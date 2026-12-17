import Foundation

/// What a task does next. Pure rules, so every case is easy to test.
public enum TaskAction: Equatable, Sendable {
    case finish(summary: String, blocked: Bool)
    /// Send "keep going".
    case keepGoing
    /// The turn failed (a network drop after sleep, the engine restarting): try again after a pause.
    case retry(after: TimeInterval)
    /// The 5-hour limit ran out: carry on after it resets.
    case waitForPlan(until: Date)
    case stop(String)
    case pause(String)
}

/// How one of Claude's turns ended.
public struct TurnOutcome: Sendable, Equatable {
    /// Claude called task_finished during the turn.
    public var finished: (summary: String, blocked: Bool)?
    /// You pressed Stop in the conversation.
    public var stoppedByYou = false
    /// The turn ended with an error (the result says so).
    public var isError = false
    public var errorText: String?
    /// Claude ran at least one tool.
    public var usedTools = false
    /// The to-do list changed.
    public var progressChanged = false
    /// The newest plan-limit report during the turn.
    public var rateLimit: RateLimitInfo?

    public init(finished: (summary: String, blocked: Bool)? = nil, stoppedByYou: Bool = false, isError: Bool = false,
                errorText: String? = nil, usedTools: Bool = false, progressChanged: Bool = false, rateLimit: RateLimitInfo? = nil) {
        self.finished = finished
        self.stoppedByYou = stoppedByYou
        self.isError = isError
        self.errorText = errorText
        self.usedTools = usedTools
        self.progressChanged = progressChanged
        self.rateLimit = rateLimit
    }

    public static func == (a: TurnOutcome, b: TurnOutcome) -> Bool {
        a.finished?.summary == b.finished?.summary && a.finished?.blocked == b.finished?.blocked
            && a.stoppedByYou == b.stoppedByYou && a.isError == b.isError && a.errorText == b.errorText
            && a.usedTools == b.usedTools && a.progressChanged == b.progressChanged && a.rateLimit == b.rateLimit
    }
}

public enum TaskDecision {
    /// Turns in a row that do nothing before the task pauses.
    static let stallLimit = 3
    /// Interruptions within an hour before the task pauses instead of trying again.
    static let interruptionLimit = 3
    /// "Keep going" messages before AgentX wants you to look (a loop guard; there's no time limit by default).
    static let continueLimit = 100
    /// How long to wait after a failed turn.
    static let retryDelay: TimeInterval = 30
    /// Extra time after the plan's reset, so the first request isn't refused again.
    static let resetMargin: TimeInterval = 60
    /// When a limit is hit but its reset time isn't known.
    static let unknownResetWait: TimeInterval = 30 * 60

    /// After a turn: what next, and the new count of turns that did nothing.
    public static func next(after turn: TurnOutcome, task: LongTask, weeklyUsage: Double?, now: Date = Date())
        -> (action: TaskAction, stalledTurns: Int)
    {
        if let done = turn.finished { return (.finish(summary: done.summary, blocked: done.blocked), 0) }
        if turn.stoppedByYou { return (.pause("you stopped it"), task.stalledTurns) }

        if let limit = turn.rateLimit, limit.status == "rejected" {
            return (planLimit(limit, task: task, now: now), task.stalledTurns)
        }
        if turn.isError {
            if let text = turn.errorText, looksLikePlanLimit(text) {
                let info = RateLimitInfo(status: "rejected", limitType: "five_hour", resetsAt: nil)
                return (planLimit(info, task: task, now: now), task.stalledTurns)
            }
            if recentInterruptions(task, now: now) >= interruptionLimit {
                return (.pause("it keeps failing (\(shortError(turn.errorText)))"), task.stalledTurns)
            }
            return (.retry(after: retryDelay), task.stalledTurns)
        }

        if let limit = task.limits.maxWorkMinutes, task.workSeconds >= Double(limit) * 60 {
            return (.stop("it reached its \(LongTask.Limits.describe(minutes: limit)) limit"), task.stalledTurns)
        }
        if let usage = weeklyUsage, usage >= task.limits.weeklyCeiling {
            return (.stop("your weekly plan usage reached \(Int((task.limits.weeklyCeiling * 100).rounded()))%"), task.stalledTurns)
        }
        let stalled = turn.usedTools || turn.progressChanged ? 0 : task.stalledTurns + 1
        if stalled >= stallLimit {
            return (.pause("it seems stuck: \(stallLimit) turns in a row without doing anything"), stalled)
        }
        if task.autoContinues >= continueLimit {
            return (.pause("it has kept going \(continueLimit) times; have a look before it carries on"), stalled)
        }
        return (.keepGoing, stalled)
    }

    /// When AgentX starts: should this task carry on?
    public static func onLaunch(_ task: LongTask, now: Date = Date()) -> TaskAction? {
        switch task.status {
        case .working, .needsYou:
            // AgentX quit or crashed mid-work (a question waiting for you was cancelled with it).
            if recentInterruptions(task, now: now) >= interruptionLimit {
                return .pause("it was interrupted \(interruptionLimit) times in an hour")
            }
            return .keepGoing
        case .waitingForPlan(let until):
            return until <= now ? .keepGoing : .waitForPlan(until: until)
        case .paused(_, let resumeOnLaunch):
            return resumeOnLaunch ? .keepGoing : nil
        case .finished, .stopped:
            return nil
        }
    }

    static func planLimit(_ limit: RateLimitInfo, task: LongTask, now: Date) -> TaskAction {
        let type = limit.limitType ?? "five_hour"
        if type != "five_hour" {
            return .stop(type.hasPrefix("seven_day") ? "your weekly plan limit is used up" : "your plan limit is used up")
        }
        guard task.limits.waitForPlanReset else { return .stop("your 5-hour plan limit is used up") }
        let resets = limit.resetsAt.map { max($0, now) } ?? now.addingTimeInterval(unknownResetWait)
        return .waitForPlan(until: resets.addingTimeInterval(resetMargin))
    }

    static func looksLikePlanLimit(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("usage limit") || (t.contains("limit") && (t.contains("reset") || t.contains("reached")))
    }

    static func recentInterruptions(_ task: LongTask, now: Date) -> Int {
        task.interruptions.filter { now.timeIntervalSince($0) < 3600 }.count
    }

    private static func shortError(_ text: String?) -> String {
        let line = text?.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        if line.isEmpty { return "no details" }
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }
}
