import Foundation
import Observation

/// Settings → Assistant → Claude or ChatGPT.
enum ChatChoiceSettings {
    static let onKey = "chatChooses", everydayKey = "chatEveryday", limitKey = "chatEverydayLimit", fallbackKey = "chatFallsBack"
    static let defaultLimit = 0.8

    /// Who gets everyday questions. ChatGPT also steps in when Claude's limit is used up, whatever this says.
    enum Everyday: String, CaseIterable, Identifiable {
        case claudeFirst, chatgpt, claude
        var id: String { rawValue }
        var label: String {
            switch self {
            case .claudeFirst: "Claude, then ChatGPT"
            case .chatgpt: "ChatGPT"
            case .claude: "Claude"
            }
        }
    }

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: onKey) as? Bool ?? true }

    /// ChatGPT answers when Claude's limit runs out in the middle of a chat.
    static func fallsBack(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: fallbackKey) as? Bool ?? true }

    static func everydayLimit(_ defaults: UserDefaults = .standard) -> Double {
        switch defaults.string(forKey: everydayKey).flatMap(Everyday.init) ?? .claudeFirst {
        case .claudeFirst: defaults.object(forKey: limitKey) as? Double ?? defaultLimit
        case .chatgpt: 0
        case .claude: .infinity
        }
    }
}

extension ChatRouter.Situation {
    /// How things stand now: your settings, and both plans' limits.
    static func now(claude: PlanUsage?, chatGPTReady: Bool, defaults: UserDefaults = .standard, at date: Date = Date()) -> Self {
        // A limit that has reset since it was last read is empty again.
        func used(_ window: UsageWindow?) -> Double? {
            guard let window else { return nil }
            return window.resetsAt.map { $0 <= date } == true ? 0 : window.fraction
        }
        let session = used(claude?.session)
        return Self(isOn: ChatChoiceSettings.isOn(defaults), chatGPTReady: chatGPTReady, claudeUsed: session,
                    claudeIsOut: (session ?? 0) >= 1 || (used(claude?.weekly) ?? 0) >= 1,
                    everydayLimit: ChatChoiceSettings.everydayLimit(defaults))
    }
}

/// Works out who answers while you type, and keeps to what you pick.
@MainActor
@Observable
final class ChatChooser {
    /// What you picked yourself. It holds until the message is sent.
    var pick: ChatEngine?
    private(set) var topic: ChatRouter.Topic?

    /// The text `topic` is for.
    @ObservationIgnored private var sortedText = ""
    /// Waits for a pause in your typing, then looks.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The look that's under way.
    @ObservationIgnored private var look: (text: String, task: Task<ChatRouter.Topic?, Never>)?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let warmUp: @MainActor () -> Void
    @ObservationIgnored private let sort: @MainActor (String) async -> ChatRouter.Topic?

    /// `patience`: how long a message waits for Apple's model. After that it's not sure, so it's Claude's.
    init(pause: Duration = .milliseconds(300), patience: Duration = .seconds(6),
         warmUp: @escaping @MainActor () -> Void = { ChatRouter.warmUp() },
         sort: @escaping @MainActor (String) async -> ChatRouter.Topic? = { await ChatRouter.topic(of: $0) }) {
        self.pause = pause
        self.patience = patience
        self.warmUp = warmUp
        self.sort = sort
    }

    func choice(in situation: ChatRouter.Situation) -> ChatRouter.Choice {
        if let pick { return .init(engine: pick, reason: .yours) }
        return ChatRouter.choose(topic, in: situation)
    }

    /// Clear words settle it at once. Otherwise Apple's model looks when you pause, and until
    /// then the last choice stays on screen, so it doesn't flicker as you type.
    func textChanged(_ text: String, in situation: ChatRouter.Situation) {
        work?.cancel()
        let text = Self.clean(text)
        func settle(_ topic: ChatRouter.Topic?) {
            self.topic = topic
            sortedText = text
        }
        guard !text.isEmpty else { return settle(nil) }   // you sent it, or start over
        if let look, look.text != text {
            look.task.cancel()
            self.look = nil
        }
        if let clear = ChatRouter.clearTopic(text) { return settle(clear) }
        guard needsSorting(in: situation) else { return settle(nil) }
        if work == nil { warmUp() }
        work = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let topic = await topic(of: text)
            guard !Task.isCancelled else { return }
            settle(topic)
        }
    }

    /// Who gets `text`, sorted to the end first: pressing Return quickly doesn't make it Claude's, and
    /// nothing goes to ChatGPT that wasn't looked at as it was sent.
    func engine(for text: String, in situation: ChatRouter.Situation) async -> ChatEngine {
        if let pick { return pick }
        let text = Self.clean(text)
        guard needsSorting(in: situation) else { return .claude }
        return ChatRouter.choose(sortedText == text ? topic : await topic(of: text), in: situation).engine
    }

    /// With ChatGPT out of the picture there's nothing to choose.
    private func needsSorting(in situation: ChatRouter.Situation) -> Bool { situation.isOn && situation.chatGPTReady }

    /// Looks once, however many ask.
    private func topic(of text: String) async -> ChatRouter.Topic? {
        if let look, look.text == text { return await look.task.value }
        let task = Task { await sort(text) }
        look = (text, task)
        let limit = Task {
            try? await Task.sleep(for: patience)
            task.cancel()
        }
        defer { limit.cancel() }
        return await task.value
    }

    private static func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
