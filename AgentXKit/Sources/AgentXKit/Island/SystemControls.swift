import AppKit
import CoreGraphics
import Observation

/// The screen's brightness and the keyboard's light. macOS has no public way to set
/// either, so this asks the same system libraries Control Center does; where they don't
/// answer, the slider isn't shown.
@MainActor
@Observable
final class SystemControls {
    /// 0…1, or nil when this Mac can't change it.
    private(set) var brightness: Double?
    private(set) var keyboard: Double?

    @ObservationIgnored private let screen = ScreenLight()
    @ObservationIgnored private let keys = KeyboardLight()

    /// Read both again (they also change with their keys, and by themselves).
    func refresh() {
        let brightness = screen?.level, keyboard = keys?.level
        if brightness != self.brightness { self.brightness = brightness }
        if keyboard != self.keyboard { self.keyboard = keyboard }
    }

    /// Not all the way down with a slider: you'd be left with a black screen.
    func setBrightness(_ level: Double, lowest: Double = 0.01) {
        let level = min(1, max(lowest, level))
        screen?.set(level)
        brightness = level
    }

    func setKeyboard(_ level: Double) {
        let level = min(1, max(0, level))
        keys?.set(level)
        keyboard = level
    }
}

/// The built-in display (or another one macOS can dim), through DisplayServices.
private struct ScreenLight {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool
    private let get: Get, setter: Set, can: Can

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let get = dlsym(library, "DisplayServicesGetBrightness"), let set = dlsym(library, "DisplayServicesSetBrightness"),
              let can = dlsym(library, "DisplayServicesCanChangeBrightness") else { return nil }
        self.get = unsafeBitCast(get, to: Get.self)
        setter = unsafeBitCast(set, to: Set.self)
        self.can = unsafeBitCast(can, to: Can.self)
    }

    private var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        let usable = ids.prefix(Int(count)).filter { can($0) }
        return usable.first { CGDisplayIsBuiltin($0) != 0 } ?? usable.first
    }

    var level: Double? {
        var value: Float = 0
        guard let display, get(display, &value) == 0 else { return nil }
        return Double(value)
    }

    func set(_ level: Double) {
        if let display { _ = setter(display, Float(level)) }
    }
}

/// The keyboard's backlight, through CoreBrightness.
private struct KeyboardLight {
    private typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Set = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private let client: NSObject, keyboard: UInt64
    private static let getter = NSSelectorFromString("brightnessForKeyboard:"), setter = NSSelectorFromString("setBrightness:forKeyboard:")

    init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = type.init(), list = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: list), client.responds(to: Self.getter), client.responds(to: Self.setter),
              let ids = client.perform(list)?.takeRetainedValue() as? [NSNumber], let first = ids.first else { return nil }
        self.client = client
        keyboard = first.uint64Value
    }

    var level: Double? {
        guard let method = client.method(for: Self.getter) else { return nil }
        let value = unsafeBitCast(method, to: Get.self)(client, Self.getter, keyboard)
        return value.isFinite && value >= 0 ? Double(min(1, value)) : nil
    }

    func set(_ level: Double) {
        guard let method = client.method(for: Self.setter) else { return }
        _ = unsafeBitCast(method, to: Set.self)(client, Self.setter, Float(level), keyboard)
    }
}
