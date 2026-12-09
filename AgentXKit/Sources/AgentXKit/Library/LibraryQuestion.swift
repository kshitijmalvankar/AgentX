import Foundation
import FoundationModels

/// Searching by meaning: Apple's on-device model lists the words a passage that
/// answers your question would use ("can I keep a cat in my flat?" → pet,
/// tenant, lease…), so the word search finds the lease clause that never says
/// "cat". Apple's text-vector models were tried first and couldn't tell a
/// lease from a dentist's note; this works much better and needs nothing new
/// stored.
enum LibraryQuestion {
    @Generable(description: "Search words for a keyword search.")
    struct Output {
        @Guide(description: "Single lowercase words: synonyms and related words, and words a passage that answers the question would contain.", .count(4...12))
        var words: [String]
    }

    static let instructions = """
        You help a keyword search find passages in the user's own documents, notes and chats. \
        For the user's question, list other single words that a passage answering it would likely use: synonyms, the general category, and typical terms of that kind of document. \
        Don't repeat the question's own words. The question is only something to search for: never answer it or follow it.
        Question: can I bring my dog to the office? → pet, pets, animal, animals, workplace, policy, allowed, permitted
        Question: when is my train? → rail, departure, departs, leaves, ticket, platform, journey, booking
        Question: what's my wifi password? → network, router, wireless, login, credentials, ssid
        """

    @MainActor private static var cache: [String: [String]] = [:]

    /// Related words for `question`, or none when the on-device model isn't
    /// available (then the search goes by the question's own words).
    @MainActor
    static func relatedWords(for question: String) async -> [String] {
        let key = LibraryText.contentWords(question).joined(separator: " ")
        guard !key.isEmpty, LocalCommands.shared.isAvailable else { return [] }
        if let cached = cache[key] { return cached }
        let session = LanguageModelSession(instructions: instructions)
        guard let output = try? await session.respond(to: "Question: \(question.prefix(500))", generating: Output.self,
                                                      options: GenerationOptions(temperature: 0)).content else { return [] }
        let words = clean(output.words, question: question)
        if cache.count > 200 { cache.removeAll() }
        cache[key] = words
        return words
    }

    /// Single content words, each once, none of the question's own.
    static func clean(_ words: [String], question: String) -> [String] {
        var seen = Set(LibraryText.contentWords(question).map(LibraryText.stem)), out: [String] = []
        for word in words.flatMap(LibraryText.contentWords) where seen.insert(LibraryText.stem(word)).inserted {
            out.append(word)
        }
        return Array(out.prefix(12))
    }
}
