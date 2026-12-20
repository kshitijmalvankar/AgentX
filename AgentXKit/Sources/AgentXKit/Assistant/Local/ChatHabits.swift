import Foundation
import Observation

/// What AgentX has learned from the choices you changed: who you'd rather ask about cooking, or that its model
/// for code is usually too small.
///
/// It keeps one small count per subject, never a question. Two changes the same way are enough to learn
/// something, and changing it back unlearns it just as fast. It only ever counts general questions, so
/// it can't learn to send anything personal to ChatGPT.
@MainActor
@Observable
final class ChatHabits {
    struct Counts: Codable, Equatable {
        /// Above zero you picked ChatGPT, below zero Claude.
        var engine = 0
        /// Above zero you went for a stronger model, below zero a lighter one.
        var level = 0
    }

    private(set) var counts: [ChatWork.Subject: Counts] = [:]

    static let enough = 2
    /// So that an old habit can be changed quickly too.
    static let most = 3

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let defaults: UserDefaults

    init(directory: URL = AppChannel.current.dataDirectory, defaults: UserDefaults = .standard) {
        file = directory.appendingPathComponent("chat-habits.json")
        self.defaults = defaults
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Counts].self, from: data) else { return }
        for (name, count) in saved { ChatWork.Subject(rawValue: name).map { counts[$0] = count } }
    }

    private var isOn: Bool { ChatChoiceSettings.learns(defaults) }
    /// There's something to look up, so a question's subject matters.
    var hasLearned: Bool { isOn && counts.values.contains { abs($0.engine) >= Self.enough || abs($0.level) >= Self.enough } }

    /// Who you'd rather ask about this, or nil.
    func engine(for subject: ChatWork.Subject?) -> ChatEngine? {
        guard isOn, let subject, let count = counts[subject]?.engine, abs(count) >= Self.enough else { return nil }
        return count > 0 ? .chatgpt : .claude
    }

    /// One step stronger (1) or lighter (-1) than the question alone would get.
    func shift(for subject: ChatWork.Subject?) -> Int {
        guard isOn, let subject, let count = counts[subject]?.level, abs(count) >= Self.enough else { return 0 }
        return count.signum()
    }

    /// You asked the other one than AgentX chose.
    func picked(_ engine: ChatEngine, for subject: ChatWork.Subject) {
        add(subject) { $0.engine = Self.step($0.engine, engine == .chatgpt) }
    }

    /// You changed to a stronger or lighter model than AgentX chose.
    func wanted(stronger: Bool, for subject: ChatWork.Subject) {
        add(subject) { $0.level = Self.step($0.level, stronger) }
    }

    private static func step(_ count: Int, _ up: Bool) -> Int { min(max(count + (up ? 1 : -1), -most), most) }

    private func add(_ subject: ChatWork.Subject, _ change: (inout Counts) -> Void) {
        // "Other" is too mixed to say anything about the next question.
        guard isOn, subject != .other else { return }
        change(&counts[subject, default: Counts()])
        if counts[subject] == Counts() { counts[subject] = nil }
        save()
    }

    func forget(_ subject: ChatWork.Subject) {
        counts[subject] = nil
        save()
    }

    func forgetAll() {
        counts = [:]
        save()
    }

    /// In words, for Settings: "Cooking: ChatGPT".
    var learned: [(subject: ChatWork.Subject, what: String)] {
        ChatWork.Subject.allCases.compactMap { subject in
            guard let count = counts[subject] else { return nil }
            var parts: [String] = []
            if abs(count.engine) >= Self.enough { parts.append(count.engine > 0 ? ChatEngine.chatgpt.name : ChatEngine.claude.name) }
            if abs(count.level) >= Self.enough { parts.append(count.level > 0 ? "a stronger model" : "a lighter model") }
            return parts.isEmpty ? nil : (subject, parts.joined(separator: ", "))
        }
    }

    private func save() {
        let named = Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(named) { try? SecureFile.write(data, to: file) }
    }
}
