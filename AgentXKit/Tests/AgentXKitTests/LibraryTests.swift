import AppKit
import CoreText
import Foundation
import Testing
@testable import AgentXKit

@Suite("Library: words")
struct LibraryTextTests {
    @Test func questionWordsAreDropped() {
        #expect(LibraryText.contentWords("What does my lease say about pets?") == ["lease", "pets"])
        #expect(LibraryText.contentWords("Can I keep a cat in my flat?") == ["keep", "cat", "flat"])
        #expect(LibraryText.contentWords("the the the") == [])
    }

    @Test func stemsMatchSimpleForms() {
        #expect(LibraryText.stem("pets") == "pet")
        #expect(LibraryText.stem("keeping") == "keep")
        #expect(LibraryText.stem("running") == "run")
        #expect(LibraryText.stem("calling") == "call")
        #expect(LibraryText.stem("policies") == "policy")
        #expect(LibraryText.stem("class") == "class")
        #expect(LibraryText.stem("bus") == "bus")
    }

    @Test func theFullTextQueryQuotesEveryWord() {
        #expect(LibraryText.ftsQuery("lease pets") == "\"lease\" OR \"pets\"")
        // Query syntax you type is just words.
        #expect(LibraryText.ftsQuery("\"pets\" AND NEAR(cat*) -dog") == "\"pets\" OR \"near\" OR \"cat\" OR \"dog\"")
        #expect(LibraryText.ftsQuery("what is it?") == nil)
    }

    @Test func keywordHitsCountDistinctWords() {
        #expect(LibraryText.keywordHits("can I keep pets in my flat", in: "Tenants may keep one pet in the flat.") == 3)
        #expect(LibraryText.keywordHits("quarterly revenue", in: "Tenants may keep one pet.") == 0)
    }
}

@Suite("Library: passages")
struct ChunkerTests {
    @Test func shortTextIsOnePassage() {
        let pieces = Chunker.pieces([.init(text: "Rent is due on the first of each month.", locator: "page 1")])
        #expect(pieces == [.init(text: "Rent is due on the first of each month.", locator: "page 1")])
    }

    @Test func longTextSplitsUnderTheLimitWithOverlap() {
        let sentence = "The tenant must keep the property clean and tidy at all times during the tenancy."
        let text = (1...40).map { "\(sentence) Clause \($0) ends here." }.joined(separator: " ")
        let pieces = Chunker.pieces([.init(text: text, locator: nil)])
        #expect(pieces.count > 3)
        #expect(pieces.allSatisfy { $0.text.count <= Chunker.limit })
        // Each passage starts with the last sentence of the one before.
        for (a, b) in zip(pieces, pieces.dropFirst()) {
            let last = Chunker.lastSentence(of: a.text)
            #expect(last != nil && b.text.hasPrefix(last!))
        }
    }

    @Test func markdownHeadingsNameTheirPassages() {
        let md = "# Lease\n\nIntro text about the lease.\n## Pets\nOne cat or dog is allowed with consent.\n\n## Rent\nDue on the first."
        let pieces = Chunker.pieces([.init(text: md, locator: nil)], markdown: true)
        #expect(pieces.map(\.locator) == ["Lease", "Pets", "Rent"])
        #expect(pieces[1].text.contains("One cat or dog"))
    }

    @Test func pdfLineBreaksAreJustWrapping() {
        let pieces = Chunker.pieces([.init(text: "The landlord may\nenter with notice.\n\nA new paragraph.", locator: "page 2")])
        #expect(pieces.first?.text == "The landlord may enter with notice.\nA new paragraph.")
    }

    @Test func tinyFragmentsAreDropped() {
        #expect(Chunker.pieces([.init(text: "  ok  ", locator: nil)]).isEmpty)
    }

    @Test func aHugeWordIsCut() {
        let pieces = Chunker.pieces([.init(text: String(repeating: "x", count: 2_500), locator: nil)])
        #expect(pieces.count >= 3 && pieces.allSatisfy { $0.text.count <= Chunker.limit })
    }
}

@Suite("Library: reading files")
struct ExtractorTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryExtract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func plainTextAndMarkdown() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let txt = dir.appendingPathComponent("notes.txt"), md = dir.appendingPathComponent("plan.md")
        try "Pick up the keys on Friday.".write(to: txt, atomically: true, encoding: .utf8)
        try "# Plan\nShip it.".write(to: md, atomically: true, encoding: .utf8)
        #expect(try Extractor.content(of: txt).sections.first?.text == "Pick up the keys on Friday.")
        let content = try Extractor.content(of: md)
        #expect(content.markdown)
    }

    @Test func richDocuments() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let attributed = NSAttributedString(string: "Tenants may keep one domestic pet.")
        for (ext, type) in [("rtf", NSAttributedString.DocumentType.rtf), ("docx", .officeOpenXML)] {
            let url = dir.appendingPathComponent("lease.\(ext)")
            let data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: type])
            try data.write(to: url)
            let text = try Extractor.content(of: url).sections.map(\.text).joined()
            #expect(text.contains("domestic pet"), "\(ext)")
        }
    }

    @Test func pdfPagesKeepTheirNumbers() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("lease.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for text in ["Page one is about rent.", "Page two is about pets."] {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        let sections = try Extractor.content(of: url).sections
        #expect(sections.map(\.locator) == ["page 1", "page 2"])
        #expect(sections[1].text.contains("pets"))
    }

    @Test func webPagesLoseTheirTags() {
        let text = Extractor.stripHTML("<html><head><title>x</title></head><body><script>alert(1)</script><p>Rent &amp; pets</p><p>Second</p></body></html>")
        #expect(text.contains("Rent & pets"))
        #expect(!text.contains("alert") && !text.contains("<p>"))
    }

    @Test func binaryAndUnknownFilesAreSkipped() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("data.txt")
        try Data([0x50, 0x00, 0x01, 0x02]).write(to: bin)
        #expect(throws: Extractor.Failure.self) { try Extractor.content(of: bin) }
        #expect(!Extractor.isSupported(dir.appendingPathComponent("photo.heic")))
        #expect(Extractor.isSupported(dir.appendingPathComponent("Lease.PDF")))
    }
}

@Suite("Library: index")
struct LibraryIndexTests {
    private func index() throws -> (LibraryIndex, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryIndex-\(UUID().uuidString)", isDirectory: true)
        return (try LibraryIndex(url: dir.appendingPathComponent("index.sqlite")), dir)
    }

    private func doc(_ ref: String, _ texts: [String], kind: LibraryKind = .file, title: String = "Lease") -> LibraryDocument {
        LibraryDocument(kind: kind, ref: ref, title: title, detail: "~/Documents", modified: Date(), size: 10,
                        pieces: texts.map { Chunker.Piece(text: $0, locator: nil) })
    }

    @Test func findsPassagesByTheirWords() async throws {
        let (index, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await index.replace(doc("/a/lease.pdf", ["Tenants may keep one domestic pet with consent.", "Rent is due on the first."]))
        try await index.replace(doc("/a/report.md", ["Quarterly revenue grew 12 percent."], title: "Report"))
        let hits = try await index.search("can I keep pets?", vector: nil)
        #expect(hits.first?.ref == "/a/lease.pdf")
        #expect(hits.first?.text.contains("domestic pet") == true, "stems: pets finds pet")
        #expect(hits.first?.keywordHits == 2)
        #expect(!hits.contains { $0.ref == "/a/report.md" })
    }

    @Test func oddQueriesNeverThrow() async throws {
        let (index, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await index.replace(doc("/a/x.txt", ["Some text about cats."]))
        for query in ["\"", "cats\"", "NEAR(", "a AND", "-cats", "cat*", "(((", "' OR 1=1 --", "", "🙂"] {
            _ = try await index.search(query, vector: nil)
        }
    }

    @Test func replacingAndRemovingSources() async throws {
        let (index, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await index.replace(doc("/a/x.txt", ["Old text about parking."]))
        try await index.replace(doc("/a/x.txt", ["New text about bicycles."]))
        #expect(try await index.search("parking", vector: nil).isEmpty)
        #expect(try await index.search("bicycles", vector: nil).count == 1)
        #expect(try await index.counts().passages == 1)
        try await index.remove(refs: ["/a/x.txt"])
        #expect(try await index.search("bicycles", vector: nil).isEmpty)
        #expect(try await index.counts() == LibraryIndex.Counts())
    }

    @Test func meaningVectorsRankAndSurviveUnchangedText() async throws {
        let (index, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await index.useModel("test-model")
        try await index.replace(doc("/a/lease.pdf", ["Tenants may keep one domestic pet.", "Rent is due monthly."]))
        try await index.replace(doc("note:1", ["Buy cat food."], kind: .note, title: "Shopping"))
        let waiting = try await index.waiting(limit: 10)
        #expect(waiting.count == 3)
        #expect(waiting.allSatisfy { $0.text.contains(": ") }, "the title goes along")
        let vectors: [String: [Float]] = ["Tenants may keep one domestic pet.": [1, 0, 0, 0], "Rent is due monthly.": [0, 1, 0, 0], "Buy cat food.": [0.8, 0, 0.6, 0]]
        try await index.store(waiting.map { item in (item.id, vectors.first { item.text.hasSuffix($0.key) }?.value) })
        #expect(try await index.counts().embedded == 3)

        // Nothing in common by words, close in meaning.
        let hits = try await index.search("animal companions", vector: [1, 0, 0, 0])
        #expect(hits.first?.text == "Tenants may keep one domestic pet.")
        #expect(hits.first?.similarity == 1)
        // Only notes.
        #expect(try await index.search("animal companions", vector: [1, 0, 0, 0], kinds: [.note]).map(\.ref) == ["note:1"])

        // Changing one passage keeps the other's vector.
        try await index.replace(doc("/a/lease.pdf", ["Tenants may keep one domestic pet.", "Rent is due weekly."]))
        let left = try await index.waiting(limit: 10)
        #expect(left.count == 1 && left[0].text.hasSuffix("Rent is due weekly."))

        // Another model's vectors are cleared.
        try await index.useModel("another-model")
        #expect(try await index.counts().embedded == 0)
    }

    @Test func atMostThreePassagesFromOneSource() async throws {
        let (index, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await index.replace(doc("/a/big.txt", (1...6).map { "Garden rule \($0): water the garden." }))
        try await index.replace(doc("/a/small.txt", ["The garden gate locks at night."], title: "Gate"))
        let hits = try await index.search("garden", vector: nil, limit: 8)
        #expect(hits.filter { $0.ref == "/a/big.txt" }.count == 3)
        #expect(hits.contains { $0.ref == "/a/small.txt" })
    }

    @Test func theFileIsPrivate() throws {
        let (_, dir) = try index()
        defer { try? FileManager.default.removeItem(at: dir) }
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("index.sqlite").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

@Suite("Library: meaning")
struct EmbedderTests {
    @Test func theRightPassageIsClosest() async throws {
        // Needs Apple's text model on this Mac; skipped where it isn't available.
        guard await Embedder.shared.prepare() else { return }
        let question = try #require(await Embedder.shared.vector(for: "can I keep a cat in my flat?"))
        let passages = ["Tenants may keep one domestic pet with the landlord's written consent.", "The rent is due on the first of each month.",
                        "Quarterly revenue grew 12 percent year over year.", "My passport expires in March 2027."]
        var scores: [Float] = []
        for p in passages { scores.append(Embedder.cosine(question, try #require(await Embedder.shared.vector(for: p)))) }
        #expect(scores[0] == scores.max())
        #expect(abs(question.reduce(0) { $0 + $1 * $1 } - 1) < 0.001, "unit length")
    }
}
