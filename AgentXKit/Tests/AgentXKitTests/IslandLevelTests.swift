import AppKit
import Testing
@testable import AgentXKit

@Suite("Island: volume and brightness keys")
struct IslandLevelTests {
    private func press(_ key: Int, state: Int = 0x0a, repeats: Bool = false, _ modifiers: NSEvent.ModifierFlags = []) -> LevelKeys.Press? {
        LevelKeys.press(subtype: 8, data: key << 16 | state << 8 | (repeats ? 1 : 0), modifiers: modifiers)
    }

    @Test func readsTheKeys() {
        #expect(press(0) == LevelKeys.Press(key: .volumeUp))
        #expect(press(1, repeats: true) == LevelKeys.Press(key: .volumeDown, isRepeat: true))
        #expect(press(2, state: 0x0b) == LevelKeys.Press(key: .brightnessUp, isDown: false))
        #expect(press(3)?.key == .brightnessDown && press(7)?.key == .mute)
        // Play, next, Caps Lock and a click of the mouse aren't ours.
        #expect(press(16) == nil && press(17) == nil && press(4) == nil)
        #expect(LevelKeys.press(subtype: 7, data: 0x0a00, modifiers: []) == nil)
    }

    @Test func otherKeysHeldWithThemMeanSomethingElse() {
        #expect(press(0, [.shift, .option])?.isFine == true && press(0, [.shift, .option])?.isPlain == true)
        #expect(press(0, .shift)?.isPlain == true && press(0, .shift)?.hasShift == true && press(0, .shift)?.isFine == false)
        #expect(press(0, .option)?.isPlain == false && press(3, .control)?.isPlain == false && press(3, [.shift, .option, .command])?.isPlain == false)
        // The fn key and Caps Lock don't matter.
        #expect(press(0, [.function, .capsLock]) == LevelKeys.Press(key: .volumeUp))
    }

    @Test func takesOnlyWhatItCanDo() {
        let keys = LevelKeys { _ in }
        let down = LevelKeys.Press(key: .volumeUp), up = LevelKeys.Press(key: .volumeUp, isDown: false)
        #expect(!keys.take(down, isAway: false) && !keys.take(up, isAway: false))
        keys.takes = [.volumeUp]
        #expect(keys.take(down, isAway: false) && keys.take(up, isAway: false))
        #expect(!keys.take(up, isAway: false))
        #expect(!keys.take(LevelKeys.Press(key: .brightnessUp), isAway: false))
        #expect(!keys.take(LevelKeys.Press(key: .volumeUp, isPlain: false), isAway: false))
        #expect(!keys.take(down, isAway: true))
        // Down with us and up after it changed: macOS would think it's still being held.
        #expect(keys.take(down, isAway: false))
        keys.takes = []
        #expect(keys.take(up, isAway: false) && !keys.isOn)
    }

    /// A second catcher that nobody answers would keep play, pause and all the others from macOS.
    @Test(.enabled(if: AXIsProcessTrusted(), "needs Accessibility")) func catchesThemOnlyOnce() async throws {
        func catchers(on: Bool? = nil) -> Int {
            var count: UInt32 = 0
            CGGetEventTapList(0, nil, &count)
            var all = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
            CGGetEventTapList(count, &all, &count)
            return all.prefix(Int(count)).count { $0.tappingProcess == getpid() && (on == nil || $0.enabled == on) }
        }
        let keys = LevelKeys { _ in }
        #expect(keys.start() && keys.start() && keys.isOn && catchers() == 1)
        keys.stop()
        #expect(!keys.isOn && catchers(on: true) == 0)
        // macOS takes it off its list a moment later.
        for _ in 0..<100 where catchers() > 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(catchers() == 0)
    }

    @Test func movesInMacOSsSteps() {
        #expect(IslandLevel.next(after: 0.5, up: true, isFine: false) == 0.5625)
        #expect(IslandLevel.next(after: 0.5, up: false, isFine: false) == 0.4375)
        #expect(IslandLevel.next(after: 0.5, up: true, isFine: true) == 0.515625)
        #expect(IslandLevel.next(after: 1, up: true, isFine: false) == 1 && IslandLevel.next(after: 0, up: false, isFine: false) == 0)
        // Between two steps: the next one ahead. Rounded by the speakers: still on.
        #expect(IslandLevel.next(after: 0.53, up: true, isFine: false) == 0.5625 && IslandLevel.next(after: 0.53, up: false, isFine: false) == 0.5)
        #expect(IslandLevel.next(after: 0.5615, up: true, isFine: false) == 0.625 && IslandLevel.next(after: 0.5635, up: false, isFine: false) == 0.5)
        var level = 0.0, steps = 0
        while level < 1, steps < 100 { (level, steps) = (IslandLevel.next(after: level, up: true, isFine: false), steps + 1) }
        #expect(steps == 16)
    }

    @Test func saysWhatItIs() {
        #expect(IslandLevel(kind: .volume, value: 0.5).label == "Volume: 50%" && IslandLevel(kind: .volume, value: 0.5).symbol == "speaker.wave.2.fill")
        let muted = IslandLevel(kind: .volume, value: 0.5, isMuted: true)
        #expect(muted.label == "Volume: muted" && muted.shown == 0 && muted.symbol == "speaker.slash.fill")
        #expect(IslandLevel(kind: .brightness, value: 0.2).symbol == "sun.min.fill" && IslandLevel(kind: .brightness, value: 0.2).light != IslandLevel(kind: .volume, value: 0.2).light)
    }

    @Test func growsBesideTheCamera() {
        let mac = IslandGeometry(screen: CGRect(x: 0, y: 0, width: 1470, height: 956), notch: CGSize(width: 179, height: 32), hasNotch: true)
        let size = mac.closedSize(isBusy: true, showsLevel: true)
        #expect(size == CGSize(width: 179 + 2 * IslandGeometry.levelWing, height: 32) && size.width < IslandSettings.Size.small.width)
        // Pointing at it opens it, over its whole width.
        #expect(mac.hotArea(isBusy: false, showsLevel: true).contains(CGPoint(x: 735 - size.width / 2 + 2, y: 940)))
    }
}
