import CoreGraphics
import Foundation

/// Where the bubbles float on the home screen.
///
/// Each one has a cell of its own (three across, or two in a narrow window) and sits a
/// little off its middle, so they look scattered but can never touch or leave the window.
enum HomeLayout {
    /// Kept clear above the bubbles for the greeting, and below for the status line.
    static let top: CGFloat = 92
    static let bottom: CGFloat = 40
    static let side: CGFloat = 28
    /// How far a bubble drifts from its place, at most.
    static let drift = CGSize(width: 5, height: 8)

    /// How a bubble sits in its cell: off to a side (-1…1) and how big it is (up to 1).
    private struct Place { let x, y, size: CGFloat }

    private static func place(of section: AppSection) -> Place {
        switch section {
        case .sessions: Place(x: 0.35, y: 0.45, size: 1)
        case .chats: Place(x: 0, y: -0.75, size: 0.94)
        case .github: Place(x: -0.35, y: 0.55, size: 0.86)
        case .system: Place(x: 0.6, y: 0.1, size: 0.84)
        case .dashboard: Place(x: 0.05, y: -0.1, size: 0.96)
        case .automations: Place(x: -0.55, y: 0.4, size: 0.88)
        }
    }

    static func columns(in size: CGSize) -> Int {
        size.width - side * 2 > (size.height - top - bottom) * 1.05 ? 3 : 2
    }

    static func frames(in size: CGSize) -> [AppSection: CGRect] {
        let sections = AppSection.allCases
        let columns = columns(in: size), rows = (sections.count + columns - 1) / columns
        // A very big window keeps them together in the middle instead of in its far corners.
        let area = CGSize(width: min(max(0, size.width - side * 2), 1180), height: min(max(0, size.height - top - bottom), 720))
        let origin = CGPoint(x: (size.width - area.width) / 2, y: top + max(0, size.height - top - bottom - area.height) / 2)
        let cell = CGSize(width: area.width / CGFloat(columns), height: area.height / CGFloat(rows))
        let largest = min(226, min(cell.width, cell.height) * 0.84)

        var frames: [AppSection: CGRect] = [:]
        for (index, section) in sections.enumerated() {
            let place = place(of: section)
            let diameter = largest * place.size
            let room = CGSize(width: max(0, (cell.width - diameter) / 2 - drift.width), height: max(0, (cell.height - diameter) / 2 - drift.height))
            let center = CGPoint(x: origin.x + (CGFloat(index % columns) + 0.5) * cell.width + place.x * room.width,
                                 y: origin.y + (CGFloat(index / columns) + 0.5) * cell.height + place.y * room.height)
            frames[section] = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        }
        return frames
    }
}
