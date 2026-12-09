import Foundation
import NaturalLanguage

/// Splits text into passages small enough for the on-device model to read
/// whole (Apple's text model reads at most 256 tokens, about 900 characters
/// of English). Passages break at paragraphs, then sentences, and each new
/// passage starts with the last sentence of the one before, so an answer
/// that straddles the break is still found.
enum Chunker {
    /// A part of a source: a PDF page, a whole note, a day of a conversation.
    struct Section: Sendable, Equatable {
        var text: String
        /// "page 3", a date… (headings inside Markdown are added on top).
        var locator: String?
    }

    struct Piece: Sendable, Equatable {
        var text: String
        var locator: String?
    }

    static let limit = 900
    /// The overlap carried into the next passage, at most.
    static let carryLimit = 200
    /// Shorter passages say too little to be worth finding.
    static let minimum = 12

    static func pieces(_ sections: [Section], markdown: Bool = false, limit: Int = limit) -> [Piece] {
        var out: [Piece] = []
        for section in sections {
            // Markdown headings above this point, outermost first ("Lisbon trip", "Hotel").
            var headings: [(level: Int, text: String)] = []
            var current = "", currentLocator: String?, hasBody = false

            func flush() {
                let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
                // A heading with nothing under it isn't a passage (it's carried into the next one).
                if text.count >= minimum, hasBody { out.append(Piece(text: text, locator: currentLocator)) }
                current = ""
                hasBody = false
            }

            for paragraph in paragraphs(section.text, markdown: markdown) {
                var unitText = paragraph, isHeading = false
                if markdown, let h = headingText(paragraph) {
                    // A heading starts a new passage, which begins with the headings it sits under
                    // ("Lisbon trip › Hotel"), so it's found by them; the nearest one names it.
                    flush()
                    let level = paragraph.prefix { $0 == "#" }.count
                    headings.removeAll { $0.level >= level }
                    headings.append((level, h))
                    unitText = headings.map(\.text).joined(separator: " › ")
                    isHeading = true
                }
                let locator = [section.locator, markdown ? headings.last?.text : nil].compactMap { $0 }.joined(separator: " · ")
                let units = unitText.count <= limit ? [unitText] : sentences(unitText, limit: limit - carryLimit)
                for (i, unit) in units.enumerated() {
                    if current.isEmpty { currentLocator = locator.isEmpty ? nil : locator }
                    if !current.isEmpty, current.count + unit.count + 1 > limit {
                        let carry = lastSentence(of: current)
                        flush()
                        currentLocator = locator.isEmpty ? nil : locator
                        if let carry, carry.count + unit.count + 1 <= limit { current = carry }
                    }
                    if !current.isEmpty { current += i == 0 ? "\n" : " " }
                    current += unit
                    if !isHeading { hasBody = true }
                }
            }
            flush()
        }
        return out
    }

    /// Paragraphs: blocks between blank lines. Outside Markdown, line breaks
    /// inside a block are just wrapping (PDFs break every line).
    static func paragraphs(_ text: String, markdown: Bool) -> [String] {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if markdown {
            // A heading line is its own paragraph even without a blank line after it.
            text = text.replacingOccurrences(of: #"(?m)^(#{1,6} .+)$"#, with: "\n$1\n", options: .regularExpression)
        }
        return text.components(separatedBy: "\n")
            .split { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { lines in
                let joined = markdown ? lines.joined(separator: "\n") : lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                return joined.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }

    static func headingText(_ paragraph: String) -> String? {
        guard paragraph.hasPrefix("#"), !paragraph.contains("\n") else { return nil }
        let text = paragraph.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        guard paragraph.count - text.count <= 7, !text.isEmpty else { return nil }
        return String(text.prefix(80))
    }

    /// Sentences, each at most `limit` characters (longer ones are cut between words).
    static func sentences(_ text: String, limit: Int) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var out: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if sentence.count <= limit {
                if !sentence.isEmpty { out.append(sentence) }
            } else {
                out += hardSplit(sentence, limit: limit)
            }
            return true
        }
        return out
    }

    static func hardSplit(_ text: String, limit: Int) -> [String] {
        var out: [String] = [], current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            if !current.isEmpty, current.count + word.count + 1 > limit {
                out.append(current)
                current = ""
            }
            if word.count > limit {
                // One very long "word" (a URL, base64): cut it.
                var rest = Substring(word)
                while rest.count > limit { out.append(String(rest.prefix(limit))); rest = rest.dropFirst(limit) }
                current = String(rest)
                continue
            }
            current += current.isEmpty ? String(word) : " " + word
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// The passage's last sentence, if it's short enough to carry over.
    static func lastSentence(of text: String) -> String? {
        let tail = String(text.suffix(carryLimit * 2))
        guard let last = sentences(tail, limit: .max).last, last.count <= carryLimit, last.count < text.count else { return nil }
        return last
    }
}
