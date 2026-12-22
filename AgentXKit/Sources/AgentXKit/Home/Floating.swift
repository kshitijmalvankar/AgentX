import AppKit
import SwiftUI

/// Lets a bubble float. macOS moves its layer by itself (Core Animation), so it costs
/// AgentX nothing: no view is worked out again while it drifts.
struct Floating<Content: View>: NSViewRepresentable {
    /// Which one this is: each floats to its own beat.
    let section: AppSection
    let isFloating: Bool
    /// Room around the bubble for its shadow and ring.
    let margin: CGFloat
    let views: FloatingViews
    let content: Content

    func makeNSView(context: Context) -> FloatingView {
        let view = FloatingView(rootView: AnyView(content))
        views[section] = view
        return view
    }

    func updateNSView(_ view: FloatingView, context: Context) {
        view.rootView = AnyView(content.environment(\.colorScheme, context.environment.colorScheme))
        view.margin = margin
        view.float(isFloating, section: section)
    }
}

/// The bubbles' views, to ask where one is right now.
@MainActor
final class FloatingViews {
    private var views: [AppSection: Weak] = [:]
    private struct Weak { weak var view: FloatingView? }

    subscript(section: AppSection) -> FloatingView? {
        get { views[section]?.view }
        set { views[section] = Weak(view: newValue) }
    }

    /// How far a bubble has drifted from its place.
    func drift(of section: AppSection) -> CGSize { self[section]?.drift ?? .zero }
}

final class FloatingView: NSHostingView<AnyView> {
    var margin: CGFloat = 0
    private var isFloating = false

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
        wantsLayer = true
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { nil }

    /// Only the bubble takes clicks, not the corners and the shadow around it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        return hypot(point.x - middle.x, point.y - middle.y) <= bounds.width / 2 - margin ? super.hitTest(point) : nil
    }

    func float(_ floats: Bool, section: AppSection) {
        guard floats != isFloating, let layer else { return }
        isFloating = floats
        let n = Double(AppSection.allCases.firstIndex(of: section) ?? 0)
        for (axis, reach, time) in [("x", HomeLayout.drift.width, 14.5 - n * 0.7), ("y", HomeLayout.drift.height, 9.5 - n * 0.55)] {
            let key = "transform.translation.\(axis)"
            if floats {
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = Self.wave(reach, startsUp: Int(n) % 2 == 0)
                animation.duration = time
                animation.repeatCount = .infinity
                layer.add(animation, forKey: axis)
            } else {
                // Settle back into place instead of jumping there.
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = layer.presentation()?.value(forKeyPath: key) ?? 0
                animation.toValue = 0
                animation.duration = 0.8
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(animation, forKey: axis)
            }
        }
    }

    /// Once there and back, starting from its place.
    static func wave(_ reach: CGFloat, startsUp: Bool, steps: Int = 48) -> [CGFloat] {
        (0...steps).map { sin(CGFloat($0) / CGFloat(steps) * 2 * .pi) * reach * (startsUp ? 1 : -1) }
    }

    var drift: CGSize {
        guard let seen = layer?.presentation() else { return .zero }
        // Layers count upwards, SwiftUI down.
        let down: CGFloat = layer?.contentsAreFlipped() == true ? 1 : -1
        return CGSize(width: seen.transform.m41, height: seen.transform.m42 * down)
    }
}

/// A ring around something that's going on: as far as it has come, turning when that isn't
/// known, or glowing when it needs you. macOS turns it, like the bubbles.
struct ActivityRing: NSViewRepresentable {
    enum Style: Equatable { case turning, glowing, steady, progress(Double) }
    let style: Style
    let color: Color
    var lineWidth: CGFloat = 4

    func makeNSView(context: Context) -> RingView { RingView() }

    func updateNSView(_ view: RingView, context: Context) {
        view.show(style, color: NSColor(color), lineWidth: lineWidth, reduceMotion: context.environment.accessibilityReduceMotion)
    }

    final class RingView: NSView {
        private let track = CAShapeLayer(), arc = CAShapeLayer()
        private var style: Style?
        private var line: CGFloat = 4
        private var still = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for ring in [track, arc] {
                ring.fillColor = nil
                layer?.addSublayer(ring)
            }
            arc.lineCap = .round
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ new: Style, color: NSColor, lineWidth: CGFloat, reduceMotion: Bool) {
            let old = style
            (style, line) = (new, lineWidth)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                track.strokeColor = color.withAlphaComponent(0.18).cgColor
                arc.strokeColor = color.cgColor
                CATransaction.commit()
            }
            // The arc glides to how far it has come.
            CATransaction.begin()
            CATransaction.setAnimationDuration(old == nil ? 0 : 0.5)
            switch new {
            case .progress(let fraction): arc.strokeEnd = max(0.02, min(1, fraction))
            case .turning: arc.strokeEnd = 0.26
            case .glowing, .steady: arc.strokeEnd = 1
            }
            CATransaction.commit()
            if old.map(Self.kind) != Self.kind(new) || still != reduceMotion {
                still = reduceMotion
                move()
            }
            needsLayout = true
        }

        private static func kind(_ style: Style) -> Int {
            switch style {
            case .turning: 0
            case .glowing: 1
            case .steady: 2
            case .progress: 3
            }
        }

        private func move() {
            arc.removeAllAnimations()
            guard !still else { return }
            let animation: CABasicAnimation
            switch style {
            case .turning:
                animation = CABasicAnimation(keyPath: "transform.rotation.z")
                animation.fromValue = 0
                animation.toValue = -2 * Double.pi
                animation.duration = 1.4
            case .glowing:
                animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 1
                animation.toValue = 0.3
                animation.duration = 1.1
                animation.autoreverses = true
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            default: return
            }
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            arc.add(animation, forKey: "move")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for ring in [track, arc] {
                ring.bounds = CGRect(origin: .zero, size: bounds.size)
                ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
                ring.lineWidth = line
                // From the top, clockwise.
                ring.path = CGPath(ellipseIn: bounds.insetBy(dx: line / 2, dy: line / 2), transform: nil).quarterTurned(in: bounds)
            }
            CATransaction.commit()
        }
    }
}

private extension CGPath {
    /// An ellipse starts at three o'clock and runs anticlockwise; a ring fills from twelve, clockwise.
    func quarterTurned(in box: CGRect) -> CGPath {
        var turn = CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: .pi / 2).scaledBy(x: 1, y: -1)
            .translatedBy(x: -box.midX, y: -box.midY)
        return copy(using: &turn) ?? self
    }
}
