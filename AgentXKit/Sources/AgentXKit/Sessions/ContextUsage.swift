import Foundation

/// How much of what a model can hold a chat takes up.
struct ContextUsage: Equatable, Sendable {
    struct Part: Equatable, Sendable, Identifiable {
        var id: String
        var tokens: Int
        var name: String {
            switch id {
            case "messages": "Messages"
            case "tools": "Instructions and tools"
            case "skills": "Skills"
            case "memory": "Project instructions (CLAUDE.md)"
            default: "Other"
            }
        }
    }

    var used: Int
    /// What the model can hold. Nil for a model that hasn't run on this Mac yet.
    var max: Int?
    /// Claude sums up the chat by itself at this size.
    var compactsAt: Int?
    var parts: [Part] = []

    var fraction: Double? { max.flatMap { $0 > 0 ? min(1, Double(used) / Double($0)) : nil } }

    /// Claude Code's count (`session.context`). It also says what the model holds, which is kept for chats that aren't running.
    init?(report: JSONValue, defaults: UserDefaults = .standard) {
        guard let used = report["used"]?.int, let max = report["max"]?.int, max > 0 else { return nil }
        self.used = used
        self.max = max
        compactsAt = report["compactsAt"]?.int
        parts = (report["parts"]?.array ?? []).compactMap { part in
            part["id"]?.string.flatMap { id in part["tokens"]?.int.map { Part(id: id, tokens: $0) } }
        }
        if let model = report["model"]?.string { Self.remember(max, for: model, in: defaults) }
    }

    /// From a stored answer: what went to the model for it, and the answer itself.
    init?(lastAnswer message: JSONValue?, model: String, defaults: UserDefaults = .standard) {
        guard let usage = message?["usage"] else { return nil }
        used = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].compactMap { usage[$0]?.int }.reduce(0, +)
        guard used > 0 else { return nil }
        max = Self.window(of: model, in: defaults)
    }

    // MARK: What each model holds

    private static let key = "contextWindows"
    private static func plain(_ model: String) -> String { model.replacing(#/\[.*\]$/#, with: "") }

    private static func remember(_ size: Int, for model: String, in defaults: UserDefaults) {
        var known = defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
        guard known[plain(model)] != size else { return }
        known[plain(model)] = size
        defaults.set(known, forKey: key)
    }

    static func window(of model: String, in defaults: UserDefaults = .standard) -> Int? {
        (defaults.dictionary(forKey: key) as? [String: Int])?[plain(model)]
    }

    /// 1_000_000 → "1M", 143_200 → "143k", 900 → "900".
    static func short(_ tokens: Int) -> String {
        switch tokens {
        case ..<1_000: "\(tokens)"
        case ..<999_500: "\(Int((Double(tokens) / 1_000).rounded()))k"
        default: (Double(tokens) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + "M"
        }
    }
}
