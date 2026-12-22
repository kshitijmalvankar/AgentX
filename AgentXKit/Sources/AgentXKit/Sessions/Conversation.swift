import Foundation
import Observation

/// Coding sessions live in a project folder; assistant conversations run in
/// AgentX's own folder with the Mac tools.
public enum ConversationKind: String, Sendable {
    case coding, assistant
}

/// Where assistant conversations run (kept out of the coding Sessions list).
public enum AssistantWorkspace {
    public static let path: String = AppChannel.current.dataDirectory.appendingPathComponent("Assistant").path
    /// The other AgentX's (Dev and the installed one share Claude Code's list of sessions).
    static let otherPath: String = (AppChannel.current.isDev ? AppChannel.stable : .dev).dataDirectory.appendingPathComponent("Assistant").path

    static func prepare() {
        try? SecureFile.prepareDirectory(AppChannel.current.dataDirectory)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    /// Extra instructions for the assistant, on top of Claude Code's own.
    static func instructions(machine: MachineInfo) -> String {
        """
        You are the AgentX assistant, running on the user's Mac (\(machine.chip), \(machine.osVersion)). Their time zone is \(TimeZone.current.identifier).
        - Use the agentx tools (mcp__agentx__*) for Calendar, Reminders, files, apps, Shortcuts, appearance and volume, the clipboard, Mail, Notes, Messages and your memory of the user. Prefer them to shell commands.
        - Pass dates to tools as local time in ISO 8601, like 2026-11-17T15:00.
        - When the user asks where something is or how to do something in an app or web page, say it and also point at the first thing to click with screen_point, using the words shown on it. If it isn't on screen yet (it appears on hover or inside a menu), say how to show it instead of pointing somewhere else.
        - To do something in an app that no other tool covers, call app_use with its name, then app_read, app_click, app_type and app_menu. Prefer the other tools where they fit (Calendar, Mail, Notes, files). When you're done, say what you did there.
        - Some tools need the user's OK. AgentX shows them an approval card when you call one, so call the tool instead of asking for permission in text first.
        - Only send email or messages when the user clearly asked you to send; otherwise make a draft.
        - Keep replies short and conversational. They often appear in a small launcher window.
        """
    }
}

/// One conversation in the UI: an existing session's history, plus anything
/// that happens live while AgentX drives it.
@MainActor
@Observable
public final class Conversation: Identifiable {
    /// Stable key: the session id for existing sessions, "new-<uuid>" for new ones.
    public let id: String
    public let kind: ConversationKind
    /// Who answers here: the one your last message went to.
    public private(set) var engine: ChatEngine
    /// Your pick for the next message, if it's the other one (nothing has gone to it yet).
    public var nextEngine: ChatEngine? { didSet { if nextEngine == nil { isYourSwitch = false } } }
    /// You clicked the switch for it, rather than taking up a suggestion.
    @ObservationIgnored var isYourSwitch = false
    /// Claude's part of the chat: a Claude Code session. It stays the same one when you switch back and forth.
    public private(set) var claudeId: String?
    /// ChatGPT's part.
    public private(set) var chatGPTId: String?
    /// The chat's id in lists: Claude's, or ChatGPT's when Claude has no part in it.
    public var sessionId: String? { claudeId ?? chatGPTId }
    public var cwd: String
    public var title: String
    public var gitBranch: String?
    /// When the session file was last written (used to warn about sessions
    /// that may still be open in another app).
    public var lastModified: Date?

    public private(set) var transcript = TranscriptBuilder()
    /// Text streaming in right now, before the full message arrives.
    public var draftText = ""
    public var draftThinking = ""

    public var liveHandle: String?
    public var liveState: LiveState?
    /// The model you chose, or the one its process reports. Nil in a new chat is the default; in one from
    /// before it's the model that answered last, and "default" means you chose the default since.
    public var model: String?
    /// Claude's model for the last answer on disk.
    private var lastModel: String?
    /// How full the chat is, as Claude Code counts it while it runs, or from its last answer on disk.
    var context: ContextUsage?
    /// Messages from before Claude summed up the chat, once you've asked for them.
    private(set) var earlier: [TranscriptItem] = []
    private var earlierTasks: [SideTask] = []
    /// What Claude left running beside this chat, oldest first.
    var backgroundTasks: [SideTask] {
        let later = transcript.tasks, known = Set(later.map(\.id))
        return earlierTasks.filter { !known.contains($0.id) } + later
    }
    /// The summary the loaded part starts with, while there may be more before it.
    private(set) var startsWithSummary: String?
    /// The loaded messages' ids (what the earlier part leaves out).
    @ObservationIgnored private(set) var loadedIDs: [String] = []
    /// Claude is summing up the chat to make room.
    private(set) var isSummingUp = false
    /// The model the next message goes to; nil for the default.
    var currentModel: String? { model == Self.defaultModel ? nil : model ?? (engine == .claude && claudeId != nil ? lastModel : nil) }
    static let defaultModel = "default"
    public var permissionMode: PermissionModeOption = .default
    /// This chat in the Claude app on your phone.
    var phone: PhoneState = .off
    var phoneURL: URL?
    /// What you chose for this chat itself (nil: what Settings says).
    @ObservationIgnored var wantsPhone: Bool?
    /// Since when its process has had nothing to do.
    @ObservationIgnored var idleSince: Date?
    /// You chose the mode here, or its process said so: what the file says is older.
    @ObservationIgnored var knowsMode = false
    /// The newest plan Claude proposed in this conversation (ExitPlanMode), and its file.
    public var latestPlan: (text: String, path: String?)? {
        for item in items.reversed() {
            if case .tool(let call) = item.kind, call.name == "ExitPlanMode",
               let text = call.input["plan"]?.string, !text.isEmpty {
                return (text, call.input["planFilePath"]?.string)
            }
        }
        return nil
    }

    /// Reasoning effort (nil: the model's default).
    public var effort: EffortOption?
    /// Ultracode: Claude Code's dynamic-workflow orchestration (coding sessions).
    public var ultracode = false

    /// Set when this conversation is an unattended automation run.
    public var automationRunID: UUID?
    /// Set once the conversation has read untrusted content (a web page, an
    /// email, …): what it read. From then on, anything that could send data
    /// out asks first. Unattended runs start with this set.
    public var taint: String?
    /// Extra system-prompt text for this conversation (automation runs).
    var extraInstructions: String?
    /// Extra Claude Code permission rules (automation runs).
    var extraAllowedTools: [String] = []
    /// Files and folders you attached here: Claude reads them without asking.
    @ObservationIgnored var attached: [String] = []
    /// Set while the conversation works on a long task: its process starts with the
    /// task's instructions and the task_finished tool.
    public var taskGoal: String?

    public var isLoadingHistory = false
    public var historyLoaded = false

    /// Streaming text arrives a few characters at a time; it's published about
    /// 25 times a second instead of on every delta.
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingThinking = ""
    @ObservationIgnored private var flushScheduled = false
    /// Messages loaded from disk, so a reload can fetch only what's new.
    @ObservationIgnored var historyCount = 0
    @ObservationIgnored var lastHistoryUUID: String?
    /// Live items were added since the last load (a reload then has to be full).
    @ObservationIgnored var hasLiveItems = false
    /// When this conversation was last shown (old transcripts are unloaded).
    @ObservationIgnored var lastViewed = Date()
    public var error: String?
    /// What AgentX made of the question that started this chat, until you change the model yourself.
    @ObservationIgnored var plan: ChatPlan?
    /// You already went against AgentX's choice here: one chat is one hint about what you like.
    @ObservationIgnored var hasTaughtPick = false
    /// Why Claude's plan wouldn't take your last message ("You've hit your 5-hour limit…"), until you send another.
    private(set) var refusal: String?

    public var items: [TranscriptItem] { transcript.items }

    /// Claude's latest reply text (an automation run's summary).
    public var lastAssistantText: String? {
        for item in items.reversed() {
            if case .assistant(let text) = item.kind, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }
    /// What you asked first.
    var firstQuestion: String? {
        guard case .user(let shown)? = items.first(where: \.isYours)?.kind else { return nil }
        return ScreenContext.notes(in: shown).text
    }

    /// What went wrong, if that's how the last answer ended.
    var lastProblem: String? {
        for item in items.reversed() {
            switch item.kind {
            case .notice(let text, isError: true): return text
            case .notice, .result: continue
            default: return nil
            }
        }
        return nil
    }
    public var isLive: Bool { liveHandle != nil }
    /// The message on its way to the assistant. The next one waits for it.
    @ObservationIgnored private(set) var sending: Task<Void, Never>?

    /// Sends one message at a time: a second one sent while the first starts Claude would start
    /// another on the same chat. Not inlined: Swift 6.4 crashes building the release app when
    /// this ends up inside a caller that has just made the chat.
    @inline(never)
    func inTurn(_ send: @escaping @MainActor () async -> Bool) async -> Bool {
        let before = sending
        let mine = Task {
            await before?.value
            return await send()
        }
        let place = Task { _ = await mine.value }
        sending = place
        let sent = await mine.value
        if sending == place { sending = nil }
        return sent
    }

    public var isWorking: Bool { liveState == .running || liveState == .starting || liveState == .waiting }
    public var projectName: String { (cwd as NSString).lastPathComponent }

    init(id: String, kind: ConversationKind = .coding, engine: ChatEngine = .claude, sessionId: String?, chatGPTId: String? = nil,
         cwd: String, title: String) {
        self.id = id
        self.kind = kind
        self.engine = engine
        self.cwd = cwd
        self.title = title
        if engine == .chatgpt, chatGPTId == nil {
            self.chatGPTId = sessionId
        } else {
            claudeId = sessionId
            self.chatGPTId = chatGPTId
        }
    }

    // MARK: Claude and ChatGPT in one chat

    /// The process answering now got its session.
    func started(_ id: String) {
        if engine == .chatgpt { chatGPTId = id } else { claudeId = id }
    }

    func part(of engine: ChatEngine) -> String? { engine == .chatgpt ? chatGPTId : claudeId }
    func has(_ id: String) -> Bool { claudeId == id || chatGPTId == id }

    /// What `engine` would need to hear to join in, or nil.
    func unseen(by engine: ChatEngine, asking question: String = "") -> SharedChat? {
        // The one you're talking to has seen everything, unless it never got as far as starting.
        if engine == self.engine, isLive || part(of: engine) != nil { return nil }
        return SharedChat.unseen(by: engine, started: part(of: engine) != nil, in: items)?.asking(question)
    }

    /// Your last message, if no answer came (the limit ran out, say).
    var unanswered: String? {
        guard let i = items.lastIndex(where: \.isYours), case .user(let shown) = items[i].kind else { return nil }
        var answered = false
        for item in items[(i + 1)...] {
            switch item.kind {
            case .assistant, .picture: answered = true
            case .result(let run) where run.isError: answered = false
            default: break
            }
        }
        return answered ? nil : ScreenContext.notes(in: shown).text
    }

    /// The question Claude just refused, if ChatGPT can simply take it over: it has already seen the rest of
    /// this chat, nothing from your screen goes with it, and Claude hadn't started on it.
    var questionForChatGPT: String? {
        guard kind == .assistant, engine == .claude, nextEngine == nil, automationRunID == nil, taskGoal == nil,
              taint == nil || taint == Self.chatGPTTaint,
              let i = items.lastIndex(where: \.isYours), case .user(let shown) = items[i].kind else { return nil }
        let (question, notes) = ScreenContext.notes(in: shown)
        let untouched = items[(i + 1)...].allSatisfy { item in
            switch item.kind {
            case .notice, .result, .thinking: true
            default: false
            }
        }
        guard untouched, notes.allSatisfy({ $0.hasPrefix(SharedChat.note("")) }), unseen(by: .chatgpt, asking: question) == nil else { return nil }
        return question
    }

    /// Answer with `engine` from here on. Each keeps its own model and effort.
    func change(to engine: ChatEngine) {
        guard engine != self.engine else { return }
        let mine = (model, effort)
        (model, effort) = otherSettings
        otherSettings = mine
        self.engine = engine
    }
    @ObservationIgnored private var otherSettings: (String?, EffortOption?) = (nil, nil)

    /// ChatGPT's answers can quote web pages, so a chat whose Claude part holds some counts as having read them.
    static let chatGPTTaint = "what ChatGPT wrote in this chat"
    private func noteSharedText() {
        guard taint == nil, chatGPTId != nil else { return }
        let marked = transcript.items.contains { item in
            guard case .user(let shown) = item.kind, item.engine == nil else { return false }
            return ScreenContext.notes(in: shown).notes.contains { $0.hasPrefix(SharedChat.note("")) }
        }
        if marked { taint = Self.chatGPTTaint }
    }

    func loadHistory(_ messages: [JSONValue]) {
        var builder = TranscriptBuilder()
        for m in messages { builder.add(m) }
        // Keep anything that arrived live while history was loading.
        for item in transcript.items { builder.appendExisting(item) }
        hasLiveItems = !transcript.items.isEmpty
        transcript = builder
        noteSummary(in: messages)
        rememberHistory(messages, count: messages.count)
        historyLoaded = true
        noteSharedText()
    }

    /// What the session's Preview tab shows. Only there once you or Claude used it: it's a web page in its own process.
    var preview: PreviewPage?

    func previewPage() -> PreviewPage {
        if let preview { return preview }
        let page = PreviewPage(folder: cwd)
        preview = page
        return page
    }

    /// A message you wrote somewhere else, like on your phone.
    func addPrompt(_ text: String, id: String) {
        guard !transcript.items.contains(where: { $0.id == id }) else { return }
        hasLiveItems = true
        refusal = nil
        transcript.add(["type": "user", "uuid": .string(id), "message": ["role": "user", "content": .string(text)]])
    }

    /// Whether what was loaded starts with a summary, so there's more before it.
    private func noteSummary(in messages: [JSONValue]) {
        let summary = chatGPTId == nil ? messages.first.flatMap { TranscriptBuilder.isSummary($0) ? $0["uuid"]?.string : nil } : nil
        // The same part read again keeps what you opened.
        if summary == nil || summary != loadedIDs.first {
            (earlier, earlierTasks) = ([], [])
            startsWithSummary = summary
        }
        loadedIDs = messages.compactMap { $0["uuid"]?.string }
    }

    /// What came before the summary, and whether there's more.
    func showEarlier(_ messages: [JSONValue], more: Bool) {
        var builder = TranscriptBuilder()
        for m in messages { builder.add(m) }
        earlier = builder.items
        earlierTasks = builder.tasks
        if !more { startsWithSummary = nil }
    }

    /// Append messages that follow what's already loaded from disk.
    func appendHistory(_ messages: [JSONValue]) {
        guard !messages.isEmpty else { return }
        loadedIDs += messages.compactMap { $0["uuid"]?.string }
        for m in messages { transcript.add(m) }
        rememberHistory(messages, count: historyCount + messages.count)
    }

    private func rememberHistory(_ messages: [JSONValue], count: Int) {
        historyCount = count
        if let uuid = messages.last?["uuid"]?.string { lastHistoryUUID = uuid }
        let answer = messages.last { $0["type"]?.string == "assistant" && $0["engine"]?.string != ChatEngine.chatgpt.rawValue && !TranscriptBuilder.isFromClaudeCode($0) }
        if let used = answer?["message"]?["model"]?.string {
            lastModel = used
            if !isLive, let size = ContextUsage(lastAnswer: answer?["message"], model: used) { context = size }
        }
    }

    /// Free the transcript (it's reloaded from disk when shown again).
    func unload() {
        preview = nil
        transcript = TranscriptBuilder()
        (earlier, earlierTasks) = ([], [])
        startsWithSummary = nil
        loadedIDs = []
        historyLoaded = false
        historyCount = 0
        lastHistoryUUID = nil
        hasLiveItems = false
    }

    /// Replace the transcript with the session's newest main line from disk.
    func replaceHistory(_ messages: [JSONValue]) {
        var builder = TranscriptBuilder()
        for m in messages { builder.add(m) }
        transcript = builder
        noteSummary(in: messages)
        clearDraft()
        hasLiveItems = false
        historyCount = 0
        lastHistoryUUID = nil
        rememberHistory(messages, count: messages.count)
        historyLoaded = true
        noteSharedText()
    }

    @discardableResult
    func addLocalPrompt(_ text: String) -> String {
        hasLiveItems = true
        refusal = nil
        return transcript.addLocalUserText(text, to: engine == .chatgpt ? .chatgpt : nil)
    }

    /// Take back a message that couldn't be sent.
    func removeLocalPrompt(_ id: String) { transcript.remove(id) }

    func addNotice(_ text: String, isError: Bool = false) {
        transcript.addNotice(text, isError: isError)
        hasLiveItems = true
    }

    private func clearDraft() {
        pendingText = ""
        pendingThinking = ""
        draftText = ""
        draftThinking = ""
    }

    private func scheduleDraftFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            self?.flushDraft()
        }
    }

    private func flushDraft() {
        flushScheduled = false
        if !pendingText.isEmpty { draftText += pendingText; pendingText = "" }
        if !pendingThinking.isEmpty { draftThinking += pendingThinking; pendingThinking = "" }
    }

    /// Apply one live SDK message.
    func apply(_ message: JSONValue) {
        switch message["type"]?.string {
        case "stream_event":
            guard message["parent_tool_use_id"]?.isNull ?? true, let event = message["event"] else { return }
            switch event["type"]?.string {
            case "message_start":
                clearDraft()
            case "content_block_delta":
                let delta = event["delta"]
                if let t = delta?["text"]?.string { pendingText += t }
                if let t = delta?["thinking"]?.string { pendingThinking += t }
                scheduleDraftFlush()
            default:
                break
            }
        case "assistant":
            clearDraft()
            if message["error"]?.string == "rate_limit", TranscriptBuilder.isFromClaudeCode(message) {
                refusal = (message["message"]?["content"] ?? .null).flattenedText
            }
            transcript.add(message, live: true)
            hasLiveItems = true
        case "user", "system":
            if message["subtype"]?.string == "status" { isSummingUp = message["status"]?.string == "compacting" }
            transcript.add(message, live: true)
            hasLiveItems = true
        case "result":
            clearDraft()
            isSummingUp = false
            transcript.add(message, live: true)
            hasLiveItems = true
        default:
            break
        }
    }
}

extension TranscriptBuilder {
    mutating func appendExisting(_ item: TranscriptItem) {
        switch item.kind {
        case .user(let text): addLocalUserText(text, to: item.engine)
        case .notice(let text, let isError): addNotice(text, isError: isError)
        default: break
        }
    }
}
