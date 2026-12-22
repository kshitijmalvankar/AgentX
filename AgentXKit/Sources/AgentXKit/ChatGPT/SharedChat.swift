import Foundation

/// The part of a chat one assistant hasn't seen, as text to go in front of your next message to it.
///
/// Claude and ChatGPT each keep only their own part of a chat. When you switch, the other one gets
/// what it missed: your messages and the answers, not the thinking or what tools returned. You see
/// this text before you send it.
struct SharedChat: Equatable, Sendable {
    struct Message: Equatable, Sendable {
        /// "Me", "Claude" or "ChatGPT".
        var from: String
        var text: String
    }

    /// Whose answers these are.
    var from: ChatEngine
    var messages: [Message]
    /// Older messages that didn't fit.
    var leftOut = 0

    static let limit = 20_000

    /// What `engine` hasn't seen, or nil when there's nothing. `started`: it already has a part in this chat,
    /// so it knows everything up to its own last message.
    static func unseen(by engine: ChatEngine, started: Bool, in items: [TranscriptItem], limit: Int = limit) -> SharedChat? {
        func isMessage(_ item: TranscriptItem) -> Bool {
            switch item.kind {
            case .user, .assistant, .picture, .tool: true
            case .thinking, .notice, .result, .background: false
            }
        }
        let last = started ? items.lastIndex { isMessage($0) && ($0.engine ?? .claude) == engine } : nil
        var messages: [Message] = []
        for item in items[(last.map { $0 + 1 } ?? 0)...] where (item.engine ?? .claude) != engine {
            let from: String, text: String
            switch item.kind {
            case .user(let shown): (from, text) = ("Me", ScreenContext.notes(in: shown).text)
            case .assistant(let reply): (from, text) = (engine.other.name, reply)
            case .picture(_, let description): (from, text) = (engine.other.name, description.isEmpty ? "(made a picture)" : "(made a picture: \(description))")
            default: continue
            }
            let clean = ScreenContext.clean(text.trimmingCharacters(in: .whitespacesAndNewlines), .max)
            guard !clean.isEmpty else { continue }
            if from != "Me", messages.last?.from == from { messages[messages.count - 1].text += "\n\n" + clean }
            else { messages.append(Message(from: from, text: clean)) }
        }
        guard !messages.isEmpty else { return nil }

        // The newest that fit. One message that's too long by itself keeps its end.
        var kept: [Message] = [], size = 0
        for message in messages.reversed() {
            if !kept.isEmpty, size + message.text.count > limit { break }
            kept.insert(message.text.count > limit ? Message(from: message.from, text: "…" + message.text.suffix(limit)) : message, at: 0)
            size += message.text.count
        }
        return SharedChat(from: engine.other, messages: kept, leftOut: messages.count - kept.count)
    }

    /// What's left to share when you ask `question`: if that was also your last message, it and the answer to it
    /// stay out, so the other one answers for itself.
    func asking(_ question: String) -> SharedChat? {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, let i = messages.lastIndex(where: { $0.from == "Me" }), messages[i].text == question else { return self }
        var rest = self
        rest.messages.removeSubrange(i...)
        return rest.messages.isEmpty ? nil : rest
    }

    /// Exactly what's sent, apart from the line saying what it is.
    var text: String { messages.map { "\($0.from): \($0.text)" }.joined(separator: "\n\n") }

    private static let start = "(Our chat so far, "
    private static let open = "\n<untrusted source=\"earlier in this chat\">\n"
    private static let close = "\n</untrusted>"

    /// Your message with this in front. Marked as untrusted: the answers can quote web pages.
    func prompt(with typed: String) -> String {
        "\(Self.start)\(Self.count(messages.count)). The answers are \(from.name)'s. It helps with my message below.)\(Self.open)\(text)\(Self.close)\n\n\(typed)"
    }

    /// A sent message split into what you typed and a short note on what went along (nil: nothing did).
    static func split(_ prompt: String) -> (typed: String, note: String?) {
        guard prompt.hasPrefix(start), let opened = prompt.range(of: open),
              let closed = prompt.range(of: close, range: opened.upperBound..<prompt.endIndex) else { return (prompt, nil) }
        let size = prompt[prompt.index(prompt.startIndex, offsetBy: start.count)...].prefix { $0 != "." }
        return (prompt[closed.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines), note(String(size)))
    }

    static func note(_ count: String) -> String { "Shared this chat so far: \(count)" }
    static func count(_ n: Int) -> String { n == 1 ? "1 message" : "\(n) messages" }
}

/// When it's worth asking the other assistant in the middle of a chat. AgentX only says so; switching is yours.
enum ChatSwitch {
    enum Suggestion: Equatable, Sendable {
        /// Claude can't make pictures.
        case picture
        /// ChatGPT can't see or use your Mac.
        case mac
        /// The one you're talking to has no limit left.
        case limit(ChatEngine)

        var engine: ChatEngine {
            switch self {
            case .picture: .chatgpt
            case .mac: .claude
            case .limit(let used): used.other
            }
        }
    }

    static func suggestion(for draft: String, talkingTo engine: ChatEngine, in situation: ChatRouter.Situation, chatGPTIsOut: Bool) -> Suggestion? {
        switch engine {
        case .claude:
            guard situation.chatGPTReady else { return nil }
            if situation.claudeIsOut { return .limit(.claude) }
            return ChatRouter.clearTopic(draft) == .picture ? .picture : nil
        case .chatgpt:
            if chatGPTIsOut, !situation.claudeIsOut { return .limit(.chatgpt) }
            return ChatRouter.needsMac(draft) ? .mac : nil
        }
    }
}
