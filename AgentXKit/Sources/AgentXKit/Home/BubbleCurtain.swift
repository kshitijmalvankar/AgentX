import AppKit
import SwiftUI

/// The bubble that swells until it fills the window, and shrinks back again.
///
/// It's two plain layers that macOS moves by itself (Core Animation), at the display's full
/// rate. AgentX can be busy building a whole page meanwhile and it never stutters.
final class BubbleCurtain: NSView {
    private let shell = CALayer()
    private let face = CALayer()

    /// How long it takes to fill the window, and to become a bubble again.
    static let openTime = 0.42, closeTime = 0.5
    static let coverTime = 0.1, fadeTime = 0.2
    /// Past the window's edges, so no rounded corner is left in it.
    static let overscan: CGFloat = 36

    private(set) var isUp = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        shell.shadowOpacity = 0.28
        shell.shadowRadius = 28
        shell.shadowOffset = CGSize(width: 0, height: -10)
        face.contentsGravity = .center
        for part in [shell, face] {
            part.isHidden = true
            layer?.addSublayer(part)
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks go to what's under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Moving

    /// Swell from `bubble` (from the content's top left) until the window is covered.
    func open(from bubble: CGRect, in content: CGSize, tint: NSColor, picture: CGImage?) {
        let start = isUp ? now(shell) : state(bubble, in: content, tint: tint)
        let end = full(tint)
        setFace(picture)
        move(from: start, to: end, time: Self.openTime, bounce: 0) {
            if !self.isUp { self.animate(self.shell, "opacity", 0, 1, 0.08) }
            self.animate(self.face, "position", start.center, end.center, Self.openTime, bounce: 0)
            self.animate(self.face, "transform.scale", 1, 1.7, Self.openTime, bounce: 0)
            self.animate(self.face, "opacity", 1, 0, Self.openTime * 0.8)
        }
    }

    /// Lie over the whole window, quickly, so what's under it can change.
    func cover(tint: NSColor) {
        let end = full(tint)
        setFace(nil)
        move(from: end, to: end, time: 0, bounce: nil) {
            self.animate(self.shell, "opacity", self.isUp ? self.shell.presentation()?.opacity ?? 1 : 0, 1, Self.coverTime)
        }
    }

    /// Shrink into `bubble`, from the whole window or from however far it had opened.
    func close(to bubble: CGRect, in content: CGSize, tint: NSColor, picture: CGImage?) {
        let start = isUp ? now(shell) : full(tint), end = state(bubble, in: content, tint: tint)
        setFace(picture)
        move(from: start, to: end, time: Self.closeTime, bounce: 0.14) {
            self.animate(self.face, "position", start.center, end.center, Self.closeTime, bounce: 0.14)
            self.animate(self.face, "transform.scale", 1.7, 1, Self.closeTime, bounce: 0.14)
            self.animate(self.face, "opacity", 0, 1, 0.2, after: 0.12, shows: true)
        }
    }

    /// Fade away and show what's under it.
    func lift(_ time: Double = BubbleCurtain.fadeTime) {
        guard isUp else { return }
        isUp = false
        for part in [shell, face] where !part.isHidden {
            animate(part, "opacity", part.presentation()?.opacity ?? part.opacity, 0, time)
        }
        CATransaction.flush()
    }

    // MARK: Layers

    private struct State {
        var center: CGPoint, size: CGSize, radius: CGFloat, color: CGColor
    }

    private func state(_ bubble: CGRect, in content: CGSize, tint: NSColor) -> State {
        // Layers count from the bottom; the toolbar above the content doesn't matter then.
        State(center: CGPoint(x: bubble.midX, y: content.height - bubble.midY), size: bubble.size, radius: bubble.width / 2,
              color: color(tint))
    }

    /// Over the whole window, in about the shade of the page that's under it.
    private func full(_ tint: NSColor) -> State {
        let size = CGSize(width: bounds.width + Self.overscan * 2, height: bounds.height + Self.overscan * 2)
        return State(center: CGPoint(x: bounds.midX, y: bounds.midY), size: size, radius: 20, color: color(tint, share: 0.08))
    }

    /// Where a move that's under way has got to.
    private func now(_ layer: CALayer) -> State {
        let seen = layer.presentation() ?? layer
        return State(center: seen.position, size: seen.bounds.size, radius: seen.cornerRadius, color: seen.backgroundColor ?? color(nil))
    }

    private func color(_ tint: NSColor?, share: CGFloat = 0.22) -> CGColor {
        var color = NSColor.windowBackgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.windowBackgroundColor
            color = (tint.flatMap { base.blended(withFraction: share, of: $0) } ?? base).cgColor
        }
        return color
    }

    private func setFace(_ picture: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        face.isHidden = picture == nil
        if let picture {
            let scale = window?.backingScaleFactor ?? 2
            face.contents = picture
            face.contentsScale = scale
            face.bounds.size = CGSize(width: CGFloat(picture.width) / scale, height: CGFloat(picture.height) / scale)
            face.opacity = 0
        }
        CATransaction.commit()
    }

    private func move(from start: State, to end: State, time: Double, bounce: CGFloat?, also: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shell.removeAllAnimations()
        face.removeAllAnimations()
        shell.isHidden = false
        shell.opacity = 1
        shell.position = end.center
        shell.bounds.size = end.size
        shell.cornerRadius = end.radius
        shell.backgroundColor = end.color
        if let bounce {
            animate(shell, "position", start.center, end.center, time, bounce: bounce)
            animate(shell, "bounds.size", start.size, end.size, time, bounce: bounce)
            animate(shell, "cornerRadius", start.radius, end.radius, time, bounce: bounce)
            animate(shell, "backgroundColor", start.color, end.color, time * 0.8)
        }
        also()
        isUp = true
        CATransaction.commit()
        // Hand it over now, before AgentX gets busy with the page.
        CATransaction.flush()
    }

    /// `bounce` nil: eases; otherwise a spring. The layer keeps the last value.
    private func animate(_ layer: CALayer, _ key: String, _ from: Any, _ to: Any, _ time: Double, bounce: CGFloat? = nil,
                         after delay: Double = 0, shows: Bool = false) {
        let animation: CABasicAnimation
        if let bounce {
            let spring = CASpringAnimation(perceptualDuration: time, bounce: bounce)
            spring.duration = spring.settlingDuration
            animation = spring
        } else {
            animation = CABasicAnimation()
            animation.duration = time
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        animation.keyPath = key
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = delay == 0 ? 0 : layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        animation.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if key == "opacity" { layer.opacity = (to as? NSNumber)?.floatValue ?? layer.opacity }
        layer.add(animation, forKey: key)
        CATransaction.commit()
    }
}

/// Puts the curtain into the window, over the home screen and the pages.
struct BubbleCurtainView: NSViewRepresentable {
    let curtain: BubbleCurtain

    func makeNSView(context: Context) -> BubbleCurtain { curtain }
    func updateNSView(_ view: BubbleCurtain, context: Context) {}
}

/// Which page is in the window, and the order things happen in when a bubble opens or closes:
/// the curtain moves by itself, and pages are only built or taken away behind it.
@MainActor
@Observable
final class PageStage {
    /// The page that's in the window (it may still be behind the curtain).
    private(set) var page: AppSection?
    private(set) var isPageVisible = false
    /// On the way: the bubbles hold still and nothing takes clicks.
    private(set) var isMoving = false

    @ObservationIgnored let curtain = BubbleCurtain()
    @ObservationIgnored private var steps: Task<Void, Never>?

    /// The bubble of the page that opens or closes: where it is and what's in it.
    struct Bubble {
        var section: AppSection
        var frame: CGRect
        var content: CGSize
        var picture: CGImage?
    }

    /// At launch: no animation, it's simply there.
    func start(with section: AppSection?) {
        page = section
        isPageVisible = section != nil
    }

    func open(_ bubble: Bubble, reduceMotion: Bool) {
        // From one page straight to another.
        if isPageVisible, !isMoving { page = bubble.section; return }
        run {
            if reduceMotion { self.curtain.cover(tint: NSColor(bubble.section.tint)) } else {
                self.curtain.open(from: bubble.frame, in: bubble.content, tint: NSColor(bubble.section.tint), picture: bubble.picture)
            }
            let covered = ContinuousClock.now + .seconds(reduceMotion ? BubbleCurtain.coverTime : BubbleCurtain.openTime)
            try await Task.sleep(for: .milliseconds(30))
            self.page = bubble.section
            // Whichever takes longer: the bubble, or building the page.
            try await Task.sleep(until: max(covered, .now + .milliseconds(20)))
            self.isPageVisible = true
            try await Task.sleep(for: .milliseconds(20))
            self.curtain.lift()
        }
    }

    func close(_ bubble: Bubble, reduceMotion: Bool) {
        guard page != nil || isMoving else { return }
        run {
            // The page isn't there yet when you change your mind quickly: just turn round.
            if self.isPageVisible || reduceMotion {
                self.curtain.cover(tint: NSColor(bubble.section.tint))
                try await Task.sleep(for: .seconds(BubbleCurtain.coverTime))
            }
            self.isPageVisible = false
            self.page = nil
            try await Task.sleep(for: .milliseconds(30))
            if !reduceMotion {
                self.curtain.close(to: bubble.frame, in: bubble.content, tint: NSColor(bubble.section.tint), picture: bubble.picture)
                try await Task.sleep(for: .seconds(BubbleCurtain.closeTime))
            }
            self.curtain.lift(0.14)
        }
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        steps?.cancel()
        isMoving = true
        steps = Task {
            do { try await body() } catch { return }   // another click took over
            isMoving = false
        }
    }
}
