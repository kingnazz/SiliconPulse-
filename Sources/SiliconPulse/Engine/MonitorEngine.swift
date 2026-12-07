import AppKit
import Foundation
import Observation
import SiliconPulseCore
import SiliconPulseSystem

/// The single owner of all sampling. Views never start timers; they read snapshots from here.
///
/// One loop drives every tier (system, processes, AI, slow). It sleeps until the next tier is due and is
/// woken early when demand rises (window opened, screen changed), so there is never more than one loop,
/// however often windows open and close or screens change.
@MainActor
@Observable
final class MonitorEngine {
    // MARK: Published state
    //
    // Observed values are only updated while a window or the popover is visible. SwiftUI keeps closed
    // windows' view trees alive, so publishing while nobody looks would still cost layout work every
    // sample. Sampling continues into `store` (history keeps recording), and everything is published
    // the moment something becomes visible again.

    private(set) var system: SystemSnapshot = .empty
    private(set) var processes: [ProcessSample] = []
    private(set) var processesByPID: [Int32: ProcessSample] = [:]
    private(set) var ai: AIMonitorResult = .empty
    private(set) var history = MetricHistory()
    private(set) var diagnostics = EngineDiagnostics()
    private(set) var menuBarTitle = ""
    private(set) var inspected: InspectedProcess?
    private(set) var perProcessGPUSupported: Bool?
    private(set) var isRunning = false
    private(set) var hasSystemSample = false

    // Narrow values for always-visible chrome (sidebar, toolbar). They change rarely, so views that
    // read only these are not re-rendered on every sample.
    private(set) var activeSchedule = SamplingSchedule(system: 1, processes: 2, aiDiscovery: 5, slow: 10)
    private(set) var memoryPressure: MemoryPressure = .unknown
    private(set) var loadedModelCount = 0
    private(set) var aiGenerating = false
    private(set) var machineSummary = ""

    /// Section the main window shows; set by the sidebar.
    var section: AppSection = .overview {
        didSet { if section != oldValue { updateDemand() } }
    }

    // MARK: Internals

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let aiMonitor = AIMonitor(http: URLSessionLocalHTTPClient())
    @ObservationIgnored private let apps = RunningAppsRegistry()
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var inspectorTask: Task<Void, Never>?
    @ObservationIgnored private var wakeContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var wakeTimer: Task<Void, Never>?
    @ObservationIgnored private var due: [Tier: Date] = [:]
    @ObservationIgnored private var visibleDashboards = Set<ObjectIdentifier>()
    @ObservationIgnored private var visiblePopovers = Set<ObjectIdentifier>()
    @ObservationIgnored private var demand = MonitoringDemand()
    @ObservationIgnored private(set) var ownPID: Int32 = getpid()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var displaysAsleep = false
    @ObservationIgnored private var store = Store()

    /// The latest data, whether or not it has been published to views.
    private struct Store {
        var system: SystemSnapshot = .empty
        var processes: [ProcessSample] = []
        var processesByPID: [Int32: ProcessSample] = [:]
        var ai: AIMonitorResult = .empty
        var history = MetricHistory()
        var diagnostics = EngineDiagnostics()
    }

    private enum Tier: CaseIterable { case system, processes, ai, slow }

    init(settings: AppSettings) {
        self.settings = settings
        demand.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDemand() }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestImmediate(.system) }
        })
        // Displays asleep: nothing can be seen, so only history is kept, at a low rate. Wake: sample everything at once
        // so the menu bar is current the moment the user looks.
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setDisplaysAsleep(true) }
        })
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setDisplaysAsleep(false) }
        })
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        })
    }

    private var schedule: SamplingSchedule { SamplingPolicy.schedule(for: demand, base: settings.samplingInterval) }

    var isDashboardVisible: Bool { !visibleDashboards.isEmpty }

    /// True while anything that shows live data is on screen.
    private var isPublishing: Bool { !visibleDashboards.isEmpty || !visiblePopovers.isEmpty }

    /// Latest values regardless of visibility (used by the profiler and the menu bar title).
    var latestDiagnostics: EngineDiagnostics { store.diagnostics }
    var latestSystem: SystemSnapshot { store.system }
    var latestProcesses: [ProcessSample] { store.processes }
    var latestAI: AIMonitorResult { store.ai }

    private func publishAll() {
        system = store.system
        history = store.history
        processes = store.processes
        processesByPID = store.processesByPID
        ai = store.ai
        diagnostics = store.diagnostics
        updateInspectedHistory()
    }

    // MARK: Lifecycle

    /// Starts the single sampling loop. Calling it again is a no-op.
    func start() {
        guard loopTask == nil else { return }
        apps.start()
        isRunning = true
        store.diagnostics.loopStarts += 1
        loopTask = Task { [weak self] in await self?.runLoop() }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        wake()
        isRunning = false
    }

    private func runLoop() async {
        store.diagnostics.activeLoops += 1
        defer { store.diagnostics.activeLoops -= 1 }
        updateDemand()
        while !Task.isCancelled {
            let now = Date()
            let schedule = self.schedule
            publish(schedule)

            if isDue(.slow, now) {
                store.system.thermal.power = await sampler.samplePower()
                markDone(.slow, interval: schedule.slow)
            }
            if isDue(.system, now) {
                await sampleSystem()
                markDone(.system, interval: schedule.system)
            }
            if isDue(.processes, now) {
                await sampleProcesses()
                markDone(.processes, interval: schedule.processes)
            }
            if isDue(.ai, now) {
                startAIRefresh()
                markDone(.ai, interval: schedule.aiDiscovery)
            }
            if Task.isCancelled { break }
            let next = due.values.min() ?? now.addingTimeInterval(1)
            await sleep(seconds: max(0.05, next.timeIntervalSinceNow))
        }
    }

    private func isDue(_ tier: Tier, _ now: Date) -> Bool { (due[tier] ?? .distantPast) <= now }

    private func markDone(_ tier: Tier, interval: TimeInterval) { due[tier] = Date().addingTimeInterval(interval) }

    /// Interruptible sleep: `wake()` resumes it early. Only ever one sleeper, on the main actor.
    private func sleep(seconds: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            wakeContinuation = continuation
            wakeTimer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.wake()
            }
        }
    }

    private func wake() {
        wakeTimer?.cancel()
        wakeTimer = nil
        if let continuation = wakeContinuation {
            wakeContinuation = nil
            continuation.resume()
        }
    }

    private func requestImmediate(_ tiers: Tier...) {
        for tier in tiers { due[tier] = .distantPast }
        wake()
    }

    // MARK: Demand

    func setDashboardVisible(_ visible: Bool, token: ObjectIdentifier) {
        let wasPublishing = isPublishing
        let changed = visible ? visibleDashboards.insert(token).inserted : visibleDashboards.remove(token) != nil
        if changed { visibilityChanged(wasPublishing: wasPublishing) }
    }

    func setPopoverVisible(_ visible: Bool, token: ObjectIdentifier) {
        let wasPublishing = isPublishing
        let changed = visible ? visiblePopovers.insert(token).inserted : visiblePopovers.remove(token) != nil
        if changed { visibilityChanged(wasPublishing: wasPublishing) }
    }

    private func visibilityChanged(wasPublishing: Bool) {
        if isPublishing && !wasPublishing { publishAll() }
        if isDashboardVisible { startInspectorIfNeeded() } else if inspectorTask != nil { pauseInspector() }
        updateDemand()
    }

    private func setDisplaysAsleep(_ asleep: Bool) {
        guard displaysAsleep != asleep else { return }
        displaysAsleep = asleep
        updateDemand()
    }

    private func systemDidWake() {
        store.diagnostics.wakes += 1
        Task { [sampler, aiMonitor] in
            await sampler.invalidatePortCache()
            await aiMonitor.resetBlindProbing()
        }
        requestImmediate(.system, .processes, .ai)
    }

    /// How much AI work the menu bar has to follow, from the latest AI pass.
    private var aiActivity: AIActivityDemand {
        let workloads = store.ai.workloads
        if workloads.contains(where: { $0.activity.isBusy }) { return .generating }
        return workloads.isEmpty ? .none : .loaded
    }

    func settingsChanged() {
        updateDemand()
        updateMenuBarTitle()
    }

    private func updateDemand() {
        let old = schedule
        demand = MonitoringDemand(dashboardVisible: !visibleDashboards.isEmpty, popoverVisible: !visiblePopovers.isEmpty,
                                  section: section, menuBarShowsLiveValues: settings.menuBarShowsLiveValues,
                                  lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, aiActivity: aiActivity,
                                  displaysAsleep: displaysAsleep)
        store.diagnostics.aiActivity = demand.aiActivity
        store.diagnostics.displaysAsleep = displaysAsleep
        let new = schedule
        publish(new)
        // Pull tiers forward when they should now run sooner, then wake the loop.
        let now = Date()
        var pulled = false
        func pull(_ tier: Tier, _ newInterval: TimeInterval, _ oldInterval: TimeInterval) {
            guard newInterval < oldInterval else { return }
            let target = now.addingTimeInterval(newInterval)
            if (due[tier] ?? .distantPast) > target {
                due[tier] = now
                pulled = true
            }
        }
        pull(.system, new.system, old.system)
        pull(.processes, new.processes, old.processes)
        pull(.ai, new.aiDiscovery, old.aiDiscovery)
        pull(.slow, new.slow, old.slow)
        if pulled { wake() }
    }

    private func publish(_ schedule: SamplingSchedule) {
        if activeSchedule != schedule { activeSchedule = schedule }
        store.diagnostics.schedule = schedule
    }

    // MARK: Sampling

    private func sampleSystem() async {
        let snapshot = await sampler.sampleSystem(previous: store.system)
        guard !Task.isCancelled else { return }
        var updated = snapshot
        updated.thermal.power = store.system.thermal.power
        store.system = updated
        if !hasSystemSample { hasSystemSample = true }
        if memoryPressure != updated.memory.pressure { memoryPressure = updated.memory.pressure }
        if machineSummary.isEmpty, updated.memory.total > 0 {
            machineSummary = updated.cpu.topology.brand + " · " + Format.bytes(updated.memory.total, decimals: 0)
        }
        store.history.record(updated)
        store.diagnostics.systemSamples += 1
        store.diagnostics.historyPoints = store.history.storedPointCount
        updateMenuBarTitle()
        if isPublishing {
            system = store.system
            history = store.history
            diagnostics = store.diagnostics
        }
    }

    private func sampleProcesses() async {
        // Per-process GPU time is shown on screen (process table, Compute, inspector, AI cards) and is evidence for
        // AI activity. With nothing on screen and no AI runner to watch it is not needed.
        let includeGPU = isPublishing || !store.ai.workloads.isEmpty || store.diagnostics.aiRefreshes == 0
        let samples = await sampler.sampleProcesses(apps: apps.snapshot, includeGPUClients: includeGPU)
        guard !Task.isCancelled else { return }
        if !includeGPU { store.diagnostics.gpuClientScansSkipped += 1 }
        store.processes = samples
        var map: [Int32: ProcessSample] = [:]
        map.reserveCapacity(samples.count)
        for sample in samples { map[sample.pid] = sample }
        store.processesByPID = map
        let gpuSupported = await sampler.perProcessGPUSupported
        if perProcessGPUSupported != gpuSupported { perProcessGPUSupported = gpuSupported }
        store.diagnostics.processSamples += 1
        if let me = map[ownPID] {
            store.diagnostics.selfCPUPercent = me.cpuPercent
            store.diagnostics.selfFootprint = me.memoryFootprint
        }
        store.diagnostics.timings = await sampler.collectorTimings()
        if isPublishing {
            processes = store.processes
            processesByPID = store.processesByPID
            diagnostics = store.diagnostics
            updateInspectedHistory()
        }
    }

    private func startAIRefresh() {
        guard aiTask == nil else {
            store.diagnostics.aiRefreshesSkippedBusy += 1
            return
        }
        let samples = store.processes
        let probe = settings.probeDefaultPorts
        let endpoints = settings.customEndpointURLs
        aiTask = Task { [weak self, sampler, aiMonitor] in
            let candidates = await sampler.aiCandidates(from: samples)
            let result = await aiMonitor.refresh(candidates: candidates, samples: samples, probeDefaultPorts: probe,
                                                 customEndpoints: endpoints)
            guard let self else { return }
            self.store.ai = result
            self.aiTask = nil
            let loaded = result.workloads.filter { $0.state == .modelLoaded }.count
            if self.loadedModelCount != loaded { self.loadedModelCount = loaded }
            let generating = result.workloads.contains { $0.activity.isBusy }
            if self.aiGenerating != generating { self.aiGenerating = generating }
            self.store.diagnostics.aiRefreshes += 1
            if result.blindProbeSkipped { self.store.diagnostics.aiBlindProbesSkipped += 1 }
            self.store.diagnostics.lastAIRefreshDuration = result.duration
            self.updateMenuBarTitle()
            // Runner started, stopped, or began/finished generating: follow it at the matching cadence.
            if self.demand.aiActivity != self.aiActivity { self.updateDemand() }
            if self.isPublishing {
                self.ai = self.store.ai
                self.diagnostics = self.store.diagnostics
            }
        }
    }

    /// Re-run AI detection now (e.g. the user just started a runner).
    func refreshAINow() {
        Task { [sampler, aiMonitor] in
            await sampler.invalidatePortCache()
            await aiMonitor.resetBlindProbing()
        }
        requestImmediate(.processes, .ai)
    }

    private func updateMenuBarTitle() {
        let title = MenuBarFormatter.title(items: Array(settings.menuBarItems), snapshot: store.system, featured: store.ai.featured,
                                           preferAI: settings.menuBarPrefersAI)
        if title != menuBarTitle { menuBarTitle = title }
    }

    // MARK: AI helpers

    /// PROCESS-scope aggregates for a workload, from the latest process sample (fresher than the AI tier).
    func liveProcessMetrics(for workload: AIWorkload) -> (cpu: Double?, memory: UInt64?, gpu: Double?) {
        let samples = workload.processPIDs.compactMap { processesByPID[$0] }
        let cpu = samples.compactMap(\.cpuPercent)
        let memory = samples.compactMap(\.memoryFootprint)
        let gpu = samples.compactMap(\.gpuTimeShare)
        return (cpu.isEmpty ? workload.processCPUPercent : cpu.reduce(0, +),
                memory.isEmpty ? workload.processMemory : memory.reduce(0, +),
                gpu.isEmpty ? workload.processGPUTimeShare : gpu.reduce(0, +))
    }

    // MARK: Inspector

    /// Starts collecting deeper metrics for one process. Only the selected process is inspected.
    func inspect(_ identity: ProcessIdentity?) {
        guard identity != inspected?.identity else { return }
        inspectorTask?.cancel()
        inspectorTask = nil
        guard let identity else {
            inspected = nil
            return
        }
        inspected = InspectedProcess(identity: identity)
        updateInspectedHistory()
        startInspectorIfNeeded()
    }

    /// Socket and open-file scans for the inspected process run only while the dashboard is visible; they pause when
    /// the window is minimized, covered or closed, and resume (with an immediate scan) when it is visible again.
    private func startInspectorIfNeeded() {
        guard inspectorTask == nil, isDashboardVisible, let identity = inspected?.identity else { return }
        inspectorTask = Task { [weak self, sampler] in
            while !Task.isCancelled {
                let details = await sampler.details(for: identity)
                guard let self, !Task.isCancelled, self.inspected?.identity == identity else { return }
                self.inspected?.details = details
                // Listening sockets and open files change slowly.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func pauseInspector() {
        inspectorTask?.cancel()
        inspectorTask = nil
        store.diagnostics.inspectorPauses += 1
    }

    private func updateInspectedHistory() {
        guard var current = inspected, let sample = processesByPID[current.identity.pid],
              sample.startTime == current.identity.startTime else { return }
        let now = Date()
        if let cpu = sample.cpuPercent { current.cpu.append(cpu, at: now) }
        if let memory = sample.memoryFootprint { current.memory.append(Double(memory), at: now) }
        inspected = current
    }

    // MARK: Profiling support

    func collectorTimings() async -> [CollectorTiming] { await sampler.collectorTimings() }
}

/// State kept only for the process shown in the inspector.
struct InspectedProcess: Equatable {
    var identity: ProcessIdentity
    var details: ProcessDetails?
    var cpu = HistorySeries()
    var memory = HistorySeries()

    static func == (lhs: InspectedProcess, rhs: InspectedProcess) -> Bool {
        lhs.identity == rhs.identity && lhs.details == rhs.details && lhs.cpu.latest == rhs.cpu.latest
            && lhs.memory.latest == rhs.memory.latest && lhs.cpu.storedPointCount == rhs.cpu.storedPointCount
    }
}
