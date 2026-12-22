import Foundation

/// Splits what arrives on a pipe into lines. A long line comes in many pieces,
/// so it only searches the new ones: a chat's history is several MB on one line.
struct LineBuffer {
    private var data = Data()
    /// How much of `data` is known to hold no line end.
    private var searched = 0

    /// The lines this piece completes, without their line ends. Empty lines are left out.
    mutating func append(_ piece: Data) -> [Data] {
        data.append(piece)
        var ends: [Int] = []
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            while searched < bytes.count, let hit = memchr(base + searched, 0x0A, bytes.count - searched) {
                let end = UnsafeRawPointer(hit) - base
                ends.append(end)
                searched = end + 1
            }
        }
        searched = data.count
        guard let last = ends.last else { return [] }
        var lines: [Data] = [], start = 0
        for end in ends {
            if end > start { lines.append(data.subdata(in: start..<end)) }
            start = end + 1
        }
        data = data.subdata(in: (last + 1)..<data.count)
        searched = data.count
        return lines
    }
}

/// Writes messages to agent-core, one per line and in order, on its own queue.
/// A message with pictures is several MB, which would hold up the app if the
/// engine is slow to read it. If the engine is gone, a write fails here instead
/// of ending AgentX.
final class PipeWriter: Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "dev.agentx.engine.write", qos: .userInitiated)

    init(_ handle: FileHandle) {
        self.handle = handle
        // Without this, writing to a program that quit sends AgentX SIGPIPE, which ends it.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /// `failed` hears about a message that couldn't be sent.
    func write(_ message: JSONValue, failed: @escaping @Sendable (String) -> Void = { _ in }) {
        queue.async { [handle] in
            guard let line = Self.line(message) else { return failed("AgentX couldn't write this message as JSON.") }
            do { try handle.write(contentsOf: line) } catch { failed("The agent engine isn't reading messages any more.") }
        }
    }

    /// Close the pipe once everything before it has been written. The engine then quits by itself.
    func close() {
        queue.async { [handle] in try? handle.close() }
    }

    /// One JSON line for agent-core. U+2028 and U+2029 (which emails can
    /// contain, and JSON allows raw) are escaped so nothing reading lines can
    /// mistake them for line ends.
    static func line(_ message: JSONValue) -> Data? {
        guard let encoded = try? JSONEncoder().encode(message) else { return nil }
        var out = Data(capacity: encoded.count + 1)
        encoded.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var copied = 0, from = 0
            while from < bytes.count, let hit = memchr(base + from, 0xE2, bytes.count - from) {
                let i = UnsafeRawPointer(hit) - base
                from = i + 1
                guard i + 2 < bytes.count, bytes[i + 1] == 0x80, bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9 else { continue }
                out.append(contentsOf: bytes[copied..<i])
                out.append(contentsOf: (bytes[i + 2] == 0xA8 ? "\\u2028" : "\\u2029").utf8)
                copied = i + 3
                from = copied
            }
            out.append(contentsOf: bytes[copied...])
        }
        out.append(0x0A)
        return out
    }
}
