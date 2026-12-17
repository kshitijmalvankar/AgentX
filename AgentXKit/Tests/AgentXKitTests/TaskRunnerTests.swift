import AppKit
import Foundation
import Testing
@testable import AgentXKit

/// The runner with a stand-in for Claude: messages it would send are collected instead.
@MainActor
private final class Harness {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-runner-\(UUID().uuidString)")
    let sessions = SessionStore(client: AgentClient())
    let store: TaskStore
    let runner: TaskRunner
    var sent: [String] = []
    var notices: [String] = []
    var log: [String] = []
    var weekly: Double? = 0.2

    init() {
        store = TaskStore(directory: dir)
        runner = Self.makeRunner(store: store, sessions: sessions)
        wire(runner)
    }

    static func makeRunner(store: TaskStore, sessions: SessionStore) -> TaskRunner {
        TaskRunner(store: store, sessions: sessions)
    }

    func wire(_ runner: TaskRunner) {
        runner.send = { [weak self] text, _ in self?.sent.append(text) }
        runner.notify = { [weak self] title, _ in self?.notices.append(title) }
        runner.record = { [weak self] action, _, _ in self?.log.append(action) }
        runner.weeklyUsage = { [weak self] in self?.weekly }
        sessions.onApprovalRequested = { [weak runner] in runner?.approvalRequested($0) }
        sessions.onApprovalAnswered = { [weak runner] request, _ in runner?.approvalAnswered(request) }
    }

    /// Let tasks the runner started finish (it sends "keep going" from a Task).
    func settle(until condition: () -> Bool = { false }) async {
        for _ in 0..<50 where !condition() { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

private func todo(_ items: [(String, String)]) -> JSONValue {
    ["type": "assistant", "parent_tool_use_id": nil, "message": ["role": "assistant", "content": [
        ["type": "tool_use", "id": .string(UUID().uuidString), "name": "TodoWrite",
         "input": ["todos": .array(items.map { ["content": .string($0.0), "activeForm": .string($0.0 + "…"), "status": .string($0.1)] })]],
    ]]]
}

private func result(seconds: Double = 60, error: String? = nil) -> JSONValue {
    ["type": "result", "subtype": error == nil ? "success" : "error_during_execution", "duration_ms": .number(seconds * 1000),
     "is_error": .bool(error != nil), "result": .optional(error)]
}

@Suite("Long task runner")
@MainActor
struct TaskRunnerTests {
    @Test func aTaskKeepsGoingUntilClaudeSaysItsDone() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/cli", goal: "Add a CLI with tests",
                                                  limits: .init(), mode: .auto))
        #expect(h.sent == ["Add a CLI with tests"])
        #expect(c.taskGoal == "Add a CLI with tests")
        #expect(c.permissionMode == .auto)
        let task = try #require(h.store.tasks.first)
        #expect(task.isWorking)
        #expect(h.runner.isKeepingAwake)

        h.runner.observe(c, todo([("Write the CLI", "in_progress"), ("Write tests", "pending")]))
        #expect(h.store.tasks.first?.progress.countLabel == "0 of 2")
        h.runner.turnFinished(c, result: result(seconds: 90))
        await h.settle { h.sent.count == 2 }
        #expect(h.sent.last == TaskRunner.keepGoing)
        #expect(h.store.tasks.first?.autoContinues == 1)
        #expect(h.store.tasks.first?.workSeconds == 90)

        h.runner.observe(c, todo([("Write the CLI", "completed"), ("Write tests", "completed")]))
        h.runner.taskFinished(c, summary: "Added the CLI and four tests.", blocked: false)
        h.runner.turnFinished(c, result: result(seconds: 30))
        let done = try #require(h.store.tasks.first)
        #expect(done.status == .finished(summary: "Added the CLI and four tests.", blocked: false))
        #expect(done.progress.countLabel == "2 of 2")
        #expect(c.taskGoal == nil)
        #expect(!h.runner.isKeepingAwake)
        #expect(h.notices.last == "Add a CLI with tests is done")
        #expect(h.log == ["started", "finished"])
        #expect(h.sent.count == 2, "nothing more is sent after it's done")
    }

    @Test func aQuestionWaitsForYouAndTheAnswerPutsItBackToWork() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .assistant, cwd: "", goal: "Sort my Downloads", limits: .init()))
        c.liveHandle = "h1"
        let asking = Task {
            try await h.sessions.handleRequest("permission.request", params: [
                "handle": "h1", "toolName": "AskUserQuestion", "input": ["questions": []],
            ], id: "q1")
        }
        await h.settle { !h.sessions.approvals.isEmpty }
        #expect(h.store.tasks.first?.status == .needsYou("Claude asked you a question"))
        #expect(!h.runner.isKeepingAwake, "waiting for you lets the Mac sleep")

        h.sessions.answer(approvalID: "q1", .deny("Use folders by type"))
        _ = try await asking.value
        #expect(h.store.tasks.first?.isWorking == true)
        #expect(h.runner.isKeepingAwake)
    }

    @Test func theFiveHourLimitWaitsAndTheWeeklyLimitStops() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/a", goal: "Refactor", limits: .init()))
        let resets = Date().addingTimeInterval(3600)
        h.runner.observe(c, ["type": "rate_limit_event", "rate_limit_info": [
            "status": "rejected", "rateLimitType": "five_hour", "resetsAt": .number(resets.timeIntervalSince1970)]])
        h.runner.turnFinished(c, result: result(error: "Claude usage limit reached"))
        guard case .waitingForPlan(let until) = h.store.tasks.first?.status else {
            Issue.record("expected to wait for the plan"); return
        }
        #expect(abs(until.timeIntervalSince(resets) - 60) < 2)
        #expect(h.store.tasks.first?.interruptions.isEmpty == true, "a plan limit isn't a failure")
        #expect(h.notices.last == "Refactor is waiting")

        let other = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/b", goal: "Docs", limits: .init()))
        h.weekly = 0.8
        h.runner.turnFinished(other, result: result())
        #expect(h.store.tasks.first?.status == .stopped(reason: "your weekly plan usage reached 75%"))
    }

    @Test func quittingPausesAndTheNextLaunchCarriesOn() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/q", goal: "Port the tests", limits: .init()))
        c.sessionId = "session-1"
        h.runner.sessionStarted(c)
        h.runner.pauseForQuit()
        #expect(h.store.tasks.first?.status == .paused(reason: "AgentX was closed", resumeOnLaunch: true))
        #expect(!h.runner.isKeepingAwake)

        // Next launch: a new store and runner read tasks.json.
        let sessions = SessionStore(client: AgentClient())
        let store = TaskStore(directory: h.dir)
        let runner = TaskRunner(store: store, sessions: sessions)
        var sent: [String] = []
        runner.send = { text, conversation in sent.append("\(conversation.id): \(text)") }
        await runner.resumeAll()
        #expect(sent == ["session-1: \(TaskRunner.resumeAfterQuit)"], "the same session carries on")
        #expect(store.tasks.first?.isWorking == true)
        #expect(store.tasks.first?.conversationID == "session-1")
        #expect(sessions.conversations["session-1"]?.taskGoal == "Port the tests")
        #expect(store.tasks.first?.interruptions.isEmpty == true, "quitting on purpose isn't an interruption")
    }

    @Test func aCrashCountsAsAnInterruptionAndStopEverythingIsFinal() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/c", goal: "Upgrade deps", limits: .init()))
        c.sessionId = "session-2"
        h.runner.sessionStarted(c)
        // AgentX crashed: the task is still marked working when it starts again.
        let store = TaskStore(directory: h.dir)
        let sessions = SessionStore(client: AgentClient())   // the runner holds it weakly, like AppModel's
        let runner = TaskRunner(store: store, sessions: sessions)
        var sent = 0
        runner.send = { _, _ in sent += 1 }
        await runner.resumeAll()
        #expect(sent == 1)
        #expect(store.tasks.first?.interruptions.count == 1)

        runner.stopAll(reason: "you pressed Stop Everything")
        #expect(store.tasks.first?.status == .stopped(reason: "you pressed Stop Everything"))
        await runner.resumeAll()
        #expect(sent == 1, "a stopped task doesn't carry on by itself")
    }

    @Test func theProcessDyingMidWorkRetriesThenPauses() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/d", goal: "Fix flaky test", limits: .init()))
        h.runner.sessionEnded(c, error: "the agent engine stopped")
        #expect(h.store.tasks.first?.isWorking == true, "it tries again after a pause")
        #expect(h.store.tasks.first?.interruptions.count == 1)
        h.runner.sessionEnded(c, error: "the agent engine stopped")
        h.runner.sessionEnded(c, error: "the agent engine stopped")
        #expect(h.store.tasks.first?.status == .paused(reason: "it was interrupted 3 times in an hour", resumeOnLaunch: false))
        #expect(!h.runner.isKeepingAwake)
    }

    @Test func pressingStopInTheConversationPausesTheTask() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/e", goal: "Write docs", limits: .init()))
        h.runner.interrupted(c)
        h.runner.turnFinished(c, result: result(error: "Interrupted"))
        #expect(h.store.tasks.first?.status == .paused(reason: "you stopped it", resumeOnLaunch: false))
        #expect(h.sent.count == 1)

        let id = try #require(h.store.tasks.first?.id)
        await h.runner.resume(id)
        #expect(h.store.tasks.first?.isWorking == true)
        #expect(h.sent.last == TaskRunner.keepGoing)
    }

    @Test func thePhoneAndTranscriptShowTheTask() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = try #require(await h.runner.start(kind: .coding, cwd: "/tmp/g", goal: "Bump the version", limits: .init()))
        h.runner.observe(c, todo([("Edit the plist", "completed"), ("Tag the release", "in_progress")]))
        let rows = RemoteSnapshotBuilder.conversations(h.sessions, tasks: h.store)
        #expect(rows.first { $0.id == c.id }?.state == "Task · 1 of 2 · Tag the release…")

        let line = ToolPresentation.activity(name: "mcp__agentx__task_finished",
                                             input: ["summary": "Bumped to 2.1\nTagged v2.1", "outcome": "done"], cwd: nil)
        #expect(line.title == "Finished the task")
        #expect(line.detail == "Bumped to 2.1")
    }

    @Test func anExistingConversationBecomesATask() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        let c = Conversation(id: "session-3", sessionId: "session-3", cwd: "/tmp/f", title: "Old chat")
        h.sessions.insert(c)
        await h.runner.makeTask(of: c, goal: "Finish the migration", limits: .init(maxWorkMinutes: 60))
        #expect(h.sent == [TaskRunner.convert("Finish the migration")])
        #expect(c.taskGoal == "Finish the migration")
        #expect(h.store.tasks.first?.sessionId == "session-3")
        #expect(h.store.tasks.first?.limits.maxWorkMinutes == 60)
        // Only one task per conversation at a time.
        await h.runner.makeTask(of: c, goal: "Something else", limits: .init())
        #expect(h.store.tasks.count == 1)
    }
}

@Suite("Quitting while a task works")
struct QuitKindTests {
    @Test func youQuittingAsks() {
        #expect(QuitKind.from(hasEvent: false, reason: nil, senderPID: nil, sender: nil) == .user, "⌘Q and the menu bar's Quit")
        #expect(QuitKind.from(hasEvent: true, reason: nil, senderPID: 300, sender: "com.apple.dock") == .user, "the Dock's Quit")
        #expect(QuitKind.from(hasEvent: true, reason: nil, senderPID: getpid(), sender: nil) == .user, "AgentX itself")
    }

    @Test func logoutRestartAndShutdownDontAsk() {
        for reason in [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown] {
            #expect(QuitKind.from(hasEvent: true, reason: OSType(reason), senderPID: 400, sender: "com.apple.loginwindow") == .system)
        }
    }

    @Test func anotherProgramQuittingDoesntWait() {
        #expect(QuitKind.from(hasEvent: true, reason: nil, senderPID: 500, sender: nil) == .script, "osascript, the installer")
        #expect(QuitKind.from(hasEvent: true, reason: nil, senderPID: 501, sender: "com.example.updater") == .script)
    }
}

@Suite("Long task banner")
struct TaskBannerTests {
    @Test func theSummaryOpensWithItsFirstParagraph() {
        let summary = "I added `calc.py` and committed it.\nAll 4 tests pass.\n\n- **Behaviour:** prints 5\n- **Tests:** four"
        #expect(TaskBanner.firstParagraph(summary) == "I added `calc.py` and committed it. All 4 tests pass.")
        #expect(TaskBanner.firstParagraph("- only a list\n- here") == "")
        #expect(String(TaskBanner.markdown("I added **calc.py**").characters) == "I added calc.py")
    }
}

@Suite("Long task names")
struct LongTaskNameTests {
    @Test func longGoalsAreCutAtAWord() {
        #expect(LongTask.shorten("Add a CLI with tests") == "Add a CLI with tests")
        let long = "Create a small Python command-line calculator in calc.py with add, subtract and multiply"
        #expect(LongTask.shorten(long) == "Create a small Python command-line calculator…")
        #expect(LongTask.shorten("Line one\nline two") == "Line one line two")
    }
}
