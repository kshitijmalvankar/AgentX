import Foundation
import Testing
@testable import AgentXKit

@Suite("Island: joining a call")
struct VideoCallTests {
    @Test(arguments: [
        ("https://us02web.zoom.us/j/123456789?pwd=abc", "Zoom"), ("https://zoom.us/my/someone", "Zoom"),
        ("https://meet.google.com/abc-defg-hij", "Google Meet"),
        ("https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=x", "Teams"), ("https://teams.live.com/meet/9312345", "Teams"),
        ("https://acme.webex.com/meet/someone", "Webex"), ("https://facetime.apple.com/join#v=1&p=x", "FaceTime"),
        ("https://eur02.safelinks.protection.outlook.com/?url=https%3A%2F%2Fzoom.us%2Fj%2F99&data=x", "Zoom"),
        ("https://www.google.com/url?q=https%3A%2F%2Fmeet.google.com%2Fabc-defg-hij&sa=D", "Google Meet"),
    ])
    func knows(link: String, service: String) throws {
        #expect(VideoCall(try #require(URL(string: link)))?.service == service)
    }

    @Test("Someone else wrote the invitation: only the services' own addresses get a Join button", arguments: [
        "http://zoom.us/j/1", "https://zoom.us.evil.example/j/1", "https://evil.example/zoom.us/j/1", "https://zoom.us@evil.example/j/1", "https://notzoom.us/j/1",
        "https://zoom.us/download", "https://zoom.us:8443/j/1", "https://meet.google.com/", "zoommtg://zoom.us/join?confno=1", "https://example.com",
        "https://www.google.com/url?q=https%3A%2F%2Fevil.example%2Fj%2F1", "https://safelinks.protection.outlook.com.evil.example/?url=https%3A%2F%2Fzoom.us%2Fj%2F1",
    ])
    func refuses(link: String) throws {
        #expect(VideoCall(try #require(URL(string: link))) == nil)
    }

    @Test func looksInTheLinkThePlaceAndTheNotes() {
        #expect(VideoCall.find(in: [nil, "Room 4", "Agenda: https://example.com/doc\nJoin: https://meet.google.com/abc-defg-hij."])?.url.path() == "/abc-defg-hij")
        #expect(VideoCall.find(in: ["https://zoom.us/j/1", "https://meet.google.com/abc"])?.service == "Zoom")
        #expect(VideoCall.find(in: [nil, "", "Call me"]) == nil)
    }
}

@MainActor
@Suite("Island: the next meeting")
struct MeetingsTests {
    private let nine = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func meeting(_ id: String, in minutes: Double, lasting: Double = 30, call: Bool = false) -> Meeting {
        let start = nine.addingTimeInterval(minutes * 60)
        return Meeting(id: id, title: id, start: start, end: start.addingTimeInterval(lasting * 60), call: call ? VideoCall(URL(string: "https://zoom.us/j/1")!) : nil)
    }

    @Test func countsDownFromTheLead() {
        let standup = meeting("standup", in: 10)
        #expect(Meetings.soon([standup], at: nine.addingTimeInterval(-1), lead: 10) == nil)
        #expect(Meetings.soon([standup], at: nine, lead: 10) == standup)
        #expect(Meetings.minutes(until: standup, at: nine) == 10)
        #expect(Meetings.minutes(until: standup, at: nine.addingTimeInterval(0.2)) == 10)
        #expect(Meetings.minutes(until: standup, at: nine.addingTimeInterval(599)) == 1)
        #expect(Meetings.minutes(until: standup, at: nine.addingTimeInterval(700)) == 0)
        // Five minutes in, you're there or you aren't.
        #expect(Meetings.soon([standup], at: nine.addingTimeInterval(899), lead: 10) == standup)
        #expect(Meetings.soon([standup], at: nine.addingTimeInterval(900), lead: 10) == nil)
        #expect(Meetings.soon([meeting("blink", in: 0, lasting: 1)], at: nine.addingTimeInterval(90), lead: 10) == nil)
    }

    @Test func ofTwoAtOnceTheOneWithACall() {
        #expect(Meetings.soon([meeting("focus", in: 5), meeting("call", in: 5, call: true), meeting("later", in: 8, call: true)], at: nine, lead: 10)?.id == "call")
    }

    @Test func looksAgainOnlyWhenSomethingChanges() {
        let later = meeting("later", in: 100)
        #expect(Meetings.nextLook([later], after: nine, lead: 10) == nine.addingTimeInterval(90 * 60))
        #expect(Meetings.nextLook([meeting("soon", in: 5)], after: nine.addingTimeInterval(1), lead: 10) == nine.addingTimeInterval(60))
        #expect(Meetings.nextLook([meeting("on", in: -2)], after: nine, lead: 10) == nine.addingTimeInterval(180))
        #expect(Meetings.nextLook([meeting("on", in: -20)], after: nine, lead: 10) == nine.addingTimeInterval(600))
        #expect(Meetings.nextLook([], after: nine, lead: 10) == nil)
        // With the countdown off, still in time to say it starts.
        #expect(Meetings.nextLook([later], after: nine, lead: 0) == nine.addingTimeInterval(99 * 60))
    }

    @Test func saysItOnceAroundTheStart() {
        let standup = meeting("standup", in: 0)
        #expect(Meetings.isStarting(standup, at: nine.addingTimeInterval(-60)) && Meetings.isStarting(standup, at: nine.addingTimeInterval(30)))
        #expect(!Meetings.isStarting(standup, at: nine.addingTimeInterval(-61)) && !Meetings.isStarting(standup, at: nine.addingTimeInterval(61)))
    }

    @Test(.timeLimit(.minutes(1))) func watchesTheClock() async throws {
        let meetings = Meetings(), start = Date().addingTimeInterval(61.5)
        let soon = Meeting(id: "soon", title: "Soon", start: start, end: start.addingTimeInterval(60))
        var said: [String] = []
        meetings.source = ({ .granted }, { _, _ in [soon] })
        meetings.onStarting = { said.append($0.id) }
        meetings.start()
        while meetings.upcoming.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(meetings.soon == soon && Meetings.minutes(until: soon, at: meetings.now) == 2 && said.isEmpty)
        while said.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(Meetings.minutes(until: soon, at: meetings.now) == 1)
        await meetings.refresh()   // the calendar changed: not said again
        #expect(said == ["soon"])
        meetings.stop()
        #expect(meetings.upcoming.isEmpty && meetings.soon == nil)
    }

    @Test func saysWhen() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 9)))
        func when(_ minutes: Double) -> String {
            let start = morning.addingTimeInterval(minutes * 60)
            return Meetings.when(Meeting(id: "a", title: "a", start: start, end: start.addingTimeInterval(3600)), at: morning, calendar: calendar)
        }
        #expect([when(8), when(60), when(95), when(400), when(-1), when(20 * 60)] == ["in 8 min", "in 1 hr", "in 1 hr 35 min", "in 6 hr", "now", "tomorrow"])
        #expect(when(-10).hasPrefix("since "))
    }

    @Test func theClosedIslandCountsDown() {
        let settings = IslandSettings(), working = BubbleStatus(text: "1 working", tone: .working)
        #expect(IslandGlance.of(claude: working, waiting: 0, isMusicPlaying: true, minutesToMeeting: 8, settings: settings) == IslandGlance(left: .meeting, right: .minutes(8)))
        #expect(IslandGlance.of(claude: BubbleStatus(tone: .needsYou), waiting: 1, isMusicPlaying: false, minutesToMeeting: 8, settings: settings)?.left == .hand)
        var off = settings
        off.meetingLead = 0
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: false, minutesToMeeting: 0, settings: off) == nil)
        off = settings
        off.hiddenPages = [.calendar]
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: false, minutesToMeeting: 3, settings: off) == nil)
    }

    @Test func filesShowWhenNothingElseDoes() {
        var settings = IslandSettings()
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: false, files: 2, settings: settings) == IslandGlance(left: .files, right: .files(2)))
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: true, files: 2, settings: settings)?.right == .bars)
        settings.showsFilesWhenClosed = false
        #expect(IslandGlance.of(claude: .quiet, waiting: 0, isMusicPlaying: false, files: 2, settings: settings) == nil)
    }
}
