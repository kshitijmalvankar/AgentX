import AppKit
import ImageIO
import SwiftUI

/// The two colours the island and the menu bar's panel glow in. Each page of the island has its own, and what's playing
/// brings its cover's.
struct IslandLight: Hashable {
    /// From the bottom left, and what's lit up on the page: a ring, the page's symbol.
    var first: Color
    /// From the bottom right.
    var second: Color
    /// Less for a very light cover, so that white words on it can still be read.
    var strength = 1.0

    static let claude = IslandLight(first: Color(red: 1, green: 0.6, blue: 0.28), second: Color(red: 0.95, green: 0.35, blue: 0.45))
    static let calendar = IslandLight(first: Color(red: 0.24, green: 0.82, blue: 0.76), second: Color(red: 0.36, green: 0.8, blue: 0.4))
    static let files = IslandLight(first: Color(red: 0.62, green: 0.55, blue: 1), second: Color(red: 0.88, green: 0.42, blue: 0.85))
    static let sound = IslandLight(first: Color(red: 0.3, green: 0.62, blue: 1), second: Color(red: 0.2, green: 0.8, blue: 0.78))
    static let brightness = IslandLight(first: Color(red: 1, green: 0.83, blue: 0.36), second: Color(red: 1, green: 0.62, blue: 0.3))
    static let failed = IslandLight(first: Color(red: 1, green: 0.36, blue: 0.33), second: Color(red: 0.75, green: 0.2, blue: 0.4))
    /// Music without a cover.
    static let music = IslandLight(first: Color(red: 0.98, green: 0.42, blue: 0.5), second: Color(red: 0.55, green: 0.36, blue: 0.95))

    var gradient: LinearGradient { LinearGradient(colors: [first, second], startPoint: .topLeading, endPoint: .bottomTrailing) }
}

extension Island {
    /// What it glows in now. nil: nothing's going on.
    var light: IslandLight? {
        switch phase {
        case .closed: level?.light ?? glance.map { light(of: $0) }
        case .notice(let notice): Self.light(of: notice.kind)
        case .open: light(of: page)
        }
    }

    func light(of page: IslandPage) -> IslandLight {
        switch page {
        case .nowPlaying: nowPlaying.light
        case .claude: .claude
        case .calendar: .calendar
        case .shelf: .files
        case .controls: .sound
        }
    }

    static func light(of kind: IslandNotice.Kind) -> IslandLight {
        switch kind {
        case .needsYou, .done: .claude
        case .failed: .failed
        case .meeting: .calendar
        }
    }

    private func light(of glance: IslandGlance) -> IslandLight {
        switch glance.left {
        case .cover: nowPlaying.light
        case .claude, .hand: .claude
        case .meeting: .calendar
        case .files: .files
        }
    }
}

/// Light from below. The top stays black, so the island is still one with the camera.
/// Another light doesn't replace this one: its colours turn into the new ones.
struct IslandGlow: View, Animatable {
    /// In the menu bar's panel, which has nothing to be one with and is taller: the light is closer to its edge there.
    private let isPanel: Bool
    private var first: Color.Resolved
    private var second: Color.Resolved
    private var strength: Double

    init(light: IslandLight, isPanel: Bool = false) {
        let environment = EnvironmentValues()
        self.isPanel = isPanel
        (first, second, strength) = (light.first.resolve(in: environment), light.second.resolve(in: environment), light.strength)
    }

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Color.Resolved.AnimatableData, Color.Resolved.AnimatableData>, Double> {
        get { AnimatablePair(AnimatablePair(first.animatableData, second.animatableData), strength) }
        set { (first.animatableData, second.animatableData, strength) = (newValue.first.first, newValue.first.second, newValue.second) }
    }

    var body: some View {
        let (first, second) = (Color(first), Color(second))
        ZStack {
            RadialGradient(colors: [first.opacity(0.58 * strength), first.opacity(0.18 * strength), .clear], center: UnitPoint(x: 0.1, y: isPanel ? 1.02 : 1.1), startRadius: 0, endRadius: 400)
            RadialGradient(colors: [second.opacity(0.5 * strength), second.opacity(0.15 * strength), .clear], center: UnitPoint(x: 0.95, y: isPanel ? 1.03 : 1.15), startRadius: 0, endRadius: 380)
            if !isPanel { LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.62)) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A gauge in a page's two colours.
struct LightRing: View {
    let level: Double
    let light: IslandLight
    var lineWidth: CGFloat = 4
    var isBright = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(isBright ? 0.24 : 0.14), lineWidth: lineWidth)
            Circle().trim(from: 0, to: level)
                .stroke(AngularGradient(colors: [light.first, light.second], center: .center, startAngle: .zero, endAngle: .degrees(360 * max(0.05, level))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

extension EnvironmentValues {
    /// Set for everything in the island and in the menu bar's panel, so that what's shared with the app's windows takes on its look.
    @Entry var isOnIsland = false
}

/// The main action in white, the others frosted.
struct IslandActionStyle: ButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, isPrimary: isPrimary) }

    private struct Pill: View {
        let configuration: Configuration
        let isPrimary: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)
                .frame(height: 32)
                .foregroundStyle(isPrimary ? .black : .white)
                .background(.white.opacity(isPrimary ? 1 : 0), in: .capsule)
                .frosted(.capsule, isBright: isHovered)
                .opacity(isEnabled ? configuration.isPressed ? 0.8 : 1 : 0.4)
                .contentShape(.capsule)
                .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        }
    }
}

extension View {
    /// Frosted glass as painted: lighter at its top edge. Real glass can't lie on the island's own.
    func frosted(_ shape: some InsettableShape, isBright: Bool = false) -> some View {
        background(.white.opacity(isBright ? 0.24 : 0.12), in: shape)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: A cover's colours

/// A colour as numbers, to work with.
struct CoverColor: Equatable, Sendable {
    var hue: Double, saturation: Double, brightness: Double
    var color: Color { Color(hue: hue, saturation: saturation, brightness: brightness) }

    /// The two colours a picture is mostly made of, the bigger one first. Colourful parts count for more than
    /// dull ones, which every cover has a lot of. The second is clearly another colour if there is one.
    /// `pixels`: red, green, blue and one more byte each.
    static func main(of pixels: [UInt8]) -> (CoverColor, CoverColor)? {
        // The colour circle in 12 parts: how much of the picture is in each, and its average.
        var parts = Array(repeating: (weight: 0.0, red: 0.0, green: 0.0, blue: 0.0), count: 12), total = 0.0
        for start in stride(from: 0, to: pixels.count - 3, by: 4) {
            let (red, green, blue) = (Double(pixels[start]) / 255, Double(pixels[start + 1]) / 255, Double(pixels[start + 2]) / 255)
            let color = CoverColor(red: red, green: green, blue: blue), weight = color.saturation * color.brightness
            total += 1
            let n = Int(color.hue * 12) % 12
            parts[n] = (parts[n].weight + weight, parts[n].red + red * weight, parts[n].green + green * weight, parts[n].blue + blue * weight)
        }
        guard total > 0 else { return nil }
        let ranked = parts.indices.sorted { parts[$0].weight > parts[$1].weight }, best = ranked[0]
        // A black and white cover glows white.
        guard parts[best].weight / total > 0.02 else { return (CoverColor(hue: 0, saturation: 0, brightness: 0.86), CoverColor(hue: 0, saturation: 0, brightness: 0.6)) }
        func average(_ n: Int) -> CoverColor { CoverColor(red: parts[n].red / parts[n].weight, green: parts[n].green / parts[n].weight, blue: parts[n].blue / parts[n].weight) }
        let first = average(best)
        let other = ranked.dropFirst().first { n in
            let apart = abs(n - best)
            return min(apart, 12 - apart) >= 2 && parts[n].weight > parts[best].weight * 0.12
        }
        var second = other.map(average) ?? first
        if other == nil { second.hue = (first.hue + 0.08).truncatingRemainder(dividingBy: 1) }
        return (first, second)
    }

    init(hue: Double, saturation: Double, brightness: Double) { (self.hue, self.saturation, self.brightness) = (hue, saturation, brightness) }

    init(red: Double, green: Double, blue: Double) {
        let high = max(red, green, blue), low = min(red, green, blue), range = high - low
        var hue = 0.0
        if range > 0 {
            hue = high == red ? (green - blue) / range : high == green ? (blue - red) / range + 2 : (red - green) / range + 4
            hue = (hue < 0 ? hue + 6 : hue) / 6
        }
        self.init(hue: hue, saturation: high == 0 ? 0 : range / high, brightness: high)
    }

    /// How light it looks, from 0 to 1.
    var luminance: Double {
        func part(_ n: Double) -> Double {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6), value = brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
            return value <= 0.04 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * part(5) + 0.7152 * part(3) + 0.0722 * part(1)
    }

    /// Light enough to read as a line or a symbol on black.
    var readable: CoverColor { CoverColor(hue: hue, saturation: min(0.72, saturation), brightness: max(0.86, brightness)) }
}

extension IslandLight {
    /// The light of a cover.
    init?(cover data: Data) {
        guard let (first, second) = Self.pixels(of: data).flatMap(CoverColor.main) else { return nil }
        let (one, two) = (first.readable, second.readable)
        self.init(first: one.color, second: two.color, strength: min(1, 0.45 / max(one.luminance, two.luminance)))
    }

    /// The picture at 24 × 24, which is plenty for its colours.
    private static func pixels(of data: Data) -> [UInt8]? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 24] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 24 * 24 * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 24 * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
            return true
        }
        return isDrawn ? pixels : nil
    }
}
