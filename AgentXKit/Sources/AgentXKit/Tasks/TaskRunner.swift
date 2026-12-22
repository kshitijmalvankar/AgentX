import Foundation

/// Runs long tasks between Claude's turns: tells Claude to keep going, waits out
/// the 5-hour limit, tries again after a failed turn, picks tasks up when AgentX
/// starts, keeps the Mac awake while one works, and tells you when a task
/// finishes, stops or needs you. The rules themselves are in TaskDecision.
@MainActor
final class TaskRunner {
    let store: TaskStore
    weak var sessions: SessionStore?

    /// Weekly plan usage, 0…1 (set by AppModel).
    var weeklyUsage: @MainActor () -> Double? = { nil }
    /// A notification for you.
    var notify: @MainActor (_ title: String, _ body: String) -> Void = { _, _ in }
    /// A task reached its end, or got stuck.
    var onFinished: @MainActor (_ task: LongTask, _ summary: String, _ blocked: Bool) -> Void = { _, _, _ in }
    /// A line in the activity log.
    var record: @MainActor (_ action: String, _ detail: String, _ task: LongTask) -> Void = { _, _, _ in }
    /// Whether the agent engine is running, and a way to start it again.
    var engineReady: @MainActor () -> Bool = { true }
    var restartEngine: @MainActor () async -> Void = {}
    /// Sends a message in a conversation (tests replace it).
    var send: @MainActor (String, Conversation) async -> Void
    var now: @MainActor () -> Date = { Date() }

    private let keepAwake = KeepAwake(reason: "AgentX is working on a long task")
    /// What happened in each task's turn under way.
    private var turns: [UUID: TurnState] = [:]
    private var trackers: [UUID: TaskProgressTracker] = [:]
    /// Waits before a task carries on (plan reset, retry after a failure).
    private var timers: [UUID: Task<Void, Never>] = [:]

    struct TurnState {
        var usedTools = false
        var progressChanged = false
        var rateLimit: RateLimitInfo?
        var finished: (summary: String, blocked: Bool)?
        var stoppedByYou = false
    }

    // What AgentX says to Claude between turns.
    static let keepGoing = "Keep going with the task. When it's completely done, or you're blocked, call task_finished."
    static let resumeAfterQuit = "AgentX was closed while you were working on this task. Check where you got to (your to-do list and the files), then carry on. Don't redo steps that already finished."
    static let afterPlanReset = "Your plan's 5-hour limit has reset. Carry on with the task."
    static func resumeAfterFailure(_ why: String) -> String {
        "The last turn was cut off (\(why)). Check where you got to, then carry on with the task."
    }
    static func convert(_ goal: String) -> String {
        "Work on this as a long task, until it's done: \(goal)"
    }

    init(store: TaskStore, sessions: SessionStore?) {
        self.store = store
        self.sessions = sessions
        // Long tasks are Claude's, also in a chat that ChatGPT answered last.
        send = { [weak sessions] text, c in await sessions?.send(text, in: c, to: .claude, sharing: c.unseen(by: .claude)) }
    }

    // MARK: Starting

    /// Start a new conversation that works on `goal` until it's done.
    @discardableResult
    func start(kind: ConversationKind, cwd: String, goal: String, limits: LongTask.Limits,
               model: String? = nil, mode: PermissionModeOption = .auto) async -> Conversation? {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sessions, !goal.isEmpty else { return nil }
        let c = sessions.newTaskConversation(kind: kind, cwd: cwd, goal: goal, model: model, mode: mode)
        let task = LongTask(conversationID: c.id, kind: kind, cwd: c.cwd, title: c.title, goal: goal, limits: limits, now: now())
        store.add(task)
        record("started", goal, task)
        begin(task)
        await send(goal, c)
        failedToSend(task, c)
        return c
    }

    /// Turn an existing conversation into a task. Its idle process is restarted so it
    /// gets the task's instructions; the session itself carries on (never a fork).
    func makeTask(of c: Conversation, goal: String, limits: LongTask.Limits) async {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sessions, !goal.isEmpty, !c.isWorking, store.task(forConversation: c.id, sessionId: c.sessionId) == nil else { return }
        await sessions.endProcess(c)
        c.taskGoal = goal
        let task = LongTask(sessionId: c.sessionId, conversationID: c.id, kind: c.kind, cwd: c.cwd, title: c.title,
                            goal: goal, limits: limits, now: now())
        store.add(task)
        record("started", goal, task)
        begin(task)
        await send(Self.convert(goal), c)
        failedToSend(task, c)
    }

    private func begin(_ task: LongTask) {
        turns[task.id] = TurnState()
        if trackers[task.id] == nil { trackers[task.id] = TaskProgressTracker(progress: task.progress) }
        updateKeepAwake()
    }

    // MARK: Your controls

    /// Pause a task (it stays paused until you resume it).
    func pause(_ id: UUID) async {
        guard let task = store.task(id: id), task.isActive else { return }
        cancelTimer(id)
        store.update(id, now: now()) { $0.status = .paused(reason: "you paused it", resumeOnLaunch: false) }
        updateKeepAwake()
        if let c = conversation(of: task), c.isWorking { await sessions?.interrupt(c) }
    }

    /// Carry on with a paused (or stopped) task.
    func resume(_ id: UUID) async {
        guard let task = store.task(id: id), !task.isActive else { return }
        store.update(id, now: now()) { $0.stalledTurns = 0; $0.autoContinues = 0 }
        // A process started after the task ended lacks its instructions: start a fresh one.
        if let c = conversation(of: task), c.isLive, !c.isWorking { await sessions?.endProcess(c) }
        await carryOn(id, message: Self.keepGoing)
    }

    /// Stop a task for good.
    func stop(_ id: UUID, reason: String = "you stopped it") async {
        guard let task = store.task(id: id), !task.isOver else { return }
        cancelTimer(id)
        store.update(id, now: now()) { $0.status = .stopped(reason: reason) }
        record("stopped", reason, task)
        conversation(of: task)?.taskGoal = nil
        updateKeepAwake()
        if let c = conversation(of: task), c.isWorking { await sessions?.interrupt(c) }
    }

    /// Stop everything: every task stops and none carries on by itself.
    func stopAll(reason: String) {
        for task in store.tasks where !task.isOver {
            cancelTimer(task.id)
            store.update(task.id, now: now()) { $0.status = .stopped(reason: reason) }
            conversation(of: task)?.taskGoal = nil
        }
        updateKeepAwake()
    }

    /// AgentX is quitting: tasks that are working carry on next time it opens
    /// (a task waiting for the plan keeps waiting; it resumes on its own later).
    func pauseForQuit() {
        for task in store.tasks {
            switch task.status {
            case .working, .needsYou:
                store.update(task.id, now: now()) { $0.status = .paused(reason: "AgentX was closed", resumeOnLaunch: true) }
            default:
                break
            }
            cancelTimer(task.id)
        }
        updateKeepAwake()
    }

    // MARK: When AgentX starts

    /// Pick up tasks that were working, waiting, or paused by quitting.
    func resumeAll() async {
        for task in store.tasks where !task.isOver {
            guard let action = TaskDecision.onLaunch(task, now: now()) else { continue }
            switch action {
            case .keepGoing:
                let message: String
                switch task.status {
                case .waitingForPlan: message = Self.afterPlanReset
                case .working, .needsYou:
                    // It didn't get to pause: AgentX quit unexpectedly or crashed.
                    store.update(task.id, now: now()) { $0.interruptions.append(self.now()) }
                    message = Self.resumeAfterQuit
                default: message = Self.resumeAfterQuit
                }
                await carryOn(task.id, message: message)
            case .waitForPlan(let until):
                schedule(task.id, at: until, message: Self.afterPlanReset)
            case .pause(let reason):
                apply(.pause(reason), to: task.id)
            default:
                break
            }
        }
        updateKeepAwake()
    }

    // MARK: Following the conversation

    /// Any message from a conversation's process.
    func observe(_ c: Conversation, _ message: JSONValue) {
        guard let task = activeTask(for: c) else { return }
        var turn = turns[task.id] ?? TurnState()
        switch message["type"]?.string {
        case "assistant":
            let topLevel = message["parent_tool_use_id"]?.isNull ?? true
            if topLevel, message["message"]?["content"]?.array?.contains(where: { $0["type"]?.string == "tool_use" }) == true {
                turn.usedTools = true
            }
        case "rate_limit_event":
            if let info = message["rate_limit_info"].flatMap(RateLimitInfo.init) { turn.rateLimit = info }
        default:
            break
        }
        var tracker = trackers[task.id] ?? TaskProgressTracker(progress: task.progress)
        if tracker.apply(message) {
            turn.progressChanged = true
            store.setProgress(task.id, tracker.progress)
        }
        trackers[task.id] = tracker
        turns[task.id] = turn
    }

    /// Claude called task_finished.
    func taskFinished(_ c: Conversation, summary: String, blocked: Bool) {
        guard let task = activeTask(for: c) else { return }
        turns[task.id, default: TurnState()].finished = (summary, blocked)
    }

    /// You pressed Stop in the conversation.
    func interrupted(_ c: Conversation) {
        guard let task = activeTask(for: c), task.isWorking else { return }
        turns[task.id, default: TurnState()].stoppedByYou = true
    }

    /// A conversation got its session id.
    func sessionStarted(_ c: Conversation) {
        guard let id = c.sessionId, let task = store.task(forConversation: c.id), task.sessionId != id else { return }
        store.update(task.id, now: now()) { $0.sessionId = id }
    }

    /// One of Claude's turns ended.
    func turnFinished(_ c: Conversation, result: JSONValue) {
        guard let task = activeTask(for: c), task.isWorking || isNeedsYou(task) else { return }
        let turn = turns[task.id] ?? TurnState()
        turns[task.id] = TurnState()
        let isError = result["is_error"]?.bool ?? false
        let errorText = result["result"]?.string ?? TranscriptBuilder.errors(in: result).first
        let outcome = TurnOutcome(finished: turn.finished, stoppedByYou: turn.stoppedByYou, isError: isError,
                                  errorText: errorText, usedTools: turn.usedTools, progressChanged: turn.progressChanged,
                                  rateLimit: turn.rateLimit)
        let seconds = (result["duration_ms"]?.number ?? 0) / 1000
        let progress = trackers[task.id]?.progress
        let failed = isError && turn.finished == nil && !turn.stoppedByYou && turn.rateLimit?.status != "rejected"
        let title = sessionTitle(task)
        guard let updated = store.update(task.id, now: now(), { t in
            if let title { t.title = title }
            t.workSeconds += seconds
            if let progress { t.progress = progress }
            if failed { t.interruptions.append(self.now()) }
            if case .needsYou = t.status { t.status = .working }
        }) else { return }
        let next = TaskDecision.next(after: outcome, task: updated, weeklyUsage: weeklyUsage(), now: now())
        store.update(task.id, now: now()) { $0.stalledTurns = next.stalledTurns }
        apply(next.action, to: task.id, why: errorText)
    }

    /// A conversation's process ended. Mid-work, that's an interruption: try again.
    func sessionEnded(_ c: Conversation, error: String?) {
        guard let task = activeTask(for: c), task.isWorking || isNeedsYou(task) else { return }
        turns[task.id] = TurnState()
        guard let updated = store.update(task.id, now: now(), { $0.interruptions.append(self.now()) }) else { return }
        if TaskDecision.recentInterruptions(updated, now: now()) >= TaskDecision.interruptionLimit {
            apply(.pause("it was interrupted \(TaskDecision.interruptionLimit) times in an hour"), to: task.id)
        } else {
            apply(.retry(after: TaskDecision.retryDelay), to: task.id, why: error ?? "the Claude process stopped")
        }
    }

    /// An approval or question for a task: it waits for you.
    func approvalRequested(_ request: ApprovalRequest) {
        guard let c = sessions?.conversation(owning: request), let task = activeTask(for: c), task.isWorking else { return }
        let why = request.isQuestion ? "Claude asked you a question" : "Waiting for your OK: \(request.headline)"
        store.update(task.id, now: now()) { $0.status = .needsYou(why) }
        updateKeepAwake()
    }

    /// You answered: back to work (unless something else is still waiting).
    func approvalAnswered(_ request: ApprovalRequest) {
        guard let sessions, let c = sessions.conversation(owning: request), let task = activeTask(for: c), isNeedsYou(task) else { return }
        guard !sessions.approvals(for: c).contains(where: { $0.id != request.id }) else { return }
        store.update(task.id, now: now()) { $0.status = .working }
        updateKeepAwake()
    }

    // MARK: Acting

    private func apply(_ action: TaskAction, to id: UUID, why: String? = nil) {
        guard let task = store.task(id: id) else { return }
        switch action {
        case .keepGoing:
            Task { await carryOn(id, message: Self.keepGoing, counts: true) }
        case .retry(let delay):
            store.update(id, now: now()) { $0.status = .working }
            let reason = why.map { String($0.prefix(120)) } ?? "something went wrong"
            schedule(id, at: now().addingTimeInterval(delay), message: Self.resumeAfterFailure(reason))
        case .waitForPlan(let until):
            store.update(id, now: now()) { $0.status = .waitingForPlan(until: until) }
            record("waiting", "for the plan to reset at \(until.formatted(date: .omitted, time: .shortened))", task)
            notify("\(name(task)) is waiting", "Your plan's 5-hour limit ran out. It carries on at \(until.formatted(date: .omitted, time: .shortened)).")
            schedule(id, at: until, message: Self.afterPlanReset)
        case .finish(let summary, let blocked):
            store.update(id, now: now()) { $0.status = .finished(summary: summary, blocked: blocked) }
            conversation(of: task)?.taskGoal = nil
            record(blocked ? "blocked" : "finished", summary, task)
            notify(blocked ? "\(name(task)) needs you" : "\(name(task)) is done", summary)
            onFinished(task, summary, blocked)
        case .stop(let reason):
            store.update(id, now: now()) { $0.status = .stopped(reason: reason) }
            conversation(of: task)?.taskGoal = nil
            record("stopped", reason, task)
            notify("\(name(task)) stopped", "It stopped because \(reason).")
        case .pause(let reason):
            store.update(id, now: now()) { $0.status = .paused(reason: reason, resumeOnLaunch: false) }
            record("paused", reason, task)
            notify("\(name(task)) paused", "It paused because \(reason).")
        }
        updateKeepAwake()
    }

    /// Send the next message in the task's conversation, starting its process if needed.
    private func carryOn(_ id: UUID, message: String, counts: Bool = false) async {
        cancelTimer(id)
        guard let task = store.task(id: id), let sessions,
              let c = sessions.conversation(forTask: task.conversationID, sessionId: task.sessionId,
                                            kind: task.kind, cwd: task.cwd, title: task.title) else {
            apply(.stop("its conversation couldn't be found"), to: id)
            return
        }
        store.update(id, now: now()) { t in
            t.conversationID = c.id
            t.status = .working
            if counts { t.autoContinues += 1 }
        }
        c.taskGoal = task.goal
        begin(task)
        guard !c.isWorking else { return }
        if !engineReady() { await restartEngine() }
        guard store.task(id: id)?.isWorking == true else { return }   // paused or stopped meanwhile
        await send(message, c)
        failedToSend(task, c)
    }

    /// The message didn't go (the engine isn't running, Claude Code couldn't start): try again later.
    private func failedToSend(_ task: LongTask, _ c: Conversation) {
        guard let error = c.error, !c.isLive, store.task(id: task.id)?.isWorking == true else { return }
        guard let updated = store.update(task.id, now: now(), { $0.interruptions.append(self.now()) }) else { return }
        if TaskDecision.recentInterruptions(updated, now: now()) >= TaskDecision.interruptionLimit {
            apply(.pause("it couldn't start (\(String(error.prefix(80))))"), to: task.id)
        } else {
            apply(.retry(after: TaskDecision.retryDelay * 2), to: task.id, why: error)
        }
    }

    private func schedule(_ id: UUID, at date: Date, message: String) {
        cancelTimer(id)
        let delay = max(0, date.timeIntervalSince(now()))
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.timers[id] = nil
            await self.carryOn(id, message: message)
        }
    }

    private func cancelTimer(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
    }

    // MARK: Helpers

    private func activeTask(for c: Conversation) -> LongTask? {
        store.task(forConversation: c.id, sessionId: c.sessionId).flatMap { $0.isOver ? nil : $0 }
    }

    private func conversation(of task: LongTask) -> Conversation? {
        guard let sessions else { return nil }
        return sessions.conversations[task.conversationID] ?? task.sessionId.flatMap(sessions.conversation(forSessionId:))
    }

    /// Claude Code's title for the task's session ("Calc.py command-line calculator"), once it has one.
    private func sessionTitle(_ task: LongTask) -> String? {
        guard let id = task.sessionId, let title = sessions?.sessions.first(where: { $0.sessionId == id })?.title,
              !title.isEmpty, !task.goal.hasPrefix(title) else { return nil }
        return title
    }

    /// A short name for notifications.
    private func name(_ task: LongTask) -> String {
        LongTask.shorten(sessionTitle(task) ?? task.title)
    }

    private func isNeedsYou(_ task: LongTask) -> Bool {
        if case .needsYou = task.status { return true }
        return false
    }

    /// Hold the Mac awake only while a task is working.
    func updateKeepAwake() {
        keepAwake.set(store.anyWorking)
    }

    var isKeepingAwake: Bool { keepAwake.isHeld }
}
