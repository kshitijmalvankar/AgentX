import AppKit
import Foundation
import Observation

/// The bubbles on the home screen, in order (⌘1 to ⌘6). Each opens into its own page.
public enum AppSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case sessions, chats, github, system, dashboard, automations

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .chats: "Chats"
        case .sessions: "Sessions"
        case .github: "GitHub"
        case .system: "System"
        case .automations: "Automations"
        }
    }

    public var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .chats: "bubble.left.and.text.bubble.right"
        case .sessions: "terminal"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .system: "gauge.with.dots.needle.50percent"
        case .automations: "clock.arrow.2.circlepath"
        }
    }
}

/// The two sides of the Chats section.
public enum ClaudeMode: String, CaseIterable, Identifiable, Sendable {
    /// Claude Code on this Mac, with AgentX's Mac tools (the assistant).
    case mac
    /// claude.ai, the same chats as the Claude app on your phone.
    case web

    public var id: String { rawValue }
    public var title: String { self == .mac ? "On this Mac" : "claude.ai" }
    public var symbol: String { self == .mac ? "desktopcomputer" : "cloud" }
    public var explanation: String {
        self == .mac
            ? "Can act on your Mac: Calendar, Reminders, files, apps, settings, Mail, Notes and Messages."
            : "Your claude.ai chats, synced with the Claude app on your phone. Can't act on your Mac."
    }
}

/// Text carried from a claude.ai chat into a new conversation on this Mac.
public struct MacHandoff: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let text: String
    /// Why the new conversation starts as having read untrusted content (nil: it hasn't).
    public let taint: String?
    /// Files to attach.
    public var files: [URL] = []
}

/// The app's root state, shared by the main window, the menu bar and Settings.
@MainActor
@Observable
public final class AppModel {
    public static let shared = AppModel()

    public let client = AgentClient()
    public let sessions: SessionStore
    let skills = SkillStore()
    let projectFiles = ProjectFileStore()
    /// Terminal tab processes (kept alive across tab and session switches).
    public let terminals = TerminalStore()
    /// Folders you can start sessions in from your phone.
    let phone: PhoneFolders
    /// Other apps Claude may use, per chat.
    let appControl = AppControl()
    /// The Mac's vitals (sampled only while something shows them).
    public let system = SystemMonitor()
    /// Your GitHub profile, contributions and repos (through the gh CLI).
    public let github = GitHubStore()
    /// Scheduled Claude tasks.
    public let automations: AutomationCenter
    /// Long tasks: jobs Claude keeps working on until they're done.
    public let tasks: TaskStore
    let taskRunner: TaskRunner
    /// Starts automations when something happens (a file, a meeting, a pull request…).
    let triggers = TriggerEngine()
    /// Your Claude plan's usage (session and weekly limits).
    public let usage: UsageStore
    /// Your ChatGPT account, for ChatGPT chats next to Claude's.
    public let chatGPT: ChatGPTStore
    /// What AgentX learned from the choices you changed (Settings → Assistant).
    let chatHabits: ChatHabits
    /// What Claude and AgentX did that changed something, and every security decision.
    public let activity: ActivityLog
    /// Today's events and reminders (the dashboard's Today card).
    public let today = TodayAgenda()
    /// What AgentX remembers about you (Settings → Memory).
    public let memory = MemoryStore.shared
    /// Anthropic's signature on the Claude Code engine binary (nil while checking).
    public private(set) var engineSignature: CodeSignature.Status?
    /// Folder to preselect the next time the New Session sheet opens.
    public var pendingNewSessionFolder: String?

    /// The page that's open; nil on the home screen.
    public var section: AppSection?
    /// Which side of the Chats section is showing (remembered between launches).
    public var claudeMode: ClaudeMode = ClaudeMode(rawValue: UserDefaults.standard.string(forKey: "claudeMode") ?? "") ?? .mac {
        didSet { UserDefaults.standard.set(claudeMode.rawValue, forKey: "claudeMode") }
    }
    /// Text waiting in a new Mac conversation's composer (from "Continue on Mac").
    public var macHandoff: MacHandoff?
    /// Set after "Continue in claude.ai" copied a conversation, so the web side can say "paste it".
    public var webPasteHint = false
    public private(set) var account: AccountSnapshot?
    public private(set) var accountError: String?
    public private(set) var isLoadingAccount = false
    /// Show the "New session" sheet (set from menus and the menu bar).
    public var showNewSession = false
    /// Show the sign-in terminal sheet.
    public var showLogin = false

    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    /// Finishes once the engine binary is verified and agent-core has the security settings.
    @ObservationIgnored private var securityReady: Task<Void, Never>?
    /// Keeps the desktop widgets' data fresh.
    @ObservationIgnored private var widgetWriter: WidgetSnapshotWriter?
    /// Opens the main window; set by a SwiftUI view that has `openWindow`.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// Bring up the main window (from the launcher or menu bar).
    public func showMainWindow() {
        restoreDockIcon()
        openMainWindow?()
        NSApp.activate()
    }

    // MARK: Running in the background

    /// Quit once no long task is working (chosen when quitting).
    public var quitWhenTasksDone = false
    /// The quit was already decided: don't ask again.
    @ObservationIgnored var quitConfirmed = false

    /// Close the windows and hide the Dock icon; AgentX keeps working from the menu bar.
    func runInBackground() {
        for window in NSApp.windows where window.isVisible && window.canBecomeMain { window.close() }
        NSApp.setActivationPolicy(.accessory)
        NotificationManager.shared.postNotice(
            title: quitWhenTasksDone ? "AgentX quits when the task is done" : "AgentX keeps working",
            body: "It's in the menu bar while Claude works. Open it from there to see how it's going.")
    }

    /// Show the Dock icon again (and AgentX Dev's badge).
    func restoreDockIcon() {
        guard NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
        if AppChannel.current.isDev { NSApp.dockTile.badgeLabel = "DEV" }
    }

    /// After "Quit When It's Done": quit once nothing is working any more.
    private func quitIfTasksDone() {
        guard quitWhenTasksDone, tasks.active.isEmpty, !quitConfirmed else { return }
        quitConfirmed = true
        Task { @MainActor in NSApp.terminate(nil) }
    }

    /// Tests pass their own activity log and automations (temporary files, no Keychain).
    init(activity: ActivityLog = ActivityLog(), automations: AutomationCenter = AutomationCenter(), tasks: TaskStore = TaskStore(),
         habits: ChatHabits = ChatHabits(), defaults: UserDefaults = .standard) {
        chatHabits = habits
        self.activity = activity
        self.automations = automations
        self.tasks = tasks
        sessions = SessionStore(client: client)
        phone = PhoneFolders(terminals: terminals, defaults: defaults)
        usage = UsageStore(client: client)
        chatGPT = ChatGPTStore(client: client, defaults: defaults)
        taskRunner = TaskRunner(store: tasks, sessions: sessions)
        client.notificationHandler = { [weak self] method, params in
            if method == "activity" { self?.recordActivity(params); return }
            if method.hasPrefix("chatgpt.") { self?.chatGPT.handleNotification(method, params: params); return }
            self?.sessions.handleNotification(method, params: params)
            if method == "session.state" || method == "session.ended" { self?.widgetWriter?.setNeedsWrite() }
        }
        client.requestHandler = { [weak self] method, params, id in
            guard let self else { throw AgentError.notRunning("App is shutting down.") }
            if method == "tool.invoke" {
                let origin = self.sessions.origin(forHandle: params["handle"]?.string ?? "")?.title
                return await MacToolbox.invoke(name: params["name"]?.string ?? "", arguments: params["args"] ?? [:], origin: origin, handle: params["handle"]?.string)
            }
            if method == "tool.check" {
                return await AppTools.check(name: params["name"]?.string ?? "", arguments: params["args"] ?? [:], handle: params["handle"]?.string)
            }
            return try await self.sessions.handleRequest(method, params: params, id: id)
        }
        sessions.assistantInstructions = AssistantWorkspace.instructions(machine: system.machine)
        sessions.memoryPrompt = {
            let sections = [MemoryStore.shared.promptSection(), LibraryStore.shared.promptSection()].compactMap { $0 }
            return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
        }
        github.context = { [weak self] in (self?.client.paths?.shellPath, self?.sessions.recentProjects ?? []) }
        automations.sessions = sessions
        triggers.center = automations
        triggers.github = github
        automations.planUsage = { [weak self] in self?.usage.usage?.highest }
        sessions.onTurnFinished = { [weak self] c, result in
            // A long task speaks up when all of it is done, not after each turn.
            let isTask = self?.tasks.task(forConversation: c.id)?.isOver == false
            defer { if !isTask { self?.tellIsland(c, result: result) } }
            guard c.engine == .claude else { return }
            self?.automations.turnFinished(c, result: result)
            self?.usage.refreshSoon()
            self?.taskRunner.turnFinished(c, result: result)
            self?.takeOverIfOut(c)
        }
        sessions.onExternalWork = { before, now in Island.shared.externalWorkChanged(from: before, to: now) }
        sessions.beforeFollowUp = { [weak self] c, text in await self?.moveUpIfNeeded(c, for: text) }
        sessions.onApprovalTimedOut = { [weak self] c in self?.automations.approvalUnanswered(c) }
        sessions.onApprovalRequested = { [weak self] request in
            NotificationManager.shared.postApproval(request)
            self?.widgetWriter?.setNeedsWrite()
            self?.taskRunner.approvalRequested(request)
            // With AgentX in front, its card is what you're looking at.
            guard request.automationName != nil || !Self.isInFront else { return }
            Island.shared.say(IslandNotice(kind: .needsYou, title: request.automationName.map { "\($0) needs your OK" } ?? "Claude needs you",
                                           detail: request.headline, conversation: self?.sessions.conversationKey(for: request)))
        }
        sessions.onApprovalAnswered = { [weak self] request, answer in
            guard let self else { return }
            self.taskRunner.approvalAnswered(request)
            let origin = request.automationName ?? self.sessions.origin(forHandle: request.handle)?.title
            self.activity.record(.approval, answer.logLabel, tool: request.toolName,
                                 detail: ToolPresentation.summary(name: request.toolName, input: request.input, cwd: request.cwd),
                                 origin: origin, sessionId: request.sessionId)
        }
        sessions.onTrustTool = { [weak self] tool in
            guard let self else { return }
            SecuritySettings.trust(tool)
            self.activity.record(.policy, "trusted", tool: tool,
                                 detail: "\(SecuritySettings.displayName(ofTool: tool)) may run without asking, even after untrusted content.")
            Task { await self.sendSecuritySettings() }
        }
        sessions.onSessionStarted = { [weak self] c in
            if c.kind == .assistant, c.automationRunID == nil { LocalTitles.shared.make(for: c) }
            self?.taskRunner.sessionStarted(c)
        }
        sessions.onMessage = { [weak self] c, message in self?.taskRunner.observe(c, message) }
        sessions.onTaskFinished = { [weak self] c, summary, blocked in self?.taskRunner.taskFinished(c, summary: summary, blocked: blocked) }
        sessions.onSessionEnded = { [weak self] c, error in
            self?.taskRunner.sessionEnded(c, error: error)
            self?.appControl.stop(chat: c.id)
        }
        sessions.onInterrupted = { [weak self] c in self?.taskRunner.interrupted(c) }
        taskRunner.weeklyUsage = { [weak self] in self?.usage.usage?.weekly?.fraction }
        taskRunner.notify = { title, body in NotificationManager.shared.postNotice(title: title, body: body) }
        taskRunner.onFinished = { [weak self] task, summary, blocked in
            let key = task.sessionId ?? task.conversationID
            if let c = self?.conversation(key), Self.canAnswer(c) { Island.shared.tell(FinishedWork(id: key, title: task.title, text: summary)) }
            Island.shared.say(IslandNotice(kind: blocked ? .needsYou : .done, title: task.title, detail: summary, conversation: key))
        }
        taskRunner.record = { [weak self] action, detail, task in
            self?.activity.record(.task, action, detail: detail, origin: task.title, sessionId: task.sessionId)
        }
        taskRunner.engineReady = { [weak self] in self?.client.status == .ready }
        taskRunner.restartEngine = { [weak self] in await self?.restartEngine() }
        tasks.onChange = { [weak self] in
            self?.widgetWriter?.setNeedsWrite()
            self?.quitIfTasksDone()
        }
        phone.program = { [weak self] in
            guard let self, let claude = self.client.paths?.claude else { return nil }
            return (claude, self.terminalEnvironment)
        }
        sessions.titleOverride = { LocalTitles.shared[$0] }
        sessions.beforeStart = { [weak self] in await self?.securityReady?.value }
        usage.beforeRefresh = { [weak self] in await self?.securityReady?.value }
        skills.load = { [weak self] folder, handle in
            guard let self else { return [] }
            await securityReady?.value   // it may start a Claude Code of its own
            return try await self.client.call("commands.list", ["cwd": .string(folder), "handle": .optional(handle)])["commands"]?
                .decode([ChatCommand].self) ?? []
        }
        sessions.chatGPTBlockedReason = { [weak self] in await self?.chatGPT.blockedReason() }
        automations.onRunUpdate = { [weak self] run in
            let action = run.status == .running ? "started" : run.status.rawValue
            self?.activity.record(.automation, action, detail: run.summary ?? run.automationName, origin: run.automationName, sessionId: run.sessionId)
        }
        usage.onUpdate = { [weak self] in self?.widgetWriter?.setNeedsWrite() }
        github.onUpdate = { [weak self] in self?.widgetWriter?.setNeedsWrite() }
        automations.onChange = { [weak self] in
            self?.widgetWriter?.setNeedsWrite()
            self?.triggers.update()
            AgentXActions.automationsChanged?()
        }
    }

    /// Start the agent engine and load everything. Safe to call more than once.
    /// Start everything once. Every caller waits until it's done (Siri or Shortcuts
    /// can launch AgentX just to run something).
    public func bootstrap() async {
        if bootstrapTask == nil { bootstrapTask = Task { await startUp() } }
        await bootstrapTask?.value
    }

    private func startUp() async {
        NotificationManager.shared.configure(store: sessions)
        ShortcutConflicts.warnOnce()
        AssistantWorkspace.prepare()
        memory.startWatching()
        LibraryStore.shared.start()
        FrontmostTracker.shared.start()
        SelectionBubble.shared.start()
        Island.shared.start(model: self)
        AppIndex.shared.refreshIfNeeded()
        await client.start()
        await client.waitUntilReady()
        guard client.status == .ready else { return }
        securityReady = Task { await configureSecurity() }
        // These are independent: run them side by side.
        sessions.startWatching()
        await chatGPT.start()   // quick: where its chats are, for the list below
        async let tools: Void = registerMacTools()
        async let list: Void = sessions.refresh()
        async let acct: Void = reloadAccount()   // also brings the first usage reading
        _ = await (tools, list, acct)
        usage.start()
        automations.start()
        triggers.update()
        phone.startAll()
        // Long tasks that were working, waiting, or paused by quitting carry on.
        Task { await taskRunner.resumeAll() }
        let writer = WidgetSnapshotWriter(model: self)
        widgetWriter = writer
        writer.start()
    }

    public func restartEngine() async {
        await client.restart()
        await client.waitUntilReady()
        securityReady = Task { await configureSecurity() }
        await chatGPT.start()
        await registerMacTools()
        await sessions.refresh()
        await reloadAccount()
    }

    /// Check the Claude Code engine's signature, then give agent-core the
    /// security settings: the verified binary, your path exceptions, and the
    /// project folders whose files don't count as untrusted.
    func configureSecurity() async {
        let claude = client.paths?.engineClaude
        let status: CodeSignature.Status = await Task.detached(priority: .userInitiated) {
            claude.map { CodeSignature.verify(path: $0) } ?? .missing
        }.value
        engineSignature = status
        switch status {
        case .verified:
            sessions.startBlockedReason = nil
        case .failed(let why):
            sessions.startBlockedReason = "AgentX won't start Claude: the Claude Code engine failed Anthropic's signature check (\(why)). Reinstall agent-core (npm ci in agent-core) and restart."
            activity.record(.policy, "blocked", tool: "claude", detail: "Engine signature check failed: \(why)")
        case .missing:
            sessions.startBlockedReason = "AgentX couldn't find the Claude Code engine inside agent-core. Run npm ci in agent-core and restart."
        }
        await sendSecuritySettings()
    }

    /// Push path exceptions and trusted folders to agent-core (also after you change them in Settings).
    func sendSecuritySettings() async {
        let claude = engineSignature?.isVerified == true ? client.paths?.engineClaude : nil
        let roots = SecuritySettings.trustedRoots(from: sessions.recentProjects, home: PathGuard.home)
        _ = try? await client.call("security.configure", [
            "pathExceptions": .array(PathGuard.exceptions.map(JSONValue.string)),
            "trustedRoots": .array(roots.map(JSONValue.string)),
            "claudePath": .optional(claude),
            "trustedTools": .array(SecuritySettings.trustedTools.map(JSONValue.string)),
            "trustConnectorReads": .bool(SecuritySettings.trustConnectorReads),
        ])
    }

    /// An "activity" notification from agent-core (a tool ran, or the policy acted).
    private func recordActivity(_ params: JSONValue) {
        let kind: ActivityEntry.Kind = params["kind"]?.string == "policy" ? .policy : .tool
        let origin = sessions.origin(forHandle: params["handle"]?.string ?? "")
        activity.record(kind, params["action"]?.string ?? "", tool: params["tool"]?.string,
                        detail: params["detail"]?.string ?? "", origin: origin?.title,
                        sessionId: params["sessionId"]?.string ?? origin?.sessionId)
    }

    /// The kill switch: interrupt and close every running Claude session, deny
    /// everything waiting for approval, and pause automations.
    public func stopEverything(source: String = "the menu bar") async {
        let runningTasks = tasks.tasks.filter { !$0.isOver }.count
        taskRunner.stopAll(reason: "you pressed Stop Everything")
        automations.isPaused = true
        automations.cancelActiveRuns(reason: "Stopped with Stop everything.")
        let pending = sessions.approvals
        for approval in pending { sessions.answer(approval, .deny("The user pressed Stop everything.")) }
        let live = sessions.liveOrStarting
        for c in live { await sessions.interrupt(c) }
        for c in live { await sessions.stop(c) }
        phone.stopAll()
        sessions.closePreviews()
        appControl.stopAll()
        activity.record(.killSwitch, "stopped",
                        detail: "Stopped \(live.count) running conversation\(live.count == 1 ? "" : "s") and \(runningTasks) long task\(runningTasks == 1 ? "" : "s"), denied \(pending.count) approval\(pending.count == 1 ? "" : "s") and paused automations (from \(source)).")
        NotificationManager.shared.postNotice(title: "AgentX stopped everything",
                                              body: "Automations stay paused until you turn them back on in Automations.")
    }

    /// Tell agent-core which Mac tools exist (defined in Swift, run in Swift).
    private func registerMacTools() async {
        _ = try? await client.call("tools.register", ["tools": MacToolbox.definitions])
    }

    /// What picking Claude or ChatGPT for a new chat depends on.
    var chatSituation: ChatRouter.Situation { .now(claude: usage.usage, chatGPTReady: chatGPT.isReady) }

    /// Ask the assistant something (the Mac side of Chats and the launcher), or ChatGPT.
    /// `taint` starts a new conversation as having read untrusted content. `engine`: who answers (nil: Claude in
    /// a new chat, whoever answers now in one that's open).
    @discardableResult
    func askAssistant(_ prompt: String, in conversation: Conversation? = nil, engine: ChatEngine? = nil, plan: ChatPlan? = nil,
                      taint: String? = nil, images: [JSONValue] = [], attachments: [Attachment] = []) async -> Conversation {
        if let conversation {
            let shared = engine.flatMap { conversation.unseen(by: $0, asking: prompt) }
            await sessions.send(prompt, in: conversation, to: engine, sharing: shared, images: images, attachments: attachments, taint: taint)
            return conversation
        }
        let engine = engine ?? .claude
        return await sessions.startAssistant(prompt: prompt, engine: engine, plan: plan, setup: plan.map(setup) ?? .init(), taint: taint, images: images, attachments: attachments)
    }

    /// The model and effort a new chat starts with.
    func setup(_ plan: ChatPlan) -> ChatLevel.Setup { plan.level.setup(plan.engine, models: plan.engine == .claude ? models : chatGPT.models) }

    /// A chat that began with a quick question has a small model. When it gets personal or takes more work,
    /// it moves up to your usual one, and stays there.
    private func moveUpIfNeeded(_ c: Conversation, for text: String) async {
        guard c.engine == .claude, c.plan?.level == .light, c.model != nil else { return }
        if ChatRouter.clearTopic(text) == nil, await amountOf(text) == .quick { return }
        guard c.plan?.level == .light else { return }
        c.plan?.level = .usual
        await sessions.setModel(nil, for: c)
    }

    /// What a question is about, worked out on this Mac.
    @ObservationIgnored var topicOf: @MainActor (String) async -> ChatRouter.Topic? = { await ChatRouter.topic(of: $0) }
    @ObservationIgnored var amountOf: @MainActor (String) async -> ChatWork.Amount? = { await ChatWork.amount(of: $0) }
    @ObservationIgnored var subjectOf: @MainActor (String) async -> ChatWork.Subject? = { await ChatWork.subject(of: $0) }

    // MARK: Learning from what you change

    /// You asked the other one than AgentX chose or than was answering. `text` is what you asked.
    func learnPick(_ engine: ChatEngine, for text: String, plan: ChatPlan? = nil) async {
        // Only when it was a matter of taste: both could answer, and neither limit was used up.
        guard ChatChoiceSettings.learns(), chatGPT.isReady, !chatSituation.claudeIsOut else { return }
        var topic = plan?.question.topic
        if topic == nil { topic = await topicOf(text) }
        guard topic == .everyday || topic == .careful else { return }
        var subject = plan?.question.subject
        if subject == nil { subject = await subjectOf(text) }
        if let subject { chatHabits.picked(engine, for: subject) }
    }

    /// Change a chat's model or effort, and learn from it once per chat: the model AgentX chose was too small or too big.
    func change(_ c: Conversation, model: String?, effort: EffortOption?) async {
        let plan = c.plan, before = strength(c.currentModel, c.effort), after = strength(model, effort)
        if model != c.currentModel { await sessions.setModel(model, for: c) }
        if effort != c.effort { await sessions.setEffort(effort, ultracode: c.ultracode, for: c) }
        c.plan = nil   // from here on it's yours: AgentX doesn't change it, or count it again
        guard let plan, plan.question.isGeneral, c.engine == .claude, before != after else { return }
        var subject = plan.question.subject
        if subject == nil { subject = await subjectOf(c.firstQuestion ?? c.title) }
        if let subject { chatHabits.wanted(stronger: before < after, for: subject) }
    }

    /// The model counts first, then the effort.
    private func strength(_ model: String?, _ effort: EffortOption?) -> Int {
        let info = models.model(model ?? "default"), rank = info?.rank ?? ModelInfo.rank(model ?? "")
        return rank * 10 + (effort.flatMap(EffortOption.allCases.firstIndex) ?? 1)   // medium is the default
    }

    /// Claude's limit ran out on this message: ChatGPT answers it instead, if it's nothing personal and
    /// nothing else of the chat has to go along. Otherwise the chat offers that, and you decide.
    func takeOverIfOut(_ c: Conversation) {
        guard sessions.isOutOfLimit(c) else { return }
        if let limit = sessions.latestRateLimit { usage.reached(limit) }
        guard ChatChoiceSettings.fallsBack(), chatGPT.isReady, tasks.task(forConversation: c.id, sessionId: c.sessionId) == nil,
              let question = c.questionForChatGPT else { return }
        Task {
            guard let topic = await topicOf(question), topic != .personal else { return }
            // The refused turn is still closing.
            for _ in 0..<100 where c.isWorking { try? await Task.sleep(for: .milliseconds(50)) }
            guard !c.isWorking, c.questionForChatGPT == question else { return }
            if await sessions.send(question, in: c, to: .chatgpt, sharing: nil) {
                activity.record(.policy, "asked ChatGPT", detail: "Claude's limit was used up, so this question went to ChatGPT.",
                                origin: c.title, sessionId: c.sessionId)
            }
        }
    }

    public func reloadAccount() async {
        isLoadingAccount = true
        defer { isLoadingAccount = false }
        await securityReady?.value   // agent-core starts no Claude Code before AgentX has checked it
        do {
            // One short-lived Claude Code process gives both the account and plan usage.
            let snapshot = try await client.call("account.snapshot")
            account = try snapshot.decode(AccountSnapshot.self)
            usage.apply(snapshot["usage"] ?? .null)
            accountError = nil
        } catch {
            accountError = error.localizedDescription
        }
    }

    public var models: [ModelInfo] { account?.models ?? [] }

    /// Environment for processes we launch in the Terminal tab.
    public var terminalEnvironment: [String: String] {
        var env = ToolLocator.baseEnvironment()
        env["PATH"] = client.paths?.shellPath ?? env["PATH"]
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env
    }

    /// Run the real `claude` CLI on a conversation in its Terminal tab.
    public func openTerminal(for c: Conversation) {
        guard let claude = client.paths?.claude else { return }
        terminals.start(id: c.id, executable: claude, arguments: c.claudeId.map { ["--resume", $0] } ?? [], directory: c.cwd,
                        environment: terminalEnvironment)
    }

    /// Start a Claude Code session in your home folder that explains the
    /// current System snapshot. Claude asks before running any command.
    public func askClaudeAboutSystem() {
        guard let snapshot = system.latest else { return }
        let prompt = """
        Here's a snapshot of my Mac right now, from AgentX's System dashboard:

        \(snapshot.report(machine: system.machine))

        What's using the most resources, and does anything look wrong or worth fixing? You can run read-only commands (ps, top -l 1, vm_stat, df -h, pmset -g batt) to look closer. Don't quit apps, delete files or change settings without asking me first.
        """
        section = .sessions
        Task { await sessions.startNew(cwd: NSHomeDirectory(), prompt: prompt, model: nil, mode: .default) }
    }

    /// Show Chats and start a new chat on whichever side you used last.
    public func newChat() {
        section = .chats
        switch claudeMode {
        case .mac: sessions.selectAssistant(nil)
        case .web: ClaudeWebController.shared.startNewChat()
        }
    }

    /// Show claude.ai and start a new chat there.
    public func startNewChat() {
        section = .chats
        claudeMode = .web
        ClaudeWebController.shared.startNewChat()
    }

    /// Bring text from a claude.ai chat into a new conversation on this Mac.
    /// It lands in the composer (nothing is sent until you do), and the
    /// conversation starts as having read untrusted content: the chat may
    /// quote web pages or files.
    public func continueOnMac(_ text: String) {
        section = .chats
        claudeMode = .mac
        sessions.selectAssistant(nil)
        macHandoff = MacHandoff(text: text, taint: "text carried over from claude.ai")
    }

    /// Whether AgentX is the app in front. `NSApp.isActive` is also true while you type in the island or the launcher over another app.
    static var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier }

    /// The conversation AgentX's window is showing, if it shows one.
    var conversationOnScreen: Conversation? {
        switch section {
        case .sessions: sessions.selectedConversation
        case .chats where claudeMode == .mac: sessions.selectedAssistantConversation
        default: nil
        }
    }

    /// A new chat with these files attached. You say what it's about.
    func newChat(about files: [URL]) {
        section = .chats
        claudeMode = .mac
        sessions.selectAssistant(nil)
        macHandoff = MacHandoff(text: "", taint: nil, files: files)
    }

    /// A conversation waiting for "Move to Trash?" (set from menus; Chats shows the dialog).
    public var pendingTrash: (key: String, title: String)?
    /// The session you're giving a new title.
    var pendingRename: (id: String, title: String)?

    /// Move a Mac conversation to the Trash (after you confirmed).
    public func trashConversation(_ key: String, title: String) async {
        do {
            try await sessions.trash(key)
            activity.record(.tool, "moved to Trash", tool: "conversation", detail: title)
        } catch {
            activity.record(.tool, "couldn't move to Trash", tool: "conversation", detail: "\(title): \(error.localizedDescription)")
            NotificationManager.shared.postNotice(title: "Couldn't delete “\(title)”", body: error.localizedDescription)
        }
    }

    /// Copy a Mac conversation for pasting into a new claude.ai chat.
    public func continueInClaudeAI(_ c: Conversation) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.handoffMarkdown(for: c), forType: .string)
        startNewChat()
        webPasteHint = true
    }

    /// A conversation as plain Markdown: your messages and Claude's replies (no tool details).
    static func handoffMarkdown(for c: Conversation, limit: Int = 20_000) -> String {
        var parts: [String] = []
        for item in c.items {
            switch item.kind {
            case .user(let text): parts.append("**Me:** \(text)")
            case .assistant(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                parts.append("**\(item.engine == .chatgpt ? "ChatGPT" : "Claude (on my Mac)"):** \(text)")
            default: break
            }
        }
        var body = parts.joined(separator: "\n\n")
        if body.count > limit { body = "…" + body.suffix(limit) }
        return "Continuing a conversation I had with Claude on my Mac (\(c.title)):\n\n\(body)\n\n"
    }

    /// agentx://dashboard, agentx://launcher?q=…, agentx://run/<id>?t=… (from
    /// widgets and controls). Links that do something need the route token.
    public func handle(_ url: URL) {
        switch URLRoute.parse(url, scheme: AppChannel.current.urlScheme, token: RouteToken.current()) {
        case .success(let route):
            perform(route)
        case .failure(.wrongScheme):
            return
        case .failure(let refusal):
            // Never log the query: it can hold the token or text.
            let why = refusal == .missingToken ? "it didn't carry AgentX's secret token" : "AgentX doesn't know it"
            activity.record(.link, "refused", detail: "Ignored a link to \(url.scheme ?? "")://\(url.host ?? "") because \(why).")
        }
    }

    func perform(_ route: URLRoute) {
        switch route {
        case .section(let item):
            section = item
            showMainWindow()
        case .chats(let mode):
            section = .chats
            claudeMode = mode
            showMainWindow()
        case .launcher(let prefill):
            LauncherController.shared.showFromLink(prefill: prefill)
        case .approvals:
            section = .sessions
            showMainWindow()
        case .runAutomation(let id):
            guard let automation = automations.automations.first(where: { $0.id == id }) else { return }
            activity.record(.link, "ran", detail: "Started \(automation.name) from a link.", origin: automation.name)
            automations.runNow(automation)
        case .stopEverything:
            Task { await stopEverything(source: "a link") }
        }
    }

    /// The session or chat a request came from.
    func openConversation(of approval: ApprovalRequest) {
        if let key = sessions.conversationKey(for: approval) { openSession(key) }
    }

    /// The island says when Claude has finished something you aren't looking at.
    private func tellIsland(_ c: Conversation, result: JSONValue) {
        guard !Self.isInFront, !LauncherController.shared.isShowing,
              let notice = IslandNotice.finished(c.title, result: result, conversation: c.sessionId ?? c.id) else { return }
        if Self.canAnswer(c), let work = FinishedWork(c.title, result: result, conversation: c.sessionId ?? c.id) { Island.shared.tell(work) }
        Island.shared.say(notice)
    }

    public func openSession(_ key: String) {
        let c = conversation(key)
        if let c { Island.shared.seen(c) }
        if c?.kind == .assistant || sessions.summary(key)?.isAssistant == true {
            section = .chats
            claudeMode = .mac
            sessions.selectAssistant(key)
        } else {
            section = .sessions
            sessions.select(key)
        }
    }
}
