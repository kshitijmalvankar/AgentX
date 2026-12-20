import Accelerate
import Foundation
import NaturalLanguage

/// Turns text into a list of numbers (a vector) that lies close to the vectors
/// of text with a similar meaning.
protocol TextEmbedder: Sendable {
    /// Get ready. The model's identifier, or nil when it can't run on this Mac.
    func prepare() async -> String?
    /// The text's unit-length vector, or nil when the model can't read it.
    func vector(for text: String) async -> [Float]?
}

/// Apple's on-device text model (NaturalLanguage's contextual embedding, for
/// languages in Latin script), averaged over the words of a passage. Nothing
/// leaves the Mac. Passages in other scripts get no vector and are found by
/// their words.
///
/// Its scores say which passages are closest, not whether they're close: an
/// unrelated passage scores about 0.8 too. So only the order is used, and
/// whether a passage answers a question is left to the on-device language model.
actor Embedder: TextEmbedder {
    static let shared = Embedder()

    private var model: NLContextualEmbedding?
    private var languages: Set<NLLanguage> = []
    private var lastUsed = Date.distantPast

    func prepare() async -> String? {
        lastUsed = Date()
        if let model { return Self.identifier(model) }
        guard let candidate = NLContextualEmbedding(language: .english) else { return nil }
        if !candidate.hasAvailableAssets {
            // macOS fetches its own language files the first time an app needs them.
            guard let result = try? await candidate.requestAssets(), result == .available else { return nil }
        }
        if let model { return Self.identifier(model) }   // another caller got here first
        do { try candidate.load() } catch { return nil }
        model = candidate
        languages = Set(candidate.languages)
        return Self.identifier(candidate)
    }

    /// Vectors from another model, or another version of it, can't be compared.
    private static func identifier(_ model: NLContextualEmbedding) -> String { "\(model.modelIdentifier)/\(model.revision)" }

    /// Free the model's memory if it hasn't been used for `seconds` (it loads again when needed).
    func unload(idleFor seconds: TimeInterval) {
        guard let model, Date().timeIntervalSince(lastUsed) >= seconds else { return }
        model.unload()
        self.model = nil
    }

    func vector(for text: String) -> [Float]? {
        guard let model else { return nil }
        lastUsed = Date()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var language = NLLanguage.english
        // Long enough to tell its language: leave out the ones the model wasn't trained on.
        if text.count >= 40, let found = NLLanguageRecognizer.dominantLanguage(for: text) {
            guard languages.contains(found) else { return nil }
            language = found
        }
        guard let result = try? model.embeddingResult(for: text, language: language) else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension)
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            if vector.count == sum.count { sum = vDSP.add(sum, vector) }
            return true
        }
        return Self.unit(sum.map(Float.init))
    }

    /// The same direction with length 1, so a dot product compares two vectors.
    static func unit(_ v: [Float]) -> [Float]? {
        let length = vDSP.sumOfSquares(v).squareRoot()
        guard length > 0, length.isFinite else { return nil }
        return vDSP.divide(v, length)
    }
}

/// The Library's vectors in one block of memory (2 KB a passage), compared with
/// a question's all at once.
struct VectorTable {
    private(set) var ids: [Int64] = []
    private var kinds: [LibraryKind] = []
    private var values: [Float] = []
    private var dimension = 0

    mutating func append(id: Int64, kind: LibraryKind, vector: [Float]) {
        if ids.isEmpty { dimension = vector.count }
        guard vector.count == dimension, dimension > 0 else { return }
        ids.append(id)
        kinds.append(kind)
        values.append(contentsOf: vector)
    }

    mutating func remove(_ removed: Set<Int64>) {
        guard !removed.isEmpty, ids.contains(where: removed.contains) else { return }
        var kept = VectorTable()
        kept.values.reserveCapacity(values.count)
        for (i, id) in ids.enumerated() where !removed.contains(id) {
            kept.append(id: id, kind: kinds[i], vector: Array(values[(i * dimension)..<((i + 1) * dimension)]))
        }
        self = kept
    }

    /// The closest `count` passages of each kind, closest first.
    func nearest(to query: [Float], kinds wanted: Set<LibraryKind>, count: Int) -> [LibraryKind: [Int64]] {
        guard !ids.isEmpty, query.count == dimension else { return [:] }
        var scores = [Float](repeating: 0, count: ids.count)
        vDSP_mmul(values, 1, query, 1, &scores, 1, vDSP_Length(ids.count), 1, vDSP_Length(dimension))
        return Dictionary(grouping: scores.indices.filter { wanted.contains(kinds[$0]) }, by: { kinds[$0] })
            .mapValues { $0.sorted { scores[$0] > scores[$1] }.prefix(count).map { ids[$0] } }
    }
}
