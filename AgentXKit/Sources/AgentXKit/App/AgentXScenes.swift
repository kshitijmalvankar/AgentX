import AppKit
import SwiftUI

/// All of AgentX's windows. Both the Xcode app target and `AgentXDev` use this:
///
///     @main struct AgentXApp: App {
///         @NSApplicationDelegateAdaptor(AgentXAppDelegate.self) var delegate
///         var body: some Scene { AgentXScenes() }
///     }
public struct AgentXScenes: Scene {
    @State private var model = AppModel.shared

    public init() {}

    public var body: some Scene {
        Window(AppChannel.current.displayName, id: "main") {
            RootView()
                .environment(model)
                .task { await model.bootstrap() }
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Session…") { model.showNewSession = true }
                    .keyboardShortcut("n")
            }
            CommandMenu("Session") { SessionMenu().environment(model) }
            CommandGroup(after: .sidebar) {
                Button("Home") { model.section = nil }
                    .keyboardShortcut("0")
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, item in
                    Button(item.title) { model.section = item }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
                .task { await model.bootstrap() }
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// The menu bar's commands for the session that's open.
private struct SessionMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let c = model.section == .sessions ? model.sessions.selectedConversation : nil
        if let c, let id = c.claudeId {
            SessionActions(id: id, title: c.title, isArchived: model.sessions.summary(id)?.archived == true, isWorking: c.isWorking)
        } else {
            Button("Rename…") {}.disabled(true)
            Button("Archive") {}.disabled(true)
        }
    }
}

/// App-level hooks SwiftUI doesn't cover.
@MainActor
public final class AgentXAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationWillFinishLaunching(_ notification: Notification) {
        // agentx:// links come here instead of to SwiftUI, which brings the main window
        // forward for every link (and so closed the launcher a link had just opened).
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text) else { return }
        AppModel.shared.handle(url)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when running the bare `AgentXDev` binary (no .app bundle).
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        // AgentX Dev wears a badge so it's never mistaken for the installed app.
        if AppChannel.current.isDev { NSApp.dockTile.badgeLabel = "DEV" }
        LauncherController.registerHotkey()
        CircleToAsk.registerHotkey()
        ServicesProvider.register()
        KillSwitch.registerHotkey()
        // Start the engine (and the automation scheduler) even if no window opens.
        Task { await AppModel.shared.bootstrap() }
    }

    /// Keep running in the menu bar after the window closes.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// While a long task works, ⌘Q asks whether to keep it going in the background.
    /// Logging out, restarting, shutting down and the installer quit without asking;
    /// tasks carry on the next time AgentX opens.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        let running = model.tasks.active.count
        guard running > 0, !model.quitConfirmed, QuitKind.current == .user else { return .terminateNow }
        switch QuitPrompt.ask(tasks: running) {
        case .background:
            model.runInBackground()
            return .terminateCancel
        case .whenDone:
            model.quitWhenTasksDone = true
            model.runInBackground()
            return .terminateCancel
        case .quit:
            return .terminateNow
        case .cancel:
            return .terminateCancel
        }
    }

    /// Opening AgentX again (Finder, Spotlight) while it runs in the background shows the window.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { AppModel.shared.showMainWindow() }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        // Tasks that were working carry on next time.
        AppModel.shared.taskRunner.pauseForQuit()
        AppModel.shared.terminals.stopAll()
        AppModel.shared.client.stop()
    }
}

/// The main window: the home screen's bubbles, and the page that opened out of one.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var stage = PageStage()
    @State private var bubbles = FloatingViews()

    var body: some View {
        @Bindable var model = model
        GeometryReader { window in
            let frames = HomeLayout.frames(in: window.size)
            ZStack {
                HomeView(frames: frames, views: bubbles, isShowing: stage.page == nil)
                    .opacity(stage.isPageVisible ? 0 : 1)
                    .allowsHitTesting(stage.page == nil && !stage.isMoving)
                    .accessibilityHidden(stage.page != nil)
                if let page = stage.page {
                    PageView(section: page)
                        .opacity(stage.isPageVisible ? 1 : 0)
                        .allowsHitTesting(!stage.isMoving)
                        .toolbarBackgroundVisibility(stage.isPageVisible ? .automatic : .hidden, for: .windowToolbar)
                }
                BubbleCurtainView(curtain: stage.curtain)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: model.conversationOnScreen?.id) { Island.shared.lookedAtAgentX() }
            .onChange(of: model.section) { old, new in
                if let new { stage.open(bubble(new, frames, window.size), reduceMotion: reduceMotion) }
                else if let old { stage.close(bubble(old, frames, window.size), reduceMotion: reduceMotion) }
            }
        }
        .overlay(alignment: .top) { EngineBanner() }
        // Every page fits, so opening one never resizes the window.
        .frame(minWidth: 800, minHeight: 560)
        .onAppear {
            stage.start(with: model.section)
            // The window is back after running in the background: so is the Dock icon.
            model.restoreDockIcon()
        }
        .sheet(isPresented: $model.showNewSession) { NewSessionSheet().environment(model) }
        .sheet(isPresented: $model.showLogin) { LoginSheet().environment(model) }
    }

    /// A bubble where it has drifted to, with a picture of what's in it.
    private func bubble(_ section: AppSection, _ frames: [AppSection: CGRect], _ size: CGSize) -> PageStage.Bubble {
        let drift = bubbles.drift(of: section), frame = (frames[section] ?? .zero).offsetBy(dx: drift.width, dy: drift.height)
        let picture = ImageRenderer(content: BubbleFace(section: section, status: model.bubbleStatus(of: section), diameter: frame.width)
            .environment(\.colorScheme, colorScheme))
        picture.scale = stage.curtain.window?.backingScaleFactor ?? 2
        return PageStage.Bubble(section: section, frame: frame, content: size, picture: picture.cgImage)
    }
}

/// One section's page, with the way back home.
private struct PageView: View {
    @Environment(AppModel.self) private var model
    let section: AppSection

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PageBackdrop(section: section).ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Home", systemImage: "house") { model.section = nil }
                        .help("Home (⌘0)")
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .sessions: SessionsView()
        case .chats: ChatsView()
        case .github: GitHubView()
        case .system: SystemView()
        case .dashboard: DashboardView()
        case .automations: AutomationsView()
        }
    }
}

/// Shown across the top when the engine failed or nobody is signed in.
private struct EngineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .failed(let why) = model.client.status {
            banner(why, symbol: "exclamationmark.triangle.fill", tint: .red) {
                Button("Retry") { Task { await model.restartEngine() } }.secondaryButton()
            }
        } else if let account = model.account?.account, !account.isSignedIn {
            banner("Claude Code isn't signed in on this Mac. Sign in with your Claude account to use your plan.", symbol: "person.crop.circle.badge.exclamationmark", tint: .orange) {
                Button("Sign In…") { model.showLogin = true }.secondaryButton()
            }
        }
    }

    private func banner(_ text: String, symbol: String, tint: Color, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout)
            Spacer()
            action()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(tint.opacity(0.12)), in: .agentCard)
        .padding(12)
    }
}

/// Runs the real `claude` CLI so you can type /login.
struct LoginSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to Claude Code").font(.title2.bold())
            Text("Type **/login** below and follow the browser prompt to sign in with your Claude account. AgentX never sees your password; Claude Code stores the login in your Keychain.")
                .foregroundStyle(.secondary)
            if let terminal = model.terminals.session(for: Self.terminalID) {
                TerminalView(session: terminal)
                    .frame(minHeight: 360)
                    .clipShape(.rect(cornerRadius: Radius.inset))
            } else if model.client.paths?.claude == nil {
                Text("The Claude Code CLI wasn't found.").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Done") {
                    model.terminals.stop(Self.terminalID)
                    dismiss()
                    Task { await model.reloadAccount() }
                }
                .primaryButton()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 560)
        .onAppear {
            guard let claude = model.client.paths?.claude else { return }
            model.terminals.start(id: Self.terminalID, executable: claude, arguments: [], directory: NSHomeDirectory(),
                                  environment: model.terminalEnvironment)
        }
    }

    private static let terminalID = "login"
}
