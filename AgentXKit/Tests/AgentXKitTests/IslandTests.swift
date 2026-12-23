import Foundation
import Testing
@testable import AgentXKit

@MainActor
@Suite("Island: settings")
struct IslandSettingsTests {
    @Test func keepsWhatYouChose() {
        let scratch = ScratchDefaults("agentx-island")
        defer { scratch.remove() }
        var settings = IslandSettings()
        settings.pages = [.controls, .claude, .nowPlaying, .shelf, .calendar]
        settings.meetingLead = 30
        settings.clearsAfterDragging = false
        settings.answersHere = false
        settings.hiddenPages = [.claude]
        settings.hiddenControls = [.keyboard]
        settings.opensOnHover = false
        settings.stays = .never
        settings.showsBubbles = false
        settings.style = .glass
        settings.save(to: scratch.defaults)
        #expect(IslandSettings.load(from: scratch.defaults) == settings)
        #expect(settings.shownPages == [.controls, .nowPlaying, .shelf, .calendar])
        #expect(!settings.shows(.keyboard))
        #expect(settings.shows(.apps))
    }

    @Test func startsWithEverythingOn() {
        let scratch = ScratchDefaults("agentx-island")
        defer { scratch.remove() }
        let settings = IslandSettings.load(from: scratch.defaults)
        #expect(settings.isOn && settings.opensOnHover && settings.stays == .shelf)
        #expect(settings.shownPages == IslandPage.allCases)
    }

    @Test("Settings from another version keep what's understood and fill in the rest", arguments: [
        #"{"isOn":false}"#,
        #"{"isOn":false,"pages":["controls","controls"],"look":"plaid","size":7,"somethingNew":true}"#,
        #"{"isOn":false,"pages":["controls","weather"]}"#,
    ])
    func readsOtherVersions(json: String) throws {
        let settings = try JSONDecoder().decode(IslandSettings.self, from: Data(json.utf8))
        #expect(!settings.isOn)
        #expect(settings.style == .glow && settings.size == .medium)
        #expect(settings.pages.count == IslandPage.allCases.count && Set(settings.pages) == Set(IslandPage.allCases))
    }

    @Test func theFitStaysReasonable() throws {
        #expect(IslandSettings().extraHeight == 2)
        let settings = try JSONDecoder().decode(IslandSettings.self, from: Data(#"{"extraHeight":500,"extraWidth":-500}"#.utf8))
        #expect(settings.extraHeight == 12 && settings.extraWidth == -8)
        #expect(try JSONDecoder().decode(IslandSettings.self, from: Data(#"{"meetingLead":-3}"#.utf8)).meetingLead == 0)
    }

    @Test func aBrokenFileStartsOver() {
        let scratch = ScratchDefaults("agentx-island")
        defer { scratch.remove() }
        scratch.defaults.set(Data("not json".utf8), forKey: IslandSettings.key)
        #expect(IslandSettings.load(from: scratch.defaults) == IslandSettings())
    }
}

extension IslandGlance {
    /// Beside the camera, from what's going on.
    static func of(claude: BubbleStatus, waiting: Int, isMusicPlaying: Bool, minutesToMeeting: Int? = nil, files: Int = 0, settings: IslandSettings) -> IslandGlance? {
        IslandGlance(IslandActivity.going(claude: claude, waiting: waiting, isMusicPlaying: isMusicPlaying, minutesToMeeting: minutesToMeeting, files: files, settings: settings), hasBubbles: settings.showsBubbles)
    }
}

@MainActor
@Suite("Island: what it shows")
struct IslandGlanceTests {
    private let working = BubbleStatus(text: "2 of 4 done", tone: .working, progress: 0.5)

    @Test func nothingWhenItsQuiet() {
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: false, settings: IslandSettings()) == nil)
        // Waiting for your plan to reset isn't work.
        #expect(IslandGlance.of(claude: BubbleStatus(text: "Resumes 14:00"), waiting: 0, isMusicPlaying: false, settings: IslandSettings()) == nil)
    }

    @Test func whatNeedsYouComesFirst() {
        let glance = IslandGlance.of(claude: BubbleStatus(text: "2 need you", tone: .needsYou), waiting: 2, isMusicPlaying: true, settings: IslandSettings())
        #expect(glance == IslandGlance(left: .hand, right: .count(2)))
        // A long task can be stuck without a request to approve.
        #expect(IslandGlance.of(claude: BubbleStatus(tone: .needsYou), waiting: 0, isMusicPlaying: false, settings: IslandSettings())?.right == .count(1))
    }

    @Test func everythingThatsGoingOnInItsOrder() {
        let settings = IslandSettings(), asking = BubbleStatus(tone: .needsYou)
        #expect(IslandActivity.going(claude: working, waiting: 0, isMusicPlaying: true, minutesToMeeting: 8, files: 2, settings: settings) == [.meeting(8), .music, .claude(0.5), .files(2)])
        #expect(IslandActivity.going(claude: asking, waiting: 1, isMusicPlaying: true, settings: settings) == [.needsYou(1), .music])
        #expect(IslandActivity.going(claude: .quiet, waiting: 0, isMusicPlaying: false, settings: settings).isEmpty)
        // Each has a page of its own: that's how its bubble is told from the others, and what it opens.
        for status in [working, asking] {
            let pages = IslandActivity.going(claude: status, waiting: 1, isMusicPlaying: true, minutesToMeeting: 8, files: 2, settings: settings).map(\.page)
            #expect(Set(pages).count == pages.count && pages.count - 1 <= IslandGeometry.mostBubbles)
        }
        var hidden = settings
        hidden.hiddenPages = [.nowPlaying]
        #expect(IslandActivity.going(claude: working, waiting: 0, isMusicPlaying: true, settings: hidden) == [.claude(0.5)])
    }

    @Test func musicAndClaudeShareItWithoutBubbles() {
        #expect(IslandGlance.of(claude: working, waiting: 0, isMusicPlaying: true, settings: IslandSettings()) == IslandGlance(left: .cover, right: .bars), "Claude has a bubble")
        var single = IslandSettings()
        single.showsBubbles = false
        #expect(IslandGlance.of(claude: working, waiting: 0, isMusicPlaying: true, settings: single) == IslandGlance(left: .cover, right: .working(0.5)))
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: true, files: 2, settings: single) == IslandGlance(left: .cover, right: .bars))
        #expect(IslandGlance.of(claude: working, waiting: 0, isMusicPlaying: false, settings: IslandSettings()) == IslandGlance(left: .claude, right: .working(0.5)))
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: true, settings: IslandSettings()) == IslandGlance(left: .cover, right: .bars))
    }

    @Test func showsOnlyWhatYouAllow() {
        var settings = IslandSettings()
        settings.showsMusicWhenClosed = false
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: true, settings: settings) == nil)
        settings.hiddenPages = [.claude]
        #expect(IslandGlance.of(claude: BubbleStatus(tone: .needsYou), waiting: 1, isMusicPlaying: true, settings: settings) == nil)
    }

    @Test func saysWhatClaudeFinished() throws {
        let done = try #require(IslandNotice.finished("Fix login", result: ["is_error": false, "result": "\n\n**Fixed** the `login` bug.\nMore."], conversation: "s1"))
        #expect(done.kind == .done && done.title == "Fix login" && done.detail == "Fixed the login bug." && done.conversation == "s1")
        #expect(IslandNotice.finished("Fix login", result: ["is_error": true, "result": "Out of credit"], conversation: "s1")?.kind == .failed)
        // Stopped by you: an error without words.
        #expect(IslandNotice.finished("Fix login", result: ["is_error": true, "subtype": "error_during_execution"], conversation: "s1") == nil)
        #expect(IslandNotice.finished("Fix login", result: [:], conversation: "s1")?.detail == "Done")
    }

    @Test func aChatWithALongTaskIsListedOnce() {
        let task = LongTask(sessionId: "s1", conversationID: "c1", kind: .coding, cwd: "/tmp/app", title: "Build it", goal: "Build it")
        let same = Conversation(id: "c1", sessionId: "s1", cwd: "/tmp/app", title: "Build it")
        same.liveState = .running
        let other = Conversation(id: "c2", sessionId: "s2", cwd: "/tmp/site", title: "Fix the header")
        other.liveState = .waiting
        let idle = Conversation(id: "c3", sessionId: "s3", cwd: "/tmp/site", title: "Old")
        idle.liveState = .idle
        let work = ClaudePage.work(tasks: [task], conversations: [same, other, idle])
        #expect(work.map(\.id) == ["s1", "s2"])
        #expect(work[1].detail == "site" && work[1].isWaiting)

        // Claude in another app is listed after what's here, and never twice.
        let away = ["s1", "s9"].map { ExternalWork(id: $0, title: "Away", folder: "app", session: ExternalSession(pid: 1, entrypoint: "claude-desktop", activity: .working)) }
        let all = ClaudePage.work(tasks: [task], conversations: [same, other, idle], elsewhere: away)
        #expect(all.map(\.id) == ["s1", "s2", "s9"])
        #expect(all[2].detail == "In the Claude app · app" && all[2].isWorking && all[2].external?.id == "s9")
    }
}

@Suite("Island: where it is")
struct IslandGeometryTests {
    private let mac = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1470, height: 956), notch: CGSize(width: 179, height: 32), hasNotch: true)

    @Test func closedItCoversTheCameraAndNothingElse() {
        #expect(mac.frame(of: mac.closedSize(isBusy: false)) == CGRect(x: 645.5, y: 924, width: 179, height: 32))
        #expect(mac.closedSize(isBusy: true) == CGSize(width: 255, height: 32))
        #expect(mac.hotArea(isBusy: false).contains(CGPoint(x: 735, y: 955.99)))
        #expect(!mac.hotArea(isBusy: false).contains(CGPoint(x: 600, y: 940)))
    }

    @Test func bubblesSitBesideItAndOpenIt() {
        let island = mac.frame(of: mac.closedSize(isBusy: true)), first = mac.bubble(0), last = mac.bubble(IslandGeometry.mostBubbles - 1)
        #expect(first.minX == island.maxX + IslandGeometry.bubbleGap && first.midY == island.midY && first.minY >= island.minY)
        #expect(mac.bubble(1).minX - first.maxX == IslandGeometry.bubbleGap)
        #expect(!mac.hotArea(isBusy: true).contains(CGPoint(x: first.midX, y: first.midY)), "without one, the menu bar keeps that place")
        #expect(mac.hotArea(isBusy: true, bubbles: 1).contains(CGPoint(x: first.midX, y: first.midY)) && !mac.hotArea(isBusy: true, bubbles: 1).contains(CGPoint(x: last.midX, y: last.midY)))
        // Opened from a bubble, it's under the pointer, or it would close again.
        for size in IslandSettings.Size.allCases { #expect(last.maxX < mac.screen.midX + size.width / 2) }
    }

    @Test func everythingFitsItsWindow() {
        #expect(mac.windowFrame.maxY == 956 && mac.windowFrame.midX == 735)
        for size in IslandSettings.Size.allCases { #expect(size.width + 40 < IslandGeometry.window.width) }
        // The buttons fit beside the camera: the pages that don't on its left go to its right, next to the two that are always there.
        for size in IslandSettings.Size.allCases {
            let sides = mac.buttonSides(IslandPage.allCases, width: size.width), room = (size.width - mac.notch.width) / 2 - 14
            #expect(sides.left + sides.right == IslandPage.allCases)
            #expect(CGFloat(sides.left.count) * 34 <= room && CGFloat(sides.right.count + 2) * 34 <= room)
        }
        #expect(mac.dropArea.contains(CGPoint(x: 735, y: 956)) && mac.dropArea.width < IslandSettings.Size.small.width)
    }

    @Test func aScreenWithoutACameraOnlyAnswersAtItsEdge() {
        let other = IslandGeometry(screen: CGRect(x: 1470, y: 0, width: 1920, height: 1080), notch: CGSize(width: 150, height: 25), hasNotch: false)
        #expect(other.hotArea(isBusy: false).contains(CGPoint(x: 2430, y: 1080)))
        #expect(!other.hotArea(isBusy: false).contains(CGPoint(x: 2430, y: 1070)))   // the menu bar stays usable
        #expect(other.hotArea(isBusy: true).contains(CGPoint(x: 2430, y: 1070)))
    }

    @Test func theOutlineStaysInside() {
        let path = IslandShape(top: 12, bottom: 30).path(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(path.boundingRect.insetBy(dx: 0.01, dy: 0.01).minX >= -12 && path.boundingRect.maxX <= 212.01)
        #expect(path.boundingRect.maxY <= 100.01)
        #expect(!path.contains(CGPoint(x: 2, y: 98)) && path.contains(CGPoint(x: 100, y: 98)))
        // While it's still tiny, the corners shrink with it.
        #expect(IslandShape(top: 12, bottom: 30).path(in: CGRect(x: 0, y: 0, width: 40, height: 20)).boundingRect.maxY <= 20.01)
    }
}

@MainActor
@Suite("Island: a page you clicked")
struct IslandKeptPageTests {
    private func island(_ change: (inout IslandSettings) -> Void = { _ in }) -> (Island, ScratchDefaults) {
        let scratch = ScratchDefaults("agentx-island")
        var settings = IslandSettings()
        change(&settings)
        settings.save(to: scratch.defaults)
        return (Island(defaults: scratch.defaults), scratch)
    }

    @Test("Only the shelf waits for you: another page is in the way once you've left it")
    func theShelfStays() {
        let (island, scratch) = island()
        defer { scratch.remove() }
        island.open(.claude)
        island.pick(.shelf)
        #expect(island.isKept && island.page == .shelf)
        island.pick(.nowPlaying)
        #expect(!island.isKept && island.page == .nowPlaying && island.phase == .open)
        island.pick(.nowPlaying)
        #expect(island.phase == .open)
        island.pick(.shelf)
        island.open(.claude)   // a click on the line under it
        #expect(!island.isKept && island.page == .claude)
        island.pick(.shelf)
        island.pick(.shelf)
        #expect(!island.isKept && island.phase == .closed)
    }

    @Test func pointingAgainGoesBackToIt() {
        let (island, scratch) = island()
        defer { scratch.remove() }
        island.tell(FinishedWork(id: "a", title: "A", text: "1"))   // what it would open on otherwise
        island.open()
        #expect(island.page == .claude)
        island.pick(.calendar)
        island.close()
        island.open(.claude)   // a bubble, or a file
        island.close()
        island.open()
        #expect(island.page == .calendar)
        island.close()
        island.settings.hiddenPages = [.calendar]
        island.open()
        #expect(island.page == .claude)
    }

    @Test func anyPageStaysIfYouWant() {
        let (island, scratch) = island { $0.stays = .every }
        defer { scratch.remove() }
        island.open(.claude)
        #expect(!island.isKept, "only pointing at it: it closes when you leave")
        island.pick(.shelf)
        #expect(island.isKept && island.page == .shelf && island.phase == .open)
        island.pick(.calendar)
        #expect(island.isKept && island.page == .calendar, "another page takes its place")
        island.pick(.calendar)
        #expect(!island.isKept && island.phase == .closed)
        island.open(.claude)
        #expect(!island.isKept, "the next time starts afresh")
        island.pick(.claude)
        #expect(island.isKept && island.phase == .open, "the page it opened on can be kept too")
    }

    @Test func aFileBroughtToItGoesOnTheShelfAndItStays() {
        let (island, scratch) = island { $0.stays = .every }
        defer { scratch.remove() }
        island.open(.claude)
        island.pick(.calendar)
        island.open(.shelf)   // what holding a file over it does
        #expect(island.isKept && island.page == .shelf)
    }

    @Test func notWhenTurnedOff() {
        let (island, scratch) = island { $0.stays = .never }
        defer { scratch.remove() }
        island.open(.claude)
        island.pick(.shelf)
        #expect(!island.isKept && island.page == .shelf && island.phase == .open)
        island.pick(.shelf)
        #expect(island.phase == .open)
    }

    @Test("It says things under a page you keep, not over it, and not twice")
    func whereItSpeaks() {
        let work = IslandNotice(kind: .done, title: "Fix login", detail: "Done")
        let start = Date(), meeting = IslandNotice(kind: .meeting, title: "Standup", detail: "Starts now", meeting: Meeting(id: "1", title: "Standup", start: start, end: start + 900))
        func spot(_ notice: IslandNotice, _ phase: Island.Phase, _ page: IslandPage, _ isKept: Bool) -> Island.Spot { Island.spot(for: notice, phase: phase, page: page, isKept: isKept) }
        #expect(spot(work, .closed, .shelf, false) == .island)
        #expect(spot(work, .notice(meeting), .shelf, false) == .island)
        #expect(spot(work, .open, .shelf, false) == .nowhere)
        #expect(spot(work, .open, .shelf, true) == .line)
        #expect(spot(work, .open, .claude, true) == .nowhere)
        #expect(spot(meeting, .open, .claude, true) == .line)
        #expect(spot(meeting, .open, .calendar, true) == .nowhere)
    }
}
