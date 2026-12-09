import Foundation
import NaturalLanguage

/// Turns text into a meaning vector with Apple's on-device text model
/// (NaturalLanguage's contextual embedding, for Latin-script languages).
/// Nothing leaves the Mac. Texts in other scripts get no vector and are
/// found by their words instead.
actor Embedder {
    static let shared = Embedder()

    private var model: NLContextualEmbedding?
    private var languages: Set<NLLanguage> = []
    /// The model's identifier: vectors from another model can't be compared.
    private(set) var identifier: String?
    private(set) var dimension = 0

    /// Load the model (downloading its assets the first time). False when it can't run here.
    func prepare() async -> Bool {
        if model != nil { return true }
        guard let candidate = NLContextualEmbedding(language: .english) else { return false }
        if !candidate.hasAvailableAssets {
            guard let result = try? await candidate.requestAssets(), result == .available else { return false }
        }
        do { try candidate.load() } catch { return false }
        model = candidate
        languages = Set(candidate.languages)
        identifier = candidate.modelIdentifier
        dimension = candidate.dimension
        return true
    }

    /// Free the model's memory (it loads again when needed).
    func unload() {
        model?.unload()
        model = nil
    }

    /// The unit-length meaning vector of `text`, or nil when the model can't read it.
    func vector(for text: String) -> [Float]? {
        guard let model else { return nil }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Long enough to tell the language: skip scripts the model wasn't trained on.
        var language: NLLanguage = .english
        if text.count >= 40, let found = NLLanguageRecognizer.dominantLanguage(for: text) {
            guard languages.contains(found) else { return nil }
            language = found
        }
        guard let result = try? model.embeddingResult(for: text, language: language) else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension)
        var count = 0.0
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for i in 0..<min(vector.count, sum.count) { sum[i] += vector[i] }
            count += 1
            return true
        }
        guard count > 0 else { return nil }
        return Self.normalized(sum.map { Float($0 / count) })
    }

    nonisolated static func normalized(_ v: [Float]) -> [Float]? {
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0, length.isFinite else { return nil }
        return v.map { $0 / length }
    }

    nonisolated static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        var dot: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i] }
        return dot
    }
}
