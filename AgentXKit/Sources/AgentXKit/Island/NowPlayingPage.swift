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

    var body: some View {
        if let track = playing.track {
            HStack(spacing: 18) {
                Button { openPlayer(track) } label: {
                    CoverArt(playing: playing, size: 112, radius: 16)
                        .shadow(color: playing.tint.opacity(0.35), radius: 16)
                        .scaleEffect(track.isPlaying ? 1 : 0.94)
                        .animation(Motion.settle, value: track.isPlaying)
                }
                .buttonStyle(.plain)
                .help("Open \(AppIcons.name(track.app) ?? "the player")")
                .accessibilityLabel("Open \(AppIcons.name(track.app) ?? "the player")")

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            Text(track.artist.isEmpty ? AppIcons.name(track.app) ?? " " : track.artist)
                                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        SoundBars(color: playing.tint, isMoving: track.isPlaying).frame(width: 20, height: 16).padding(.top, 2)
                    }
                    TrackPosition(track: track, tint: playing.tint) { playing.send(.seek($0)) }
                    HStack(spacing: 26) {
                        PlayerButton(symbol: "backward.fill", label: "Previous", size: 17) { playing.send(.previous) }
                        PlayerButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", label: track.isPlaying ? "Pause" : "Play", size: 25) { playing.send(.toggle) }
                        PlayerButton(symbol: "forward.fill", label: "Next", size: 17) { playing.send(.next) }
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) { outputMenu(track) }
                }
            }
        } else {
            EmptyPage(symbol: "music.note", title: "Nothing playing", detail: playing.problem ?? "Play something in any app and it shows up here.")
        }
    }

    /// Where this app's sound goes, when Sound and Display is on.
    @ViewBuilder private func outputMenu(_ track: NowPlaying.Track) -> some View {
        if let app = island.sound.apps.first(where: { $0.id == track.app }), island.sound.outputs.count > 1 {
            OutputMenu(sound: island.sound, app: app)
        }
    }

    private func openPlayer(_ track: NowPlaying.Track) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.app) else { return }
        island.close()
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

/// How far along it is. Drag it to go somewhere else.
private struct TrackPosition: View {
    let track: NowPlaying.Track
    let tint: Color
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
                            Capsule().fill(.white.opacity(0.16))
                            Capsule().fill(tint).frame(width: max(5, area.size.width * min(1, now / track.duration)))
                        }
                        .frame(height: dragged == nil ? 5 : 8)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { dragged = min(1, max(0, $0.location.x / max(1, area.size.width))) * track.duration }
                            .onEnded { _ in
                                if let dragged { seek(dragged) }
                                dragged = nil
                            })
                    }
                    .frame(height: 12)
                    .animation(Motion.quick, value: dragged == nil)
                    HStack {
                        Text(Self.clock(now))
                        Spacer()
                        Text("−" + Self.clock(track.duration - now))
                    }
                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.5))
                }
                .accessibilityElement()
                .accessibilityLabel("Position")
                .accessibilityValue("\(Self.clock(now)) of \(Self.clock(track.duration))")
                .accessibilityAdjustableAction { seek(max(0, now + ($0 == .increment ? 10 : -10))) }
            } else {
                // Without a length the position is often wrong too, so say neither.
                Text("Playing in \(AppIcons.name(track.app) ?? "another app")")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                    .padding(.vertical, 6)
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds.rounded(.down))).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct PlayerButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 34)
                .background(.white.opacity(isHovered ? 0.12 : 0), in: .rect(cornerRadius: 11, style: .continuous))
                .contentShape(.rect)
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
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}
