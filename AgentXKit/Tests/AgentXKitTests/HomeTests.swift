import Foundation
import SwiftUI
import Testing
@testable import AgentXKit

@Suite("Home screen")
struct HomeTests {
    // MARK: Where the bubbles are

    /// From the smallest window (under its toolbar) to a big display, and tall ones too.
    static let windows = [CGSize(width: 800, height: 508), CGSize(width: 1240, height: 748), CGSize(width: 800, height: 1200),
                          CGSize(width: 1728, height: 1050), CGSize(width: 3440, height: 1380), CGSize(width: 900, height: 900)]

    @Test(arguments: windows)
    func bubblesNeverTouchOrLeaveTheWindow(size: CGSize) {
        let frames = HomeLayout.frames(in: size)
        #expect(frames.count == AppSection.allCases.count)
        for (section, frame) in frames {
            // Wherever it has drifted to.
            let reach = frame.insetBy(dx: -HomeLayout.drift.width, dy: -HomeLayout.drift.height)
            #expect(CGRect(origin: .zero, size: size).contains(reach), "\(section) leaves a \(size) window")
            #expect(frame.minY - HomeLayout.drift.height >= HomeLayout.top - 1, "\(section) covers the greeting")
            #expect(frame.width >= 100, "\(section) is too small to read")
            for (other, otherFrame) in frames where other != section {
                let apart = hypot(frame.midX - otherFrame.midX, frame.midY - otherFrame.midY) - (frame.width + otherFrame.width) / 2
                #expect(apart > 8, "\(section) and \(other) touch in a \(size) window")
            }
        }
    }

    @Test func threeAcrossOrTwoInATallWindow() {
        #expect(HomeLayout.columns(in: CGSize(width: 1240, height: 748)) == 3)
        #expect(HomeLayout.columns(in: CGSize(width: 800, height: 1200)) == 2)
    }

    @Test func theOrderIsTheShortcuts() {
        // ⌘1 to ⌘6, left to right and top to bottom.
        #expect(AppSection.allCases == [.sessions, .chats, .github, .system, .dashboard, .automations])
        let frames = HomeLayout.frames(in: CGSize(width: 1240, height: 748))
        #expect(frames[.sessions]!.midX < frames[.chats]!.midX && frames[.chats]!.midX < frames[.github]!.midX)
        #expect(frames[.sessions]!.midY < frames[.system]!.midY)
    }

    @Test func aWindowTooSmallToShowAnythingIsStillSafe() {
        for frame in HomeLayout.frames(in: .zero).values { #expect(frame.width >= 0 && frame.height >= 0) }
    }

    @Test @MainActor func aBubbleDriftsRoundItsPlaceAndNeverJumps() {
        for up in [true, false] {
            let wave = FloatingView.wave(8, startsUp: up)
            // It starts and ends in its place, so stopping, starting and repeating are seamless.
            #expect(abs(wave.first!) < 0.001 && abs(wave.last!) < 0.001)
            #expect(wave.allSatisfy { abs($0) <= 8 } && wave.contains { abs($0) > 7.9 })
        }
    }

    @Test @MainActor func onlyTheBubbleItselfTakesClicks() {
        let view = FloatingView(rootView: AnyView(Color.red))
        view.margin = 44
        view.frame = CGRect(x: 100, y: 100, width: 288, height: 288)
        #expect(view.hitTest(CGPoint(x: 110, y: 110)) == nil, "the corner belongs to what's behind it")
        #expect(view.hitTest(CGPoint(x: 100 + 144 + 101, y: 244)) == nil, "so does the shadow")
    }

    // MARK: Opening

    @MainActor private func bubble(_ section: AppSection) -> PageStage.Bubble {
        PageStage.Bubble(section: section, frame: CGRect(x: 100, y: 200, width: 180, height: 180), content: CGSize(width: 1240, height: 748), picture: nil)
    }

    /// Waits for the bubble to finish moving (a second and a half at most).
    @MainActor private func settle(_ stage: PageStage) async {
        for _ in 0..<150 where stage.isMoving { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!stage.isMoving)
    }

    @Test @MainActor func aPageIsBuiltBehindTheBubbleAndShownWhenItCovers() async {
        let stage = PageStage()
        stage.open(bubble(.chats), reduceMotion: false)
        #expect(stage.page == nil && stage.isMoving, "the bubble is on its way before the page is built")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!stage.isPageVisible, "it stays behind the bubble until that covers the window")
        await settle(stage)
        #expect(stage.page == .chats && stage.isPageVisible && !stage.curtain.isUp)
        // Straight from one page to another.
        stage.open(bubble(.github), reduceMotion: false)
        #expect(stage.page == .github && stage.isPageVisible && !stage.isMoving)
        stage.close(bubble(.github), reduceMotion: false)
        await settle(stage)
        #expect(stage.page == nil && !stage.isPageVisible && !stage.curtain.isUp)
    }

    @Test(arguments: [false, true]) @MainActor func changingYourMindHalfwayEndsWhereYouWent(reduceMotion: Bool) async {
        let stage = PageStage()
        stage.open(bubble(.sessions), reduceMotion: reduceMotion)
        try? await Task.sleep(for: .milliseconds(60))
        stage.close(bubble(.sessions), reduceMotion: reduceMotion)
        await settle(stage)
        #expect(stage.page == nil && !stage.isPageVisible && !stage.curtain.isUp)

        stage.open(bubble(.sessions), reduceMotion: reduceMotion)
        try? await Task.sleep(for: .milliseconds(60))
        stage.open(bubble(.system), reduceMotion: reduceMotion)
        await settle(stage)
        #expect(stage.page == .system && stage.isPageVisible && !stage.curtain.isUp)
    }

    // MARK: What they say

    @Test func quietWhenNothingIsGoingOn() {
        #expect(BubbleStatus.conversations(waiting: 0, working: 0) == .quiet)
        #expect(BubbleStatus.github(nil) == .quiet)
        #expect(BubbleStatus.system([]) == .quiet)
        #expect(BubbleStatus.dashboard(planUsed: nil) == .quiet)
        #expect(BubbleStatus.dashboard(planUsed: 0.79) == .quiet)
        #expect(BubbleStatus.automations([]) == .quiet)
    }

    private func task(_ status: LongTask.Status, done: Int = 0, of total: Int = 0) -> LongTask {
        var task = LongTask(conversationID: "c", kind: .coding, cwd: "/tmp", title: "Task", goal: "Goal")
        task.status = status
        task.progress = TaskProgress(items: (0..<total).map { .init(id: "\($0)", title: "Step \($0)", state: $0 < done ? .completed : .pending) })
        return task
    }

    @Test func whatNeedsYouComesFirst() {
        let status = BubbleStatus.conversations(waiting: 1, working: 3)
        #expect(status.text == "1 needs you" && status.tone == .needsYou)
        #expect(BubbleStatus.conversations(waiting: 2, working: 0).text == "2 need you")
        // The task that asks and its approval are the same thing, counted once.
        #expect(BubbleStatus.conversations(waiting: 1, working: 1, tasks: [task(.needsYou("Allow?"))]).text == "1 needs you")
    }

    @Test func aLongTaskShowsHowFarItIs() {
        let status = BubbleStatus.conversations(waiting: 0, working: 1, tasks: [task(.working, done: 3, of: 12)])
        #expect(status.text == "3 of 12 done" && status.progress == 0.25 && status.tone == .working)
        // With no list yet, or something else running too, there's no one number.
        #expect(BubbleStatus.conversations(waiting: 0, working: 1, tasks: [task(.working)]) == BubbleStatus(text: "1 working", tone: .working))
        #expect(BubbleStatus.conversations(waiting: 0, working: 2, tasks: [task(.working, done: 3, of: 12)]).progress == nil)
        // Between two turns nothing runs for a moment; the task is still working.
        #expect(BubbleStatus.conversations(waiting: 0, working: 0, tasks: [task(.working)]).text == "1 working")
    }

    @Test func aTaskWaitingForYourPlanSaysWhenItResumes() {
        let status = BubbleStatus.conversations(waiting: 0, working: 0, tasks: [task(.waitingForPlan(until: Date()))])
        #expect(status.text?.hasPrefix("Resumes ") == true && status.tone == .quiet)
    }

    @Test func pullRequestsToReviewAndFailingChecks() {
        func pr(_ checks: GitHubPullRequest.Checks) -> GitHubPullRequest {
            GitHubPullRequest(url: URL(string: "https://github.com/a/b/pull/1")!, title: "PR", number: 1, repo: "a/b", author: nil,
                              isDraft: false, updatedAt: nil, checks: checks, review: nil)
        }
        #expect(BubbleStatus.github(GitHubPullRequests(mine: [pr(.passing)], toReview: [], fetchedAt: .now)) == .quiet)
        #expect(BubbleStatus.github(GitHubPullRequests(mine: [pr(.failing)], toReview: [], fetchedAt: .now)).text == "1 failing")
        #expect(BubbleStatus.github(GitHubPullRequests(mine: [pr(.failing)], toReview: [pr(.none)], fetchedAt: .now)).text == "1 to review")
    }

    private func snapshot(cpu: Double = 0.1, pressure: MemoryPressure = .normal, free: UInt64 = 50, battery: BatteryInfo? = nil,
                          thermal: ThermalLevel = .nominal) -> SystemSnapshot {
        SystemSnapshot(date: .now, cpu: cpu, cpuPerCore: [], loadAverage: [], memory: MemoryUsage(total: 16, app: 4, wired: 1, compressed: 1, cached: 2, swapUsed: 0),
                       memoryPressure: pressure, disk: DiskUsage(total: 100, available: free), battery: battery, networkIn: 0, networkOut: 0,
                       processes: [], thermal: thermal, uptime: 0)
    }

    @Test func theMacSpeaksUpOnlyWhenSomethingIsWrong() {
        #expect(BubbleStatus.system([snapshot()]) == .quiet)
        #expect(BubbleStatus.system([snapshot(thermal: .serious)]).text == "Running hot")
        #expect(BubbleStatus.system([snapshot(pressure: .warning)]).text == "Low on memory")
        #expect(BubbleStatus.system([snapshot(free: 4)]).text == "Disk almost full")
        #expect(BubbleStatus.system([snapshot(battery: BatteryInfo(level: 0.08, isCharging: false, onACPower: false))]).text == "Battery 8%")
        #expect(BubbleStatus.system([snapshot(battery: BatteryInfo(level: 0.08, isCharging: true, onACPower: true))]) == .quiet)
        // A spike isn't news; ten busy seconds are.
        #expect(BubbleStatus.system([snapshot(), snapshot(), snapshot(), snapshot(), snapshot(cpu: 1)]) == .quiet)
        #expect(BubbleStatus.system([snapshot(cpu: 0.9)]) == .quiet)
        #expect(BubbleStatus.system(Array(repeating: snapshot(cpu: 0.9), count: 5)).text == "CPU 90%")
    }

    @Test func aRunningAutomationIsNamed() {
        func run(_ name: String, _ status: AutomationRun.Status) -> AutomationRun {
            AutomationRun(automationID: UUID(), automationName: name, trigger: .manual, status: status)
        }
        #expect(BubbleStatus.automations([run("Morning brief", .running), run("Old", .succeeded)]).text == "Morning brief")
        #expect(BubbleStatus.automations([run("A", .running), run("B", .running)]).text == "2 running")
        #expect(BubbleStatus.automations([run("A", .failed)]) == .quiet)
    }

    @Test func aPlanLimitNearlyUsedUpShowsOnTheDashboard() {
        #expect(BubbleStatus.dashboard(planUsed: 0.82) == BubbleStatus(text: "82% of plan", tone: .warning, progress: 0.82))
    }

    // MARK: Light

    /// Every page glows from the top, strongest there, in every window it fits in.
    @Test(arguments: windows)
    func aPagesLightFallsInFromTheTop(size: CGSize) throws {
        let spots = SectionLight.page(size)
        let main = try #require(spots.first)
        #expect(main.center.y == 0 && (0...size.width).contains(main.center.x))
        #expect(main.radius >= size.height * 0.7)
        #expect(spots.dropFirst().allSatisfy { $0.share < main.share })
    }

    @Test func eachSectionHasItsOwnColour() {
        #expect(Set(AppSection.allCases.map(\.tint)).count == AppSection.allCases.count)
    }

    // MARK: Getting around

    @Test @MainActor func startsOnTheHomeScreen() {
        let scratch = ScratchDefaults()
        let model = AppModel(activity: ActivityLog(fileURL: scratch.folder.appendingPathComponent("activity.jsonl")),
                             automations: AutomationCenter(directory: scratch.folder, defaults: scratch.defaults),
                             tasks: TaskStore(directory: scratch.folder), defaults: scratch.defaults)
        #expect(model.section == nil)
        #expect(model.bubbleStatus(of: .sessions) == .quiet)
    }
}
