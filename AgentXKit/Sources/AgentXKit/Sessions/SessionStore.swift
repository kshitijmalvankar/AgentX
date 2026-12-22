import Foundation
import Observation

/// A tool call waiting for the user's OK.
public struct ApprovalRequest: Identifiable, Sendable {
    public let id: String
    let rpcID: JSONValue
    public let handle: String
    public let sessionId: String?
    public let cwd: String?
    public let toolName: String
    public let input: JSONValue
    public let title: String?
    public let displayName: String?
    public let detail: String?
    public let decisionReason: String?
    public let blockedPath: String?
    public let canAlwaysAllow: Bool
    public let defaultToNo: Bool
    /// The automation this came from, if it's an unattended run.
    public var automationName: String?
    /// Why AgentX's security policy asked (e.g. the conversation read a web page), if it did.
    public var policyReason: String?
    /// What untrusted content the conversation has read, if any.
    public var taint: String?
    /// Risky actions this conversation asked for in the last 10 minutes (including this one).
    public var recentRiskyActions = 0
    public var unattended = false
    /// A read-only connector tool the policy asked about: "Always Allow" trusts it from now on.
    public var canTrustTool = false
    /// What "Always Allow" allows, in words ("Allow All Edits"; "Don't ask again … for Bash(npm test:*)").
    public var alwaysAllowLabel: String?
    public var alwaysAllowDetail: String?
    public let receivedAt = Date()

    public var headline: String {
        if isQuestion { return "Claude has a question" }
        return title ?? "Claude wants to use \(SecuritySettings.displayName(ofTool: toolName))"
    }

    /// Claude asking you something (AskUserQuestion): it needs an answer, not an Allow.
    public var isQuestion: Bool { toolName == "AskUserQuestion" }
}

public enum ApprovalAnswer: Sendable {
    case allow
    case allowAlways
    case deny(String? = nil)
    /// Allow with the tool's input changed (a question's answers) and/or the session switched
    /// to a mode (approving a plan: edit automatically, or keep asking).
    case allowWith(input: JSONValue?, mode: PermissionModeOption?)

    var logLabel: String {
        switch self {
        case .allow, .allowWith: "allowed"
        case .allowAlways: "always allowed"
        case .deny: "denied"
        }
    }

    var json: JSONValue {
        switch self {
        case .allow: return ["behavior": "allow"]
        case .allowAlways: return ["behavior": "allowAlways"]
        case .deny(let message): return ["behavior": "deny", "message": .optional(message)]
        case .allowWith(let input, let mode):
            // Leave out what isn't set: the SDK reads null as a value.
            var fields: [String: JSONValue] = ["behavior": "allow"]
            if let input { fields["updatedInput"] = input }
            if let mode { fields["mode"] = .string(mode.rawValue) }
            return .object(fields)
        }
    }
}

/// Everything about Claude Code sessions: the list on disk, the
/// conversations open in AgentX, and pending approvals.
@MainActor
@Observable
public final class SessionStore {
    public private(set) var sessions: [SessionSummary] = []
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public private(set) var conversations: [String: Conversation] = [:]
    public private(set) var approvals: [ApprovalRequest] = []
    public private(set) var latestRateLimit: RateLimitInfo?
    /// Claude's plan refused the last message here because a limit is used up (not just a busy moment).
    func isOutOfLimit(_ c: Conversation) -> Bool {
        guard c.engine == .claude, let refusal = c.refusal else { return false }
        return latestRateLimit?.status == "rejected" || ["You've hit your", "You've reached your"].contains { refusal.hasPrefix($0) }
    }
    /// sessionId → Claude Code processes outside AgentX that have it open.
    public private(set) var externalOwners: [String: [ExternalSession]] = [:]
    /// Selected row in the Sessions list (a conversation id or session id).
    public var selectedKey: String?
    /// Selected conversation in the Assistant section.
    public var assistantSelectedKey: String?
    /// Extra instructions for assistant conversations (set by AppModel).
    @ObservationIgnored var assistantInstructions = ""
    /// AgentX's memory notes, added for assistant conversations when a process starts (nil: none or paused).
    @ObservationIgnored var memoryPrompt: @MainActor () -> String? = { nil }

    @ObservationIgnored private let client: AgentClient
    @ObservationIgnored private var approvalWaiters: [String: CheckedContinuation<JSONValue, Never>] = [:]
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var registryWatcher: DirectoryWatcher?
    @ObservationIgnored private var registryCheck: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Conversation id → timer that closes its idle Claude Code process.
    @ObservationIgnored private var idleTimers: [String: Task<Void, Never>] = [:]
    /// An idle Claude Code process (~300 MB) is closed after this long; the
    /// next message resumes the session.
    @ObservationIgnored var idleProcessTimeout: Duration = .seconds(600)
    /// How many non-running transcripts stay loaded in memory.
    static let loadedTranscriptLimit = 6
    @ObservationIgnored var phoneDefaults: UserDefaults = .standard
    @ObservationIgnored var onApprovalRequested: ((ApprovalRequest) -> Void)?
    /// A Claude Code turn ended (`result` message): used to finish automation runs.
    @ObservationIgnored var onTurnFinished: ((Conversation, JSONValue) -> Void)?
    /// What Claude was doing in other apps, and what it's doing there now.
    @ObservationIgnored var onExternalWork: (([ExternalWork], [ExternalWork]) -> Void)?
    /// An unattended run's approval went unanswered and was denied.
    @ObservationIgnored var onApprovalTimedOut: ((Conversation) -> Void)?
    /// How long an unattended run waits for an approval before denying it.
    @ObservationIgnored var unattendedApprovalTimeout: Duration = .seconds(600)
    /// An approval was answered (by you, a notification or a timeout): for the activity log.
    @ObservationIgnored var onApprovalAnswered: ((ApprovalRequest, ApprovalAnswer) -> Void)?
    /// You chose Always Allow for a read-only connector tool after untrusted content.
    @ObservationIgnored var onTrustTool: ((String) -> Void)?
    /// A conversation got its session id (AgentX titles new Mac conversations then).
    @ObservationIgnored var onSessionStarted: ((Conversation) -> Void)?
    /// A title made on this Mac for a session, if there is one.
    @ObservationIgnored var titleOverride: (String) -> String? = { _ in nil }
    /// Every message from a conversation's Claude Code process (long tasks follow their progress).
    @ObservationIgnored var onMessage: ((Conversation, JSONValue) -> Void)?
    /// Claude called task_finished: the summary, and whether it's blocked.
    @ObservationIgnored var onTaskFinished: ((Conversation, String, Bool) -> Void)?
    /// A conversation's process ended (closed, crashed, or the engine stopped), with the error if any.
    @ObservationIgnored var onSessionEnded: ((Conversation, String?) -> Void)?
    /// You stopped Claude's turn in a conversation.
    @ObservationIgnored var onInterrupted: ((Conversation) -> Void)?
    /// Set when sessions mustn't start (e.g. the Claude Code binary failed its signature check).
    public var startBlockedReason: String?
    /// Why a ChatGPT chat can't start (not installed, not signed in), or nil.
    @ObservationIgnored var chatGPTBlockedReason: (() async -> String?)?
    /// Your next message in a chat is on screen and about to go.
    @ObservationIgnored var beforeFollowUp: (@MainActor (Conversation, String) async -> Void)?
    /// Where ChatGPT chats are kept (a temporary folder in tests).
    @ObservationIgnored var chatGPTFiles = ChatGPTFiles.standard

    init(client: AgentClient) {
        self.client = client
    }

    // MARK: Derived

    /// Claude Code sessions in your projects (assistant conversations excluded).
    public var codingSessions: [SessionSummary] { sessions.filter { !$0.isAssistant && !$0.isOtherAgentX && $0.archived != true } }

    /// The ones you put away. A new message brings one back.
    var archivedSessions: [SessionSummary] { sessions.filter { !$0.isAssistant && !$0.isOtherAgentX && $0.archived == true } }

    /// Past assistant conversations and ChatGPT chats, newest first.
    public var assistantSessions: [SessionSummary] { sessions.filter(\.isAssistant) }

    public var selectedAssistantConversation: Conversation? {
        guard let key = assistantSelectedKey else { return nil }
        return conversations[key] ?? conversation(forSessionId: key)
    }

    public func selectAssistant(_ key: String?) {
        assistantSelectedKey = key
        show(key)
    }

    public var liveConversations: [Conversation] {
        conversations.values.filter(\.isLive).sorted { $0.title < $1.title }
    }

    /// The running ones and those that are just starting: everything Stop Everything has to stop.
    var liveOrStarting: [Conversation] { conversations.values.filter { $0.isLive || $0.sending != nil } }

    public var selectedConversation: Conversation? {
        guard let key = selectedKey else { return nil }
        return conversations[key] ?? conversation(forSessionId: key)
    }

    /// Select a row; opens the session (and loads its history) if needed.
    public func select(_ key: String?) {
        selectedKey = key
        show(key)
    }

    /// Open (or reload) a conversation that's about to be shown, and unload old ones.
    private func show(_ key: String?) {
        guard let key else { return }
        if let existing = conversations[key] ?? conversation(forSessionId: key) {
            existing.lastViewed = Date()
            if !existing.historyLoaded, !existing.isLoadingHistory, existing.sessionId != nil {
                Task { await loadHistory(existing) }
            } else {
                reloadIfChangedElsewhere(existing)
            }
        } else if let summary = summary(key) {
            open(summary)
        }
        unloadOldTranscripts()
    }

    /// Keep only the most recently viewed transcripts in memory.
    private func unloadOldTranscripts() {
        let shown = Set([selectedConversation?.id, selectedAssistantConversation?.id].compactMap { $0 })
        let candidates = conversations.values
            .filter { $0.historyLoaded && !$0.isLive && $0.automationRunID == nil && !shown.contains($0.id) && $0.sessionId != nil }
            .sorted { $0.lastViewed > $1.lastViewed }
        for c in candidates.dropFirst(Self.loadedTranscriptLimit) { c.unload() }
    }

    /// Close a live session's Claude Code process once it has sat idle for a while.
    private func scheduleIdleClose(_ c: Conversation) {
        idleTimers[c.id]?.cancel()
        c.idleSince = Date()
        // Your phone can only reach it while it runs.
        if c.phone != .off { closeOldestOnPhone(); return }
        let timeout = idleProcessTimeout
        idleTimers[c.id] = Task { [weak self, weak c] in
            repeat { try? await Task.sleep(for: timeout) } while !Task.isCancelled && c?.preview?.needsItsServer == true
            guard !Task.isCancelled, let self, let c, c.liveState == .idle, c.liveHandle != nil else { return }
            await self.stop(c)
        }
    }

    func closePreviews() {
        for c in conversations.values { c.preview = nil }
    }

    // MARK: Phone

    /// How many chats with nothing to do stay open for your phone (about 300 MB each).
    static let phoneLimit = 5

    private func closeOldestOnPhone() {
        let waiting = liveConversations.filter { $0.phone != .off && $0.liveState == .idle }
            .sorted { ($0.idleSince ?? .distantPast) > ($1.idleSince ?? .distantPast) }
        for c in waiting.dropFirst(Self.phoneLimit) { Task { await stop(c) } }
    }

    /// Put a chat on your phone, or take it off. It stays the same session, in the same process.
    func setPhone(_ on: Bool, for c: Conversation) async {
        c.wantsPhone = on
        await syncPhone(c)
    }

    func reconnectPhone(_ c: Conversation) async {
        c.phone = .off
        await syncPhone(c)
    }

    /// The setting changed: chats that are running follow it.
    func applyPhoneSync() async {
        for c in liveConversations { await syncPhone(c) }
    }

    private func syncPhone(_ c: Conversation) async {
        let wanted = PhoneSync.current(phoneDefaults).wants(c)
        guard wanted != (c.phone != .off) else { return }
        if wanted, !c.isLive, await !startWithoutMessage(c) { return }
        guard let handle = c.liveHandle else { return }
        c.phone = wanted ? .connecting : .off
        c.phoneURL = nil
        do {
            let found = try await client.call("session.phone", ["handle": .string(handle), "on": .bool(wanted), "name": .string(c.title)])
            guard c.liveHandle == handle, wanted else {
                if c.liveState == .idle { scheduleIdleClose(c) }   // it no longer has to stay open
                return
            }
            if c.phone == .connecting { c.phone = .on }
            c.phoneURL = found["url"]?.string.flatMap(URL.init)
            idleTimers.removeValue(forKey: c.id)?.cancel()
        } catch {
            guard c.liveHandle == handle else { return }
            c.phone = .off
            c.wantsPhone = false   // not again with every message
            c.error = wanted ? "Couldn't put this chat on your phone: \(error.localizedDescription)" : error.localizedDescription
        }
    }

    /// Start a chat's process with nothing to do yet.
    private func startWithoutMessage(_ c: Conversation) async -> Bool {
        await c.inTurn {
            if c.isLive { return true }
            guard c.claudeId != nil else { return false }
            c.liveState = .starting
            do {
                if let blocked = await self.blockedReason(.claude) { throw AgentError.remote(blocked) }
                let result = try await self.client.call("session.start", self.startParameters(for: c, text: ""))
                c.liveHandle = result["handle"]?.string
                return c.liveHandle != nil
            } catch {
                c.liveState = nil
                c.error = error.localizedDescription
                return false
            }
        }
    }

    /// Other apps that have this conversation's session open right now.
    public func externalOwners(of conversation: Conversation) -> [ExternalSession] {
        conversation.sessionId.flatMap { externalOwners[$0] } ?? []
    }

    /// Claude at work in other apps: the Claude app, a terminal, an editor.
    var externalWork: [ExternalWork] {
        externalOwners.compactMap { id, owners in
            guard let owner = owners.first(where: { $0.activity == .waiting }) ?? owners.first(where: { $0.activity == .working }),
                  conversation(forSessionId: id)?.isWorking != true else { return nil }
            let folder = owner.cwd.map { ($0 as NSString).lastPathComponent }
            return ExternalWork(id: id, title: summary(id)?.title ?? owner.name ?? folder ?? "Claude Code", folder: folder, session: owner)
        }.sorted { $0.title < $1.title }
    }

    /// How many approvals are waiting in conversations of one kind (the home screen's bubbles).
    public func approvalCount(kind: ConversationKind) -> Int {
        approvals.filter { conversation(forHandle: $0.handle)?.kind == kind }.count
    }

    public func approvals(for conversation: Conversation) -> [ApprovalRequest] {
        guard let handle = conversation.liveHandle else { return [] }
        return approvals.filter { $0.handle == handle }
    }

    /// Distinct project folders seen in history, most recent first.
    public var recentProjects: [String] {
        var seen = Set<String>()
        return (codingSessions + archivedSessions).compactMap(\.cwd).filter { seen.insert($0).inserted }
    }

    /// By Claude's session id or ChatGPT's chat id.
    func conversation(forSessionId id: String) -> Conversation? {
        conversations.values.first { $0.has(id) }
    }

    /// The row for a Claude session id or a ChatGPT chat id.
    func summary(_ id: String) -> SessionSummary? {
        sessions.first { $0.has(id) }
    }

    func conversation(forHandle handle: String) -> Conversation? {
        conversations.values.first { $0.liveHandle == handle }
    }

    /// The conversation an approval came from.
    func conversation(owning approval: ApprovalRequest) -> Conversation? {
        conversation(forHandle: approval.handle) ?? approval.sessionId.flatMap(conversation(forSessionId:))
    }

    // MARK: Session list

    public func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            // Titles written on this Mac win over the first line of the conversation.
            sessions = try await client.call("sessions.list", ["limit": 500], as: [SessionSummary].self).map { summary in
                var s = summary
                if s.customTitle == nil, let title = titleOverride(s.sessionId) ?? s.chatgptId.flatMap(titleOverride) { s.customTitle = title }
                return s
            }
            refreshError = nil
        } catch {
            refreshError = error.localizedDescription
        }
        refreshExternalOwners()
        if let selected = selectedConversation { reloadIfChangedElsewhere(selected) }
    }

    func refreshExternalOwners() {
        var ownParents: Set<Int32> = [getpid()]
        if let sidecar = client.sidecarPID { ownParents.insert(sidecar) }
        let owners = SessionRegistry.scan(ownParents: ownParents)
        guard owners != externalOwners else { return }
        let before = externalWork
        externalOwners = owners
        onExternalWork?(before, externalWork)
    }

    /// If an idle conversation's session file has been written since we
    /// loaded it (Terminal, the Claude app, ...), show the newest version.
    private func reloadIfChangedElsewhere(_ c: Conversation) {
        guard !c.isLive, !c.isLoadingHistory, c.historyLoaded, let id = c.sessionId,
              let summary = summary(id) else { return }
        guard let loaded = c.lastModified, summary.modifiedDate.timeIntervalSince(loaded) > 1 else { return }
        c.lastModified = summary.modifiedDate
        Task { await reloadHistory(c) }
    }

    /// Coalesce bursts of file changes into one refresh.
    func scheduleRefresh(after delay: Duration = .seconds(2)) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func startWatching() {
        guard watcher == nil else { return }
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects").path
        let watcher = DirectoryWatcher(path: path) { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        watcher.start()
        self.watcher = watcher

        try? FileManager.default.createDirectory(at: SessionRegistry.directory, withIntermediateDirectories: true)
        let registryWatcher = DirectoryWatcher(path: SessionRegistry.directory.path, latency: 1) { [weak self] in
            Task { @MainActor in self?.refreshExternalOwners() }
        }
        registryWatcher.start()
        self.registryWatcher = registryWatcher
        refreshExternalOwners()
        // A process that quits can leave its entry behind, so the folder may not change:
        // look every few seconds whether any of the other apps' processes has gone.
        registryCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                if SessionRegistry.anyQuit(self.externalOwners.values.flatMap { $0.map(\.pid) }) { self.refreshExternalOwners() }
            }
        }
    }

    // MARK: Opening & starting

    /// Open an existing session (loads its history the first time).
    @discardableResult
    public func open(_ summary: SessionSummary) -> Conversation {
        if let existing = conversations[summary.sessionId] ?? conversation(forSessionId: summary.sessionId) {
            return existing
        }
        let kind: ConversationKind = summary.isAssistant ? .assistant : .coding
        let c = Conversation(id: summary.sessionId, kind: kind, engine: summary.engine ?? .claude, sessionId: summary.sessionId, chatGPTId: summary.chatgptId,
                             cwd: summary.cwd ?? NSHomeDirectory(), title: summary.title)
        c.gitBranch = summary.gitBranch
        c.lastModified = summary.modifiedDate
        conversations[c.id] = c
        Task { await loadHistory(c) }
        return c
    }

    /// A chat's messages, from Claude's part, ChatGPT's, or both in order.
    private func messages(of c: Conversation, from offset: Int? = nil) async throws -> [JSONValue] {
        try await client.call("sessions.messages", ["sessionId": .optional(c.claudeId), "chatgptId": .optional(c.chatGPTId),
                                                    "dir": .string(c.cwd), "offset": offset.map { .number(Double($0)) } ?? .null]).array ?? []
    }

    public func loadHistory(_ c: Conversation) async {
        guard c.sessionId != nil, !c.isLoadingHistory else { return }
        c.isLoadingHistory = true
        defer { c.isLoadingHistory = false }
        do {
            async let mode = lastMode(of: c)
            c.loadHistory(try await messages(of: c))
            if let mode = await mode, !c.knowsMode, !c.isLive { c.permissionMode = mode }
        } catch {
            c.error = "Couldn't load history: \(error.localizedDescription)"
        }
    }

    /// The mode a session was in when it last ran, here or in another app.
    private func lastMode(of c: Conversation) async -> PermissionModeOption? {
        guard c.kind == .coding, !c.knowsMode, let id = c.claudeId,
              let found = try? await client.call("sessions.mode", ["sessionId": .string(id)]) else { return nil }
        return .continued(found["permissionMode"]?.string)
    }

    /// Give a session a title of your own. Claude Code and the Claude app show it too.
    func rename(_ id: String, to title: String) async {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines), row = summary(id), c = conversations[id] ?? conversation(forSessionId: id)
        guard !title.isEmpty, let claudeId = c?.claudeId ?? row?.claudePart else { return }
        let before = (row?.customTitle, c?.title)
        show(title: title, for: claudeId, in: c)
        do {
            try await client.call("sessions.rename", ["sessionId": .string(claudeId), "title": .string(title)])
        } catch {
            show(title: before.0, for: claudeId, in: nil)
            if let c, let old = before.1 { c.title = old }
            report(error, "Couldn't rename this session", in: c)
        }
    }

    private func show(title: String?, for id: String, in c: Conversation?) {
        if let i = sessions.firstIndex(where: { $0.has(id) }) { sessions[i].customTitle = title }
        if let c, let title { c.title = title }
    }

    /// Put a session away, or bring it back. It stays on this Mac either way.
    func setArchived(_ archived: Bool, _ id: String) async {
        let c = conversations[id] ?? conversation(forSessionId: id)
        guard let claudeId = c?.claudeId ?? summary(id)?.claudePart, c?.isWorking != true else { return }
        if archived, let c, c.isLive { await stop(c) }
        func mark(_ on: Bool) { if let i = sessions.firstIndex(where: { $0.has(claudeId) }) { sessions[i].archived = on } }
        mark(archived)
        if archived, let selectedKey, selectedKey == id || selectedKey == c?.id { self.selectedKey = nil }
        do {
            try await client.call("sessions.archive", ["sessionId": .string(claudeId), "archived": .bool(archived)])
        } catch {
            mark(!archived)
            report(error, archived ? "Couldn't archive this session" : "Couldn't bring this session back", in: c)
        }
    }

    private func report(_ error: Error, _ what: String, in c: Conversation?) {
        let text = "\(what): \(error.localizedDescription)"
        if let c { c.error = text } else { refreshError = text }
    }

    /// Show more of what came before Claude summed up the chat.
    func loadEarlier(_ c: Conversation) async {
        guard let id = c.claudeId, let before = c.startsWithSummary else { return }
        do {
            let found = try await client.call("sessions.earlier", ["sessionId": .string(id), "before": .string(before), "limit": .number(Double(c.earlier.count + 300)),
                                                                   "shown": .array(c.loadedIDs.map(JSONValue.string))])
            c.showEarlier(found["messages"]?.array ?? [], more: found["more"]?.bool ?? false)
        } catch {
            c.error = "Couldn't load earlier messages: \(error.localizedDescription)"
        }
    }

    /// Bring the transcript up to the session's newest main line on disk.
    /// When nothing was added live, only the new messages are fetched (checked
    /// against the last one already loaded); otherwise it's a full reload.
    public func reloadHistory(_ c: Conversation) async {
        guard c.sessionId != nil else { return }
        do {
            if !c.hasLiveItems, c.historyLoaded, c.historyCount > 0, let last = c.lastHistoryUUID {
                let tail = try await messages(of: c, from: c.historyCount - 1)
                if tail.first?["uuid"]?.string == last {
                    c.appendHistory(Array(tail.dropFirst()))
                    return
                }
            }
            c.replaceHistory(try await messages(of: c))
        } catch {
            c.error = "Couldn't reload history: \(error.localizedDescription)"
        }
    }

    /// Start a brand-new coding session in `cwd`.
    @discardableResult
    func startNew(cwd: String, prompt: String, model: String?, mode: PermissionModeOption, attachments: [Attachment] = []) async -> Conversation {
        let title = prompt.isEmpty ? attachments.first?.name ?? "" : prompt
        let c = Conversation(id: "new-\(UUID().uuidString)", sessionId: nil, cwd: cwd, title: String(title.prefix(80)))
        c.model = model
        c.permissionMode = mode
        c.historyLoaded = true
        conversations[c.id] = c
        selectedKey = c.id
        await send(prompt, in: c, attachments: attachments)
        return c
    }

    /// Start an unattended automation run (assistant or coding).
    func startAutomationRun(kind: ConversationKind, cwd: String, prompt: String, title: String,
                            runID: UUID, instructions: String, allowedTools: [String]) async -> Conversation {
        if kind == .assistant { AssistantWorkspace.prepare() }
        let c = Conversation(id: "auto-\(UUID().uuidString)", kind: kind, sessionId: nil, cwd: cwd, title: title)
        c.automationRunID = runID
        c.taint = "it was started by a schedule or trigger, not by you"
        c.extraInstructions = instructions
        c.extraAllowedTools = allowedTools
        c.historyLoaded = true
        conversations[c.id] = c
        await send(prompt, in: c)
        return c
    }

    /// For tests and tools that build a conversation themselves.
    func insert(_ c: Conversation) { conversations[c.id] = c }

    /// A new conversation for a long task (not started yet: the task runner sends the goal).
    func newTaskConversation(kind: ConversationKind, cwd: String, goal: String, model: String?,
                             mode: PermissionModeOption) -> Conversation {
        if kind == .assistant { AssistantWorkspace.prepare() }
        let c = Conversation(id: "new-\(UUID().uuidString)", kind: kind, sessionId: nil,
                             cwd: kind == .assistant ? AssistantWorkspace.path : cwd, title: String(goal.prefix(80)))
        c.model = model
        c.permissionMode = mode
        c.taskGoal = goal
        c.historyLoaded = true
        conversations[c.id] = c
        if kind == .assistant { assistantSelectedKey = c.id } else { selectedKey = c.id }
        return c
    }

    /// The conversation a saved task works in, opened again after AgentX restarted.
    func conversation(forTask key: String, sessionId: String?, kind: ConversationKind, cwd: String, title: String) -> Conversation? {
        if let c = conversations[key] { return c }
        guard let sessionId else { return nil }
        if let c = conversations[sessionId] ?? conversation(forSessionId: sessionId) { return c }
        let c = Conversation(id: sessionId, kind: kind, sessionId: sessionId, cwd: cwd, title: title)
        conversations[c.id] = c
        return c
    }

    /// Close a conversation's Claude Code process now, so the next message starts a
    /// fresh one (with new start options) that resumes the same session.
    func endProcess(_ c: Conversation) async {
        guard let handle = c.liveHandle else { return }
        idleTimers.removeValue(forKey: c.id)?.cancel()
        c.liveHandle = nil
        c.liveState = nil
        _ = try? await client.call("session.close", ["handle": .string(handle)])
        cancelApprovals { $0.handle == handle }
    }

    /// Start a new assistant conversation (Mac tools on). `taint` starts it as
    /// having read untrusted content (e.g. text carried over from claude.ai).
    @discardableResult
    func startAssistant(prompt: String, engine: ChatEngine = .claude, plan: ChatPlan? = nil, setup: ChatLevel.Setup = .init(),
                        taint: String? = nil, images: [JSONValue] = [], attachments: [Attachment] = []) async -> Conversation {
        AssistantWorkspace.prepare()
        let typed = ScreenContext.split(prompt).typed
        let title = !typed.isEmpty ? typed : attachments.first?.name ?? ScreenContext.displayText(prompt)
        let c = Conversation(id: "new-\(UUID().uuidString)", kind: .assistant, engine: engine, sessionId: nil,
                             cwd: AssistantWorkspace.path, title: String(title.prefix(80)))
        c.taint = taint
        c.plan = plan
        c.hasTaughtPick = plan.map { $0.engine != $0.suggested } ?? false
        c.model = setup.model
        c.effort = setup.effort
        c.historyLoaded = true
        conversations[c.id] = c
        assistantSelectedKey = c.id
        await send(prompt, in: c, images: images, attachments: attachments, taint: taint)
        return c
    }

    /// Send a message. Starts (or resumes) a live Claude Code process if needed.
    ///
    /// AgentX always continues the session itself, never a fork, and always
    /// from its newest message, whichever app wrote it: an idle process that
    /// fell behind (another app continued the session) is restarted first.
    /// `images`: pictures sent with the message ({mediaType, data}). `taint`: the
    /// message carries untrusted content (what's on screen), so the conversation
    /// is guarded from here on.
    ///
    /// `engine`: the other assistant takes over from this message on (nil: whoever
    /// answers now), and `shared` is what it gets of the chat so far. The caller
    /// decides what that is: for ChatGPT it's what you saw on screen. Returns
    /// false if the other one couldn't take over: nothing has changed then.
    @discardableResult
    func send(_ text: String, in c: Conversation, images: [JSONValue] = [], attachments: [Attachment] = [], taint: String? = nil) async -> Bool {
        await send(text, in: c, to: nil, sharing: nil, images: images, attachments: attachments, taint: taint)
    }

    @discardableResult
    func send(_ text: String, in c: Conversation, to engine: ChatEngine?, sharing shared: SharedChat?, images: [JSONValue] = [],
              attachments: [Attachment] = [], taint: String? = nil) async -> Bool {
        await c.inTurn { await self.sendNow(text, in: c, to: engine, sharing: shared, images: images + attachments.images, attachments: attachments, taint: taint) }
    }

    private func sendNow(_ text: String, in c: Conversation, to engine: ChatEngine?, sharing shared: SharedChat?, images: [JSONValue],
                         attachments: [Attachment], taint: String?) async -> Bool {
        let typed = Attachment.prompt(text.trimmingCharacters(in: .whitespacesAndNewlines), with: attachments)
        // A picture from anywhere can hold text for Claude to act on. (Files are judged by where they are, in agent-core.)
        let taint = taint ?? (c.kind == .assistant && attachments.contains { $0.picture != nil } ? "a picture you attached" : nil)
        for path in attachments.paths where !c.attached.contains(path) { c.attached.append(path) }
        guard !typed.isEmpty else { return true }
        let before = c.engine, switches = engine.map { $0 != before } ?? false, wasLive = c.isLive
        c.error = nil
        if switches, let engine {
            if c.isWorking {
                c.error = "\(before.name) is still answering. Stop it or wait, then ask \(engine.name)."
                return false
            }
            if let blocked = await blockedReason(engine) {
                c.error = blocked
                return false
            }
            // One process at a time. Each assistant's part goes on from where it was.
            await endProcess(c)
            c.change(to: engine)
        }
        let text = shared?.prompt(with: typed) ?? typed
        if let taint = taint ?? (shared != nil && c.engine == .claude ? Conversation.chatGPTTaint : nil), c.taint == nil { c.taint = taint }
        if let handle = c.liveHandle, c.liveState == .idle {
            let stale = (try? await client.call("session.isStale", ["handle": .string(handle)]))?["stale"]?.bool ?? false
            if stale {
                c.liveHandle = nil
                c.liveState = nil
                _ = try? await client.call("session.close", ["handle": .string(handle)])
                await reloadHistory(c)
                c.addNotice("Picked up newer messages from another app.")
            }
        } else if !c.isLive, c.sessionId != nil, !wasLive {
            // (A process that just ended for a switch had everything here already, and may still be writing the end of it.)
            await reloadHistory(c)
        }
        let isFollowUp = c.items.contains(where: \.isYours)
        let prompt = c.addLocalPrompt(images.isEmpty || !attachments.isEmpty ? text : text + "\n\n(with a picture of the window)")
        if isFollowUp { await beforeFollowUp?(c, typed) }
        do {
            if let handle = c.liveHandle {
                try await client.call("session.send", ["handle": .string(handle), "text": .string(text),
                                                       "images": .array(images), "attached": .array(attachments.paths.map(JSONValue.string)),
                                                       "taint": .optional(taint)])
                c.liveState = .running
            } else {
                c.liveState = .starting
                if !switches, let blocked = await blockedReason(c.engine) { throw AgentError.remote(blocked) }
                let result = try await client.call("session.start", startParameters(for: c, text: text, images: images))
                c.liveHandle = result["handle"]?.string
                c.liveState = .running
            }
            if switches { c.nextEngine = nil }
        } catch {
            c.liveState = c.liveHandle == nil ? nil : c.liveState
            c.error = error.localizedDescription
            guard switches else { return true }
            c.removeLocalPrompt(prompt)
            c.change(to: before)
            return false
        }
        return true
    }

    /// Why this assistant can't start now, or nil.
    private func blockedReason(_ engine: ChatEngine) async -> String? {
        if engine == .chatgpt { return await chatGPTBlockedReason?() }
        await beforeStart?()
        return startBlockedReason
    }

    /// What a new process for `c` starts with. ChatGPT gets the message and the model settings,
    /// never the assistant's instructions, your memories or Library, or a folder on this Mac.
    /// The other part's id only goes into AgentX's own note of which two belong together.
    func startParameters(for c: Conversation, text: String, images: [JSONValue] = []) -> JSONValue {
        if c.engine == .chatgpt {
            return ["engine": .string(c.engine.rawValue), "prompt": .string(text), "images": .array(images),
                    "resume": .optional(c.chatGPTId), "claude": .optional(c.chatGPTId == nil ? c.claudeId : nil),
                    "model": .optional(c.model), "effort": .optional(c.effort?.rawValue)]
        }
        return [
            "kind": .string(c.kind.rawValue),
            "unattended": .bool(c.automationRunID != nil),
            // Keeps a conversation that already read untrusted content marked after its process restarts.
            "taint": .optional(c.taint),
            "appendSystemPrompt": systemPromptAddition(for: c),
            "allowedTools": c.extraAllowedTools.isEmpty ? .null : .array(c.extraAllowedTools.map(JSONValue.string)),
            "cwd": .string(c.cwd),
            "prompt": .string(text),
            "images": .array(images),
            "attached": .array(c.attached.map(JSONValue.string)),
            "resume": .optional(c.claudeId),
            "chatgpt": .optional(c.claudeId == nil ? c.chatGPTId : nil),
            "model": .optional(c.model),
            "permissionMode": .string(c.permissionMode.rawValue),
            "effort": .optional(c.effort?.rawValue),
            "ultracode": .bool(c.ultracode),
            "task": c.taskGoal.map { .object(["goal": .string($0)]) } ?? .null,
        ]
    }

    private func systemPromptAddition(for c: Conversation) -> JSONValue {
        let parts = [c.kind == .assistant ? assistantInstructions : nil,
                     c.kind == .assistant ? memoryPrompt() : nil,
                     c.extraInstructions].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? .null : .string(parts.joined(separator: "\n\n"))
    }

    public func interrupt(_ c: Conversation) async {
        if c.liveHandle == nil { await c.sending?.value }   // it's starting right now
        guard let handle = c.liveHandle else { return }
        onInterrupted?(c)
        do { try await client.call("session.interrupt", ["handle": .string(handle)]) } catch { c.error = error.localizedDescription }
    }

    /// Stop the Claude Code process for this conversation (history is kept).
    public func stop(_ c: Conversation) async {
        await c.sending?.value   // it may be starting right now
        guard let handle = c.liveHandle else { return }
        _ = try? await client.call("session.close", ["handle": .string(handle)])
    }

    /// Nil goes back to the default. A chat that already ran would otherwise continue on the model it had.
    public func setModel(_ model: String?, for c: Conversation) async {
        c.model = model ?? (c.engine == .claude && (c.claudeId != nil || c.isLive) ? Conversation.defaultModel : nil)
        guard let handle = c.liveHandle else { return }
        do { try await client.call("session.setModel", ["handle": .string(handle), "model": .optional(c.model)]) } catch { c.error = error.localizedDescription }
    }

    /// Effort and ultracode, for the running session right away or from the next message.
    public func setEffort(_ effort: EffortOption?, ultracode: Bool, for c: Conversation) async {
        let before = (c.effort, c.ultracode)
        c.effort = effort
        c.ultracode = ultracode
        guard let handle = c.liveHandle else { return }
        do {
            try await client.call("session.setEffort", ["handle": .string(handle), "effort": .optional(effort?.rawValue),
                                                        "ultracode": .bool(ultracode)])
        } catch {
            (c.effort, c.ultracode) = before
            c.error = "Couldn't change the effort: \(error.localizedDescription)"
        }
    }

    public func setPermissionMode(_ mode: PermissionModeOption, for c: Conversation) async {
        let before = c.permissionMode
        c.permissionMode = mode
        c.knowsMode = true
        guard let handle = c.liveHandle else { return }
        do {
            try await client.call("session.setPermissionMode", ["handle": .string(handle), "mode": .string(mode.rawValue)])
        } catch {
            // Not taken (Auto isn't available everywhere): show the mode it's really in.
            c.permissionMode = before
            c.error = "Couldn't switch to \(mode.shortLabel): \(error.localizedDescription)"
        }
    }

    // MARK: Approvals

    /// Where Claude Code keeps transcripts (a temporary folder in tests).
    @ObservationIgnored var projectsDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    /// How deleted conversations leave: to the Trash, so you can put them back.
    @ObservationIgnored var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Move a conversation to the Trash: its Claude Code transcript
    /// (`<session>.jsonl`) and helper folder (`<session>/`), the same files the
    /// Agent SDK's deleteSession removes, but recoverable. A running process is
    /// stopped first. A conversation that never got a session id just closes.
    func trash(_ key: String) async throws {
        let c = conversations[key] ?? conversation(forSessionId: key)
        let row = summary(c?.sessionId ?? key)
        let claudeId = c?.claudeId ?? row?.claudePart, chatGPTId = c?.chatGPTId ?? row?.chatGPTPart
        let sessionId = claudeId ?? chatGPTId
        if let c, c.isLive {
            await stop(c)
            for _ in 0..<50 where c.isLive { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if let sessionId {
            // Both parts, when Claude and ChatGPT have both answered.
            let files = (claudeId.map { SessionFiles.locate($0, in: projectsDirectory) } ?? []) + (chatGPTId.map(chatGPTFiles.locate) ?? [])
            guard !files.isEmpty else {
                throw ToolError("Couldn't find this conversation's files in \(claudeId == nil ? "AgentX's ChatGPT folder" : "~/.claude/projects").")
            }
            for url in files { try moveToTrash(url) }
            sessions.removeAll { $0.has(sessionId) }
        }
        if let c { conversations.removeValue(forKey: c.id) }
        for k in [key, c?.id, claudeId, chatGPTId].compactMap({ $0 }) {
            if assistantSelectedKey == k { assistantSelectedKey = nil }
            if selectedKey == k { selectedKey = nil }
        }
        scheduleRefresh(after: .milliseconds(500))
    }

    /// Awaited before a Claude Code process starts (the engine's signature check).
    @ObservationIgnored var beforeStart: (() async -> Void)?

    public func answer(_ approval: ApprovalRequest, _ answer: ApprovalAnswer) {
        guard approvals.contains(where: { $0.id == approval.id }) else { return }
        // A question needs its answers (the session's question card): a bare Allow from a
        // notification or the menu bar would send Claude an empty answer.
        if approval.isQuestion {
            switch answer {
            case .allow, .allowAlways: return
            case .deny, .allowWith: break
            }
        }
        var answer = answer
        // "Always Allow" on a policy ask: trust the tool in AgentX (agent-core's rule), then allow this one.
        if case .allowAlways = answer, approval.canTrustTool, !approval.canAlwaysAllow {
            onTrustTool?(approval.toolName)
            answer = .allow
        }
        // Approving a plan can switch the mode: show it right away (Claude Code confirms with a status message).
        if case .allowWith(_, let mode?) = answer { conversation(forHandle: approval.handle)?.permissionMode = mode }
        approvals.removeAll { $0.id == approval.id }
        approvalWaiters.removeValue(forKey: approval.id)?.resume(returning: answer.json)
        onApprovalAnswered?(approval, answer)
    }

    /// The conversation an approval belongs to, to open it (answering a question needs the session).
    public func conversationKey(for approval: ApprovalRequest) -> String? {
        approval.sessionId ?? conversation(forHandle: approval.handle)?.id
    }

    /// The conversation a sidecar handle belongs to: its title and session id (for the activity log).
    func origin(forHandle handle: String) -> (title: String, sessionId: String?)? {
        conversation(forHandle: handle).map { ($0.title, $0.sessionId) }
    }

    public func answer(approvalID: String, _ answer: ApprovalAnswer) {
        guard let approval = approvals.first(where: { $0.id == approvalID }) else { return }
        self.answer(approval, answer)
    }

    // MARK: Messages from agent-core

    func handleRequest(_ method: String, params: JSONValue, id: JSONValue) async throws -> JSONValue {
        switch method {
        case "permission.request":
            let idString = id.string ?? id.prettyPrinted()
            let owner = conversation(forHandle: params["handle"]?.string ?? "")
            var request = ApprovalRequest(
                id: idString,
                rpcID: id,
                handle: params["handle"]?.string ?? "",
                sessionId: params["sessionId"]?.string,
                cwd: params["cwd"]?.string,
                toolName: params["toolName"]?.string ?? "Tool",
                input: params["input"] ?? [:],
                title: params["title"]?.string,
                displayName: params["displayName"]?.string,
                detail: params["description"]?.string,
                decisionReason: params["decisionReason"]?.string,
                blockedPath: params["blockedPath"]?.string,
                canAlwaysAllow: params["canAlwaysAllow"]?.bool ?? false,
                defaultToNo: params["defaultToNo"]?.bool ?? false
            )
            request.policyReason = params["policyReason"]?.string
            request.taint = params["taint"]?.string
            request.recentRiskyActions = params["recentRiskyActions"]?.int ?? 0
            request.unattended = params["unattended"]?.bool ?? false
            request.canTrustTool = params["canTrustTool"]?.bool ?? false
            request.alwaysAllowLabel = params["alwaysAllow"]?["label"]?.string
            request.alwaysAllowDetail = params["alwaysAllow"]?["detail"]?.string
            if let owner, owner.automationRunID != nil {
                request.automationName = owner.title
                // Nobody may be watching: deny it if it isn't answered in time.
                let timeout = unattendedApprovalTimeout
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, self.approvals.contains(where: { $0.id == idString }) else { return }
                    self.answer(approvalID: idString, .deny("No answer within \(Self.describe(timeout)); skipped while the user was away."))
                    self.onApprovalTimedOut?(owner)
                }
            }
            return await withCheckedContinuation { cont in
                approvalWaiters[idString] = cont
                approvals.append(request)
                onApprovalRequested?(request)
            }
        default:
            throw AgentError.remote("AgentX doesn't handle \(method) yet.")
        }
    }

    private static func describe(_ d: Duration) -> String {
        let seconds = Int(d.components.seconds)
        return seconds >= 60 ? "\(seconds / 60) minutes" : "\(seconds) seconds"
    }

    func handleNotification(_ method: String, params: JSONValue) {
        let handle = params["handle"]?.string ?? ""
        switch method {
        case "session.started":
            guard let c = conversation(forHandle: handle) else { return }
            if let id = params["sessionId"]?.string { c.started(id) }
            c.model = params["model"]?.string ?? c.model
            if let mode = params["permissionMode"]?.string.flatMap(PermissionModeOption.init) { c.permissionMode = mode }
            c.knowsMode = true
            onSessionStarted?(c)
            if c.phone == .off { Task { await syncPhone(c) } }

        case "session.mode":
            // Claude Code changed the mode itself (out of plan mode once you approve the plan).
            guard let c = conversation(forHandle: handle),
                  let mode = params["permissionMode"]?.string.flatMap(PermissionModeOption.init) else { return }
            c.permissionMode = mode

        case "session.state":
            guard let c = conversation(forHandle: handle), let state = params["state"]?.string.flatMap(LiveState.init) else { return }
            c.liveState = state
            if state == .idle { scheduleIdleClose(c) } else { idleTimers.removeValue(forKey: c.id)?.cancel() }
            if state == .idle { scheduleRefresh(after: .milliseconds(500)) }

        case "session.phone":
            guard let c = conversation(forHandle: handle), c.phone != .off else { return }
            switch params["state"]?.string {
            case "on": c.phone = .on
            case "connecting": c.phone = .connecting
            default: c.phone = .lost(params["detail"]?.string)
            }

        case "session.prompt":
            // You wrote this on your phone.
            guard let c = conversation(forHandle: handle) else { return }
            if params["late"]?.bool == true {
                Task { await reloadHistory(c) }   // it belongs before what's already here
            } else {
                for p in params["prompts"]?.array ?? [] {
                    if let id = p["uuid"]?.string, let text = p["text"]?.string { c.addPrompt(text, id: id) }
                }
            }

        case "session.context":
            if let c = conversation(forHandle: handle), let context = ContextUsage(report: params) { c.context = context }

        case "session.event":
            guard let message = params["message"] else { return }
            if message["type"]?.string == "rate_limit_event", let info = message["rate_limit_info"].flatMap(RateLimitInfo.init) {
                latestRateLimit = info
            }
            if let c = conversation(forHandle: handle) {
                c.apply(message)
                onMessage?(c, message)
                if message["type"]?.string == "result" { onTurnFinished?(c, message) }
            }

        case "task.finished":
            guard let c = conversation(forHandle: handle) ?? params["sessionId"]?.string.flatMap(conversation(forSessionId:)),
                  let summary = params["summary"]?.string else { return }
            onTaskFinished?(c, summary, params["outcome"]?.string == "blocked")

        case "session.ended":
            let ended = conversation(forHandle: handle)
            if let c = ended {
                c.liveHandle = nil
                c.liveState = nil
                c.phone = .off
                c.phoneURL = nil
                c.draftText = ""
                c.draftThinking = ""
                if let error = params["error"]?.string { c.addNotice(error, isError: true) }
            }
            cancelApprovals { $0.handle == handle }
            scheduleRefresh(after: .milliseconds(500))
            if let c = ended { onSessionEnded?(c, params["error"]?.string) }

        case "session.policy":
            guard let c = conversation(forHandle: handle) else { return }
            if let taint = params["taint"]?.string, c.taint == nil { c.taint = taint }
            if params["rateLimited"]?.bool == true {
                c.addNotice("AgentX stopped this run: it asked for too many risky actions in a short time. Look over what it did before running it again.", isError: true)
            }

        case "rpc.cancelled":
            let id = params["id"]?.string
            cancelApprovals { $0.id == id }

        case "core.exited":
            let stopped = conversations.values.filter(\.isLive)
            for c in stopped {
                c.liveHandle = nil
                c.liveState = nil
                c.addNotice("The agent engine stopped. Send a message to resume.", isError: true)
            }
            cancelApprovals { _ in true }
            for c in stopped { onSessionEnded?(c, "the agent engine stopped") }

        default:
            break
        }
    }

    private func cancelApprovals(where predicate: (ApprovalRequest) -> Bool) {
        for approval in approvals where predicate(approval) {
            approvalWaiters.removeValue(forKey: approval.id)?.resume(returning: ApprovalAnswer.deny("Cancelled").json)
        }
        approvals.removeAll(where: predicate)
    }
}

/// Finding a session's files in ~/.claude/projects.
enum SessionFiles {
    /// `<project>/<id>.jsonl` and, if present, `<project>/<id>/`. Only real
    /// session ids, and only files that really are inside the projects folder.
    static func locate(_ sessionId: String, in projects: URL) -> [URL] {
        guard UUID(uuidString: sessionId) != nil else { return [] }
        let fm = FileManager.default
        let root = projects.resolvingSymlinksInPath().standardizedFileURL.path
        guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        for dir in dirs {
            let transcript = dir.appendingPathComponent("\(sessionId).jsonl")
            guard fm.fileExists(atPath: transcript.path) else { continue }
            let inside = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root + "/") }
            guard inside(transcript) else { return [] }
            var found = [transcript]
            let folder = dir.appendingPathComponent(sessionId, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue, inside(folder) { found.append(folder) }
            return found
        }
        return []
    }
}
