import Foundation
import Testing
@testable import AgentXKit

@Suite("What Claude Code keeps as your messages")
struct SideTaskTests {
    private func user(_ text: String, from: JSONValue = ["kind": "human"], at time: String? = nil, more: [String: JSONValue] = [:]) -> JSONValue {
        .object(["type": "user", "uuid": .string(UUID().uuidString), "origin": from, "timestamp": time.map(JSONValue.string) ?? .null,
                 "message": ["role": "user", "content": .string(text)]].merging(more) { $1 })
    }
    private func call(_ id: String, _ input: JSONValue, answer: String, at time: String) -> [JSONValue] {
        [["type": "assistant", "uuid": .string("a-" + id), "timestamp": .string(time),
          "message": ["role": "assistant", "content": [["type": "tool_use", "id": .string(id), "name": "Bash", "input": input]]]],
         ["type": "user", "uuid": .string("r-" + id), "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": .string(id), "content": .string(answer)]]]]]
    }
    private func ended(_ id: String, _ status: String, _ summary: String, more: String = "") -> String {
        "<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>\(id)</tool-use-id>\n<output-file>/private/tmp/claude-501/p/s/tasks/b1.output</output-file>\n<status>\(status)</status>\n<summary>\(summary)</summary>\n\(more)</task-notification>"
    }
    private let task: JSONValue = ["kind": "task-notification"]

    @Test func aBackgroundCommandIsARowWithItsNameAndTime() throws {
        var b = TranscriptBuilder()
        for m in call("t1", ["command": "make", "description": "Build it"], answer: "Command running in background with ID: b1. Output is being written to: /x", at: "2026-12-22T10:00:00.000Z") { b.add(m) }
        #expect(b.tasks.map(\.state) == [.running] && b.tasks.first?.title == "Build it")
        b.add(user(ended("t1", "completed", #"Background command "Build it, then "check" it" completed (exit code 0)"#), from: task, at: "2026-12-22T10:01:47.200Z"))
        guard case .background(let row) = try #require(b.items.last).kind else { Issue.record("not a row"); return }
        #expect(row.title == #"Build it, then "check" it"# && row.kind == .command && row.state == .done && row.exitCode == 0 && row.command == "make")
        #expect(SideTask.time(try #require(row.seconds)) == "1m 47s")
        #expect(b.tasks == [row] && !b.items.contains(where: \.isYours))
    }

    @Test func howOneEnded() throws {
        #expect(SideTask(note: ended("t", "failed", #"Background command "Test" failed with exit code 2"#)).map { [$0.state == .failed, $0.exitCode == 2, $0.title == "Test"] } == [true, true, true])
        #expect(SideTask(note: ended("t", "killed", #"Background command "Test" was stopped"#))?.state == .stopped)
        let helper = try #require(SideTask(note: ended("t", "completed", #"Agent "Look it up" finished"#, more: "<result>It says <result>x</result>.</result>\n<usage><duration_ms>65000</duration_ms></usage>\n")))
        #expect(helper.kind == .helper && helper.title == "Look it up" && helper.report == "It says <result>x</result>." && helper.seconds == 65)
        #expect(SideTask(note: ended("t", "completed", "Something new"))?.title == "Something new")
        #expect([0.2, 9.6, 65, 3_600, 7_380].map(SideTask.time) == ["1s", "10s", "1m 05s", "1h 00m", "2h 03m"])
    }

    @Test func aRunningSessionSaysItToo() {
        var b = TranscriptBuilder()
        for m in call("t1", ["command": "make"], answer: "Command did not complete within its 120s timeout and was moved to the background (ID: b1).", at: "2026-12-22T10:00:00.000Z") { b.add(m, live: true) }
        func event(_ tool: JSONValue) -> JSONValue {
            ["type": "system", "subtype": "task_notification", "uuid": .string(UUID().uuidString), "task_id": "b1", "tool_use_id": tool, "status": "failed", "summary": #"Background command "Make" failed with exit code 1"#, "output_file": "/x", "duration_ms": 4000]
        }
        b.add(event("another"), live: true)   // it ran while Claude waited: its call shows the answer
        #expect(b.items.count == 1)
        b.add(event("t1"), live: true)
        #expect(b.items.count == 2 && b.tasks.map(\.state) == [.failed] && b.tasks.first?.seconds == 4)
        // The same note, as the text Claude gets: not twice.
        b.add(user(ended("t1", "failed", #"Background command "Make" failed with exit code 1"#), from: task), live: true)
        #expect(b.items.count == 2)
    }

    @Test func aReplyKeepsWhatItAnswersAndNotItsMark() {
        var b = TranscriptBuilder()
        b.add(user("<!-- reply 1 -->\n> Fix it now?\n\nYes\n\n<!-- reply 2 -->\n> And this?\n> Or that?\n\nThat"))
        #expect(b.items.map(\.kind) == [.user("> Fix it now?\n\nYes\n\n> And this?\n> Or that?\n\nThat")])
        #expect(QuotedText.parts(of: "> Fix it now?\n\nYes\n\n> And this?\n> Or that?\n\nThat") == [.quote("Fix it now?"), .words("Yes"), .quote("And this?\nOr that?"), .words("That")])
        #expect(QuotedText.parts(of: "a > b\n>c\n\nd") == [.words("a > b\n>c\n\nd")])
        #expect(QuotedText.withoutMarks("what does <!-- reply 1 --> mean") == "what does <!-- reply 1 --> mean")
    }

    @Test func onlyYourWordsAreYours() throws {
        var b = TranscriptBuilder()
        b.add(user("Base directory for this skill: /x", more: ["is_meta": true]))
        b.add(user("<system-reminder>internal</system-reminder>\n<system-reminder>more</system-reminder>\nWhat's next?"))
        b.add(user("<system-reminder>cut off"))
        #expect(b.items.map(\.kind) == [.user("What's next?")])
        // What you ran yourself looks like what Claude runs.
        b.add(user("<bash-input>git status</bash-input><bash-stdout>\u{1B}[32mclean\u{1B}[0m</bash-stdout><bash-stderr></bash-stderr>"))
        guard case .tool(let ran) = try #require(b.items.last).kind else { Issue.record("not a command"); return }
        #expect(ran.name == "Bash" && ran.input["command"]?.string == "git status" && ran.result == "clean" && ran.isFinished)
        // From another session, and from something that starts by itself.
        b.add(user(#"<agent-message from="x">The <b>answer</b> is 4.</agent-message>"#, from: ["kind": "peer", "name": "Research"]))
        b.add(user("Time to check the build.", from: ["kind": "task-notification"]))
        let notes = b.items.suffix(2).compactMap { if case .background(let t) = $0.kind { t } else { nil } }
        #expect(notes.map(\.title) == ["Message from Research", "Message Claude got automatically"] && notes.map(\.report) == ["The <b>answer</b> is 4.", "Time to check the build."])
        b.add(user("<side-sessions-event>One has ended.</side-sessions-event>"))
        guard case .background(let news) = try #require(b.items.last).kind else { Issue.record("not a note"); return }
        #expect(news.kind == .message && news.report == "One has ended.")
        // You can still write about these.
        b.add(user("<task-notification> is what I see in the chat"))
        #expect(b.items.last?.kind == .user("<task-notification> is what I see in the chat"))
        #expect(b.items.count(where: \.isYours) == 2)
    }

    @Test func picturesAreOneLineUnderYourWords() {
        func message(_ pictures: Int, _ text: String?) -> [TranscriptKind] {
            var b = TranscriptBuilder()
            let blocks = Array(repeating: JSONValue.object(["type": "image"]), count: pictures) + (text.map { [["type": "text", "text": .string($0)]] } ?? [])
            b.add(["type": "user", "uuid": "u", "origin": ["kind": "human"], "message": ["role": "user", "content": .array(blocks)]])
            return b.items.map(\.kind)
        }
        #expect(message(3, "Why?") == [.user("Why?\n\n(Attached 3 pictures)")])
        #expect(ScreenContext.notes(in: "Why?\n\n(Attached 3 pictures)").notes == ["Attached 3 pictures"])
        #expect(message(1, "Why?") == [.user("Why?\n\n(Attached a picture)")])
        #expect(message(1, nil) == [.user(TranscriptBuilder.picture)])
        var after = TranscriptBuilder()
        after.add(["type": "user", "uuid": "u", "message": ["role": "user", "content": [["type": "text", "text": "Look"], ["type": "image"]]]])
        #expect(after.items.map(\.kind) == [.user("Look\n\n(Attached a picture)")])
    }

    @Test func onlyItsOwnOutputIsRead() throws {
        let folder = URL(fileURLWithPath: "/private/tmp/claude-agentx-test-\(UUID().uuidString)"), tasks = folder.appendingPathComponent("tasks")
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = tasks.appendingPathComponent("b1.output"), other = folder.appendingPathComponent("secret.output"), link = tasks.appendingPathComponent("b2.output")
        try Data("first\n\u{1B}[31mlast\u{1B}[0m\n".utf8).write(to: file)
        try Data("secret".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        #expect(SideTask.output(at: file.path) == "first\nlast")
        #expect(SideTask.output(at: file.path, limit: 14)?.hasPrefix("…") == true)
        for path in [other.path, link.path, tasks.path + "/../secret.output", tasks.path + "/none.output", "/etc/hosts", ""] { #expect(SideTask.output(at: path) == nil, "\(path)") }
    }

    @Test @MainActor func earlierOnesCountOnce() {
        let c = Conversation(id: "c", sessionId: "c", cwd: "/p", title: "t")
        let start = call("t1", ["command": "make"], answer: "Command running in background with ID: b1.", at: "2026-12-22T10:00:00.000Z")
        c.showEarlier(start, more: false)
        #expect(c.backgroundTasks.map(\.state) == [.running])
        c.loadHistory([user(ended("t1", "completed", #"Background command "Make" completed (exit code 0)"#), from: task)])
        c.showEarlier(start, more: false)
        #expect(c.backgroundTasks.map(\.state) == [.done])
    }
}
