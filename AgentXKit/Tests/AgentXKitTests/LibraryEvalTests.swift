import Foundation
import FoundationModels
import Testing
@testable import AgentXKit

/// How well the Library finds and answers, measured on invented passages hidden
/// among public documentation (Fixtures/library-eval.json):
///
///     scripts/eval.sh library
///
/// It runs Apple's on-device models on every question, which takes minutes, so it
/// isn't part of a normal test run. `AGENTX_EVAL_HAY` is a file listing the
/// documents to hide the passages among, one path a line.
struct LibraryEval: Decodable {
    struct Passage: Decodable { var id, title, text: String }
    struct Question: Decodable {
        enum Kind: String, Decodable { case meaning, mixed, exact, none }
        var question: String
        var type: Kind
        var answers: [String]
        /// Asked in other words than the passage uses.
        var isByMeaning: Bool { type == .meaning || type == .mixed }
    }
    var passages: [Passage]
    var questions: [Question]

    static func load() throws -> LibraryEval {
        let url = try #require(Bundle.module.url(forResource: "library-eval", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(LibraryEval.self, from: Data(contentsOf: url))
    }

    /// The invented passages as files, and about 1,500 others as conversations (the usual mix).
    func fill(_ index: LibraryIndex, hay: [String]) async throws -> Int {
        let old = Date(timeIntervalSince1970: 0)
        for p in passages {
            try await index.replace(LibraryDocument(kind: .file, ref: p.id, title: p.title, detail: nil, modified: old, size: 1,
                                                    pieces: [.init(text: p.text, locator: nil)]))
        }
        var others = 0
        for path in hay where others < 1_500 {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let pieces = Array(Chunker.pieces([.init(text: text, locator: nil)], markdown: true).prefix(12))
            guard !pieces.isEmpty else { continue }
            let title = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
            try await index.replace(LibraryDocument(kind: .conversation, ref: "hay:" + path, title: title, detail: nil, modified: old, size: 1, pieces: pieces))
            others += pieces.count
        }
        return others
    }
}

@Suite("Library eval: the questions")
struct LibraryEvalFixtureTests {
    @Test func everyAnswerIsAPassage() throws {
        let eval = try LibraryEval.load()
        let ids = Set(eval.passages.map(\.id))
        #expect(ids.count == eval.passages.count)
        for q in eval.questions {
            #expect(q.answers.allSatisfy(ids.contains), "\(q.question)")
            #expect(q.answers.isEmpty == (q.type == .none), "\(q.question)")
        }
    }
}

@Suite("Library eval", .serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTX_EVAL"] == "library"))
struct LibraryEvalTests {
    @MainActor @Test(.timeLimit(.minutes(30)))
    func findsAndAnswers() async throws {
        let eval = try LibraryEval.load()
        let hayList = try #require(ProcessInfo.processInfo.environment["AGENTX_EVAL_HAY"], "run scripts/eval.sh library")
        let hay = try String(contentsOfFile: hayList, encoding: .utf8).split(separator: "\n").map(String.init)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryEval-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = try LibraryIndex(url: folder.appendingPathComponent("index.sqlite"))
        let others = try await eval.fill(index, hay: hay)
        let asked = eval.questions.filter(\.isByMeaning).count, exact = eval.questions.filter { $0.type == .exact }.count
        let empty = eval.questions.filter { $0.type == .none }.count
        let indexer = LibraryIndexer(index: index, settings: .init(folders: [], notes: false, conversations: true), pauses: { false }) { _, _ in }
        let learned = await ContinuousClock().measure { await indexer.understandAll() }
        let search = LibrarySearch(index: index)
        print("\n=== \(eval.passages.count) passages with answers, hidden among \(others) others · \((learned / (eval.passages.count + others)).formatted(.units(allowed: [.milliseconds]))) each to learn what it means")
        #expect(try await index.counts().waiting == 0)
        #expect(others >= 1_000, "too few other passages for a fair test")

        // Finding: where the right passage ranks.
        func finds(_ name: String, top: Int, _ search: (String) async throws -> [LibraryHit]) async throws -> Int {
            var meaning = 0, exactFound = 0
            for q in eval.questions where q.type != .none {
                let found = try await search(q.question).prefix(top).contains { q.answers.contains($0.ref) }
                if found { if q.type == .exact { exactFound += 1 } else { meaning += 1 } }
            }
            print("=== finds · \(name), top \(top): \(meaning) of \(asked) by meaning, \(exactFound) of \(exact) exact")
            return exactFound
        }
        let claude = try await finds("Claude's library_search", top: 8) { await search.hits(for: $0, limit: 8) }
        let launcher = try await finds("the launcher", top: LibraryAnswer.passages) {
            await search.hits(for: $0, related: true, limit: LibraryAnswer.passages)
        }
        #expect(claude == exact && launcher == exact)

        // Answering, as the launcher does it.
        var right = 0, exactRight = 0, wrong: [String] = [], madeUp: [String] = []
        let clock = ContinuousClock(), start = clock.now
        for q in eval.questions {
            guard let answer = await LibraryAnswer.ask(q.question, in: search) else { continue }
            let line = "\(q.question) → \(answer.text) [\(answer.sources.map(\.title).joined(separator: ", "))]"
            if q.type == .none { madeUp.append(line) }
            else if !answer.sources.contains(where: { q.answers.contains($0.ref) }) { wrong.append(line) }
            else if q.type == .exact { exactRight += 1 } else { right += 1 }
        }
        let each = (clock.now - start) / eval.questions.count
        print("=== answers · \(right) of \(asked) by meaning, \(exactRight) of \(exact) exact, \(wrong.count) wrong of \(asked + exact), "
              + "\(madeUp.count) of \(empty) made up · \(each.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) a question")
        for line in wrong { print("=== wrong: \(line)") }
        for line in madeUp { print("=== made up: \(line)") }
        // Where it stood in December 2026 was 20, 12, 3 and 0. Apple's models vary a little between macOS versions.
        #expect(right >= 18 && exactRight == exact)
        #expect(wrong.count <= 3 && madeUp.isEmpty)
    }
}
