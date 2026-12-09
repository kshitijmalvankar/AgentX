import Accelerate
import Foundation

/// A source ready to go into the index: its passages and where it came from.
struct LibraryDocument: Sendable {
    var kind: LibraryKind
    /// A file path, `note:<id>` or `conversation:<session id>`.
    var ref: String
    var title: String
    var detail: String?
    var modified: Date
    var size: Int
    var pieces: [Chunker.Piece]
}

/// The Library's search index: one SQLite file in AgentX's data folder
/// (readable only by you). It finds passages two ways and merges them:
/// by their words (SQLite full-text search, with stems: "pets" finds "pet")
/// and by meaning (Apple's on-device text model, see Embedder). The meaning
/// vectors are kept in memory while the Library is in use.
actor LibraryIndex {
    struct Counts: Sendable, Equatable {
        var sources: [LibraryKind: Int] = [:]
        var passages = 0
        /// Passages with a meaning vector (the rest are still waiting, or in a script the model can't read).
        var embedded = 0
        var waiting = 0
    }

    /// What was indexed, to skip unchanged sources.
    struct Stamp: Sendable, Equatable {
        var modified: Double
        var size: Int
    }

    let url: URL
    private let db: SQLiteDB
    private var statements: [String: Statement] = [:]
    private var vectors: VectorTable?
    private(set) var lastUsed = Date()

    /// How many of each ranking a search merges.
    static let candidates = 50
    /// Reciprocal-rank fusion's constant (the usual 60).
    static let fusion = 60.0

    init(url: URL) throws {
        let fm = FileManager.default
        try SecureFile.prepareDirectory(url.deletingLastPathComponent())
        if !fm.fileExists(atPath: url.path) {
            // Only you can read it (SQLite gives its side files the same permissions).
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        db = try SQLiteDB(path: url.path)
        try db.exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS sources(
                id INTEGER PRIMARY KEY,
                kind TEXT NOT NULL,
                ref TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                detail TEXT,
                modified REAL NOT NULL,
                size INTEGER NOT NULL DEFAULT 0,
                indexed REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS sources_kind ON sources(kind);
            CREATE TABLE IF NOT EXISTS chunks(
                id INTEGER PRIMARY KEY,
                source INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                ord INTEGER NOT NULL,
                locator TEXT
            );
            CREATE INDEX IF NOT EXISTS chunks_source ON chunks(source);
            CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(text, title, tokenize = 'porter unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS vectors(
                chunk INTEGER PRIMARY KEY REFERENCES chunks(id) ON DELETE CASCADE,
                vec BLOB NOT NULL
            );
            """)
        self.url = url
    }

    private func statement(_ sql: String) throws -> Statement {
        if let cached = statements[sql] { return cached }
        let s = try db.prepare(sql)
        statements[sql] = s
        return s
    }

    // MARK: Writing

    /// When each source of a kind was indexed (by ref).
    func stamps(kind: LibraryKind) throws -> [String: Stamp] {
        let rows = try statement("SELECT ref, modified, size FROM sources WHERE kind = ?1")
            .bind(.text(kind.rawValue))
            .rows { ($0.text(0) ?? "", Stamp(modified: $0.double(1), size: Int($0.int(2)))) }
        return Dictionary(rows, uniquingKeysWith: { a, _ in a })
    }

    /// Put a source in the index, replacing what was there. Passages whose text
    /// didn't change keep their meaning vectors. Returns how many passages it has.
    @discardableResult
    func replace(_ doc: LibraryDocument) throws -> Int {
        var removed: [Int64] = [], kept: [(Int64, [Float])] = []
        try db.transaction {
            var reuse: [String: Data] = [:]
            let sourceID: Int64
            if let existing = try statement("SELECT id FROM sources WHERE ref = ?1").bind(.text(doc.ref)).rows({ $0.int(0) }).first {
                sourceID = existing
                let old = try statement("""
                    SELECT c.id, f.text, v.vec FROM chunks c JOIN chunks_fts f ON f.rowid = c.id
                    LEFT JOIN vectors v ON v.chunk = c.id WHERE c.source = ?1
                    """).bind(.int(existing)).rows { ($0.int(0), $0.text(1) ?? "", $0.blob(2)) }
                for (id, text, vec) in old {
                    removed.append(id)
                    if let vec { reuse[text] = vec }
                }
                try statement("DELETE FROM chunks_fts WHERE rowid IN (SELECT id FROM chunks WHERE source = ?1)").bind(.int(existing)).run()
                try statement("DELETE FROM chunks WHERE source = ?1").bind(.int(existing)).run()
                try statement("UPDATE sources SET kind = ?2, title = ?3, detail = ?4, modified = ?5, size = ?6, indexed = ?7 WHERE id = ?1")
                    .bind(.int(existing), .text(doc.kind.rawValue), .text(doc.title), doc.detail.map(SQLValue.text) ?? .null,
                          .double(doc.modified.timeIntervalSince1970), .int(Int64(doc.size)), .double(Date().timeIntervalSince1970))
                    .run()
            } else {
                try statement("INSERT INTO sources(kind, ref, title, detail, modified, size, indexed) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)")
                    .bind(.text(doc.kind.rawValue), .text(doc.ref), .text(doc.title), doc.detail.map(SQLValue.text) ?? .null,
                          .double(doc.modified.timeIntervalSince1970), .int(Int64(doc.size)), .double(Date().timeIntervalSince1970))
                    .run()
                sourceID = db.lastInsertID
            }
            for (ord, piece) in doc.pieces.enumerated() {
                try statement("INSERT INTO chunks(source, ord, locator) VALUES (?1, ?2, ?3)")
                    .bind(.int(sourceID), .int(Int64(ord)), piece.locator.map(SQLValue.text) ?? .null).run()
                let chunkID = db.lastInsertID
                try statement("INSERT INTO chunks_fts(rowid, text, title) VALUES (?1, ?2, ?3)")
                    .bind(.int(chunkID), .text(piece.text), .text(doc.title)).run()
                if let vec = reuse[piece.text] {
                    try statement("INSERT INTO vectors(chunk, vec) VALUES (?1, ?2)").bind(.int(chunkID), .blob(vec)).run()
                    if let floats = Self.floats(vec) { kept.append((chunkID, floats)) }
                }
            }
        }
        vectors?.remove(Set(removed))
        for (id, v) in kept { vectors?.append(id: id, kind: doc.kind, vector: v) }
        return doc.pieces.count
    }

    /// Take sources out of the index.
    func remove(refs: [String]) throws {
        guard !refs.isEmpty else { return }
        var removed = Set<Int64>()
        try db.transaction {
            for ref in refs {
                guard let id = try statement("SELECT id FROM sources WHERE ref = ?1").bind(.text(ref)).rows({ $0.int(0) }).first else { continue }
                removed.formUnion(try statement("SELECT id FROM chunks WHERE source = ?1").bind(.int(id)).rows { $0.int(0) })
                try statement("DELETE FROM chunks_fts WHERE rowid IN (SELECT id FROM chunks WHERE source = ?1)").bind(.int(id)).run()
                try statement("DELETE FROM sources WHERE id = ?1").bind(.int(id)).run()
            }
        }
        vectors?.remove(removed)
    }

    /// Every ref of a kind (files under a folder are filtered by the caller).
    func refs(kind: LibraryKind) throws -> [String] {
        try statement("SELECT ref FROM sources WHERE kind = ?1").bind(.text(kind.rawValue)).rows { $0.text(0) ?? "" }
    }

    func removeAll() throws {
        try db.exec("DELETE FROM chunks_fts; DELETE FROM vectors; DELETE FROM chunks; DELETE FROM sources;")
        vectors = nil
    }

    // MARK: Meaning vectors

    /// The embedding model the stored vectors came from. A different one clears them.
    func useModel(_ identifier: String) throws {
        let current = try statement("SELECT value FROM meta WHERE key = 'model'").bind().rows { $0.text(0) }.first ?? nil
        guard current != identifier else { return }
        try db.exec("DELETE FROM vectors")
        try statement("INSERT OR REPLACE INTO meta(key, value) VALUES ('model', ?1)").bind(.text(identifier)).run()
        vectors = nil
    }

    /// Passages still waiting for a meaning vector: (id, the text to embed).
    func waiting(limit: Int) throws -> [(id: Int64, text: String)] {
        try statement("""
            SELECT c.id, f.title, f.text FROM chunks c JOIN chunks_fts f ON f.rowid = c.id
            LEFT JOIN vectors v ON v.chunk = c.id WHERE v.chunk IS NULL LIMIT ?1
            """).bind(.int(Int64(limit))).rows { ($0.int(0), "\($0.text(1) ?? ""): \($0.text(2) ?? "")") }
    }

    /// Store vectors (nil: the model can't read that passage; it's found by its words only).
    func store(_ items: [(id: Int64, vector: [Float]?)]) throws {
        var added: [(Int64, LibraryKind, [Float])] = []
        try db.transaction {
            for item in items {
                let data = item.vector.map(Self.data) ?? Data()
                try statement("INSERT OR REPLACE INTO vectors(chunk, vec) VALUES (?1, ?2)").bind(.int(item.id), .blob(data)).run()
                if let v = item.vector, vectors != nil,
                   let kind = try statement("SELECT s.kind FROM chunks c JOIN sources s ON s.id = c.source WHERE c.id = ?1")
                    .bind(.int(item.id)).rows({ $0.text(0) }).first.flatMap({ $0.flatMap(LibraryKind.init) }) {
                    added.append((item.id, kind, v))
                }
            }
        }
        for (id, kind, v) in added { vectors?.append(id: id, kind: kind, vector: v) }
    }

    /// Drop the in-memory vectors (they load again on the next search).
    func releaseVectors() { vectors = nil }

    private func loadVectors() throws -> VectorTable {
        if let vectors { return vectors }
        var table = VectorTable()
        let s = try statement("SELECT v.chunk, s.kind, v.vec FROM vectors v JOIN chunks c ON c.id = v.chunk JOIN sources s ON s.id = c.source")
        s.bind()
        while try s.step() {
            guard let data = s.blob(2), !data.isEmpty, let v = Self.floats(data),
                  let kind = s.text(1).flatMap(LibraryKind.init) else { continue }
            table.append(id: s.int(0), kind: kind, vector: v)
        }
        vectors = table
        return table
    }

    // MARK: Reading

    func counts() throws -> Counts {
        var counts = Counts()
        for (kind, n) in try statement("SELECT kind, COUNT(*) FROM sources GROUP BY kind").bind().rows({ ($0.text(0) ?? "", Int($0.int(1))) }) {
            if let k = LibraryKind(rawValue: kind) { counts.sources[k] = n }
        }
        counts.passages = Int(try statement("SELECT COUNT(*) FROM chunks").bind().rows { $0.int(0) }.first ?? 0)
        counts.embedded = Int(try statement("SELECT COUNT(*) FROM vectors WHERE length(vec) > 0").bind().rows { $0.int(0) }.first ?? 0)
        let done = Int(try statement("SELECT COUNT(*) FROM vectors").bind().rows { $0.int(0) }.first ?? 0)
        counts.waiting = max(0, counts.passages - done)
        return counts
    }

    /// The best passages for `query`: by words and, given `vector`, by meaning.
    /// At most three passages come from any one source.
    func search(_ query: String, vector: [Float]?, kinds: Set<LibraryKind> = Set(LibraryKind.allCases), limit: Int = 8) throws -> [LibraryHit] {
        lastUsed = Date()
        guard !kinds.isEmpty else { return [] }
        let kindList = kinds.map { "'\($0.rawValue)'" }.sorted().joined(separator: ",")
        var fused: [Int64: Double] = [:]
        var similarity: [Int64: Float] = [:]

        if let match = LibraryText.ftsQuery(query) {
            let ids = try statement("""
                SELECT chunks_fts.rowid FROM chunks_fts JOIN chunks c ON c.id = chunks_fts.rowid JOIN sources s ON s.id = c.source
                WHERE chunks_fts MATCH ?1 AND s.kind IN (\(kindList)) ORDER BY bm25(chunks_fts, 1.0, 0.4) LIMIT \(Self.candidates)
                """).bind(.text(match)).rows { $0.int(0) }
            for (rank, id) in ids.enumerated() { fused[id, default: 0] += 1 / (Self.fusion + Double(rank + 1)) }
        }
        if let vector {
            for (rank, (id, score)) in try loadVectors().nearest(to: vector, kinds: kinds, count: Self.candidates).enumerated() {
                fused[id, default: 0] += 1 / (Self.fusion + Double(rank + 1))
                similarity[id] = score
            }
        }
        guard !fused.isEmpty else { return [] }

        let details = try statement("""
            SELECT c.locator, f.text, s.kind, s.ref, s.title, s.detail, s.modified
            FROM chunks c JOIN chunks_fts f ON f.rowid = c.id JOIN sources s ON s.id = c.source WHERE c.id = ?1
            """)
        let recent = Date().addingTimeInterval(-14 * 86_400)
        var hits: [LibraryHit] = []
        for (id, score) in fused.sorted(by: { $0.value > $1.value }).prefix(limit * 4) {
            details.bind(.int(id))
            guard try details.step(), let kind = details.text(2).flatMap(LibraryKind.init) else { continue }
            let text = details.text(1) ?? "", title = details.text(4) ?? ""
            let modified = Date(timeIntervalSince1970: details.double(6))
            // Recent conversations win a near tie ("what did we decide last week").
            let boost = kind == .conversation && modified > recent ? 0.002 : 0
            hits.append(LibraryHit(id: id, kind: kind, ref: details.text(3) ?? "", title: title, detail: details.text(5),
                                   modified: modified, text: text, locator: details.text(0), score: score + boost,
                                   similarity: similarity[id], keywordHits: LibraryText.keywordHits(query, in: title + " " + text)))
        }
        var perSource: [String: Int] = [:]
        return hits.sorted { $0.score > $1.score }.filter { hit in
            perSource[hit.ref, default: 0] += 1
            return perSource[hit.ref]! <= 3
        }.prefix(limit).map { $0 }
    }

    // MARK: Vector bytes

    static func data(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }

    static func floats(_ data: Data) -> [Float]? {
        guard data.count % MemoryLayout<Float>.size == 0, !data.isEmpty else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// The meaning vectors in one block of memory, searched with Accelerate.
struct VectorTable {
    private(set) var ids: [Int64] = []
    private var kinds: [LibraryKind] = []
    private var values: [Float] = []
    private(set) var dimension = 0

    var count: Int { ids.count }

    mutating func append(id: Int64, kind: LibraryKind, vector: [Float]) {
        if dimension == 0 { dimension = vector.count }
        guard vector.count == dimension else { return }
        ids.append(id)
        kinds.append(kind)
        values.append(contentsOf: vector)
    }

    mutating func remove(_ removed: Set<Int64>) {
        guard !removed.isEmpty, ids.contains(where: removed.contains) else { return }
        var keptIDs: [Int64] = [], keptKinds: [LibraryKind] = [], keptValues: [Float] = []
        keptValues.reserveCapacity(values.count)
        for (i, id) in ids.enumerated() where !removed.contains(id) {
            keptIDs.append(id)
            keptKinds.append(kinds[i])
            keptValues.append(contentsOf: values[(i * dimension)..<((i + 1) * dimension)])
        }
        ids = keptIDs
        kinds = keptKinds
        values = keptValues
    }

    /// The closest `count` vectors (cosine, since all are unit length).
    func nearest(to query: [Float], kinds wanted: Set<LibraryKind>, count: Int) -> [(Int64, Float)] {
        guard !ids.isEmpty, query.count == dimension else { return [] }
        var scores = [Float](repeating: 0, count: ids.count)
        values.withUnsafeBufferPointer { matrix in
            query.withUnsafeBufferPointer { q in
                scores.withUnsafeMutableBufferPointer { out in
                    vDSP_mmul(matrix.baseAddress!, 1, q.baseAddress!, 1, out.baseAddress!, 1,
                              vDSP_Length(ids.count), 1, vDSP_Length(dimension))
                }
            }
        }
        let all = wanted.count == LibraryKind.allCases.count
        return scores.indices
            .filter { all || wanted.contains(kinds[$0]) }
            .sorted { scores[$0] > scores[$1] }
            .prefix(count)
            .map { (ids[$0], scores[$0]) }
    }
}
