import AppKit
import Observation

/// Samples the Mac's vitals every 2 seconds, but only while something is
/// showing them (System section, dashboard card, menu bar) and an AgentX window
/// is actually on screen, so AgentX costs nothing in the background.
@MainActor
@Observable
public final class SystemMonitor {
    public static let interval: Duration = .seconds(2)
    /// 3 minutes of history at 2-second samples.
    public static let historyLength = 90

    public private(set) var latest: SystemSnapshot?
    public private(set) var history: [SystemSnapshot] = []
    public let machine = MachineInfo.current()

    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var appInfo: [Int32: (name: String, icon: NSImage?)] = [:]
    /// Whether anything showing the vitals could be seen (tests replace it).
    @ObservationIgnored var isOnScreen: @MainActor () -> Bool = { SystemMonitor.anyWindowOnScreen() }

    public init() {}

    /// Call from `.onAppear`; pair with `endWatching()` in `.onDisappear`.
    public func beginWatching() {
        viewers += 1
        guard loop == nil else { return }
        loop = Task { [weak self] in
            guard let sampler = self?.sampler else { return }
            await sampler.reset()
            _ = await sampler.sample()                    // prime the counters
            try? await Task.sleep(for: .milliseconds(700))
            var paused = false
            while !Task.isCancelled {
                // Covered, minimized, on another Space, or the display is asleep: don't sample.
                guard self?.isOnScreen() ?? false else {
                    paused = true
                    try? await Task.sleep(for: Self.interval)
                    continue
                }
                if paused {
                    // Start the counters and the sparklines afresh rather than across the gap.
                    paused = false
                    self?.history.removeAll()
                    await sampler.reset()
                    _ = await sampler.sample()
                    try? await Task.sleep(for: .milliseconds(700))
                }
                let snapshot = await sampler.sample()
                guard let self, !Task.isCancelled else { return }
                self.record(snapshot)
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    public func endWatching() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        loop?.cancel()
        loop = nil
        history.removeAll()   // a gap would make the sparklines lie
    }

    /// Whether any AgentX window (main window, menu bar dropdown) is on screen and not fully covered.
    static func anyWindowOnScreen() -> Bool {
        NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) }
    }

    private func record(_ snapshot: SystemSnapshot) {
        latest = snapshot
        history.append(snapshot)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    /// An app's icon. nil for a program that isn't an app.
    func icon(_ app: AppUsage) -> NSImage? {
        guard app.isApp else { return nil }
        if let known = icons[app.path] { return known }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icons[app.path] = icon
        return icon
    }

    /// App name and icon for GUI apps; the process name otherwise.
    public func display(_ process: ProcessUsage) -> (name: String, icon: NSImage?) {
        if let cached = appInfo[process.pid], cached.name == process.name || cached.icon != nil { return cached }
        let app = NSRunningApplication(processIdentifier: process.pid)
        let info = (name: app?.localizedName ?? process.name, icon: app?.icon)
        if appInfo.count > 500 { appInfo.removeAll() }
        appInfo[process.pid] = info
        return info
    }
}
