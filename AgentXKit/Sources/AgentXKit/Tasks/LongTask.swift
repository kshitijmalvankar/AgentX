import Foundation

extension ConversationKind: Codable {}

/// A job AgentX keeps going until it's done (M10). Claude works in an ordinary
/// conversation; the task adds the goal, the limits, the progress and what
/// happens between turns. Saved in tasks.json so it survives AgentX quitting.
public struct LongTask: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    /// The Claude Code session it works in (known once it has started).
    public var sessionId: String?
    /// SessionStore's key for the conversation in this launch ("new-…" until the session id is known).
    public var conversationID: String
    public var kind: ConversationKind
    public var cwd: String
    public var title: String
    public var goal: String
    public var startedAt: Date
    public var updatedAt: Date
    public var limits: Limits
    public var status: Status
    /// Time Claude spent working (turn durations), not time waiting for you or for the plan.
    public var workSeconds: Double = 0
    /// "Keep going" messages AgentX has sent.
    public var autoContinues = 0
    /// Turns in a row that did nothing (no tools, no change to the to-do list).
    public var stalledTurns = 0
    /// When the work was cut off (AgentX quit or crashed, the engine stopped, a turn failed).
    public var interruptions: [Date] = []
    public var progress = TaskProgress()

    public struct Limits: Codable, Sendable, Equatable {
        /// Working time allowed, in minutes. nil: no limit.
        public var maxWorkMinutes: Int?
        /// Stop before weekly plan usage passes this (0…1).
        public var weeklyCeiling: Double = 0.75
        /// When the 5-hour limit runs out: wait for it to reset and carry on.
        public var waitForPlanReset = true

        public init(maxWorkMinutes: Int? = nil, weeklyCeiling: Double = 0.75, waitForPlanReset: Bool = true) {
            self.maxWorkMinutes = maxWorkMinutes
            self.weeklyCeiling = weeklyCeiling
            self.waitForPlanReset = waitForPlanReset
        }

        /// The choices offered for a task's time limit (nil: none).
        public static let timeChoices: [Int?] = [nil, 30, 60, 120, 240, 480]

        public static func describe(minutes: Int?) -> String {
            guard let minutes else { return "No time limit" }
            if minutes < 60 { return "\(minutes) minutes" }
            let hours = minutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
    }

    public enum Status: Codable, Sendable, Equatable {
        /// Claude is working on it (or about to be told to keep going).
        case working
        /// Waiting for you: a question or an approval.
        case needsYou(String)
        /// The 5-hour limit ran out; carries on by itself after this.
        case waitingForPlan(until: Date)
        /// Not running. `resumeOnLaunch`: carries on next time AgentX opens (Stop and Quit).
        case paused(reason: String, resumeOnLaunch: Bool)
        case finished(summary: String, blocked: Bool)
        case stopped(reason: String)
    }

    public init(id: UUID = UUID(), sessionId: String? = nil, conversationID: String, kind: ConversationKind, cwd: String,
                title: String, goal: String, limits: Limits = Limits(), now: Date = Date()) {
        self.id = id
        self.sessionId = sessionId
        self.conversationID = conversationID
        self.kind = kind
        self.cwd = cwd
        self.title = title
        self.goal = goal
        self.startedAt = now
        self.updatedAt = now
        self.limits = limits
        self.status = .working
    }

    /// Working, waiting for you, or waiting for the plan: the task isn't over and isn't paused.
    public var isActive: Bool {
        switch status {
        case .working, .needsYou, .waitingForPlan: true
        default: false
        }
    }

    /// Finished or stopped: nothing more will happen.
    public var isOver: Bool {
        switch status {
        case .finished, .stopped: true
        default: false
        }
    }

    public var isWorking: Bool { status == .working }

    /// One line for the banner, menu bar and phone ("Running tests", "Needs you: …").
    public var statusLine: String {
        switch status {
        case .working:
            return progress.current ?? "Working"
        case .needsYou(let why):
            return why
        case .waitingForPlan(let until):
            return "Waiting for your plan to reset at \(until.formatted(date: .omitted, time: .shortened))"
        case .paused(let reason, _):
            return "Paused: \(reason)"
        case .finished(_, let blocked):
            return blocked ? "Stopped: it needs you to continue" : "Done"
        case .stopped(let reason):
            return "Stopped: \(reason)"
        }
    }

    /// "Task · 4 of 9 · Running tests", for places with one short line (the phone).
    public var compactLine: String {
        var parts = ["Task"]
        if let count = progress.countLabel { parts.append(count) }
        parts.append(statusLine)
        return parts.joined(separator: " · ")
    }

    /// "Create a small Python command-line…": at most `limit` characters, cut at a word.
    public static func shorten(_ text: String, limit: Int = 48) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard flat.count > limit else { return flat }
        let cut = flat.prefix(limit)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<end]).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// "1 h 20 min" of working time.
    public var workTimeLabel: String {
        let minutes = Int(workSeconds / 60)
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }
}
