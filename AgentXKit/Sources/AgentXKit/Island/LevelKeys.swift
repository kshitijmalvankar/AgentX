import AppKit
import CoreGraphics
import Synchronization

/// The keyboard's volume and brightness keys, taken before macOS acts on them: it shows its
/// own bubble only for the ones it gets. What you type never comes here, only these special keys.
/// It needs Accessibility.
///
/// It listens on a thread of its own, so a key or a click never waits for AgentX to be done with something.
final class LevelKeys: Sendable {
    enum Key: Int, Sendable, CaseIterable {
        // The numbers macOS gives them (NX_KEYTYPE_… in IOKit).
        case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    struct Press: Equatable, Sendable {
        var key: Key
        var isDown = true
        /// It's being held.
        var isRepeat = false
        /// With ⇧⌥: a quarter of a step.
        var isFine = false
        var hasShift = false
        /// With other keys it means something else, which stays macOS's to do: ⌥ opens Settings.
        var isPlain = true
    }

    private struct State {
        var takes: Set<Key> = []
        /// Taken when they went down, so their way up is too.
        var held: Set<Key> = []
        var listener: Listener?
    }

    /// Only touched where it's made and where it ends.
    private struct Listener: @unchecked Sendable {
        let port: CFMachPort
        let source: CFRunLoopSource
    }

    private let state = Mutex(State())
    private let pressed: @MainActor @Sendable (Press) -> Void

    init(pressed: @escaping @MainActor @Sendable (Press) -> Void) {
        self.pressed = pressed
    }

    /// The keys AgentX can do something with now. macOS keeps the others.
    var takes: Set<Key> {
        get { state.withLock { $0.takes } }
        set { state.withLock { $0.takes = newValue } }
    }

    var isOn: Bool { state.withLock { $0.listener != nil } }

    /// False when macOS doesn't let it (no Accessibility).
    @discardableResult
    func start() -> Bool {
        guard !isOn else { return true }
        let mask = CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue
        let callback: CGEventTapCallBack = { _, type, event, keys in
            guard let keys else { return Unmanaged.passUnretained(event) }
            return Unmanaged<LevelKeys>.fromOpaque(keys).takeUnretainedValue().received(type, event)
        }
        func listen(at place: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(tap: place, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                              callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        }
        // As early as macOS allows: some keyboards' brightness keys don't come by later. Never two of them:
        // one that nobody answers would keep every such key from macOS, play and pause too.
        guard let port = listen(at: .cghidEventTap) ?? listen(at: .cgSessionEventTap),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        let listener = Listener(port: port, source: source)
        state.withLock { $0.listener = listener }
        // It keeps this object for as long as it listens.
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), listener.source, .defaultMode)
            while state.withLock({ $0.listener?.port === listener.port }), CFMachPortIsValid(listener.port) {
                CFRunLoopRunInMode(.defaultMode, 60, false)
            }
        }
        thread.name = "Volume and brightness keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let listener = state.withLock { state in
            defer { (state.listener, state.held) = (nil, []) }
            return state.listener
        }
        guard let listener else { return }
        CGEvent.tapEnable(tap: listener.port, enable: false)
        CFMachPortInvalidate(listener.port)   // this ends its thread too
    }

    private func received(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS switches it off when it thinks it's slow. If it isn't allowed any more, that's for good.
            if AXIsProcessTrusted(), let port = state.withLock({ $0.listener?.port }) { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let press = Self.press(event), take(press, isAway: Self.isAway) else { return Unmanaged.passUnretained(event) }
        if press.isDown { Task { @MainActor [pressed] in pressed(press) } }
        return nil
    }

    /// Whether AgentX does it instead of macOS. `isAway`: nobody would see the island.
    func take(_ press: Press, isAway: @autoclosure () -> Bool) -> Bool {
        state.withLock { state in
            guard press.isDown else { return state.held.remove(press.key) != nil }
            guard press.isPlain, state.takes.contains(press.key), !isAway() else { return false }
            state.held.insert(press.key)
            return true
        }
    }

    private static func press(_ event: CGEvent) -> Press? {
        guard event.type.rawValue == NSEvent.EventType.systemDefined.rawValue, let event = NSEvent(cgEvent: event), event.type == .systemDefined else { return nil }
        return press(subtype: Int(event.subtype.rawValue), data: event.data1, modifiers: event.modifierFlags)
    }

    /// The key's number is in the upper half, and in the lower one whether it went down or up and whether it repeats.
    static func press(subtype: Int, data: Int, modifiers: NSEvent.ModifierFlags) -> Press? {
        guard subtype == 8, let key = Key(rawValue: (data >> 16) & 0xffff) else { return nil }
        let state = (data >> 8) & 0xff
        guard state == 0x0a || state == 0x0b else { return nil }
        let held = modifiers.intersection([.shift, .option, .control, .command]), isFine = held == [.shift, .option]
        return Press(key: key, isDown: state == 0x0a, isRepeat: data & 1 == 1, isFine: isFine, hasShift: held.contains(.shift),
                     isPlain: isFine || held.subtracting(.shift).isEmpty)
    }

    /// The screen is locked, or another user is using the Mac.
    private static var isAway: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey as String] as? Bool != true
    }
}
