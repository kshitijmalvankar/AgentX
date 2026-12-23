import AppKit
import SwiftUI

/// Where the island is on a display: around the camera, or hanging from the top edge
/// where there isn't one.
struct IslandGeometry: Equatable, Sendable {
    /// The display, in screen coordinates (counted from the bottom).
    var screen: CGRect
    /// The camera cutout, or the size it pretends to have on other displays.
    var notch: CGSize
    var hasNotch: Bool

    /// Room for the open island and its shadow. Everything around it lets clicks through.
    static let window = CGSize(width: 760, height: 640)
    /// Each side of the camera while something is going on.
    static let wing: CGFloat = 38
    /// The same while the volume or the brightness changes.
    static let levelWing: CGFloat = 104
    /// Round, to the right of the island while more than one thing is going on.
    static let bubbleGap: CGFloat = 6
    static let mostBubbles = 3

    init(screen: CGRect, notch: CGSize, hasNotch: Bool) {
        self.screen = screen
        self.notch = notch
        self.hasNotch = hasNotch
    }

    /// `fit`: what you added to the camera's size to match what you see (Settings → Island).
    init(_ screen: NSScreen, fit: CGSize = .zero) {
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            self.init(screen: screen.frame, notch: CGSize(width: screen.frame.width - left.width - right.width + fit.width, height: screen.safeAreaInsets.top + fit.height), hasNotch: true)
        } else {
            self.init(screen: screen.frame, notch: CGSize(width: 150, height: min(32, max(24, menuBar))), hasNotch: false)
        }
    }

    /// The display to use: the built-in one while it's on, unless you chose the main one.
    @MainActor static func screen(for display: IslandSettings.Display) -> NSScreen? {
        let builtIn = NSScreen.screens.first { $0.displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false }
        let main = NSScreen.screens.first   // the one with the menu bar
        return display == .builtIn ? builtIn ?? main : main
    }

    var windowFrame: CGRect {
        CGRect(x: screen.midX - Self.window.width / 2, y: screen.maxY - Self.window.height, width: Self.window.width, height: Self.window.height)
    }

    func closedSize(isBusy: Bool, showsLevel: Bool = false) -> CGSize {
        CGSize(width: notch.width + (showsLevel ? Self.levelWing * 2 : isBusy ? Self.wing * 2 : 0), height: notch.height)
    }

    var bubbleSize: CGFloat { min(28, notch.height - 2) }

    /// Where the bubbles are, counted from the island.
    func bubble(_ n: Int) -> CGRect {
        let island = frame(of: closedSize(isBusy: true)), size = bubbleSize
        return CGRect(x: island.maxX + Self.bubbleGap + CGFloat(n) * (size + Self.bubbleGap), y: island.midY - size / 2, width: size, height: size)
    }

    /// Where a file you're dragging makes it open: a bit around the camera, so there's something to aim at.
    var dropArea: CGRect { frame(of: CGSize(width: notch.width + 120, height: notch.height + 26)).insetBy(dx: 0, dy: -1) }

    /// The pages' buttons on each side of the camera: as many as fit on its left, the rest on its right.
    func buttonSides<Page>(_ pages: [Page], width: CGFloat) -> (left: [Page], right: [Page]) {
        let room = (width - notch.width) / 2 - 14 - 8, fit = max(1, Int((room + 2) / 34))
        return (Array(pages.prefix(fit)), Array(pages.dropFirst(fit)))
    }

    /// The part of the screen an island of `size` covers.
    func frame(of size: CGSize) -> CGRect {
        CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// Where the pointer opens it. With nothing on a display without a camera, only its very top edge.
    func hotArea(isBusy: Bool, showsLevel: Bool = false, bubbles: Int = 0) -> CGRect {
        if !hasNotch, !isBusy, !showsLevel { return frame(of: CGSize(width: notch.width, height: 3)).insetBy(dx: 0, dy: -1) }
        // The screen's own edge counts too: the pointer stops there.
        let area = frame(of: closedSize(isBusy: isBusy, showsLevel: showsLevel))
        let right = bubbles > 0 ? bubble(bubbles - 1).maxX : area.maxX
        return CGRect(x: area.minX, y: area.minY, width: right - area.minX, height: area.height + 1)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}

/// The island's outline: flush with the top edge, curving out of it like the camera cutout
/// does, and round at the bottom.
struct IslandShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { (top, bottom) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let bottom = min(bottom, rect.height / 2, rect.width / 2), top = min(top, rect.height - bottom)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - top, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + top), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bottom))
        path.addArc(center: CGPoint(x: rect.minX + bottom, y: rect.maxY - bottom), radius: bottom, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX - bottom, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.maxX - bottom, y: rect.maxY - bottom), radius: bottom, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + top, y: rect.minY), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
