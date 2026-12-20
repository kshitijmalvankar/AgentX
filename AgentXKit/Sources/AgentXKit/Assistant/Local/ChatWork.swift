import Foundation
import FoundationModels

/// How much work a new chat's question takes, and what it's about. Both are worked out on this Mac by Apple's
/// model, only for general questions: anything about you or your Mac gets your usual model.
enum ChatWork {
    @Generable
    enum Amount: String, CaseIterable, Codable, Sendable {
        case quick, normal, hard
    }

    /// What AgentX keeps your preferences by.
    @Generable
    enum Subject: String, CaseIterable, Codable, Sendable {
        case cooking, language, science, history, home, code, writing, travel, entertainment, other

        /// In a sentence: "for cooking".
        var name: String {
            switch self {
            case .language: "languages"
            case .home: "things at home"
            case .entertainment: "films, music and sport"
            case .other: "other things"
            default: rawValue
            }
        }
    }

    @Generable(description: "How much work a message takes to answer.")
    struct AmountOutput {
        @Guide(description: "How much work a good answer takes.")
        var work: Amount
    }

    @Generable(description: "What a message is about.")
    struct SubjectOutput {
        @Guide(description: "The subject that fits best.")
        var subject: Subject
    }

    static let amountInstructions = """
        You judge how much work it takes to answer a message well. Never answer it.
        quick: one fact, word or line.
        normal: a short explanation, recipe, list or piece of text.
        hard: long or detailed work, several parts to plan or weigh up, or careful reasoning where mistakes are easy.
        Message: what is the capital of Peru? → quick
        Message: how does a fridge work? → normal
        Message: a toast for a wedding → normal
        Message: design a database for a hospital → hard
        Message: a five day plan for repainting a house → hard
        """

    static let subjectInstructions = """
        You sort a message by subject. Never answer it.
        cooking: food and recipes. language: words, meanings, translation, learning languages. science: nature, the body, space, physics. history: past events, people, art. home: cleaning, repairs, garden. code: programming and computers. writing: asks for a piece of text. travel: places, trips, transport. entertainment: films, music, games, sport. other: none of these.
        Message: what is the capital of Peru? → travel
        Message: how does a fridge work? → science
        Message: a toast for a wedding → writing
        Message: design a database for a hospital → code
        Message: what is a pension? → other
        """

    @MainActor
    static func amount(of text: String) async -> Amount? {
        await ask(text, amountInstructions, AmountOutput.self)?.work
    }

    @MainActor
    static func subject(of text: String) async -> Subject? {
        await ask(text, subjectInstructions, SubjectOutput.self)?.subject
    }

    @MainActor
    private static func ask<T: Generable & Sendable>(_ text: String, _ instructions: String, _ type: T.Type) async -> T? {
        guard text.count <= 600, LocalCommands.shared.isAvailable else { return nil }
        return try? await LanguageModelSession(instructions: instructions)
            .respond(to: "Message: \(text)", generating: type, options: GenerationOptions(temperature: 0)).content
    }
}

/// Everything worked out about a question before it's sent.
struct SortedQuestion: Equatable, Sendable {
    /// nil: not sure (then it's Claude's, with your usual model).
    var topic: ChatRouter.Topic?
    var work: ChatWork.Amount?
    var subject: ChatWork.Subject?

    /// A general question, so there's a model to match and something to learn. Never about you.
    var isGeneral: Bool { topic == .everyday || topic == .careful }

    /// `withSubject`: only needed once AgentX has learned something.
    @MainActor
    static func sort(_ text: String, withSubject: Bool) async -> SortedQuestion {
        var sorted = SortedQuestion(topic: await ChatRouter.topic(of: text))
        guard sorted.isGeneral else { return sorted }
        sorted.work = await ChatWork.amount(of: text)
        if withSubject, !Task.isCancelled { sorted.subject = await ChatWork.subject(of: text) }
        return sorted
    }
}

/// How strong a model a chat starts with.
enum ChatLevel: Int, Comparable, Sendable {
    /// A smaller, faster model that uses less of the plan.
    case light
    /// The one you always get.
    case usual
    /// A big model that thinks longer.
    case strong

    static func < (a: ChatLevel, b: ChatLevel) -> Bool { a.rawValue < b.rawValue }

    /// `shift`: one step up or down, from what you changed before.
    static func matching(_ question: SortedQuestion, shift: Int = 0) -> ChatLevel {
        guard question.isGeneral, let work = question.work else { return .usual }
        let level: ChatLevel = switch work {
        case .quick: .light
        case .normal: .usual
        case .hard: .strong
        }
        return ChatLevel(rawValue: min(max(level.rawValue + shift, 0), 2)) ?? level
    }

    struct Setup: Equatable, Sendable {
        /// nil: the default.
        var model: String?
        var effort: EffortOption?
        /// "Haiku 5.5" or "Opus 5.5, high effort"; nil when it's simply your usual one.
        var label: String?
    }

    /// The model and effort for this level among the ones your plan has.
    func setup(_ engine: ChatEngine, models: [ModelInfo]) -> Setup {
        let usual = models.first { $0.value == "default" }
        func has(_ effort: EffortOption, _ model: ModelInfo?) -> Bool { model?.supportedEffortLevels?.contains(effort.rawValue) == true }
        guard engine == .claude else {
            // ChatGPT's plan picks the model; a hard question gets more thinking.
            return self == .strong && has(.high, models.first) ? Setup(effort: .high, label: "high effort") : Setup()
        }
        let usualRank = usual?.rank ?? ModelInfo.unknownRank
        switch self {
        case .usual:
            return Setup()
        case .light:
            guard let small = models.first(where: { $0.value == "haiku" }), small.rank < usualRank else { return Setup() }
            return Setup(model: small.value, label: small.displayName)
        case .strong:
            guard let opus = models.first(where: { $0.value == "opus" }) else { return Setup() }
            // Your own default is at least as big: keep it, and only think longer.
            let model = usualRank >= opus.rank ? usual ?? opus : opus
            let name = models.first { $0.value != "default" && $0.resolvedModel == model.resolvedModel }?.displayName ?? opus.displayName
            let effort: EffortOption? = has(.high, model) ? .high : nil
            guard model.value != "default" || effort != nil else { return Setup() }
            return Setup(model: model.value == "default" ? nil : model.value, effort: effort, label: name + (effort == nil ? "" : ", high effort"))
        }
    }
}

extension ModelInfo {
    static let unknownRank = 2
    /// From small to big, by family.
    var rank: Int { Self.rank(resolvedModel ?? value) }
    static func rank(_ id: String) -> Int {
        let families = ["haiku", "sonnet", "opus", "fable"]
        return families.firstIndex { id.lowercased().contains($0) } ?? unknownRank
    }
}
