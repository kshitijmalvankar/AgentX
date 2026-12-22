import SwiftUI

/// What's next in your calendar, with a button to join when it's a video call.
struct CalendarPage: View {
    let island: Island
    private var meetings: Meetings { island.meetings }

    var body: some View {
        if meetings.access != .granted {
            VStack(alignment: .leading, spacing: 14) {
                EmptyPage(symbol: "calendar", light: .calendar, title: "Your next meeting", detail: meetings.access == .denied
                          ? "AgentX isn't allowed to see your calendar. Turn it on in System Settings › Privacy & Security › Calendars."
                          : "AgentX can count down to it here and give you a button to join.")
                if meetings.access == .notDetermined {
                    IslandButton("Show My Calendar", symbol: "calendar") { Task { await meetings.requestAccess() } }
                }
            }
        } else {
            // The times move on while you look.
            TimelineView(.everyMinute) { timeline in
                let now = max(timeline.date, meetings.now), list = meetings.upcoming.filter { $0.end > now }
                let first = Meetings.soon(list, at: now, lead: meetings.lead) ?? list.first { $0.start > now } ?? list.first
                if let first {
                    VStack(alignment: .leading, spacing: 16) {
                        NextMeeting(meeting: first, now: now) { join(first) }
                        let rest = list.filter { $0.id != first.id || $0.start != first.start }.prefix(3)
                        if !rest.isEmpty {
                            VStack(spacing: 2) {
                                ForEach(Array(rest), id: \.self.key) { meeting in MeetingRow(meeting: meeting, now: now) { join(meeting) } }
                            }
                        }
                    }
                } else {
                    EmptyPage(symbol: "calendar", light: .calendar, title: "Nothing coming up", detail: "Your calendar is free for the next day.")
                }
            }
        }
    }

    private func join(_ meeting: Meeting) { island.join(meeting) }
}

extension Meeting {
    /// Each time a repeating one happens is its own.
    var key: String { "\(id) \(start.timeIntervalSince1970)" }

    var times: String { "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))" }
    /// Where it is, unless that's only the call's link.
    var place: String? { location.flatMap { $0.isBlank || $0.contains("://") ? nil : $0.split(whereSeparator: \.isNewline).first.map(String.init) } }
    var tint: Color { color.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .blue }
}

private struct NextMeeting: View {
    let meeting: Meeting
    let now: Date
    let join: () -> Void

    var body: some View {
        HStack(spacing: 18) {
            Countdown(meeting: meeting, now: now)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title).font(.system(size: 20, weight: .bold)).lineLimit(2).minimumScaleFactor(0.85)
                Text([Countdown.isShort(meeting, at: now) ? nil : Meetings.when(meeting, at: now), meeting.times, meeting.place].compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let call = meeting.call { JoinButton(call: call, action: join) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The minutes left in a ring that empties over the last hour. Before that, just the calendar's colour.
private struct Countdown: View {
    let meeting: Meeting
    let now: Date

    static func isShort(_ meeting: Meeting, at now: Date) -> Bool { meeting.start.timeIntervalSince(now) < 3600 }

    var body: some View {
        let left = meeting.start.timeIntervalSince(now), minutes = max(0, Int((left / 60).rounded(.up)))
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: 5)
            if left < 3600 {
                Circle().trim(from: 0, to: left <= 0 ? 1 : min(1, left / 3600))
                    .stroke(IslandLight.calendar.gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if minutes == 0 {
                    Text("Now").font(.system(size: 17, weight: .bold, design: .rounded))
                } else {
                    VStack(spacing: -3) {
                        Text("\(minutes)").font(.system(size: 25, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                        Text("min").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
                    }
                }
            } else {
                Image(systemName: "calendar").font(.system(size: 23, weight: .semibold)).foregroundStyle(meeting.tint)
            }
        }
        .padding(2.5)   // half of the ring's line
        .frame(width: 70, height: 70)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Meetings.when(meeting, at: now))
    }
}

/// Opens a meeting's video call.
struct JoinButton: View {
    let call: VideoCall
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label("Join", systemImage: "video.fill")
                .font(.system(size: 14, weight: .bold))
                .padding(.horizontal, 17)
                .frame(height: 38)
                .background(.white, in: .capsule)
                .foregroundStyle(.black)
                .scaleEffect(isHovered ? 1.05 : 1)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help("Join in \(call.service): \(call.url.host() ?? "")")
        .accessibilityLabel("Join in \(call.service)")
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let now: Date
    let join: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Capsule().fill(meeting.tint).frame(width: 4, height: 18)
            Text(meeting.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
            Text(Calendar.current.isDate(meeting.start, inSameDayAs: now) ? meeting.times : "tomorrow, \(meeting.start.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(.white.opacity(0.65)).lineLimit(1).fixedSize()
            if let call = meeting.call {
                Button("Join", action: join).buttonStyle(.plain).font(.system(size: 13, weight: .bold)).foregroundStyle(IslandLight.calendar.first).help("Join in \(call.service)")
            }
        }
        .padding(.leading, 32)   // under the ring's middle
        .frame(height: 28)
    }
}
