import Foundation

/// What a bubble says under its name: nothing at all, unless something is going on.
struct BubbleStatus: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case quiet, working
        /// Waiting for you: an approval, a question, a review.
        case needsYou
        /// Something is wrong or running out.
        case warning
    }

    var text: String?
    var tone: Tone = .quiet
    /// 0…1 when it's known how far along it is. Working without it just turns.
    var progress: Double?

    static let quiet = BubbleStatus()

    // MARK: Each section

    /// Sessions and Chats: what needs you, then what's working, then what waits for your plan.
    static func conversations(waiting: Int, working: Int, tasks: [LongTask] = []) -> BubbleStatus {
        let asking = max(waiting, tasks.count { if case .needsYou = $0.status { true } else { false } })
        if asking > 0 { return BubbleStatus(text: asking == 1 ? "1 needs you" : "\(asking) need you", tone: .needsYou) }

        let busy = tasks.filter(\.isWorking)
        // A long task may be between two turns: still working.
        let count = max(working, busy.count)
        if count == 1, let task = busy.first, let label = task.progress.countLabel {
            return BubbleStatus(text: "\(label) done", tone: .working, progress: task.progress.fraction)
        }
        if count > 0 { return BubbleStatus(text: "\(count) working", tone: .working) }

        let resumes = tasks.compactMap { if case .waitingForPlan(let until) = $0.status { until } else { nil } }.min()
        if let resumes { return BubbleStatus(text: "Resumes \(resumes.formatted(date: .omitted, time: .shortened))") }
        return .quiet
    }

    static func github(_ pullRequests: GitHubPullRequests?) -> BubbleStatus {
        guard let pullRequests else { return .quiet }
        if !pullRequests.toReview.isEmpty { return BubbleStatus(text: "\(pullRequests.toReview.count) to review", tone: .needsYou) }
        if pullRequests.failing > 0 { return BubbleStatus(text: "\(pullRequests.failing) failing", tone: .warning) }
        return .quiet
    }

    /// This Mac, only when something is wrong. `history` is oldest first.
    static func system(_ history: [SystemSnapshot]) -> BubbleStatus {
        guard let now = history.last else { return .quiet }
        if now.thermal.rawValue >= ThermalLevel.serious.rawValue { return BubbleStatus(text: "Running hot", tone: .warning) }
        if now.memoryPressure != .normal { return BubbleStatus(text: "Low on memory", tone: .warning) }
        if let battery = now.battery, !battery.onACPower, battery.level <= 0.1 {
            return BubbleStatus(text: "Battery \(Format.percent(battery.level))", tone: .warning, progress: battery.level)
        }
        if now.disk.usedFraction >= 0.95 { return BubbleStatus(text: "Disk almost full", tone: .warning, progress: now.disk.usedFraction) }
        // Busy for about 10 seconds, not just a spike.
        let recent = history.suffix(5)
        let cpu = recent.map(\.cpu).reduce(0, +) / Double(recent.count)
        if recent.count == 5, cpu >= 0.8 { return BubbleStatus(text: "CPU \(Format.percent(cpu))", tone: .warning, progress: cpu) }
        return .quiet
    }

    /// The dashboard holds your plan's limits, so it speaks up when one is nearly used up.
    static func dashboard(planUsed: Double?) -> BubbleStatus {
        guard let planUsed, planUsed >= 0.8 else { return .quiet }
        return BubbleStatus(text: "\(Format.percent(planUsed)) of plan", tone: .warning, progress: planUsed)
    }

    static func automations(_ runs: [AutomationRun]) -> BubbleStatus {
        let running = runs.filter { $0.status == .running }
        return switch running.count {
        case 0: .quiet
        case 1: BubbleStatus(text: running[0].automationName, tone: .working)
        default: BubbleStatus(text: "\(running.count) running", tone: .working)
        }
    }
}

extension AppModel {
    func bubbleStatus(of section: AppSection) -> BubbleStatus {
        switch section {
        case .sessions: conversationStatus(.coding)
        case .chats: conversationStatus(.assistant)
        case .github: .github(github.pullRequests)
        case .system: .system(system.history)
        case .dashboard: .dashboard(planUsed: usage.usage?.highest)
        case .automations: .automations(automations.runs)
        }
    }

    private func conversationStatus(_ kind: ConversationKind) -> BubbleStatus {
        let conversations = sessions.liveOrStarting.filter { $0.kind == kind }
        // Sessions lists what runs in other apps too.
        let elsewhere = kind == .coding ? sessions.externalWork : []
        return .conversations(waiting: sessions.approvalCount(kind: kind) + elsewhere.count(where: \.isWaiting),
                              working: conversations.count { $0.isWorking || $0.sending != nil } + elsewhere.count { !$0.isWaiting },
                              tasks: tasks.active.filter { $0.kind == kind })
    }
}
