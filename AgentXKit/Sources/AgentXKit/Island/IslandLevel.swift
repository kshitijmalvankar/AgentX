import AppKit
import SwiftUI

/// The volume or the brightness, for a moment after you press its keys.
struct IslandLevel: Equatable {
    enum Kind: Equatable { case volume, brightness }
    var kind: Kind
    /// 0…1
    var value: Double
    var isMuted = false

    var shown: Double { isMuted ? 0 : min(1, max(0, value)) }

    var symbol: String {
        switch kind {
        case .volume: Self.speaker(shown)
        case .brightness: value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        }
    }

    var light: IslandLight { kind == .volume ? .sound : .brightness }

    var label: String { "\(kind == .volume ? "Volume" : "Display brightness"): \(isMuted ? "muted" : Format.percent(shown))" }

    static func speaker(_ level: Double) -> String {
        level <= 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    /// The next of macOS's 16 steps, or of 64 small ones. A level between two goes to the nearest one ahead;
    /// speakers that round what they're told still move on.
    static func next(after value: Double, up: Bool, isFine: Bool) -> Double {
        let steps = isFine ? 64.0 : 16, at = value * steps, slack = 0.25
        return min(1, max(0, (up ? (at + slack).rounded(.down) + 1 : (at - slack).rounded(.up) - 1) / steps))
    }
}

/// What the volume and brightness keys do in macOS, with the island showing it.
extension Island {
    func pressed(_ press: LevelKeys.Press) {
        let up = press.key == .volumeUp || press.key == .brightnessUp
        switch press.key {
        case .mute:
            guard !press.isRepeat else { return }
            sound.setMuted(!sound.isMuted)
            show(IslandLevel(kind: .volume, value: Double(sound.volume ?? 0), isMuted: sound.isMuted))
        case .volumeUp, .volumeDown:
            guard let volume = sound.volume else { return }
            let next = IslandLevel.next(after: level(.volume, now: Double(volume)), up: up, isFine: press.isFine)
            // Louder ends the silence. Quieter doesn't: you may have muted it for a reason.
            sound.setVolume(Float(next), unmutes: up)
            show(IslandLevel(kind: .volume, value: next, isMuted: sound.isMuted))
            if !sound.isMuted, SoundFeedback.isOn != press.hasShift, !press.isFine { SoundFeedback.play() }
        case .brightnessUp, .brightnessDown:
            controls.refresh()
            guard let brightness = controls.brightness else { return }
            let next = IslandLevel.next(after: level(.brightness, now: brightness), up: up, isFine: press.isFine)
            controls.setBrightness(next, lowest: 0)   // all the way down, as macOS does
            show(IslandLevel(kind: .brightness, value: next))
        }
    }

    /// While you go on pressing, what you asked for counts, not what the speakers made of it.
    private func level(_ kind: IslandLevel.Kind, now: Double) -> Double {
        guard let level, level.kind == kind, abs(level.value - now) < 0.09 else { return now }
        return level.value
    }
}

/// The short sound macOS makes when you change the volume, if you have that on (System Settings → Sound).
@MainActor
private enum SoundFeedback {
    static var isOn: Bool { UserDefaults.standard.integer(forKey: "com.apple.sound.beep.feedback") == 1 }
    private static let sound = NSSound(contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff", byReference: true)

    static func play() {
        sound?.stop()
        sound?.play()
    }
}

/// Around the camera: what it is on its left, how much on its right.
struct LevelRow: View {
    let level: IslandLevel
    let geometry: IslandGeometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: level.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(level.light.first)
                    .frame(width: 22)
                Text(level.isMuted ? "Muted" : Format.percent(level.shown))
                    .font(.system(size: 12.5, weight: .bold, design: .rounded)).monospacedDigit().fixedSize()
                    .foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            if geometry.hasNotch { Color.clear.frame(width: geometry.notch.width) } else { Spacer(minLength: 12) }
            bar.frame(maxWidth: 120).padding(.leading, geometry.hasNotch ? 14 : 0).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 13)
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(level.label)
    }

    private var bar: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(LinearGradient(colors: [level.light.first, level.light.second], startPoint: .leading, endPoint: .trailing))
                    .frame(width: area.size.width)
                    .offset(x: -area.size.width * (1 - level.shown))
            }
            .clipShape(.capsule)
        }
        .frame(height: 6)
    }
}
