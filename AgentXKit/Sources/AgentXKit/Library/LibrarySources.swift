import AppKit
import Foundation

// Where the Library's text comes from. Each source reads on this Mac and
// hands the index finished passages; none of them sends anything anywhere.

// MARK: Files in folders you chose

enum LibraryFolders {
    /// Files AgentX never indexes: secrets (PathGuard), hidden files, app
    /// internals and what build tools leave behind (FileSearch.isNoise).
    static func shouldIndex(_ url: URL) -> Bool {
        Extractor.isSupported(url) && !FileSearch.isNoise(url.path) && PathGuard.reason(for: url) == nil
    }

    /// The one spelling of a path the Library uses: the real one, as the folder
    /// watcher reports it (`/var/…` is really `/private/var/…`), even for a
    /// file that was just deleted.
    static func canonical(_ path: String) -> String { resolve(path, links: 0) }

    private static func resolve(_ path: String, links: Int) -> String {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        // realpath, not resolvingSymlinksInPath: that one strips /private again.
        func real(_ p: String) -> String? {
            guard let resolved = realpath(p, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        if let resolved = real(path) { return resolved }
        // A link to something that isn't there (yet): where it points.
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path), links < 20 {
            return resolve(target.hasPrefix("/") ? target : ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target), links: links + 1)
        }
        // Deleted: resolve the folder it was in.
        let parent = (path as NSString).deletingLastPathComponent
        if parent != path, parent != "/" { return (resolve(parent, links: links) as NSString).appendingPathComponent((path as NSString).lastPathComponent) }
        return path
    }

    /// Every file to index under `folder`, with when it changed and its size.
    static func walk(_ folder: URL, limit: Int = 50_000) -> [String: LibraryIndex.Stamp] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey]
        let folder = URL(fileURLWithPath: canonical(folder.path), isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        var found: [String: LibraryIndex.Stamp] = [:]
        for case let url as URL in walker {
            guard found.count < limit else { break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true, values?.isPackage != true {
                // Whole folders of noise (node_modules, build…) or secrets are skipped.
                if FileSearch.isNoise(url.path + "/") || PathGuard.reason(for: url) != nil { walker.skipDescendants() }
                continue
            }
            guard shouldIndex(url) else { continue }
            found[url.path] = stamp(url, values)
        }
        return found
    }

    static func stamp(_ url: URL, _ values: URLResourceValues? = nil) -> LibraryIndex.Stamp {
        let v = values ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]))
        return LibraryIndex.Stamp(modified: v?.contentModificationDate?.timeIntervalSince1970 ?? 0, size: v?.fileSize ?? 0)
    }

    static func document(_ url: URL, stamp: LibraryIndex.Stamp) throws -> LibraryDocument {
        let content = try Extractor.content(of: url)
        return LibraryDocument(kind: .file, ref: url.path, title: url.deletingPathExtension().lastPathComponent,
                               detail: PathGuard.display(url.deletingLastPathComponent().path),
                               modified: Date(timeIntervalSince1970: stamp.modified), size: stamp.size,
                               pieces: Chunker.pieces(content.sections, markdown: content.markdown))
    }
}

// MARK: Conversations with Claude

/// Claude Code keeps every session (AgentX's included) as JSON lines in
/// ~/.claude/projects. The Library keeps only what you typed and Claude's
/// replies: never tool calls or their output, which hold file contents and
/// command results.
enum LibraryConversations {
    static var folder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects", isDirectory: true) }

    /// Each session's transcript (not the helper agents' ones).
    static func transcripts(in folder: URL = folder) -> [String: LibraryIndex.Stamp] {
        let fm = FileManager.default
        var found: [String: LibraryIndex.Stamp] = [:]
        let projects = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for project in projects {
            let files = (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                     options: [.skipsHiddenFiles])) ?? []
            for file in files where file.pathExtension == "jsonl" && !file.lastPathComponent.hasPrefix("agent-") {
                found[file.path] = LibraryFolders.stamp(file)
            }
        }
        return found
    }

    struct Turn: Equatable {
        enum Who: String { case you = "You", claude = "Claude" }
        var who: Who
        var text: String
        var date: Date?
    }

    struct Parsed: Equatable {
        var sessionId: String
        var title: String
        var project: String?
        var turns: [Turn]
    }

    static func parse(_ data: Data, fallbackId: String) -> Parsed {
        var turns: [Turn] = []
        var customTitle: String?, summary: String?, project: String?, sessionId = fallbackId
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in data.split(separator: UInt8(ascii: "\n")) {
            // Most lines are tool traffic: skip them before parsing.
            guard line.count < 2_000_000, let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            switch type {
            case "custom-title": customTitle = (object["customTitle"] as? String) ?? customTitle
            case "summary": summary = (object["summary"] as? String) ?? summary
            case "user", "assistant":
                if object["isSidechain"] as? Bool == true || object["isMeta"] as? Bool == true { continue }
                if let id = object["sessionId"] as? String { sessionId = id }
                if project == nil { project = object["cwd"] as? String }
                let message = object["message"] as? [String: Any]
                let date = (object["timestamp"] as? String).flatMap { iso.date(from: $0) }
                let text = type == "user" ? typed(message?["content"]) : replied(message?["content"])
                guard let text, !text.isEmpty else { continue }
                turns.append(Turn(who: type == "user" ? .you : .claude, text: text, date: date))
            default: continue
            }
        }
        let first = turns.first { $0.who == .you }?.text.split(separator: "\n").first.map(String.init)
        let title = [customTitle, summary, first].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "Conversation"
        return Parsed(sessionId: sessionId, title: String(title.prefix(80)), project: project, turns: turns)
    }

    /// What you typed: plain text only, without what AgentX or Claude Code added
    /// (screen context, reminders, command output).
    static func typed(_ content: Any?) -> String? {
        var parts: [String] = []
        if let s = content as? String { parts = [s] }
        if let blocks = content as? [[String: Any]] {
            // A reply to a tool (tool_result) isn't something you typed.
            parts = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
        }
        let text = cleanTyped(parts.joined(separator: "\n"))
        return text.isEmpty ? nil : text
    }

    static func cleanTyped(_ raw: String) -> String {
        var t = QuotedText.withoutMarks(ScreenContext.split(raw).typed)
        for tag in ["system-reminder", "untrusted", "command-name", "command-message", "command-args", "local-command-stdout", "local-command-stderr", "local-command-caveat",
                    "task-notification", "agent-message", "bash-input", "bash-stdout", "bash-stderr"] {
            t = t.replacingOccurrences(of: "(?s)<\(tag)[^>]*>.*?</\(tag)>", with: "", options: .regularExpression)
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("Caveat:") || t.hasPrefix("[Request interrupted") || t.hasPrefix("This session is being continued from a previous conversation") { return "" }
        return t
    }

    /// Claude's words (not its tool calls or thinking).
    static func replied(_ content: Any?) -> String? {
        guard let blocks = content as? [[String: Any]] else { return (content as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// One section per day: "You: …" and "Claude: …" turns, dated.
    static func sections(_ parsed: Parsed, calendar: Calendar = .current) -> [Chunker.Section] {
        var sections: [Chunker.Section] = []
        var day: Date?, lines: [String] = []
        func flush() {
            guard !lines.isEmpty else { return }
            sections.append(Chunker.Section(text: lines.joined(separator: "\n\n"),
                                            locator: day.map { $0.formatted(date: .abbreviated, time: .omitted) }))
            lines = []
        }
        for turn in parsed.turns {
            let turnDay = turn.date.map { calendar.startOfDay(for: $0) }
            if turnDay != day, turnDay != nil { flush(); day = turnDay }
            lines.append("\(turn.who.rawValue): \(turn.text)")
        }
        flush()
        return sections
    }

    static func document(_ url: URL, stamp: LibraryIndex.Stamp) throws -> LibraryDocument? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Extractor.Failure.unreadable }
        let parsed = parse(data, fallbackId: url.deletingPathExtension().lastPathComponent)
        guard !parsed.turns.isEmpty else { return nil }
        return LibraryDocument(kind: .conversation, ref: ref(url), title: parsed.title, detail: projectName(parsed.project),
                               modified: Date(timeIntervalSince1970: stamp.modified), size: stamp.size,
                               pieces: Chunker.pieces(sections(parsed)))
    }

    /// `conversation:<path of the transcript>` (the session id is its file name).
    static func ref(_ url: URL) -> String { "conversation:" + url.path }

    static func sessionId(ref: String) -> String? {
        guard ref.hasPrefix("conversation:") else { return nil }
        return URL(fileURLWithPath: String(ref.dropFirst("conversation:".count))).deletingPathExtension().lastPathComponent
    }

    static func projectName(_ cwd: String?) -> String? {
        guard let cwd else { return nil }
        if cwd.contains("/Application Support/AgentX") { return "AgentX" }
        return PathGuard.display(cwd)
    }
}

// MARK: Apple Notes

/// Notes, read through Notes' own scripting (macOS asks you once). Locked
/// notes are never read.
enum LibraryNotes {
    static let field = "\u{1F}", record = "\u{1E}"

    struct Listing: Equatable {
        var id: String
        var modified: Double
    }

    /// Every unlocked note's id and when it changed.
    static func list() async throws -> [Listing] {
        let output = try await AppleScript.run("""
            on run argv
              set fs to character id 31
              set rs to character id 30
              tell application "Notes"
                set theIDs to id of every note
                set theDates to modification date of every note
                set theLocks to password protected of every note
              end tell
              set out to {}
              repeat with i from 1 to count of theIDs
                if not (item i of theLocks) then
                  set d to item i of theDates
                  set end of out to (item i of theIDs) & fs & (d as «class isot» as string)
                end if
              end repeat
              set AppleScript's text item delimiters to rs
              return out as text
            end run
            """, timeout: 120)
        return parseList(output)
    }

    static func parseList(_ output: String) -> [Listing] {
        output.components(separatedBy: record).compactMap { line in
            let parts = line.components(separatedBy: field)
            guard parts.count == 2, !parts[0].isEmpty else { return nil }
            return Listing(id: parts[0], modified: date(parts[1])?.timeIntervalSince1970 ?? 0)
        }
    }

    /// AppleScript's "2026-12-09T10:20:30" (local time, the same in every language).
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    struct Note: Equatable {
        var id: String
        var title: String
        var folder: String?
        var text: String
    }

    /// The text of these notes (a few at a time; each is one request to Notes).
    static func read(_ ids: [String]) async throws -> [Note] {
        guard !ids.isEmpty else { return [] }
        let output = try await AppleScript.run("""
            on run argv
              set fs to character id 31
              set rs to character id 30
              set out to {}
              tell application "Notes"
                repeat with theID in argv
                  try
                    set n to note id (theID as text)
                    if not (password protected of n) then
                      set folderName to ""
                      try
                        set folderName to name of container of n
                      end try
                      set end of out to (theID as text) & fs & (name of n) & fs & folderName & fs & (plaintext of n)
                    end if
                  end try
                end repeat
              end tell
              set AppleScript's text item delimiters to rs
              return out as text
            end run
            """, arguments: ids, timeout: 120)
        return parseNotes(output)
    }

    static func parseNotes(_ output: String) -> [Note] {
        output.components(separatedBy: record).compactMap { entry in
            let parts = entry.components(separatedBy: field)
            guard parts.count >= 4, !parts[0].isEmpty else { return nil }
            return Note(id: parts[0], title: parts[1], folder: parts[2].isEmpty ? nil : parts[2],
                        text: parts[3...].joined(separator: field))
        }
    }

    static func document(_ note: Note, modified: Double) -> LibraryDocument {
        LibraryDocument(kind: .note, ref: ref(note.id), title: note.title.isEmpty ? "Note" : note.title, detail: note.folder,
                        modified: Date(timeIntervalSince1970: modified), size: note.text.utf8.count,
                        pieces: Chunker.pieces([Chunker.Section(text: note.text, locator: nil)]))
    }

    static func ref(_ id: String) -> String { "note:" + id }

    /// Show the note in Notes.
    static func show(ref: String) async throws {
        guard ref.hasPrefix("note:") else { return }
        _ = try await AppleScript.run("""
            on run argv
              tell application "Notes"
                show note id (item 1 of argv)
                activate
              end tell
            end run
            """, arguments: [String(ref.dropFirst("note:".count))])
    }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: AutomationTarget.notes.rawValue).isEmpty
    }
}
