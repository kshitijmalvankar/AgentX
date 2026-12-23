import SwiftUI

/// The cover of what's playing, or its app's icon while there isn't one.
struct CoverArt: View {
    let playing: NowPlaying
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let cover = playing.cover {
                Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
            } else if let icon = AppIcons.icon(playing.track?.app) {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.12))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .contentShape(.rect)   // a wide cover is cut off, and so is where it takes clicks
    }
}

/// Apps' names and icons by bundle identifier, looked up once.
@MainActor
enum AppIcons {
    private static var found: [String: (name: String, icon: NSImage)?] = [:]

    private static func look(_ id: String) -> (name: String, icon: NSImage)? {
        if let known = found[id] { return known }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { url in
            (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), NSWorkspace.shared.icon(forFile: url.path))
        }
        found[id] = .some(app)
        return app
    }

    static func icon(_ id: String?) -> NSImage? { id.flatMap { look($0)?.icon } }
    static func name(_ id: String?) -> String? { id.flatMap { look($0)?.name } }
}

struct NowPlayingPage: View {
    let island: Island
    private var playing: NowPlaying { island.nowPlaying }
    private var light: IslandLight { playing.light }

    var body: some View {
        if let track = playing.track {
            HStack(spacing: 22) {
                Button { openPlayer(track) } label: {
                    CoverArt(playing: playing, size: 128, radius: 22)
                        .shadow(color: light.first.opacity(0.5 * light.strength), radius: 20, y: 5)
                        .scaleEffect(track.isPlaying ? 1 : 0.93)
                        .animation(Motion.settle, value: track.isPlaying)
                }
                .buttonStyle(.plain)
                .help("Open \(AppIcons.name(track.app) ?? "the player")")
                .accessibilityLabel("Open \(AppIcons.name(track.app) ?? "the player")")

                VStack(alignment: .leading, spacing: 0) {
                    TrackTitle(title: track.title)
                    Text(track.artist.isEmpty ? AppIcons.name(track.app) ?? " " : track.artist)
                        .font(.system(size: 14)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
                    TrackPosition(track: track, light: light) { playing.send(.seek($0)) }
                        .padding(.top, 9)
                    HStack(spacing: 8) {
                        StepButton(track: track, forward: false, send: playing.send)
                        PlayerButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", label: track.isPlaying ? "Pause" : "Play", isMain: true) { playing.send(.toggle) }
                        StepButton(track: track, forward: true, send: playing.send)
                        Spacer(minLength: 8)
                        output(track)
                    }
                    .padding(.leading, -8)   // the symbol lines up with the title, not its button's edge
                    .padding(.top, 3)
                }
            }
        } else {
            EmptyPage(symbol: "music.note", light: .music, title: "Nothing playing", detail: playing.problem ?? "Play something in any app and it shows up here.")
        }
    }

    /// Where this app's sound goes, when Sound and Display is on.
    @ViewBuilder private func output(_ track: NowPlaying.Track) -> some View {
        if let app = island.sound.apps.first(where: { $0.id == track.app }), island.sound.outputs.count > 1 {
            ViewThatFits(in: .horizontal) {
                OutputMenu(sound: island.sound, app: app, look: .named)
                OutputMenu(sound: island.sound, app: app, look: .symbol)
            }
        } else {
            SoundBars(color: light.first, isMoving: track.isPlaying).frame(width: 22, height: 17).padding(.trailing, 2)
        }
    }

    private func openPlayer(_ track: NowPlaying.Track) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.app) else { return }
        island.close()
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

/// Big when it fits on a line; a video's long title gets two smaller ones.
private struct TrackTitle: View {
    let title: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(title).font(.system(size: 22, weight: .bold)).lineLimit(1)
            Text(title).font(.system(size: 18, weight: .bold)).lineLimit(1)
            Text(title).font(.system(size: 15, weight: .bold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 1)
    }
}

/// How far along it is. Drag it to go somewhere else.
private struct TrackPosition: View {
    let track: NowPlaying.Track
    let light: IslandLight
    let seek: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        // Once a second is enough, and only while it's open and playing.
        TimelineView(.periodic(from: track.measuredAt, by: track.isPlaying ? 1 : 3600)) { timeline in
            if track.duration > 0 {
                let now = dragged ?? track.position(at: timeline.date)
                VStack(spacing: 4) {
                    GeometryReader { area in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule().fill(LinearGradient(colors: [light.first, .white], startPoint: .leading, endPoint: .trailing)).frame(width: max(7, area.size.width * min(1, now / track.duration)))
                        }
                        .frame(height: dragged == nil ? 7 : 11)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { dragged = min(1, max(0, $0.location.x / max(1, area.size.width))) * track.duration }
                            .onEnded { _ in
                                if let dragged { seek(dragged) }
                                dragged = nil
                            })
                    }
                    .frame(height: 14)
                    .animation(Motion.quick, value: dragged == nil)
                    HStack {
                        Text(Self.clock(now))
                        Spacer()
                        Text("−" + Self.clock(track.duration - now))
                    }
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.62))
                }
                .accessibilityElement()
                .accessibilityLabel("Position")
                .accessibilityValue("\(Self.clock(now)) of \(Self.clock(track.duration))")
                .accessibilityAdjustableAction { seek(max(0, now + ($0 == .increment ? 10 : -10))) }
            } else {
                // Without a length the position is often wrong too, so say neither.
                Text("Playing in \(AppIcons.name(track.app) ?? "another app")")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                    .padding(.vertical, 8)
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds.rounded(.down))).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// Before or after play: another track, or some seconds back or on where there isn't one.
private struct StepButton: View {
    let track: NowPlaying.Track
    let forward: Bool
    let send: (NowPlaying.Command) -> Void
    /// The numbers macOS has a symbol for.
    private static let drawn: Set<Double> = [5, 10, 15, 30, 45, 60, 75, 90]

    var body: some View {
        let step = track.step(forward: forward)
        PlayerButton(symbol: symbol(step), label: label(step)) { track.command(forward: forward).map(send) }
            .disabled(step == .none)
            .opacity(step == .none ? 0.3 : 1)
    }

    private func symbol(_ step: NowPlaying.Step) -> String {
        guard case .seconds(let seconds) = step else { return forward ? "forward.fill" : "backward.fill" }
        return (forward ? "goforward" : "gobackward") + (Self.drawn.contains(seconds) ? ".\(Int(seconds))" : "")
    }

    private func label(_ step: NowPlaying.Step) -> String {
        guard case .seconds(let seconds) = step else { return forward ? "Next" : "Previous" }
        return "\(Int(seconds)) seconds \(forward ? "on" : "back")"
    }
}

private struct PlayerButton: View {
    let symbol: String
    let label: String
    /// Play and pause: black on white, and bigger.
    var isMain = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: isMain ? 19 : 17))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isMain ? .black : .white)
                .frame(width: isMain ? 46 : 38, height: isMain ? 46 : 38)
                .background(.white.opacity(isMain ? 1 : isHovered ? 0.15 : 0), in: .circle)
                .scaleEffect(isMain && isHovered ? 1.06 : 1)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A page with nothing on it.
struct EmptyPage: View {
    let symbol: String
    let light: IslandLight
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(light.gradient)
                .frame(width: 54, height: 54)
                .frosted(.circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 18, weight: .bold))
                Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.68)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}
