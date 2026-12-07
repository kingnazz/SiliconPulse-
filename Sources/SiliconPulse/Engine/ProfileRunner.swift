import AppKit
import Darwin
import SiliconPulseCore
import SwiftUI

/// Scripted self-profiling, enabled with `--profile <directory>`.
///
/// Drives the real app through its states (dashboard visible, every screen, window closed, rapid open/close)
/// and records SiliconPulse's own CPU time and memory footprint per phase, plus window screenshots.
/// The numbers come from the kernel's accounting for this process (getrusage, task_info), not estimates.
@MainActor
final class ProfileRunner {
    struct Phase: Codable {
        var name: String
        var seconds: Double
        var cpuSeconds: Double
        var averageCPUPercent: Double
        var footprintStartMB: Double
        var footprintEndMB: Double
        /// Resident set size at the end of the phase (includes shared framework pages, unlike the footprint).
        var residentEndMB: Double
        var systemSamples: Int
        var processSamples: Int
        var aiRefreshes: Int
        var activeLoopsAtEnd: Int
        var loopStartsAtEnd: Int
        var historyPoints: Int
    }

    struct Report: Codable {
        var machine: String
        var macOS: String
        var logicalCores: Int
        var memoryGB: Double
        var phases: [Phase]
        var collectors: [Collector]
        var gpuReported: Bool
        var perProcessGPUSupported: Bool?
        var processCount: Int
        var restrictedProcessCount: Int
        var aiWorkloads: [String]
        var problems: [String]
    }

    struct Collector: Codable {
        var name: String
        var runs: Int
        var averageCPUMilliseconds: Double
        var lastWallMilliseconds: Double
    }

    private let engine: MonitorEngine
    private let directory: URL
    private var phases: [Phase] = []
    private var problems: [String] = []

    init(engine: MonitorEngine, directory: URL) {
        self.engine = engine
        self.directory = directory
    }

    func start() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { await run() }
    }

    /// `SILICONPULSE_PROFILE_SCENARIO=idle` profiles a machine with no AI runners: dashboard, minimized and
    /// menu-bar-only phases only. The default (`full`) drives every screen.
    private var scenario: String { ProcessInfo.processInfo.environment["SILICONPULSE_PROFILE_SCENARIO"] ?? "full" }

    private var soakMinutes: Int { Int(ProcessInfo.processInfo.environment["SILICONPULSE_SOAK_MINUTES"] ?? "") ?? 0 }

    private func run() async {
        if scenario == "idle" { await runIdle() } else { await runFull() }
        writeReport()
        try? await Task.sleep(nanoseconds: 500_000_000)
        NSApp.terminate(nil)
    }

    /// Idle machine: what SiliconPulse costs while it sits in the menu bar and nothing interesting happens.
    private func runIdle() async {
        engine.section = .overview
        await wait(6)
        await measure("Idle · window visible · Overview", seconds: 30)

        minimizeMainWindow()
        await wait(3)
        await measure("Idle · window minimized", seconds: 30)

        AppWindows.mainWindow?.deminiaturize(nil)
        await wait(2)
        closeMainWindow()
        await wait(4)
        let minutes = max(1, soakMinutes)
        let first = phases.count
        for minute in 1...minutes { await measure("Idle · menu bar only · minute \(minute)", seconds: 60) }
        let hidden = Array(phases[first...])
        if hidden.count >= 3 {
            let growth = hidden[hidden.count - 1].footprintEndMB - hidden[1].footprintStartMB
            if growth > 8 { problems.append("Footprint grew \(Format.fixed(growth, 1)) MB while idle in the menu bar") }
        }
        if engine.latestDiagnostics.activeLoops != 1 { problems.append("Expected 1 sampling loop, found \(engine.latestDiagnostics.activeLoops)") }
    }

    private func runFull() async {
        engine.section = .overview
        await wait(6)
        await measure("Window visible · Overview (1 s sampling)", seconds: 30)

        // Tour every screen and capture it.
        let tourStart = mark()
        for section in AppSection.allCases {
            engine.section = section
            await wait(3.5)
            capture(name: "\(section.rawValue)")
        }
        record("Screen tour (all sections)", start: tourStart)

        engine.section = .processes
        await wait(2)
        await measure("Window visible · Processes", seconds: 20)

        engine.section = .ai
        await wait(2)
        await measure("Window visible · AI Models", seconds: 15)

        renderPopover()

        // Minimized: the dashboard is not visible, so it must cost what the menu bar costs.
        minimizeMainWindow()
        await wait(3)
        await measure("Window minimized", seconds: 20)
        AppWindows.mainWindow?.deminiaturize(nil)
        await wait(2)

        engine.section = .overview
        closeMainWindow()
        await wait(4)
        await measure("Window closed · menu bar only", seconds: 40)

        // Open and close the window repeatedly: must not accumulate loops or tasks.
        let cycleStart = mark()
        for _ in 0..<10 {
            AppWindows.showMain()
            await wait(1.2)
            closeMainWindow()
            await wait(1.2)
        }
        record("10× open/close window", start: cycleStart)
        if engine.latestDiagnostics.activeLoops != 1 { problems.append("Expected 1 sampling loop, found \(engine.latestDiagnostics.activeLoops)") }
        if engine.latestDiagnostics.loopStarts != 1 { problems.append("Sampling loop was started \(engine.latestDiagnostics.loopStarts) times") }

        AppWindows.showMain()
        engine.section = .overview
        await wait(3)
        await measure("Window reopened · Overview", seconds: 20)
        capture(name: "overview-final")

        // Optional soak (SILICONPULSE_SOAK_MINUTES): minutes with the dashboard visible, then minutes with the
        // window closed. Memory must plateau: a steady climb would mean something is unbounded.
        if soakMinutes > 0 {
            let firstSoakPhase = phases.count
            for minute in 1...soakMinutes { await measure("Soak · window visible · minute \(minute)", seconds: 60) }
            closeMainWindow()
            for minute in 1...soakMinutes { await measure("Soak · window closed · minute \(minute)", seconds: 60) }
            let soak = Array(phases[firstSoakPhase...])
            // Ignore the first visible minute (caches warm up) and compare like with like.
            if soak.count >= 4 {
                let visibleGrowth = soak[soakMinutes - 1].footprintEndMB - soak[1].footprintStartMB
                let hiddenGrowth = soak[soak.count - 1].footprintEndMB - soak[soakMinutes + 1].footprintStartMB
                if visibleGrowth > 8 { problems.append("Footprint grew \(Format.fixed(visibleGrowth, 1)) MB during the visible soak") }
                if hiddenGrowth > 8 { problems.append("Footprint grew \(Format.fixed(hiddenGrowth, 1)) MB during the hidden soak") }
            }
            if engine.latestDiagnostics.activeLoops != 1 { problems.append("Loop count changed during soak") }
        }
    }

    // MARK: Measurement

    private struct Mark {
        var time: Date
        var cpu: Double
        var footprint: Double
        var resident: Double
        var diagnostics: EngineDiagnostics
    }

    private func mark() -> Mark {
        let memory = Self.ownMemoryMB()
        return Mark(time: Date(), cpu: Self.ownCPUSeconds(), footprint: memory.footprint, resident: memory.resident,
                    diagnostics: engine.latestDiagnostics)
    }

    private func measure(_ name: String, seconds: Double) async {
        let start = mark()
        await wait(seconds)
        record(name, start: start)
    }

    private func record(_ name: String, start: Mark) {
        let end = mark()
        let wall = end.time.timeIntervalSince(start.time)
        let cpu = end.cpu - start.cpu
        phases.append(Phase(name: name, seconds: wall, cpuSeconds: cpu, averageCPUPercent: wall > 0 ? cpu / wall * 100 : 0,
                            footprintStartMB: start.footprint, footprintEndMB: end.footprint, residentEndMB: end.resident,
                            systemSamples: end.diagnostics.systemSamples - start.diagnostics.systemSamples,
                            processSamples: end.diagnostics.processSamples - start.diagnostics.processSamples,
                            aiRefreshes: end.diagnostics.aiRefreshes - start.diagnostics.aiRefreshes,
                            activeLoopsAtEnd: end.diagnostics.activeLoops, loopStartsAtEnd: end.diagnostics.loopStarts,
                            historyPoints: end.diagnostics.historyPoints))
        writeReport()
    }

    private func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func ownCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Physical footprint (what Activity Monitor's Memory column and `footprint` report) and resident size.
    static func ownMemoryMB() -> (footprint: Double, resident: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.resident_size) / 1_048_576)
    }

    // MARK: Windows & screenshots

    private func closeMainWindow() {
        AppWindows.mainWindow?.close()
    }

    private func minimizeMainWindow() {
        AppWindows.mainWindow?.miniaturize(nil)
    }

    /// Captures the app's own main window (no screen-recording permission needed for own windows).
    private func capture(name: String) {
        guard let window = AppWindows.mainWindow, let content = window.contentView else {
            problems.append("No main window to capture for \(name)")
            return
        }
        let view = content.superview ?? content
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: directory.appendingPathComponent("screen-\(name).png"))
        }
    }

    private func renderPopover() {
        let view = MenuBarPopover(alwaysLive: true)
            .environment(engine)
            .environment(engine.settings)
            .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: directory.appendingPathComponent("screen-menubar-popover.png"))
        }
    }

    // MARK: Report

    private func writeReport() {
        let snapshot = engine.latestSystem
        let processes = engine.latestProcesses
        let report = Report(
            machine: snapshot.cpu.topology.brand,
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            logicalCores: snapshot.cpu.topology.logicalCores,
            memoryGB: Double(snapshot.memory.total) / 1_073_741_824,
            phases: phases,
            collectors: engine.latestDiagnostics.timings.map {
                Collector(name: $0.name, runs: $0.runs, averageCPUMilliseconds: $0.averageCPUMilliseconds,
                          lastWallMilliseconds: Double($0.lastWallNanoseconds) / 1_000_000)
            },
            gpuReported: snapshot.gpu.isAvailable,
            perProcessGPUSupported: engine.perProcessGPUSupported,
            processCount: processes.count,
            restrictedProcessCount: processes.filter { !$0.countersAvailable }.count,
            aiWorkloads: engine.latestAI.workloads.map { w in
                var text = "\(w.runner.displayName): \(w.state.label)"
                if let model = w.primaryModel { text += " · \(model.displayName)" }
                text += " · " + (w.tokensPerSecond.value.map { Format.tokensPerSecond($0) } ?? "tok/s unavailable")
                return text + " · " + w.activity.label
            },
            problems: problems)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: directory.appendingPathComponent("report.json"))
        }
        try? markdown(report).write(to: directory.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
    }

    private func markdown(_ r: Report) -> String {
        var lines = [
            "# SiliconPulse self-profile",
            "",
            "Machine: \(r.machine), \(r.logicalCores) logical cores, \(Format.fixed(r.memoryGB, 0)) GB, \(r.macOS)",
            "GPU utilization reported: \(r.gpuReported) · per-process GPU accounting: \(r.perProcessGPUSupported.map(String.init) ?? "unknown")",
            "Processes: \(r.processCount) (\(r.restrictedProcessCount) restricted)",
            "",
            "| Phase | Duration | CPU time | Avg CPU | Footprint start → end | RSS end | System samples | Process samples | AI refreshes | Loops |",
            "|---|---|---|---|---|---|---|---|---|---|",
        ]
        for p in r.phases {
            lines.append("| \(p.name) | \(Format.fixed(p.seconds, 0)) s | \(Format.fixed(p.cpuSeconds, 2)) s | \(Format.fixed(p.averageCPUPercent, 2))% | \(Format.fixed(p.footprintStartMB, 1)) → \(Format.fixed(p.footprintEndMB, 1)) MB | \(Format.fixed(p.residentEndMB, 1)) MB | \(p.systemSamples) | \(p.processSamples) | \(p.aiRefreshes) | \(p.activeLoopsAtEnd) running / \(p.loopStartsAtEnd) started |")
        }
        lines += ["", "| Collector | Runs | Avg thread CPU | Last wall time |", "|---|---|---|---|"]
        for c in r.collectors {
            lines.append("| \(c.name) | \(c.runs) | \(Format.fixed(c.averageCPUMilliseconds, 3)) ms | \(Format.fixed(c.lastWallMilliseconds, 3)) ms |")
        }
        lines += ["", "AI workloads: " + (r.aiWorkloads.isEmpty ? "none" : r.aiWorkloads.joined(separator: ", ")),
                  "Problems: " + (r.problems.isEmpty ? "none" : r.problems.joined(separator: "; "))]
        return lines.joined(separator: "\n") + "\n"
    }
}
