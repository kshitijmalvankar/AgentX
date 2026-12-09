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
/// (readable only by you). Passages are found by their words, with stems
/// ("pets" finds "pet"), ranked with BM25. A question's related words (see
/// LibraryQuestion) widen the search; each kind of source is ranked on its
/// own, so a few files aren't buried under hundreds of conversations.
actor LibraryIndex {
    struct Counts: Sendable, Equatable {
        var sources: [LibraryKind: Int] = [:]
        var passages = 0
    }

    /// What was indexed, to skip unchanged sources.
    struct Stamp: Sendable, Equatable {
        var modified: Double
        var size: Int
    }

    let url: URL
    private let db: SQLiteDB
    private var statements: [String: Statement] = [:]

    /// How many passages each ranking contributes.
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
            DROP TABLE IF EXISTS vectors;
            DELETE FROM meta WHERE key = 'model';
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

    /// Put a source in the index, replacing what was there. Returns how many passages it has.
    @discardableResult
    func replace(_ doc: LibraryDocument) throws -> Int {
        try db.transaction {
            let sourceID: Int64
            if let existing = try statement("SELECT id FROM sources WHERE ref = ?1").bind(.text(doc.ref)).rows({ $0.int(0) }).first {
                sourceID = existing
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
                try statement("INSERT INTO chunks_fts(rowid, text, title) VALUES (?1, ?2, ?3)")
                    .bind(.int(db.lastInsertID), .text(piece.text), .text(doc.title)).run()
            }
        }
        return doc.pieces.count
    }

    /// Take sources out of the index.
    func remove(refs: [String]) throws {
        guard !refs.isEmpty else { return }
        try db.transaction {
            for ref in refs {
                guard let id = try statement("SELECT id FROM sources WHERE ref = ?1").bind(.text(ref)).rows({ $0.int(0) }).first else { continue }
                try statement("DELETE FROM chunks_fts WHERE rowid IN (SELECT id FROM chunks WHERE source = ?1)").bind(.int(id)).run()
                try statement("DELETE FROM sources WHERE id = ?1").bind(.int(id)).run()
            }
        }
    }

    /// Every ref of a kind (files under a folder are filtered by the caller).
    func refs(kind: LibraryKind) throws -> [String] {
        try statement("SELECT ref FROM sources WHERE kind = ?1").bind(.text(kind.rawValue)).rows { $0.text(0) ?? "" }
    }

    func removeAll() throws {
        try db.exec("DELETE FROM chunks_fts; DELETE FROM chunks; DELETE FROM sources;")
    }

    // MARK: Reading

    func counts() throws -> Counts {
        var counts = Counts()
        for (kind, n) in try statement("SELECT kind, COUNT(*) FROM sources GROUP BY kind").bind().rows({ ($0.text(0) ?? "", Int($0.int(1))) }) {
            if let k = LibraryKind(rawValue: kind) { counts.sources[k] = n }
        }
        counts.passages = Int(try statement("SELECT COUNT(*) FROM chunks").bind().rows { $0.int(0) }.first ?? 0)
        return counts
    }

    /// The best passages for `query`. `related` words (synonyms, words an answer
    /// would use) add a second, wider ranking. Each kind is ranked on its own and
    /// the rankings are merged, so every kind's best passages compete. At most
    /// three passages come from any one source, and none twice.
    func search(_ query: String, related: [String] = [], kinds: Set<LibraryKind> = Set(LibraryKind.allCases), limit: Int = 8) throws -> [LibraryHit] {
        var matches: [String] = []
        if let match = LibraryText.ftsQuery(query) { matches.append(match) }
        if !related.isEmpty, let wide = LibraryText.ftsQuery(([query] + related).joined(separator: " "), limit: 24), !matches.contains(wide) {
            matches.append(wide)
        }
        guard !matches.isEmpty, !kinds.isEmpty else { return [] }

        var fused: [Int64: Double] = [:]
        let ranked = try statement("""
            SELECT chunks_fts.rowid FROM chunks_fts JOIN chunks c ON c.id = chunks_fts.rowid JOIN sources s ON s.id = c.source
            WHERE chunks_fts MATCH ?1 AND s.kind = ?2 ORDER BY bm25(chunks_fts, 1.0, 0.4) LIMIT \(Self.candidates)
            """)
        for kind in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
            for match in matches {
                let ids = try ranked.bind(.text(match), .text(kind.rawValue)).rows { $0.int(0) }
                for (rank, id) in ids.enumerated() { fused[id, default: 0] += 1 / (Self.fusion + Double(rank + 1)) }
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
            // Recent conversations win a tie ("what did we decide last week"); less than one rank apart.
            let boost = kind == .conversation && modified > recent ? 0.0002 : 0
            hits.append(LibraryHit(id: id, kind: kind, ref: details.text(3) ?? "", title: title, detail: details.text(5),
                                   modified: modified, text: text, locator: details.text(0), score: score + boost,
                                   keywordHits: LibraryText.keywordHits(query, in: [title, details.text(0) ?? "", text].joined(separator: " "))))
        }
        var perSource: [String: Int] = [:], texts = Set<String>()
        return hits.sorted { $0.score > $1.score }.filter { hit in
            // The same words twice (a message repeated in a transcript) say nothing new.
            guard texts.insert(hit.text).inserted else { return false }
            perSource[hit.ref, default: 0] += 1
            return perSource[hit.ref]! <= 3
        }.prefix(limit).map { $0 }
    }
}
