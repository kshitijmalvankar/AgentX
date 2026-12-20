import Foundation
import Observation

/// Settings → Assistant → Claude or ChatGPT.
enum ChatChoiceSettings {
    static let onKey = "chatChooses", everydayKey = "chatEveryday", limitKey = "chatEverydayLimit", fallbackKey = "chatFallsBack", modelKey = "chatMatchesModel", learnKey = "chatLearns"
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

    /// A smaller model for quick questions, more thinking for hard ones.
    static func matchesModel(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: modelKey) as? Bool ?? true }

    /// AgentX remembers which of its choices you change.
    static func learns(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: learnKey) as? Bool ?? true }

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
                    everydayLimit: ChatChoiceSettings.everydayLimit(defaults), matchesModel: ChatChoiceSettings.matchesModel(defaults))
    }
}

/// Who answers a new chat, and how strong a model it starts with.
struct ChatPlan: Equatable, Sendable {
    var question: SortedQuestion
    var choice: ChatRouter.Choice
    var level: ChatLevel
    var engine: ChatEngine { choice.engine }

    /// Who it would have been without your pick.
    var suggested: ChatEngine

    @MainActor
    init(_ question: SortedQuestion, pick: ChatEngine? = nil, habits: ChatHabits? = nil, in situation: ChatRouter.Situation) {
        self.question = question
        let learned = habits?.engine(for: question.subject).flatMap { engine in question.subject.map { (engine, $0) } }
        let own = ChatRouter.choose(question.topic, learned: learned, in: situation)
        suggested = own.engine
        choice = pick.map { .init(engine: $0, reason: .yours) } ?? own
        level = situation.isOn && situation.matchesModel ? .matching(question, shift: habits?.shift(for: question.subject) ?? 0) : .usual
    }

    /// The few words next to the switch: "Saves Claude's limit", "Quick question: Haiku 5.5".
    func why(_ setup: ChatLevel.Setup) -> String? {
        let model = setup.label.map { label in
            // After learning, the level isn't only about how hard the question is.
            let reason = question.work == .quick && level == .light ? "quick question: " : question.work == .hard && level == .strong ? "hard question: " : ""
            return choice.why == nil ? reason + label : label
        }
        let parts = [choice.why, model].compactMap { $0 }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: " · ")
    }
}

/// Works out who answers while you type, and keeps to what you pick.
@MainActor
@Observable
final class ChatChooser {
    /// What you picked yourself. It holds until the message is sent.
    private(set) var pick: ChatEngine?
    /// The pick was a click on the switch, so it says something about what you like.
    private(set) var isYourClick = false
    /// What you changed before. Its subjects are only looked up once there's something in it.
    @ObservationIgnored var habits: ChatHabits?
    /// What's known about the question so far.
    private(set) var question = SortedQuestion()

    /// The text `question` is for.
    @ObservationIgnored private var sortedText = ""
    /// Waits for a pause in your typing, then looks.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The look that's under way.
    @ObservationIgnored private var look: (text: String, task: Task<SortedQuestion, Never>)?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let warmUp: @MainActor () -> Void
    @ObservationIgnored private let sort: @MainActor (String, _ withSubject: Bool) async -> SortedQuestion

    /// `patience`: how long a message waits for Apple's model. After that it's not sure, so it's Claude's.
    init(pause: Duration = .milliseconds(300), patience: Duration = .seconds(6),
         warmUp: @escaping @MainActor () -> Void = { ChatRouter.warmUp() },
         sort: @escaping @MainActor (String, _ withSubject: Bool) async -> SortedQuestion = { await SortedQuestion.sort($0, withSubject: $1) }) {
        self.pause = pause
        self.patience = patience
        self.warmUp = warmUp
        self.sort = sort
    }

    func plan(in situation: ChatRouter.Situation) -> ChatPlan { ChatPlan(question, pick: pick, habits: habits, in: situation) }

    /// nil: let AgentX choose again.
    func pick(_ engine: ChatEngine?, byClick: Bool = true) {
        pick = engine
        isYourClick = engine != nil && byClick
    }

    /// Clear words settle it at once. Otherwise Apple's model looks when you pause, and until
    /// then the last choice stays on screen, so it doesn't flicker as you type.
    func textChanged(_ text: String, in situation: ChatRouter.Situation) {
        work?.cancel()
        let text = Self.clean(text)
        func settle(_ question: SortedQuestion) {
            self.question = question
            sortedText = text
        }
        guard !text.isEmpty else { return settle(.init()) }   // you sent it, or start over
        if let look, look.text != text {
            look.task.cancel()
            self.look = nil
        }
        if let clear = ChatRouter.clearTopic(text) { return settle(.init(topic: clear)) }
        guard needsSorting(in: situation) else { return settle(.init()) }
        if work == nil { warmUp() }
        work = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let question = await sorted(text)
            guard !Task.isCancelled else { return }
            settle(question)
        }
    }

    /// Who gets `text` and with what, sorted to the end first: pressing Return quickly doesn't make it Claude's,
    /// and nothing goes to ChatGPT that wasn't looked at as it was sent.
    func plan(for text: String, in situation: ChatRouter.Situation) async -> ChatPlan {
        let text = Self.clean(text), pick = pick
        let question = sortedText == text ? question : needsSorting(in: situation) ? await sorted(text) : .init()
        return ChatPlan(question, pick: pick, habits: habits, in: situation)
    }

    /// With ChatGPT out of the picture and one model for everything, there's nothing to choose.
    private func needsSorting(in situation: ChatRouter.Situation) -> Bool {
        situation.isOn && (situation.chatGPTReady || situation.matchesModel)
    }

    /// Looks once, however many ask.
    private func sorted(_ text: String) async -> SortedQuestion {
        if let look, look.text == text { return await look.task.value }
        let task = Task { await sort(text, habits?.hasLearned == true) }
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
