import Foundation

/// Something that went on beside the chat: a command or a helper Claude left running, or a message
/// from another session. Claude Code keeps its notes about these as messages of yours.
public struct SideTask: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case command, helper, message }
    public enum State: Sendable, Equatable { case running, done, failed, stopped }

    /// The tool call that started it, or the task's own id.
    public var id: String
    public var kind: Kind
    public var title: String
    public var state: State
    public var command: String?
    public var exitCode: Int?
    public var seconds: Double?
    /// What a helper or another session wrote.
    public var report: String?
    public var outputPath: String?

    init(id: String, kind: Kind, title: String, state: State, command: String? = nil, report: String? = nil) {
        (self.id, self.kind, self.title, self.state, self.command, self.report) = (id, kind, title, state, command, report)
    }

    /// Claude Code's note that one has ended, as it's kept in a session:
    /// "<task-notification>… <status>completed</status> <summary>Background command "Run the tests" completed (exit code 0)</summary> …".
    init?(note: String) {
        guard let summary = TranscriptBuilder.tag("summary", in: note) else { return nil }
        self.init(id: TranscriptBuilder.tag("tool-use-id", in: note) ?? TranscriptBuilder.tag("task-id", in: note), status: TranscriptBuilder.tag("status", in: note),
                  summary: summary, outputPath: TranscriptBuilder.tag("output-file", in: note))
        // A report can quote anything, its own closing tag included.
        if let start = note.range(of: "<result>"), let end = note.range(of: "</result>", options: .backwards), start.upperBound <= end.lowerBound {
            report = note[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        seconds = TranscriptBuilder.tag("duration_ms", in: note).flatMap(Double.init).map { $0 / 1000 }
    }

    /// The same from a running session. Nil for what Claude Code says isn't worth showing.
    init?(event: JSONValue) {
        guard event["skip_transcript"]?.bool != true, event["ambient"]?.bool != true, let summary = event["summary"]?.string else { return nil }
        self.init(id: event["tool_use_id"]?.string ?? event["task_id"]?.string, status: event["status"]?.string, summary: summary, outputPath: event["output_file"]?.string)
        seconds = (event["duration_ms"]?.number ?? event["usage"]?["duration_ms"]?.number).map { $0 / 1000 }
    }

    private init(id: String?, status: String?, summary: String, outputPath: String?) {
        // The name is in quotes, and what happened is around it.
        let quoted = summary.firstMatch(of: #/(?s)^([^"]*)"(.+)"([^"]*)$/#)
        let around = quoted.map { "\($0.1) \($0.3)" } ?? summary
        let state: State = switch status {
        case "failed": .failed
        case "killed", "stopped": .stopped
        default: .done
        }
        self.init(id: id ?? UUID().uuidString, kind: around.hasPrefix("Agent") ? .helper : .command, title: quoted.map { String($0.2) } ?? summary, state: state)
        exitCode = around.firstMatch(of: #/exit code (\d+)/#).flatMap { Int($0.1) }
        self.outputPath = outputPath
    }

    /// The start of one: Claude Code answers the call right away and lets it run on.
    init?(started call: ToolCall) {
        guard !call.isError, let result = call.result?.prefix(200) else { return nil }
        let isHelper = result.hasPrefix("Async agent launched")
        guard isHelper || result.hasPrefix("Command ") && result.contains(#/background(ed)?\b.*\bID: \w/#) else { return nil }
        let input = call.input
        self.init(id: call.id, kind: isHelper ? .helper : .command, title: input["description"]?.string ?? input["command"]?.string ?? "Background task",
                  state: .running, command: input["command"]?.string)
    }

    /// "4s", "1m 05s", "2h 03m"
    static func time(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded()))
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(two(s % 60))s" : "\(s / 3600)h \(two(s / 60 % 60))m"
    }

    /// The end of what it wrote, which Claude Code keeps in a temporary folder until the Mac restarts.
    /// Only a file of its kind, whatever a session's record says.
    static func output(at path: String, limit: Int = 24_000) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let parts = url.path.split(separator: "/").drop { $0 == "private" }.map(String.init)
        guard parts.first == "tmp", parts.dropFirst().first?.hasPrefix("claude") == true, parts.dropLast().last == "tasks", url.pathExtension == "output",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url), let size = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        guard (try? file.seek(toOffset: start)) != nil, let data = try? file.readToEnd() ?? Data() else { return nil }
        var text = TranscriptBuilder.withoutColours(String(decoding: data, as: UTF8.self))
        if start > 0 { text = "…" + (text.firstIndex(of: "\n").map { String(text[$0...]) } ?? text) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Your words, apart from what you replied to.
enum QuotedText {
    enum Part: Equatable, Sendable { case quote(String), words(String) }

    /// "> " starts a quoted line, as in Markdown and email.
    static func parts(of text: String) -> [Part] {
        var parts: [Part] = [], lines: [Substring] = [], inQuote = false
        func close() {
            let block = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !block.isEmpty { parts.append(inQuote ? .quote(block) : .words(block)) }
            lines = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let isQuote = line.hasPrefix("> ") || line == ">"
            if isQuote != inQuote { close(); inQuote = isQuote }
            lines.append(isQuote ? line.dropFirst(2) : line)
        }
        close()
        return parts
    }

    /// Without the marks the Claude app puts in front of each reply ("<!-- reply 1 -->").
    static func withoutMarks(_ text: String) -> String {
        guard text.contains("<!-- reply") else { return text }
        return text.replacing(#/(?m)^<!-- reply \d+ -->[ \t]*\n?/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
