import SwiftUI

/// What's next in your calendar, with a button to join when it's a video call.
struct CalendarPage: View {
    let island: Island
    private var meetings: Meetings { island.meetings }

    var body: some View {
        if meetings.access != .granted {
            VStack(alignment: .leading, spacing: 10) {
                EmptyPage(symbol: "calendar", title: "Your next meeting", detail: meetings.access == .denied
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
                    VStack(alignment: .leading, spacing: 12) {
                        NextMeeting(meeting: first, now: now) { join(first) }
                        let rest = list.filter { $0.id != first.id || $0.start != first.start }.prefix(3)
                        if !rest.isEmpty {
                            VStack(spacing: 2) {
                                ForEach(Array(rest), id: \.self.key) { meeting in MeetingRow(meeting: meeting, now: now) { join(meeting) } }
                            }
                        }
                    }
                } else {
                    EmptyPage(symbol: "calendar", title: "Nothing coming up", detail: "Your calendar is free for the next day.")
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
        HStack(spacing: 14) {
            Capsule().fill(meeting.tint).frame(width: 4, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text([Meetings.when(meeting, at: now), meeting.times, meeting.place].compactMap(\.self).joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let call = meeting.call { JoinButton(call: call, action: join) }
        }
        .accessibilityElement(children: .contain)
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
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(.green.opacity(isHovered ? 1 : 0.85), in: .capsule)
                .foregroundStyle(.black)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Join in \(call.service): \(call.url.host() ?? "")")
        .accessibilityLabel("Join in \(call.service)")
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let now: Date
    let join: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(meeting.tint).frame(width: 7, height: 7)
            Text(meeting.title).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 8)
            Text(Calendar.current.isDate(meeting.start, inSameDayAs: now) ? meeting.times : "tomorrow, \(meeting.start.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.5)).lineLimit(1).fixedSize()
            if let call = meeting.call {
                Button("Join", action: join).buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(.green).help("Join in \(call.service)")
            }
        }
        .padding(.horizontal, 2)
        .frame(height: 24)
    }
}
