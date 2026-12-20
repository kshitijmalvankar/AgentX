import Foundation
import Testing
@testable import AgentXKit

private func assistant(_ blocks: [JSONValue], parent: JSONValue = nil) -> JSONValue {
    ["type": "assistant", "parent_tool_use_id": parent, "message": ["role": "assistant", "content": .array(blocks)]]
}

private func user(_ blocks: [JSONValue], structured: JSONValue? = nil) -> JSONValue {
    var message: [String: JSONValue] = ["type": "user", "parent_tool_use_id": nil, "message": ["role": "user", "content": .array(blocks)]]
    if let structured { message["tool_use_result"] = structured }
    return .object(message)
}

private func toolUse(_ name: String, id: String, _ input: JSONValue) -> JSONValue {
    ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
}

private func toolResult(_ id: String, _ text: String, isError: Bool = false) -> JSONValue {
    ["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(isError)]
}

@Suite("Long task progress")
struct TaskProgressTests {
    @Test func todoWriteReplacesTheWholeList() {
        var tracker = TaskProgressTracker()
        let changed = tracker.apply(assistant([toolUse("TodoWrite", id: "t1", ["todos": [
            ["content": "Write the parser", "activeForm": "Writing the parser", "status": "completed"],
            ["content": "Run the tests", "activeForm": "Running the tests", "status": "in_progress"],
            ["content": "Update the README", "activeForm": "Updating the README", "status": "pending"],
        ]])]))
        #expect(changed)
        #expect(tracker.progress.countLabel == "1 of 3")
        #expect(tracker.progress.current == "Running the tests")

        tracker.apply(assistant([toolUse("TodoWrite", id: "t2", ["todos": [
            ["content": "Write the parser", "activeForm": "", "status": "completed"],
            ["content": "Run the tests", "activeForm": "", "status": "completed"],
        ]])]))
        #expect(tracker.progress.countLabel == "2 of 2")
        #expect(tracker.progress.current == nil)
        #expect(tracker.progress.fraction == 1)
    }

    @Test func taskToolsAreReplayedOneByOne() {
        var tracker = TaskProgressTracker()
        tracker.apply(assistant([
            toolUse("TaskCreate", id: "c1", ["subject": "Add the CLI", "description": "…", "activeForm": "Adding the CLI"]),
            toolUse("TaskCreate", id: "c2", ["subject": "Write tests", "description": "…"]),
            toolUse("TaskCreate", id: "c3", ["subject": "Spike", "description": "…"]),
        ]))
        #expect(tracker.progress.total == 0, "items count once their result gives them an id")
        // Live: the id comes as data. From history: only the text has it.
        tracker.apply(user([toolResult("c1", "Task #1 created successfully: Add the CLI")], structured: ["task": ["id": "1", "subject": "Add the CLI"]]))
        tracker.apply(user([toolResult("c2", "Task #2 created successfully: Write tests")]))
        tracker.apply(user([toolResult("c3", "Task #3 created successfully: Spike")]))
        #expect(tracker.progress.items.map(\.id) == ["1", "2", "3"])

        tracker.apply(assistant([toolUse("TaskUpdate", id: "u1", ["taskId": "1", "status": "in_progress"])]))
        #expect(tracker.progress.current == "Adding the CLI")
        tracker.apply(assistant([
            toolUse("TaskUpdate", id: "u2", ["taskId": "1", "status": "completed"]),
            toolUse("TaskUpdate", id: "u3", ["taskId": "3", "status": "deleted"]),
            toolUse("TaskUpdate", id: "u4", ["taskId": "2", "status": "in_progress"]),
        ]))
        #expect(tracker.progress.countLabel == "1 of 2")
        #expect(tracker.progress.current == "Write tests", "no active form: the title")
    }

    @Test func failedCreatesAndSubagentListsDontCount() {
        var tracker = TaskProgressTracker()
        tracker.apply(assistant([toolUse("TaskCreate", id: "c1", ["subject": "Nope", "description": "…"])]))
        tracker.apply(user([toolResult("c1", "Error: something went wrong", isError: true)]))
        tracker.apply(assistant([toolUse("TodoWrite", id: "t1", ["todos": [["content": "Subagent step", "status": "pending"]]])],
                                parent: "agent-1"))
        #expect(tracker.progress.total == 0)
        #expect(tracker.progress.countLabel == nil)
        let changedByResult = tracker.apply(["type": "result", "subtype": "success"])
        #expect(!changedByResult)
    }

    @Test func anUpdateForAnItemFromBeforeTheHistoryAddsIt() {
        var tracker = TaskProgressTracker()
        tracker.apply(assistant([toolUse("TaskUpdate", id: "u1", ["taskId": "7", "subject": "Ship it", "status": "in_progress"])]))
        #expect(tracker.progress.items.map(\.title) == ["Ship it"])
        tracker.apply(assistant([toolUse("TaskUpdate", id: "u2", ["taskId": "8", "status": "completed"])]))
        #expect(tracker.progress.total == 1, "no title to show: skipped")
    }
}

@Suite("Long task decisions")
struct TaskDecisionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func task(_ change: (inout LongTask) -> Void = { _ in }) -> LongTask {
        var t = LongTask(conversationID: "c", kind: .coding, cwd: "/tmp", title: "CLI", goal: "Add a CLI", now: now)
        change(&t)
        return t
    }

    @Test func aTurnThatDidSomethingKeepsGoing() {
        let next = TaskDecision.next(after: TurnOutcome(usedTools: true), task: task { $0.stalledTurns = 2 }, weeklyUsage: 0.3, now: now)
        #expect(next.action == .keepGoing)
        #expect(next.stalledTurns == 0)
    }

    @Test func finishingWinsOverEverythingElse() {
        let turn = TurnOutcome(finished: ("All done.", false), isError: true, rateLimit: RateLimitInfo(status: "rejected"))
        #expect(TaskDecision.next(after: turn, task: task(), weeklyUsage: 0.99, now: now).action == .finish(summary: "All done.", blocked: false))
    }

    @Test func pressingStopPausesIt() {
        #expect(TaskDecision.next(after: TurnOutcome(stoppedByYou: true), task: task(), weeklyUsage: nil, now: now).action
                == .pause("you stopped it"))
    }

    @Test func theFiveHourLimitWaitsForTheReset() {
        let resets = now.addingTimeInterval(2 * 3600)
        let turn = TurnOutcome(rateLimit: RateLimitInfo(status: "rejected", limitType: "five_hour", resetsAt: resets))
        #expect(TaskDecision.next(after: turn, task: task(), weeklyUsage: 0.4, now: now).action == .waitForPlan(until: resets.addingTimeInterval(60)))

        let stopInstead = task { $0.limits.waitForPlanReset = false }
        #expect(TaskDecision.next(after: turn, task: stopInstead, weeklyUsage: 0.4, now: now).action == .stop("your 5-hour plan limit is used up"))

        // Only the error text says so: wait half an hour.
        let fromText = TurnOutcome(isError: true, errorText: "Claude AI usage limit reached. Your limit will reset at 3pm.")
        #expect(TaskDecision.next(after: fromText, task: task(), weeklyUsage: nil, now: now).action
                == .waitForPlan(until: now.addingTimeInterval(30 * 60 + 60)))
    }

    @Test func theWeeklyLimitStopsIt() {
        let turn = TurnOutcome(rateLimit: RateLimitInfo(status: "rejected", limitType: "seven_day", resetsAt: now))
        #expect(TaskDecision.next(after: turn, task: task(), weeklyUsage: nil, now: now).action == .stop("your weekly plan limit is used up"))

        let busy = TurnOutcome(usedTools: true)
        #expect(TaskDecision.next(after: busy, task: task(), weeklyUsage: 0.75, now: now).action
                == .stop("your weekly plan usage reached 75%"))
        #expect(TaskDecision.next(after: busy, task: task(), weeklyUsage: 0.74, now: now).action == .keepGoing)
        // A warning isn't a refusal.
        let warned = TurnOutcome(usedTools: true, rateLimit: RateLimitInfo(status: "allowed_warning", limitType: "five_hour"))
        #expect(TaskDecision.next(after: warned, task: task(), weeklyUsage: 0.5, now: now).action == .keepGoing)
    }

    @Test func aTimeLimitStopsItButThereIsNoneByDefault() {
        let long = task { $0.workSeconds = 9 * 3600 }
        #expect(TaskDecision.next(after: TurnOutcome(usedTools: true), task: long, weeklyUsage: 0.1, now: now).action == .keepGoing)
        let limited = task { $0.workSeconds = 2 * 3600; $0.limits.maxWorkMinutes = 120 }
        #expect(TaskDecision.next(after: TurnOutcome(usedTools: true), task: limited, weeklyUsage: 0.1, now: now).action
                == .stop("it reached its 2 hours limit"))
    }

    @Test func threeTurnsOfNothingPauseIt() {
        let quiet = TurnOutcome()
        var t = task()
        for expected in 1...2 {
            let next = TaskDecision.next(after: quiet, task: t, weeklyUsage: nil, now: now)
            #expect(next.action == .keepGoing)
            #expect(next.stalledTurns == expected)
            t.stalledTurns = next.stalledTurns
        }
        let third = TaskDecision.next(after: quiet, task: t, weeklyUsage: nil, now: now)
        #expect(third.action == .pause("it seems stuck: 3 turns in a row without doing anything"))
        // A changed to-do list counts as doing something.
        #expect(TaskDecision.next(after: TurnOutcome(progressChanged: true), task: t, weeklyUsage: nil, now: now).stalledTurns == 0)
    }

    @Test func failedTurnsRetryUntilTheyKeepFailing() {
        let failed = TurnOutcome(isError: true, errorText: "API Error: Connection error.\nmore")
        #expect(TaskDecision.next(after: failed, task: task(), weeklyUsage: nil, now: now).action == .retry(after: 30))
        let flaky = task { $0.interruptions = [now.addingTimeInterval(-600), now.addingTimeInterval(-300), now.addingTimeInterval(-60)] }
        #expect(TaskDecision.next(after: failed, task: flaky, weeklyUsage: nil, now: now).action
                == .pause("it keeps failing (API Error: Connection error.)"))
        let longAgo = task { $0.interruptions = Array(repeating: now.addingTimeInterval(-7200), count: 5) }
        #expect(TaskDecision.next(after: failed, task: longAgo, weeklyUsage: nil, now: now).action == .retry(after: 30))
    }

    @Test func aRunawayLoopPausesIt() {
        let t = task { $0.autoContinues = 100 }
        if case .pause = TaskDecision.next(after: TurnOutcome(usedTools: true), task: t, weeklyUsage: nil, now: now).action {} else {
            Issue.record("expected a pause after 100 automatic continues")
        }
    }

    @Test func onLaunch() {
        #expect(TaskDecision.onLaunch(task(), now: now) == .keepGoing)
        #expect(TaskDecision.onLaunch(task { $0.status = .needsYou("Claude asked you a question") }, now: now) == .keepGoing)
        #expect(TaskDecision.onLaunch(task { $0.status = .paused(reason: "AgentX quit", resumeOnLaunch: true) }, now: now) == .keepGoing)
        #expect(TaskDecision.onLaunch(task { $0.status = .paused(reason: "you stopped it", resumeOnLaunch: false) }, now: now) == nil)
        #expect(TaskDecision.onLaunch(task { $0.status = .stopped(reason: "Stop everything") }, now: now) == nil)
        #expect(TaskDecision.onLaunch(task { $0.status = .finished(summary: "ok", blocked: false) }, now: now) == nil)
        let later = now.addingTimeInterval(600)
        #expect(TaskDecision.onLaunch(task { $0.status = .waitingForPlan(until: later) }, now: now) == .waitForPlan(until: later))
        #expect(TaskDecision.onLaunch(task { $0.status = .waitingForPlan(until: now) }, now: now) == .keepGoing)
        let crashing = task { $0.interruptions = [now, now, now] }
        #expect(TaskDecision.onLaunch(crashing, now: now) == .pause("it was interrupted 3 times in an hour"))
    }
}

@Suite("Long task storage")
@MainActor
struct TaskStoreTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("agentx-tasks-\(UUID().uuidString)")
    }

    @Test func tasksSurviveARestart() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TaskStore(directory: dir)
        #expect(store.tasks.isEmpty)
        var task = LongTask(sessionId: "s1", conversationID: "new-1", kind: .assistant, cwd: "/tmp", title: "Sort Downloads",
                            goal: "Sort everything in my Downloads", limits: .init(maxWorkMinutes: 60))
        task.progress = TaskProgress(items: [.init(id: "1", title: "Look", activeForm: "Looking", state: .inProgress)])
        store.add(task)
        let resetAt = Date(timeIntervalSince1970: 1_800_000_000)
        store.update(task.id) { $0.status = .waitingForPlan(until: resetAt); $0.workSeconds = 95 }

        let reopened = TaskStore(directory: dir)
        let saved = try #require(reopened.tasks.first)
        #expect(saved.id == task.id)
        #expect(saved.status == .waitingForPlan(until: resetAt))
        #expect(saved.limits.maxWorkMinutes == 60)
        #expect(saved.limits.weeklyCeiling == 0.75)
        #expect(saved.progress.current == "Looking")
        #expect(saved.workTimeLabel == "1 min")
        #expect(reopened.task(forConversation: "other", sessionId: "s1")?.id == task.id)

        let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("tasks.json").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test func oldFinishedTasksMakeRoomButActiveOnesStay() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TaskStore(directory: dir)
        let keeper = LongTask(conversationID: "keep", kind: .coding, cwd: "/tmp", title: "Keep", goal: "Keep")
        store.add(keeper)
        for i in 0..<TaskStore.keep {
            var t = LongTask(conversationID: "c\(i)", kind: .coding, cwd: "/tmp", title: "T\(i)", goal: "G")
            t.status = .finished(summary: "ok", blocked: false)
            store.add(t)
        }
        #expect(store.tasks.count == TaskStore.keep)
        #expect(store.tasks.contains { $0.id == keeper.id }, "a task that isn't over is never dropped")
        store.clearFinished()
        #expect(store.tasks.map(\.id) == [keeper.id])
    }

    @Test func labels() {
        var t = LongTask(conversationID: "c", kind: .coding, cwd: "/tmp", title: "CLI", goal: "Add a CLI")
        #expect(t.statusLine == "Working")
        t.progress = TaskProgress(items: [.init(id: "1", title: "Tests", activeForm: "Running tests", state: .inProgress),
                                          .init(id: "2", title: "Docs", activeForm: nil, state: .completed)])
        #expect(t.progress.countLabel == "1 of 2")
        #expect(t.statusLine == "Running tests")
        t.workSeconds = 80 * 60
        #expect(t.workTimeLabel == "1 h 20 min")
        #expect(LongTask.Limits.describe(minutes: nil) == "No time limit")
        #expect(LongTask.Limits.describe(minutes: 30) == "30 minutes")
        #expect(LongTask.Limits.describe(minutes: 60) == "1 hour")
        t.status = .paused(reason: "you stopped it", resumeOnLaunch: false)
        #expect(t.statusLine == "Paused: you stopped it")
        #expect(!t.isActive && !t.isOver)
    }
}
