import Foundation

/// What the Library holds: files from folders you chose, Apple Notes, and
/// past conversations with Claude (AgentX's and Claude Code's).
public enum LibraryKind: String, CaseIterable, Sendable, Codable {
    case file, note, conversation

    public var label: String {
        switch self {
        case .file: "Files"
        case .note: "Notes"
        case .conversation: "Conversations"
        }
    }

    public var symbol: String {
        switch self {
        case .file: "doc.text"
        case .note: "note.text"
        case .conversation: "bubble.left.and.bubble.right"
        }
    }
}

/// One passage the Library found, with where it came from.
public struct LibraryHit: Identifiable, Sendable, Equatable {
    /// The passage's id in the index.
    public var id: Int64
    public var kind: LibraryKind
    /// A file path, `note:<id>` or `conversation:<session id>`.
    public var ref: String
    public var title: String
    /// The folder, the note's folder, or the conversation's project.
    public var detail: String?
    public var modified: Date
    public var text: String
    /// Where in the source ("page 3", a heading, a date).
    public var locator: String?
    /// Higher is better (reciprocal-rank fusion of the rankings).
    public var score: Double
    /// How many of the question's words the passage contains.
    public var keywordHits: Int
}

/// Words, stems and the full-text query, shared by the index, the launcher's
/// check and the tests.
enum LibraryText {
    /// Words that say nothing about what you're looking for.
    static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "then", "so", "of", "in", "on", "at", "to", "for", "from", "with",
        "by", "about", "as", "into", "over", "after", "before", "under", "up", "down", "out", "off", "than", "too", "very",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "done", "have", "has", "had",
        "can", "could", "should", "would", "will", "shall", "may", "might", "must",
        "i", "me", "my", "mine", "we", "us", "our", "ours", "you", "your", "yours", "he", "him", "his", "she", "her",
        "it", "its", "they", "them", "their", "this", "that", "these", "those", "there", "here",
        "what", "when", "where", "which", "who", "whom", "whose", "why", "how", "whats", "whens", "wheres", "hows",
        "any", "some", "all", "each", "every", "no", "not", "only", "own", "same", "such", "more", "most", "other",
        "say", "says", "said", "tell", "told", "know", "find", "show", "give", "get", "got", "let", "please",
        "just", "also", "again", "ever", "still", "yet", "one", "thing", "things", "something", "anything",
        "s", "t", "d", "ll", "m", "re", "ve", "im", "dont", "didnt", "doesnt", "cant", "wont", "isnt",
    ]

    /// Lowercased, accent-free words (letters and digits), in order.
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The words that carry meaning, each once, in order.
    static func contentWords(_ text: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for word in words(text) where !stopwords.contains(word) && (word.count >= 2 || word.first?.isNumber == true) {
            if seen.insert(word).inserted { out.append(word) }
        }
        return out
    }

    /// A rough English stem ("pets" → "pet", "keeping" → "keep"), enough to
    /// count which words of a question a passage contains.
    static func stem(_ word: String) -> String {
        var w = word
        if w.count > 4, w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 4, w.hasSuffix("sses") { return String(w.dropLast(2)) }
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss"), !w.hasSuffix("us"), !w.hasSuffix("is") {
            w.removeLast()
            return w
        }
        for suffix in ["ing", "ed"] where w.count > suffix.count + 3 && w.hasSuffix(suffix) {
            w = String(w.dropLast(suffix.count))
            // "running" → "run", but "calling" stays "call".
            if w.count > 3, let last = w.last, w.dropLast().last == last, !"ls".contains(last) { w.removeLast() }
            return w
        }
        return w
    }

    /// The full-text query for what you typed: each content word quoted (so
    /// nothing you type is read as query syntax), any of them may match.
    static func ftsQuery(_ text: String, limit: Int = 12) -> String? {
        let words = contentWords(text).prefix(limit)
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"" }.joined(separator: " OR ")
    }

    /// How many of the question's content words appear in `text`.
    static func keywordHits(_ query: String, in text: String) -> Int {
        let wanted = Set(contentWords(query).map(root))
        guard !wanted.isEmpty else { return 0 }
        let have = Set(words(text).map(root))
        return wanted.intersection(have).count
    }

    /// A word's first five letters after stemming, so "insured" matches
    /// "insurance" and "covers" matches "coverage" (close enough for counting).
    static func root(_ word: String) -> String { String(stem(word).prefix(5)) }
}
