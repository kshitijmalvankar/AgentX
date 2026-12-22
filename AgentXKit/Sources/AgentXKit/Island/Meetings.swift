import AppKit
import EventKit
import Foundation
import Observation

/// Something in your calendar with a time.
struct Meeting: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var start: Date
    var end: Date
    var location: String?
    /// The video call, when the event has a link to one.
    var call: VideoCall?
    var color: Agenda.RGB?
}

/// A link to a video call that AgentX knows. Anyone can put a link in an invitation, so only the
/// services' own addresses count, and it only opens when you click Join.
struct VideoCall: Equatable, Sendable {
    var service: String
    var url: URL

    /// The first one in an event's link, place or notes.
    static func find(in texts: [String?]) -> VideoCall? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap(\.self) {
            let text = String(text.prefix(20_000))
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, let call = VideoCall(url) { return call }
            }
        }
        return nil
    }

    init?(_ link: URL) {
        let url = Self.unwrapped(link)
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil, let host = url.host()?.lowercased() else { return nil }
        let path = url.path().lowercased()
        func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        func at(_ starts: String...) -> Bool { starts.contains { path.hasPrefix($0) } }
        let service: String? = switch true {
        case (on("zoom.us") || on("zoomgov.com")) && at("/j/", "/my/", "/w/", "/s/"): "Zoom"
        case host == "meet.google.com" && path.count > 1: "Google Meet"
        case host == "teams.microsoft.com" && at("/l/meetup-join/", "/meet/"), host == "teams.live.com" && at("/meet/"), host == "teams.cloud.microsoft" && at("/meet/", "/l/meetup-join/"): "Teams"
        case on("webex.com") && path.count > 1: "Webex"
        case host == "facetime.apple.com" && at("/join"): "FaceTime"
        case on("whereby.com") && path.count > 1: "Whereby"
        case host == "meet.jit.si" && path.count > 1: "Jitsi"
        case host == "meet.goto.com" && path.count > 1, host == "global.gotomeeting.com" && at("/join/"): "GoTo"
        case host == "chime.aws" && path.count > 1: "Chime"
        case host == "app.slack.com" && at("/huddle/"): "Slack"
        default: nil
        }
        guard let service else { return nil }
        (self.service, self.url) = (service, url)
    }

    /// Outlook and Google wrap links in their own. What's inside is held to the same rules.
    private static func unwrapped(_ url: URL) -> URL {
        guard let host = url.host()?.lowercased(), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let name = host.hasSuffix(".safelinks.protection.outlook.com") ? "url" : host == "www.google.com" && parts.path == "/url" ? "q" : nil
        guard let name, let inner = parts.queryItems?.first(where: { $0.name == name })?.value.flatMap({ URL(string: $0) }) else { return url }
        return inner
    }
}

/// What's next in your calendar, and how soon. It never asks for access by itself.
@MainActor
@Observable
final class Meetings {
    /// Not over yet, in the next day, soonest first.
    private(set) var upcoming: [Meeting] = []
    private(set) var access = CalendarAccess.notDetermined
    /// The time it was when we last looked. It moves on whenever that changes what's shown.
    private(set) var now = Date()

    /// Minutes before the start that the countdown begins.
    @ObservationIgnored var lead = 10 { didSet { if lead != oldValue, isOn { look() } } }
    /// A meeting is about to start.
    @ObservationIgnored var onStarting: (Meeting) -> Void = { _ in }
    /// Where they come from (tests have their own).
    @ObservationIgnored var source: (access: @MainActor () -> CalendarAccess, load: @MainActor (Date, Date) async -> [Meeting]) = (
        { CalendarService.access(to: .event) }, { await CalendarService.shared.meetings(from: $0, to: $1) })
    @ObservationIgnored private var isOn = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var said: Set<String> = []

    func start() {
        guard !isOn else { return }
        isOn = true
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in Task { @MainActor in await self?.refresh() } }
        for (center, name) in [(NotificationCenter.default, Notification.Name.EKEventStoreChanged), (NotificationCenter.default, .NSCalendarDayChanged),
                               (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: changed)))
        }
        Task { await refresh() }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        watcher?.cancel()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        upcoming = []
    }

    func refresh() async {
        let from = Date()
        access = source.access()
        let found = await source.load(from, from.addingTimeInterval(86_400))
        guard isOn else { return }
        if found != upcoming { upcoming = found }
        look()
    }

    /// The page's button: macOS asks for Calendar.
    func requestAccess() async {
        await CalendarService.shared.requestCalendarAccess()
        await refresh()
    }

    /// See what time it is, then sleep until that matters again.
    private func look() {
        watcher?.cancel()
        now = Date()
        if upcoming.contains(where: { $0.end <= now }) { upcoming.removeAll { $0.end <= now } }
        if let starting = upcoming.first(where: { Self.isStarting($0, at: now) }), said.insert("\(starting.id) \(starting.start.timeIntervalSince1970)").inserted {
            onStarting(starting)
        }
        // At least once an hour, to bring in what's a day away by now.
        let hour = now.addingTimeInterval(3600), next = Self.nextLook(upcoming, after: now, lead: lead), isHourly = next == nil || next! >= hour
        watcher = Task {
            try? await Task.sleep(for: .seconds(max(0.5, min(next ?? hour, hour).timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            if isHourly { await refresh() } else { look() }
        }
    }

    // MARK: When

    /// The one to count down to: from `lead` minutes before it starts until 5 minutes after.
    static func soon(_ meetings: [Meeting], at now: Date, lead: Int) -> Meeting? {
        let close = meetings.filter { $0.start.timeIntervalSince(now) <= Double(lead) * 60 && $0.start.timeIntervalSince(now) > -300 && $0.end > now }
        // Of two at once, the one with a call to join.
        return close.min { ($0.start, $0.call == nil ? 1 : 0) < ($1.start, $1.call == nil ? 1 : 0) }
    }

    /// Whole minutes left; 0 once it has started.
    static func minutes(until meeting: Meeting, at now: Date) -> Int { max(0, Int((meeting.start.timeIntervalSince(now) / 60).rounded(.up))) }

    /// In the minute before it starts, and the one after (this Mac may have been asleep).
    static func isStarting(_ meeting: Meeting, at now: Date) -> Bool { (-60...60).contains(meeting.start.timeIntervalSince(now)) }

    /// The next moment something changes: the countdown begins, a minute passes, it starts, it ends.
    static func nextLook(_ meetings: [Meeting], after now: Date, lead: Int) -> Date? {
        meetings.flatMap { m in (0...max(1, lead)).map { m.start.addingTimeInterval(Double(-60 * $0)) } + [m.start.addingTimeInterval(300), m.end] }
            .filter { $0 > now }.min()
    }

    var soon: Meeting? { Self.soon(upcoming, at: now, lead: lead) }

    /// "in 8 min", "now", "since 14:00", "in 3 hr", "tomorrow".
    static func when(_ meeting: Meeting, at now: Date, calendar: Calendar = .current) -> String {
        let minutes = minutes(until: meeting, at: now)
        if minutes == 0 { return now.timeIntervalSince(meeting.start) < 300 ? "now" : "since \(meeting.start.formatted(date: .omitted, time: .shortened))" }
        if !calendar.isDate(meeting.start, inSameDayAs: now) { return "tomorrow" }
        if minutes < 60 { return "in \(minutes) min" }
        return "in \(minutes / 60) hr" + (minutes % 60 == 0 || minutes >= 300 ? "" : " \(minutes % 60) min")
    }
}

extension CalendarService {
    /// Events with a time that aren't over by `from`, without the ones you declined. Never asks for access.
    func meetings(from: Date, to: Date) -> [Meeting] {
        events(from: from, to: to).filter { event in
            !event.isAllDay && event.endDate > from && event.status != .canceled
                && event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } != true
        }.map { event in
            Meeting(id: event.calendarItemIdentifier, title: event.title ?? "Untitled event", start: event.startDate, end: event.endDate,
                    location: event.location, call: VideoCall.find(in: [event.url?.absoluteString, event.location, event.notes]), color: Self.rgb(event.calendar?.cgColor))
        }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }
}
