import Foundation

public enum SamplingInterval: Double, CaseIterable, Identifiable, Sendable {
    case halfSecond = 0.5
    case oneSecond = 1
    case twoSeconds = 2
    case fiveSeconds = 5

    public var id: Double { rawValue }

    public var label: String {
        switch self {
        case .halfSecond: return "0.5 s"
        case .oneSecond: return "1 s"
        case .twoSeconds: return "2 s"
        case .fiveSeconds: return "5 s"
        }
    }
}

public enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case overview, ai, processes, memory, compute, diskNetwork, history, settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .ai: return "AI Models"
        case .processes: return "Processes"
        case .memory: return "Memory"
        case .compute: return "Compute"
        case .diskNetwork: return "Disk & Network"
        case .history: return "History"
        case .settings: return "Settings"
        }
    }

    public var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .ai: return "sparkles"
        case .processes: return "list.bullet.rectangle"
        case .memory: return "memorychip"
        case .compute: return "cpu"
        case .diskNetwork: return "arrow.up.arrow.down"
        case .history: return "chart.xyaxis.line"
        case .settings: return "gearshape"
        }
    }

    /// Screens that render the process table or per-process figures.
    var needsProcesses: Bool { self == .processes || self == .overview || self == .ai || self == .memory || self == .compute || self == .diskNetwork }
}

/// How much local AI work there is to follow. Decides how often process and AI tiers run while nothing is on screen.
public enum AIActivityDemand: Int, Comparable, Sendable {
    /// No runner detected.
    case none
    /// A runner is up (model loaded, or server running) but not generating.
    case loaded
    /// A runner is generating: the menu bar shows its model and tokens/sec.
    case generating

    public static func < (lhs: AIActivityDemand, rhs: AIActivityDemand) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What the UI currently needs. The engine derives its schedule from this.
public struct MonitoringDemand: Equatable, Sendable {
    public var dashboardVisible: Bool
    public var popoverVisible: Bool
    public var section: AppSection
    public var menuBarShowsLiveValues: Bool
    public var lowPowerMode: Bool
    public var aiActivity: AIActivityDemand
    /// Every display is asleep: nothing SiliconPulse draws can be seen, only history is being kept.
    public var displaysAsleep: Bool

    public init(dashboardVisible: Bool = false, popoverVisible: Bool = false, section: AppSection = .overview,
                menuBarShowsLiveValues: Bool = true, lowPowerMode: Bool = false, aiActivity: AIActivityDemand = .none,
                displaysAsleep: Bool = false) {
        self.dashboardVisible = dashboardVisible
        self.popoverVisible = popoverVisible
        self.section = section
        self.menuBarShowsLiveValues = menuBarShowsLiveValues
        self.lowPowerMode = lowPowerMode
        self.aiActivity = aiActivity
        self.displaysAsleep = displaysAsleep
    }
}

/// Interval per collection tier, in seconds.
public struct SamplingSchedule: Equatable, Sendable {
    public var system: TimeInterval
    public var processes: TimeInterval
    public var aiDiscovery: TimeInterval
    public var slow: TimeInterval

    public init(system: TimeInterval, processes: TimeInterval, aiDiscovery: TimeInterval, slow: TimeInterval) {
        self.system = system
        self.processes = processes
        self.aiDiscovery = aiDiscovery
        self.slow = slow
    }

    public var fastest: TimeInterval { min(system, processes, aiDiscovery, slow) }
}

/// Adaptive cadence: fast when someone is looking, slow when SiliconPulse only feeds the menu bar.
///
/// | State | System | Processes | AI | Power |
/// |---|---|---|---|---|
/// | Dashboard visible | base (1 s default) | 2 s on screens with process figures, else 15 s | 2 s on AI, 5 s on Overview, else 10 s | 10 s |
/// | Popover open | base | 2 s | 5 s | 10 s |
/// | Menu bar only, no AI runner | 5 s (10 s without live values) | 15 s | 30 s | 60 s |
/// | Menu bar only, runner up but idle | same | 15 s | 15 s | 60 s |
/// | Menu bar only, runner generating | same | 10 s | 10 s | 60 s |
/// | Displays asleep | 15 s | twice the menu-bar values | twice the menu-bar values | 120 s |
///
/// Intervals are averages over the whole interval (CPU ticks, byte counters and GPU time are cumulative), so a
/// slower cadence lowers chart resolution while nobody looks but does not make values less accurate.
public enum SamplingPolicy {
    public static func schedule(for demand: MonitoringDemand, base: SamplingInterval) -> SamplingSchedule {
        let b = base.rawValue
        let onScreen = !demand.displaysAsleep
        let dashboard = demand.dashboardVisible && onScreen
        let popover = demand.popoverVisible && onScreen
        var schedule: SamplingSchedule

        if dashboard {
            // The process table refreshes at most every 2 s: re-sorting ~500 NSTableView rows is by far the
            // most expensive thing SiliconPulse draws (Activity Monitor defaults to 5 s).
            let processes = demand.section.needsProcesses ? max(b, 2) : 15
            let ai: TimeInterval
            switch demand.section {
            case .ai: ai = 2
            case .overview: ai = 5
            default: ai = 10
            }
            schedule = SamplingSchedule(system: b, processes: processes, aiDiscovery: ai, slow: 10)
        } else if popover {
            schedule = SamplingSchedule(system: b, processes: max(b, 2), aiDiscovery: 5, slow: 10)
        } else {
            // Menu bar only. Process enumeration and AI discovery follow how much AI work there is to report.
            var system: TimeInterval = demand.menuBarShowsLiveValues ? max(b, 5) : 10
            var processes: TimeInterval
            var ai: TimeInterval
            switch demand.aiActivity {
            case .generating: (processes, ai) = (10, 10)
            case .loaded: (processes, ai) = (15, 15)
            case .none: (processes, ai) = (15, 30)
            }
            var slow: TimeInterval = 60
            if demand.displaysAsleep {
                system = 15
                processes *= 2
                ai *= 2
                slow = 120
            }
            schedule = SamplingSchedule(system: system, processes: processes, aiDiscovery: ai, slow: slow)
        }
        // The AI tier needs fresh per-process values, so it never runs faster than the process tier.
        schedule.aiDiscovery = max(schedule.aiDiscovery, schedule.processes)
        if !(dashboard || popover) { schedule.processes = max(schedule.processes, schedule.system) }

        if demand.lowPowerMode {
            schedule = SamplingSchedule(system: schedule.system * 2, processes: schedule.processes * 2,
                                        aiDiscovery: schedule.aiDiscovery * 2, slow: schedule.slow * 2)
        }
        return schedule
    }
}

public enum MenuBarItem: String, CaseIterable, Identifiable, Sendable {
    case cpu, gpu, memory, pressure, aiModel, tokensPerSecond

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .pressure: return "Memory pressure"
        case .aiModel: return "Active AI model"
        case .tokensPerSecond: return "Tokens/sec (when available)"
        }
    }
}

/// Builds the status-item title, e.g. "CPU 22% · GPU 91% · RAM 21.8G" or "Qwen3 · GPU 91% · 38 tok/s".
public enum MenuBarFormatter {
    public static func title(items: [MenuBarItem], snapshot: SystemSnapshot, featured: AIWorkload?, preferAI: Bool) -> String {
        var parts: [String] = []
        let showAI = preferAI && featured?.primaryModel != nil && featured?.state != .apiUnreachable
        let selected = Set(items)

        if showAI, let featured, let model = featured.primaryModel {
            parts.append(model.shortName)
            if selected.contains(.gpu), let gpu = snapshot.gpu.deviceUtilization { parts.append("GPU " + Format.percent(gpu)) }
            if let tps = featured.liveTokensPerSecond {
                parts.append(Format.fixed(tps, 0) + " tok/s")
            } else if selected.contains(.memory) {
                parts.append("RAM " + Format.compactBytes(snapshot.memory.used))
            }
            return parts.joined(separator: " · ")
        }

        for item in MenuBarItem.allCases where selected.contains(item) {
            switch item {
            case .cpu: parts.append("CPU " + Format.percent(snapshot.cpu.usage.total))
            case .gpu: if let gpu = snapshot.gpu.deviceUtilization { parts.append("GPU " + Format.percent(gpu)) }
            case .memory: parts.append("RAM " + Format.compactBytes(snapshot.memory.used))
            case .pressure: if snapshot.memory.pressure != .normal { parts.append(snapshot.memory.pressure.label.uppercased()) }
            case .aiModel:
                if !preferAI, let name = featured?.primaryModel?.shortName, featured?.state == .modelLoaded { parts.append(name) }
            case .tokensPerSecond:
                if let tps = featured?.liveTokensPerSecond { parts.append(Format.fixed(tps, 0) + " tok/s") }
            }
        }
        return parts.joined(separator: " · ")
    }
}
