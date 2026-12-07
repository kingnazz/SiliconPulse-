import Darwin
import Foundation
import SiliconPulseCore

/// Owns every collector. All OS calls happen on this actor, off the main thread,
/// and each collector's own CPU cost is measured so SiliconPulse can report what it costs.
public actor SystemSampler {
    private let cpu = CPUCollector()
    private let memory = MemoryCollector()
    private let gpu = GPUCollector()
    private let disk = DiskCollector()
    private let network = NetworkCollector()
    private let power = PowerCollector()
    private let processes = ProcessCollector()
    private var gpuTracker = GPUTimeTracker()
    private var lastPower: PowerSnapshot = .unknown
    private var timings: [String: CollectorTiming] = [:]
    private var lastProcesses: [ProcessSample] = []
    /// Listening ports per candidate, rescanned at most every `portRescanInterval` seconds.
    private var portCache: [ProcessIdentity: (ports: [UInt16], time: UInt64)] = [:]
    private let portRescanInterval: UInt64 = 15_000_000_000
    /// A candidate with no listening socket is checked again sooner: servers bind their port a few
    /// seconds after they start (oMLX preloads models first), and until then they look unreachable.
    private let emptyPortRescanInterval: UInt64 = 3_000_000_000
    /// Candidate classification never changes for a process, so it is decided once per PID + start time.
    private var candidateCache: [ProcessIdentity: Bool] = [:]

    public init() {}

    public var ownPID: Int32 { processes.ownPID }

    public nonisolated var cpuTopology: CPUTopology { CPUCollector.readTopology() }

    private func measure<T>(_ name: String, _ body: () -> T) -> T {
        let cpuStart = Clock.threadCPUNanoseconds()
        let wallStart = Clock.uptimeNanoseconds()
        let value = body()
        let cpu = Clock.threadCPUNanoseconds() &- cpuStart
        let wall = Clock.uptimeNanoseconds() &- wallStart
        timings[name, default: CollectorTiming(name: name)].record(cpu: cpu, wall: wall)
        return value
    }

    /// Fast tier: CPU, GPU, memory, disk, network, thermal.
    public func sampleSystem(previous: SystemSnapshot) -> SystemSnapshot {
        let now = Clock.uptimeNanoseconds()
        let cpuSnapshot = measure("CPU") { cpu.sample() }
        let gpuSnapshot = measure("GPU") { gpu.sample() }
        let memorySnapshot = measure("Memory") { memory.sample(now: now) }
        let diskSnapshot = measure("Disk") { disk.sample(now: now) }
        let networkSnapshot = measure("Network") { network.sample(now: now) }
        let thermal = measure("Thermal") { power.thermalLevel() }
        var snapshot = SystemSnapshot.assemble(previous: previous, timestamp: Date(), cpu: cpuSnapshot, gpu: gpuSnapshot,
                                               memory: memorySnapshot, disk: diskSnapshot, network: networkSnapshot,
                                               thermal: thermal)
        snapshot.thermal.power = lastPower
        return snapshot
    }

    /// Slow tier: power source and battery.
    public func samplePower() -> PowerSnapshot {
        lastPower = measure("Power") { power.power() }
        return lastPower
    }

    /// Process tier: process table plus, when `includeGPUClients`, per-process GPU time.
    ///
    /// Skipping the GPU client scan forgets the previous GPU totals, so the first share after it resumes is not an
    /// average over the whole gap: per-process GPU reads "—" for one sample, then live values.
    public func sampleProcesses(apps: [Int32: RunningAppInfo], includeGPUClients: Bool = true) -> [ProcessSample] {
        let now = Clock.uptimeNanoseconds()
        var shares: [Int32: Double] = [:]
        if includeGPUClients {
            let gpuTotals = measure("GPU clients") { gpu.perProcessGPUTime() }
            shares = gpuTotals.map { gpuTracker.update(totals: $0, now: now) } ?? [:]
        } else {
            gpuTracker = GPUTimeTracker()
        }
        let result = measure("Processes") { processes.sample(now: now, apps: apps, gpuShares: shares) }
        lastProcesses = result
        return result
    }

    public var perProcessGPUSupported: Bool? { gpu.perProcessSupported }

    /// AI tier: arguments, selected environment and listening ports for candidate processes only.
    public func aiCandidates(from samples: [ProcessSample]) -> [AIProcessInfo] {
        let now = Clock.uptimeNanoseconds()
        let result = measure("AI candidates") {
            samples.filter(isCandidate).map { sample in
                let args = sample.countersAvailable ? processes.arguments(for: sample.id) : nil
                var environment: [String: String] = [:]
                for key in ["OLLAMA_HOST", "OMLX_PORT"] {
                    if let value = args?.environment[key] { environment[key] = value }
                }
                return AIProcessInfo(sample: sample, arguments: args?.arguments ?? [], environment: environment,
                                     listeningPorts: sample.countersAvailable ? listeningPorts(for: sample.id, now: now) : [])
            }
        }
        if candidateCache.count > samples.count + 256 {
            let alive = Set(samples.map(\.id))
            candidateCache = candidateCache.filter { alive.contains($0.key) }
            portCache = portCache.filter { alive.contains($0.key) }
        }
        return result
    }

    private func isCandidate(_ sample: ProcessSample) -> Bool {
        if let cached = candidateCache[sample.id] { return cached }
        let value = AICandidateFilter.isCandidate(sample)
        candidateCache[sample.id] = value
        return value
    }

    private func listeningPorts(for identity: ProcessIdentity, now: UInt64) -> [UInt16] {
        if let cached = portCache[identity],
           now &- cached.time < (cached.ports.isEmpty ? emptyPortRescanInterval : portRescanInterval) { return cached.ports }
        let ports = Array(Set(processes.listeningSockets(pid: identity.pid).map(\.port))).sorted()
        portCache[identity] = (ports, now)
        return ports
    }

    /// Forces the next AI pass to rescan listening ports (e.g. the user asked for a refresh).
    public func invalidatePortCache() { portCache.removeAll() }

    /// Inspector detail for one process.
    public func details(for identity: ProcessIdentity) -> ProcessDetails {
        measure("Inspector") {
            ProcessDetails(pid: identity.pid,
                           arguments: processes.arguments(for: identity)?.arguments ?? [],
                           workingDirectory: processes.workingDirectory(pid: identity.pid),
                           listening: processes.listeningSockets(pid: identity.pid),
                           openFileCount: processes.openFileCount(pid: identity.pid))
        }
    }

    public func collectorTimings() -> [CollectorTiming] {
        timings.values.sorted { $0.averageCPUMilliseconds > $1.averageCPUMilliseconds }
    }
}
