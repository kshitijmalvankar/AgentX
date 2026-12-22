import Foundation
import Testing
@testable import AgentXKit

@Suite("Engine pipe")
struct EnginePipeTests {
    @Test func linesComeOutWholeHoweverTheyArrive() {
        let text = Data("{\"a\":1}\n\n{\"b\":\"é\u{2028}\"}\nlast".utf8)
        for size in 1...text.count {
            var buffer = LineBuffer(), lines: [String] = []
            for start in stride(from: 0, to: text.count, by: size) {
                // A slice whose indices don't start at 0, as pipes can give.
                lines += buffer.append(text[start..<min(start + size, text.count)]).map { String(decoding: $0, as: UTF8.self) }
            }
            #expect(lines == ["{\"a\":1}", "{\"b\":\"é\u{2028}\"}"], "in pieces of \(size)")
            #expect(buffer.append(Data()).isEmpty)
            #expect(buffer.append(Data("\n".utf8)) == [Data("last".utf8)])
        }
    }

    /// A chat's history with pictures. This took 25 seconds when each piece was searched from the start.
    @Test func aVeryLongLineIsQuick() {
        let piece = Data(repeating: 0x78, count: 65_536), start = ContinuousClock.now
        var buffer = LineBuffer()
        for _ in 0..<500 { #expect(buffer.append(piece).isEmpty) }
        #expect(buffer.append(Data([0x0A])).first?.count == 500 * 65_536)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    /// Nobody reads until everything is written, and a pipe holds only 64 KB: a write that waited
    /// for the reader would never come back. (No stopwatch: that measures how busy the Mac is.)
    @Test(.timeLimit(.minutes(1))) func messagesArriveInOrderAndABigOneDoesntHoldUpTheCaller() async throws {
        let pipe = Pipe(), writer = PipeWriter(pipe.fileHandleForWriting)
        writer.write(["n": 0, "picture": .string(String(repeating: "x", count: 6_000_000))])
        for n in 1..<50 { writer.write(["n": .number(Double(n))]) }
        writer.close()
        let received = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        let numbers = try received.split(separator: 0x0A).map { try JSONValue.parse(Data($0))["n"]?.int }
        #expect(numbers == Array(0..<50))
    }

    @Test func writingToAnEngineThatQuitFailsWithoutEndingAgentX() async throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        let quit = OneShot(), failed = OneShot()
        process.terminationHandler = { _ in quit.fire() }
        try process.run()
        let writer = PipeWriter(pipe.fileHandleForWriting)
        kill(process.processIdentifier, SIGKILL)
        await quit.wait()
        try pipe.fileHandleForReading.close()
        writer.write(["x": 1]) { _ in failed.fire() }
        await failed.wait()
        writer.close()
        writer.write(["x": 1])   // and after closing
    }

    @Test func aNumberJSONCantHoldIsReported() async {
        let writer = PipeWriter(Pipe().fileHandleForWriting), failed = OneShot()
        writer.write(["x": .number(.nan)]) { _ in failed.fire() }
        await failed.wait()
    }
}

@Suite("Sending messages", .timeLimit(.minutes(1)))
@MainActor
struct SendingTests {
    @Test func twoQuickMessagesStartOneProcess() async {
        let client = AgentClient(), store = SessionStore(client: client)
        var calls: [String] = []
        client.standIn = { method, params in
            if method == "session.start" { try? await Task.sleep(for: .milliseconds(80)) }
            if method == "session.start" || method == "session.send" { calls.append("\(method) \(params["prompt"]?.string ?? params["text"]?.string ?? "")") }
            return method == "session.start" ? ["handle": "h1"] : [:]
        }
        let c = Conversation(id: "c", kind: .assistant, sessionId: nil, cwd: "/tmp", title: "t")
        c.historyLoaded = true
        store.insert(c)
        async let first = store.send("one", in: c)
        async let second = store.send("two", in: c)
        async let third = store.send("three", in: c)
        _ = await (first, second, third)
        #expect(calls.count == 3 && calls.filter { $0.hasPrefix("session.start") }.count == 1, "\(calls)")
        #expect(c.items.filter(\.isYours).count == 3 && c.sending == nil)
    }

    @Test func stoppingAChatThatIsStartingStopsIt() async {
        let client = AgentClient(), store = SessionStore(client: client)
        var closed: [String] = []
        client.standIn = { method, params in
            if method == "session.start" { try? await Task.sleep(for: .milliseconds(80)); return ["handle": "h1"] }
            if method == "session.close" { closed.append(params["handle"]?.string ?? "") }
            return [:]
        }
        let c = Conversation(id: "c", kind: .assistant, sessionId: nil, cwd: "/tmp", title: "t")
        c.historyLoaded = true
        store.insert(c)
        let sending = Task { await store.send("one", in: c) }
        while c.sending == nil { await Task.yield() }
        #expect(!c.isLive && store.liveOrStarting.count == 1)
        await store.stop(c)
        #expect(closed == ["h1"])
        _ = await sending.value
    }
}
