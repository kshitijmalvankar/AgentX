import AppKit
import SwiftUI

/// Guiding you through a task in an app, one step at a time: the pointer stays on the
/// step until you click it, then AgentX looks at the app again and points at the next
/// one, until it's done. A menu command is followed into the menu as it opens. "Do it for
/// me" does the steps instead, each shown with the pointer first; it stops before a step
/// that sends, deletes, pays, submits, signs in or grants something, which is yours to
/// click (or "Do this step"). A bar at the bottom of the screen says where you are; Stop
/// or Esc ends it.
@MainActor
final class Guide {
    static let shared = Guide()
    /// A task this long is more than a guide should do on its own.
    static let maxSteps = 10

    let state = GuideState()

    private var app: NSRunningApplication?
    private var goal = ""
    /// The steps done so far ("File › Export as PDF…").
    private var done: [String] = []
    private var current: ShowHow.Found?
    /// The labels the last look saw, so what a click opens can come first.
    private var seen: Set<String>?
    /// Doing the steps for you.
    private var doing = false
    /// The menu being pointed into has been seen open.
    private var menuOpened = false
    private var work: Task<Void, Never>?
    private var follow: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var panel: NSPanel?

    var isActive: Bool { app != nil }

    /// Start guiding toward `goal` in `app` from its first step.
    func start(_ goal: String, in app: NSRunningApplication, first: ShowHow.Found) {
        end()
        self.goal = goal
        self.app = app
        done = []
        doing = false
        seen = nil
        state.goal = goal
        state.appName = app.localizedName ?? "the app"
        state.canAct = ScreenActions.mayAct(in: app)
        showBar()
        // Your clicks should go to the app, not just bring it forward.
        ScreenActions.bringForward(app)
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return }   // Esc
            Task { @MainActor in Guide.shared.stop() }
        }
        Task { seen = Set(await ShowHow.gather(app).map(\.label)) }
        show(first)
    }

    /// "Do it for me": do this step and the ones after it (stopping before risky ones).
    func doItForMe() {
        guard let current, state.canAct else { return }
        doing = true
        show(current)
    }

    /// "Do this step": you've OK'd a risky step.
    func doThisStep() {
        guard let current, state.canAct else { return }
        work?.cancel()
        work = Task { await act(current, approved: true) }
    }

    func stop() { end() }

    // MARK: Steps

    private func show(_ found: ShowHow.Found) {
        guard let app else { return }
        current = found
        stopWatching()
        work?.cancel()
        state.step = done.count + 1
        // A menu's place in the menu bar, as it is now that the app is in front (an app in
        // the background reports its menu bar with no size).
        var found = found
        if case .menuCommand(let path) = found.item.kind, let top = ScreenTargets.openMenuFrames(path, pid: app.processIdentifier).first {
            found.item.frame = top
        }
        current = found
        PointerOverlay.shared.point(at: found.item.frame, label: found.note, hold: true)
        let risky = ScreenActions.isRisky(found.item)
        if doing, !risky, state.canAct {
            state.phase = .doing(Self.describe(found, doing: true))
            work = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))   // long enough to see where
                guard !Task.isCancelled else { return }
                await self?.act(found)
            }
            return
        }
        state.phase = risky ? .yours(found.item.leaf) : .pointing(Self.describe(found, doing: false))
        watch(found, in: app)
    }

    /// Wait for you to do the step: a click on it, or for a menu command, the menu opening
    /// (the pointer follows into it) and closing on the command.
    private func watch(_ found: ShowHow.Found, in app: NSRunningApplication) {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            let point = Guide.mouse
            Task { @MainActor in Guide.shared.clicked(at: point) }
        }
        guard case .menuCommand(let path) = found.item.kind else { return }
        let pid = app.processIdentifier
        follow = Task { [weak self] in
            var shown: CGRect?, depth = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let frames = await Task.detached { ScreenTargets.openMenuFrames(path, pid: pid) }.value
                guard !Task.isCancelled, let self else { return }
                if frames.count >= 2 {
                    menuOpened = true
                    if frames.last != shown {
                        shown = frames.last
                        depth = frames.count - 1
                        PointerOverlay.shared.point(at: frames[depth], label: path[depth...].joined(separator: ", then "), hold: true)
                    }
                } else if menuOpened {
                    // The menu closed: on the command if the mouse is on it, otherwise look again.
                    let chosen = depth == path.count - 1 && (shown?.insetBy(dx: -4, dy: -4).contains(Self.mouse) ?? false)
                    chosen ? advance(after: found) : lookAgain(progressed: false)
                    return
                }
            }
        }
    }

    private func clicked(at point: CGPoint) {
        guard let current else { return }
        switch state.phase {
        case .pointing, .yours: break
        default: return
        }
        if case .menuCommand = current.item.kind {
            // Opening the menu, or choosing in it: the menu follower sees to that.
            if menuOpened || current.item.frame.insetBy(dx: -4, dy: -4).contains(point) { return }
            lookAgain(progressed: false)
            return
        }
        current.item.frame.insetBy(dx: -6, dy: -6).contains(point) ? advance(after: current) : lookAgain(progressed: false)
    }

    /// Do the step: press it, choose it, or click it.
    private func act(_ found: ShowHow.Found, approved: Bool = false) async {
        guard let app else { return }
        stopWatching()
        state.phase = .doing(Self.describe(found, doing: true))
        do {
            try await ScreenActions.perform(found.item, in: app, approved: approved)
            AppModel.shared.activity.record(.tool, Self.verb(found.item), tool: "screen",
                                            detail: "“\(found.item.label)” in \(state.appName)", origin: "Guide (on this Mac)")
            advance(after: found)
        } catch {
            // Leave it to you: keep pointing, and say why.
            doing = false
            state.phase = .problem(error.localizedDescription)
            watch(found, in: app)
        }
    }

    private func advance(after found: ShowHow.Found) {
        done.append(found.item.label)
        guard done.count < Self.maxSteps else {
            finish("That's as far as I'll go on my own.")
            return
        }
        lookAgain(progressed: true)
    }

    /// Look at the app again for the next step. After a click that wasn't the step, keep
    /// pointing at it if it's still there.
    private func lookAgain(progressed: Bool) {
        guard let app else { return }
        stopWatching()
        work?.cancel()
        if progressed { state.phase = .looking }
        let goal = goal, steps = done, before = seen, current = current
        work = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))   // let the app catch up
            guard !Task.isCancelled else { return }
            let (step, now) = await ShowHow.next(goal, done: steps, in: app, before: before, fresh: true)
            guard !Task.isCancelled, let self else { return }
            seen = now
            switch step {
            case .item(let found):
                show(found)
            case .done where progressed:
                finish("Done.")
            case .nothing where progressed:
                finish(steps.isEmpty ? "I can't see what to click here." : "That's as far as I can see from here.")
            default:
                if let current, now.contains(current.item.label) { show(current) } else { finish("The screen changed, so I've stopped.") }
            }
        }
    }

    private func finish(_ message: String) {
        stopWatching()
        work?.cancel()
        PointerOverlay.shared.hide()
        current = nil
        doing = false
        state.phase = .finished(message)
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    private func end() {
        stopWatching()
        work?.cancel()
        closeTask?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if app != nil { PointerOverlay.shared.hide() }
        panel?.orderOut(nil)
        app = nil
        current = nil
        doing = false
    }

    private func stopWatching() {
        follow?.cancel()
        follow = nil
        menuOpened = false
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: Words

    /// "Click File, then Export as PDF…", or "Choosing File › Export as PDF…".
    static func describe(_ found: ShowHow.Found, doing: Bool) -> String {
        func ongoing(_ text: String) -> String { text.hasSuffix("…") ? text : text + "…" }
        return switch (found.item.kind, doing) {
        case (.menuCommand(let path), false): "Click " + path.joined(separator: ", then ")
        case (.menuCommand(let path), true): ongoing("Choosing " + path.joined(separator: " › "))
        case (_, false): "Click “\(found.item.label)”"
        case (_, true): "Clicking “\(found.item.label)”…"
        }
    }

    static func verb(_ item: ShowHow.Item) -> String {
        if case .menuCommand = item.kind { return "chose" }
        return "clicked"
    }

    /// The mouse, in global coordinates with the origin at the top-left of the main screen.
    static var mouse: CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
    }

    // MARK: The bar

    private func showBar() {
        let panel = self.panel ?? GuidePanel(rootView: GuideBar(state: state))
        self.panel = panel
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = GuidePanel.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 20))
        }
        panel.orderFrontRegardless()
    }
}

/// Where the guide is, for its bar.
@MainActor
@Observable
final class GuideState {
    enum Phase: Equatable {
        case looking
        /// "Click File, then Export as PDF…"
        case pointing(String)
        /// A risky step ("Send"): yours to click, or Do this step.
        case yours(String)
        case doing(String)
        case problem(String)
        case finished(String)
    }

    var goal = ""
    var appName = ""
    var step = 1
    var phase: Phase = .looking
    /// Whether AgentX may act in this app (not System Settings, a password prompt, itself…).
    var canAct = false
}

/// The bar's window: floats over everything, never takes the keyboard or brings AgentX
/// forward (so the app you're working in stays in front), and takes the first click.
private final class GuidePanel: NSPanel {
    static let size = NSSize(width: 560, height: 84)

    init(rootView: GuideBar) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        contentView = GuideHostingView(rootView: rootView.frame(width: Self.size.width, height: Self.size.height))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class GuideHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct GuideBar: View {
    let state: GuideState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.goal)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(status)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if case .looking = state.phase { ProgressView().controlSize(.small) }
            if case .doing = state.phase { ProgressView().controlSize(.small) }
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cardSurface()
        .padding(6)
    }

    @ViewBuilder private var buttons: some View {
        switch state.phase {
        case .pointing:
            if state.canAct { Button("Do it for me") { Guide.shared.doItForMe() }.primaryButton() }
            Button("Stop") { Guide.shared.stop() }.secondaryButton()
        case .yours:
            if state.canAct { Button("Do this step") { Guide.shared.doThisStep() }.secondaryButton() }
            Button("Stop") { Guide.shared.stop() }.secondaryButton()
        case .finished:
            Button("Close") { Guide.shared.stop() }.secondaryButton()
        case .looking, .doing, .problem:
            Button("Stop") { Guide.shared.stop() }.secondaryButton()
        }
    }

    private var status: String {
        switch state.phase {
        case .looking: "Looking for the next step…"
        case .pointing(let text): "Step \(state.step) · \(text)"
        case .yours(let name): "Step \(state.step) · Click “\(name)” yourself, or let me"
        case .doing(let text): "Step \(state.step) · \(text)"
        case .problem(let text): text
        case .finished(let text): text
        }
    }

    private var symbol: String {
        switch state.phase {
        case .finished: "checkmark.circle"
        case .doing: "wand.and.stars"
        case .yours, .problem: "hand.raised"
        default: "hand.point.up.left"
        }
    }
}
