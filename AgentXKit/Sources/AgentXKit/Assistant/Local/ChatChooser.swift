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
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let warmUp: @MainActor () -> Void
    @ObservationIgnored let sort: @MainActor (String) async -> ChatRouter.Topic?

    init(pause: Duration = .milliseconds(300), warmUp: @escaping @MainActor () -> Void = { ChatRouter.warmUp() },
         sort: @escaping @MainActor (String) async -> ChatRouter.Topic? = { await ChatRouter.topic(of: $0) }) {
        self.pause = pause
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
        guard !text.isEmpty else { return settle(nil) }
        if let clear = ChatRouter.clearTopic(text) { return settle(clear) }
        // With ChatGPT out of the picture there's nothing to choose.
        guard situation.isOn, situation.chatGPTReady else { return settle(nil) }
        if work == nil { warmUp() }
        work = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let topic = await sort(text)
            guard !Task.isCancelled else { return }
            settle(topic)
        }
    }

    /// Who gets `text`, or nil when that has to be worked out first. It's ChatGPT only if you picked it, or if it was
    /// on screen for exactly this text: what you typed since the last look could be personal.
    func engine(for text: String, in situation: ChatRouter.Situation) -> ChatEngine? {
        let engine = choice(in: situation).engine
        return pick != nil || engine == .claude || sortedText == Self.clean(text) ? engine : nil
    }

    private static func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
