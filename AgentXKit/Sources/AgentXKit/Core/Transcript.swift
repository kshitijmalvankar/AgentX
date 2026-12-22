import Foundation

/// One tool call Claude made, plus its result once it arrives.
public struct ToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    public var input: JSONValue
    public var result: String?
    public var isError = false

    public var isFinished: Bool { result != nil }
}

public struct RunSummary: Sendable, Equatable {
    public var isError: Bool
    public var subtype: String
    public var durationMs: Double?
    public var costUSD: Double?
    public var turns: Int?
}

/// Something to show in a conversation.
public enum TranscriptKind: Sendable, Equatable {
    case user(String)
    case assistant(String)
    case thinking(String)
    case tool(ToolCall)
    /// A picture ChatGPT made, in a file on this Mac.
    case picture(path: String, description: String)
    case notice(String, isError: Bool)
    case result(RunSummary)
    /// A command or helper that ran beside the chat ended, or another session wrote.
    case background(SideTask)
}

public struct TranscriptItem: Identifiable, Sendable, Equatable {
    public let id: String
    public var kind: TranscriptKind
    /// Who it came from or went to, when it isn't Claude.
    public var engine: ChatEngine?
    /// Your own message.
    var isYours: Bool { if case .user = kind { true } else { false } }
}

/// Builds a flat list of transcript items from Claude Code messages.
///
/// The same Anthropic message format shows up in two places:
/// - history (`getSessionMessages`): `{type, uuid, message: {role, content}}`
/// - live SDK events: `{type: "assistant" | "user" | "result" | ..., message: {...}}`
public struct TranscriptBuilder: Sendable {
    /// Stands for a picture in a message; the picture itself is not kept in memory.
    static let picture = "[image]"
    static let summedUp = "Claude summed up the chat so far to make room"
    /// Claude Code's summary of a chat, which it keeps as a message of yours.
    static func isSummary(_ message: JSONValue) -> Bool {
        let content = message["message"]?["content"]
        return message["type"]?.string == "user" && (content?.string ?? content?[0]?["text"]?.string)?.hasPrefix("This session is being continued from a previous conversation") == true
    }

    public private(set) var items: [TranscriptItem] = []
    /// What was left running beside the chat, in the order it started.
    public private(set) var tasks: [SideTask] = []
    /// When each tool call was made, as the session's file says it.
    private var calledAt: [String: String] = [:]
    /// When the message being added was written, and who by when that isn't you.
    private var writtenAt: String?
    private var origin: JSONValue?
    /// How many pictures came with the words being added.
    private var pictures = 0
    private var toolIndex: [String: Int] = [:]
    /// The ids in `items`, so finding out whether one is taken doesn't go through all of them.
    private var ids: Set<String> = []
    /// Who the message being added came from.
    private var engine: ChatEngine?

    public init() {}

    /// Add one message. Subagent messages (parent_tool_use_id set) are skipped:
    /// their work shows up as the parent Agent tool card.
    /// `live` messages come from a running session: user text there is an echo
    /// of a prompt we already showed, so only tool results are taken from it.
    public mutating func add(_ message: JSONValue, live: Bool = false) {
        if let parent = message["parent_tool_use_id"], !parent.isNull { return }
        let uuid = message["uuid"]?.string ?? UUID().uuidString
        engine = message["engine"]?.string.flatMap(ChatEngine.init)
        (writtenAt, origin) = (message["timestamp"]?.string, message["origin"])
        defer { (engine, writtenAt, origin) = (nil, nil, nil) }

        switch message["type"]?.string {
        case "assistant":
            if let answer = Self.commandOutput(message["local_command_source"]?.string) {
                append(.assistant(answer), id: uuid)
                return
            }
            if Self.isFromClaudeCode(message) {
                let text = (message["message"]?["content"] ?? .null).flattenedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { append(.notice(text, isError: true), id: uuid) }
                return
            }
            addBlocks(message["message"]?["content"], role: "assistant", uuid: uuid)
        case "user":
            if Self.isSummary(message) {
                if !live { put(TranscriptItem(id: uuid, kind: .notice(Self.summedUp, isError: false))) }
                return
            }
            var content = message["message"]?["content"]
            // Notes for Claude only, like a skill's instructions.
            if message["is_meta"]?.bool == true { content = .array((content?.array ?? []).filter { $0["type"]?.string == "tool_result" }) }
            addBlocks(content, role: live ? "user-live" : "user", uuid: uuid)
        case "result":
            put(TranscriptItem(id: uuid, kind: .result(RunSummary(
                isError: message["is_error"]?.bool ?? false,
                subtype: message["subtype"]?.string ?? "success",
                durationMs: message["duration_ms"]?.number,
                costUSD: message["total_cost_usd"]?.number,
                turns: message["num_turns"]?.int
            ))))
            if message["is_error"]?.bool == true {
                let text = Self.errors(in: message).joined(separator: "\n")
                if !text.isEmpty { put(TranscriptItem(id: uuid + "-err", kind: .notice(text, isError: true))) }
            }
        case "system":
            if message["subtype"]?.string == "compact_boundary" {
                put(TranscriptItem(id: uuid, kind: .notice(Self.summedUp, isError: false)))
            } else if message["subtype"]?.string == "local_command", let answer = Self.commandOutput(message["content"]?.string) {
                append(.assistant(answer), id: uuid)
            } else if message["subtype"]?.string == "status", let problem = message["compact_error"]?.string {
                put(TranscriptItem(id: uuid, kind: .notice("Couldn't sum up the chat: \(problem)", isError: true)))
            } else if message["subtype"]?.string == "task_notification", let task = SideTask(event: message) {
                // It says this of everything that ran a while; a call you saw finish has its answer already.
                if tasks.contains(where: { $0.id == task.id }) { finish(task, id: uuid) }
            } else if message["subtype"]?.string == "notice", let text = message["text"]?.string {
                put(TranscriptItem(id: uuid, kind: .notice(text, isError: false)))
            }
        default:
            break
        }
    }

    /// What a command like /context answered. Claude Code wraps it in a tag, and may colour it for a terminal.
    static func commandOutput(_ text: String?) -> String? {
        guard let text, let out = tag("local-command-stdout", in: text) else { return nil }
        let plain = withoutColours(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    static func withoutColours(_ text: String) -> String { text.replacing(#/\u{1B}\[[0-9;]*[A-Za-z]/#, with: "") }

    /// What went wrong in a turn, without Claude Code's notes to itself ("[ede_diagnostic] result_type=user …",
    /// which is all there is when you stopped it).
    static func errors(in result: JSONValue) -> [String] {
        (result["errors"]?.array ?? []).compactMap(\.string).filter { !$0.hasPrefix("[ede_diagnostic]") }
    }

    /// Claude Code wrote this in place of an answer: "You've hit your 5-hour limit", or that the request failed.
    static func isFromClaudeCode(_ message: JSONValue) -> Bool {
        message["type"]?.string == "assistant" && message["message"]?["model"]?.string == "<synthetic>"
    }

    /// The question Claude couldn't answer, going to ChatGPT word for word: it's already on screen.
    private func isAskedAgain(_ shown: String, to engine: ChatEngine?) -> Bool {
        guard engine == .chatgpt, let last = items.lastIndex(where: \.isYours), items[last].engine == nil,
              case .user(let before) = items[last].kind, ScreenContext.notes(in: before).text == shown else { return false }
        return items[(last + 1)...].allSatisfy { item in
            switch item.kind {
            case .notice, .result, .thinking: true
            default: false
            }
        }
    }

    /// Add text the user just typed (shown immediately, before Claude echoes anything).
    @discardableResult
    public mutating func addLocalUserText(_ text: String, to engine: ChatEngine? = nil) -> String {
        let id = UUID().uuidString
        if isAskedAgain(ScreenContext.displayText(text), to: engine) { return id }
        put(TranscriptItem(id: id, kind: .user(ScreenContext.displayText(text)), engine: engine))
        return id
    }

    /// Take back a message that wasn't sent.
    mutating func remove(_ id: String) {
        guard let index = items.lastIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        ids.remove(id)
        for (tool, i) in toolIndex where i > index { toolIndex[tool] = i - 1 }
    }

    public mutating func addNotice(_ text: String, isError: Bool) {
        put(TranscriptItem(id: UUID().uuidString, kind: .notice(text, isError: isError)))
    }

    private mutating func addBlocks(_ content: JSONValue?, role: String, uuid: String) {
        guard let content else { return }

        if let text = content.string {
            switch role {
            case "user": addUserText(text, id: uuid)
            case "user-live": break  // echo of a prompt we already showed
            default: append(.assistant(text), id: uuid)
            }
            return
        }

        // A message that names its pictures shows them by name.
        let named = role == "user" && (content.array ?? []).contains { $0["text"]?.string.map { !Attachment.split($0).notes.isEmpty } ?? false }
        let blocks = content.array ?? [], hasWords = blocks.contains { $0["type"]?.string == "text" && $0["text"]?.string?.isEmpty == false }
        pictures = role == "user" && !named && hasWords ? blocks.count { $0["type"]?.string == "image" } : 0
        let areCounted = pictures > 0
        defer { pictures = 0 }
        for (i, block) in blocks.enumerated() {
            let id = "\(uuid)-\(i)"
            switch block["type"]?.string {
            case "text":
                let text = block["text"]?.string ?? ""
                switch role {
                case "user": addUserText(text, id: id)
                case "user-live": break
                default: if !text.isEmpty { append(.assistant(text), id: id) }
                }
            case "thinking":
                if let t = block["thinking"]?.string, !t.isEmpty { append(.thinking(t), id: id) }
            case "tool_use":
                let call = ToolCall(id: block["id"]?.string ?? id, name: block["name"]?.string ?? "Tool", input: block["input"] ?? [:])
                toolIndex[call.id] = items.count
                calledAt[call.id] = writtenAt
                append(.tool(call), id: id)
            case "tool_result":
                attachResult(block)
            case "picture":
                if let path = block["path"]?.string { append(.picture(path: path, description: block["description"]?.string ?? ""), id: id) }
            case "image":
                if named || areCounted { continue }   // the words say it
                append(role == "assistant" ? .assistant(Self.picture) : .user(Self.picture), id: id)
            default:
                break
            }
        }
    }

    private mutating func addUserText(_ text: String, id: String) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Claude Code stores some bookkeeping as user text; hide or condense it. Your own words can follow a reminder.
        while trimmed.hasPrefix("<system-reminder>") {
            guard let end = trimmed.range(of: "</system-reminder>") else { return }
            trimmed = trimmed[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.isEmpty || trimmed.hasPrefix("<local-command-caveat>") { return }
        if addNote(trimmed, id: id) { return }
        if trimmed.hasPrefix("[Request interrupted") { append(.notice("Interrupted", isError: false), id: id); return }
        if let command = Self.tag("command-name", in: trimmed) {
            if command == "/compact" { return }   // the notice says it
            let args = Self.tag("command-args", in: trimmed) ?? ""
            append(.user("\(command) \(args)".trimmingCharacters(in: .whitespaces)), id: id)   // as you typed it
            return
        }
        if trimmed.hasPrefix("<local-command-stdout>") {
            if let answer = Self.commandOutput(trimmed), !answer.hasPrefix("Compacted") { append(.assistant(answer), id: id) }
            return
        }
        // Screen context sent with a message shows as a short note, not the whole block.
        let shown = ScreenContext.displayText(QuotedText.withoutMarks(trimmed))
        if isAskedAgain(shown, to: engine) { return }
        let note = pictures == 0 ? "" : "\n\n(Attached \(pictures == 1 ? "a picture" : "\(pictures) pictures"))"
        append(.user(shown + note), id: id)
        pictures = 0
    }

    /// What isn't from you, though it's kept as if it were, and commands you ran yourself with "!".
    private mutating func addNote(_ text: String, id: String) -> Bool {
        let from = origin?["kind"]?.string
        if let command = Self.tag("bash-input", in: text), text.hasPrefix("<bash-input>") {
            var call = ToolCall(id: id, name: "Bash", input: ["command": .string(command)])
            call.result = Self.capped(["bash-stdout", "bash-stderr"].compactMap { Self.tag($0, in: text) }.map(Self.withoutColours).filter { !$0.isEmpty }.joined(separator: "\n"))
            append(.tool(call), id: id)
            return true
        }
        // The Claude app's own news about a session or a pull request.
        let isNews = text.hasPrefix("<side-sessions-event>") || text.hasPrefix("<ci-monitor-event>")
        guard from != "human" || isNews else { return false }
        if text.hasPrefix("<task-notification>") {
            for note in text.components(separatedBy: "<task-notification>").dropFirst() {
                if let task = SideTask(note: note) { finish(task, id: id) }
            }
            return true
        }
        guard from != nil || isNews else { return false }
        // Another session or helper, or something that starts by itself: never as if you wrote it.
        let name = origin?["name"]?.string, title = from == "peer" ? "Message from \(name ?? "another session")" : "Message Claude got automatically"
        let words = text.wholeMatch(of: #/(?s)<([a-z][\w-]*)[^>]*>(.*)</\1>/#).map { String($0.2) } ?? text
        append(.background(SideTask(id: id, kind: .message, title: title, state: .done, report: words.trimmingCharacters(in: .whitespacesAndNewlines))), id: id)
        return true
    }

    /// One that was running has ended. Its call says what ran and when it began.
    private mutating func finish(_ ended: SideTask, id: String) {
        var task = ended
        if let index = toolIndex[task.id], case .tool(let call) = items[index].kind { task.command = call.input["command"]?.string }
        if task.seconds == nil, let began = calledAt[task.id].flatMap(Self.date), let at = writtenAt.flatMap(Self.date), at > began { task.seconds = at.timeIntervalSince(began) }
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        append(.background(task), id: id)
    }

    private static func date(_ text: String) -> Date? { try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    private mutating func attachResult(_ block: JSONValue) {
        guard let toolID = block["tool_use_id"]?.string, let index = toolIndex[toolID],
              case .tool(var call) = items[index].kind else { return }
        call.result = Self.capped((block["content"] ?? .null).flattenedText)
        call.isError = block["is_error"]?.bool ?? false
        items[index].kind = .tool(call)
        if let task = SideTask(started: call), !tasks.contains(where: { $0.id == task.id }) { tasks.append(task) }
    }

    private mutating func append(_ kind: TranscriptKind, id: String) {
        // History can repeat a uuid across content splits; keep ids unique.
        let uniqueID = ids.contains(id) ? id + "-" + UUID().uuidString.prefix(6) : id
        put(TranscriptItem(id: uniqueID, kind: kind, engine: engine))
    }

    private mutating func put(_ item: TranscriptItem) {
        items.append(item)
        ids.insert(item.id)
    }

    /// Tool results can be huge (a whole file, a long log). Keep the start in
    /// memory; the full text stays in the session file on disk.
    static let resultLimit = 20_000

    static func capped(_ text: String) -> String {
        guard text.utf8.count > resultLimit * 2 else { return text }
        let kept = text.prefix(resultLimit)
        return kept + "\n… (output shortened in AgentX; \(text.count - kept.count) more characters are in the session file)"
    }

    static func tag(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(name)>"), let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
