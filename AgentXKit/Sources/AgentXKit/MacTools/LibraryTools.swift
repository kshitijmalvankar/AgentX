import Foundation

/// Claude's way into the Library (see LibraryStore): the passages that match,
/// not whole files. What comes back is the user's own documents, notes and
/// conversations, so it counts as untrusted: after a search, sending anything
/// out of the Mac asks first.
enum LibraryTools {
    static let kindNames: [String: LibraryKind] = ["files": .file, "notes": .note, "conversations": .conversation]

    static var all: [MacTool] {[
        MacTool("library_search", area: "Library", summary: "Search your Library", risk: .read,
                description: "Search the user's Library: an index on this Mac of the folders they chose, their Apple Notes and their past conversations with Claude. Returns the best passages with where they come from (file path and page or heading, note, or conversation and date), not whole files. It matches words in any form (pet finds pets) and finds passages with a similar meaning, best first; the closest ones come back even when nothing fits, so check that a passage is really about the question. Search again with other words, or words the answer would contain, if the first try misses. Use it to find what the user's own documents, notes or earlier conversations say, before reading whole files.",
                parameters: [
                    .init("query", .string, "Words to look for, e.g. \"lease pets animals tenant\"."),
                    .init("kinds", .stringList, "Only these: files, notes, conversations. Default: all.", required: false),
                    .init("limit", .integer, "Maximum passages (default 6, max 12).", required: false),
                ], untrustedSource: "your documents, notes and past conversations") { args in
            let query = try args.string("query")
            let kinds = Set(args.stringList("kinds").compactMap { kindNames[$0.lowercased()] })
            let limit = min(max(args.int("limit", default: 6), 1), 12)
            guard await MainActor.run(body: { LibraryStore.shared.isEnabled }) else {
                return "The Library is off. The user can turn it on in Settings → Library."
            }
            let hits = await LibraryStore.shared.search(query, kinds: kinds.isEmpty ? Set(LibraryKind.allCases) : kinds, limit: limit)
            return describe(hits, query: query)
        },
    ]}

    /// Numbered passages, each with where it's from.
    static func describe(_ hits: [LibraryHit], query: String) -> String {
        guard !hits.isEmpty else {
            return "Nothing in the Library matches “\(query)”. Try other words: synonyms, or words the answer would contain."
        }
        let passages = hits.enumerated().map { n, hit in "[\(n + 1)] \(source(of: hit))\n\(hit.text)" }
        return "\(hits.count) passage\(hits.count == 1 ? "" : "s") from the user's Library:\n\n" + passages.joined(separator: "\n\n")
    }

    static func source(of hit: LibraryHit) -> String {
        let date = hit.modified.formatted(date: .abbreviated, time: .omitted)
        var parts: [String]
        switch hit.kind {
        case .file:
            parts = ["\(hit.title) (file \(PathGuard.display(hit.ref)))"]
        case .note:
            parts = ["\(hit.title) (Apple Note\(hit.detail.map { " in \($0)" } ?? ""))"]
        case .conversation:
            let session = LibraryConversations.sessionId(ref: hit.ref).map { ", session \($0)" } ?? ""
            parts = ["\(hit.title) (conversation\(hit.detail.map { " in \($0)" } ?? "")\(session))"]
        }
        if let locator = hit.locator, !locator.isEmpty { parts.append(locator) }
        if hit.kind != .conversation { parts.append("modified \(date)") }
        return parts.joined(separator: " · ")
    }
}
