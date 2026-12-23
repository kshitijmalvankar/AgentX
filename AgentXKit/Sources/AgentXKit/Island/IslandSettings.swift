import Foundation
import Observation

/// The pages of the open island.
enum IslandPage: String, Codable, CaseIterable, Identifiable, Sendable {
    case nowPlaying, claude, calendar, shelf, controls

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nowPlaying: "Now Playing"
        case .claude: "Claude"
        case .calendar: "Calendar"
        case .shelf: "Files"
        case .controls: "Sound and Display"
        }
    }

    var symbol: String {
        switch self {
        case .nowPlaying: "music.note"
        case .claude: "sparkle"
        case .calendar: "calendar"
        case .shelf: "tray.full.fill"
        case .controls: "slider.horizontal.3"
        }
    }
}

/// How your island looks and behaves (Settings → Island).
struct IslandSettings: Codable, Equatable, Sendable {
    /// `glow`: each page in its own light. `black`: the same without it. `glass`: you see through it.
    enum Style: String, Codable, CaseIterable, Sendable { case glow, black, glass }
    enum Size: String, Codable, CaseIterable, Sendable {
        case small, medium, large
        var width: CGFloat { switch self { case .small: 480; case .medium: 560; case .large: 640 } }
    }
    /// `builtIn`: the MacBook's own display, around its camera. `main`: the one with the menu bar.
    enum Display: String, Codable, CaseIterable, Sendable { case builtIn, main }
    /// Which page stays open when you leave it, once you've clicked its button. `shelf`: for a while, so you can fetch a file.
    enum Stays: String, Codable, CaseIterable, Sendable { case never, shelf, every }
    /// What's in Sound and Display.
    enum Control: String, Codable, CaseIterable, Sendable { case brightness, keyboard, volume, outputs, apps }

    var isOn = true
    /// In the order of their buttons.
    var pages = IslandPage.allCases
    var hiddenPages: Set<IslandPage> = []
    var hiddenControls: Set<Control> = []
    /// Otherwise it opens with a click.
    var opensOnHover = true
    /// Seconds the pointer rests on it before it opens.
    var hoverDelay = 0.08
    var stays = Stays.shelf
    var style = Style.glow
    /// A little of that light around it while it's closed.
    var glowsWhenClosed = true
    var size = Size.medium
    var display = Display.builtIn
    var showsInFullScreen = false
    /// Points added to the camera's size as macOS gives it, which is a little less than what you see.
    var extraHeight = 2.0
    var extraWidth = 0.0
    /// What's beside the camera while it's closed.
    var showsMusicWhenClosed = true
    var showsClaudeWhenClosed = true
    /// Whatever else is going on gets a bubble next to it. Otherwise it only shows what comes first.
    var showsBubbles = true
    /// It grows for a moment when Claude finishes or needs you.
    var speaksUp = true
    /// What Claude finished stays on its page for you to answer.
    var answersHere = true
    /// Minutes before a meeting that the countdown beside the camera begins; 0 for none.
    var meetingLead = 10
    /// It grows for a moment, with a Join button, just before a meeting starts.
    var announcesMeetings = true
    /// Files you dragged out come off the shelf.
    var clearsAfterDragging = true
    /// How many files are on the shelf, while nothing else is going on.
    var showsFilesWhenClosed = true
    /// The volume and brightness keys show their level in the island, not in macOS's own bubble.
    var showsLevels = true
    /// Open on what's going on now; otherwise on the page you used last.
    var opensOnWhatsUp = true

    var shownPages: [IslandPage] { pages.filter { !hiddenPages.contains($0) } }
    func shows(_ control: Control) -> Bool { !hiddenControls.contains(control) }
    func keeps(_ page: IslandPage) -> Bool { stays == .every || stays == .shelf && page == .shelf }

    init() {}

    /// Settings saved by an older version keep their values, and new ones start as they come.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ into: WritableKeyPath<IslandSettings, T>) {
            if let value = try? c.decodeIfPresent(T.self, forKey: key) { self[keyPath: into] = value }
        }
        read(.isOn, \.isOn)
        read(.pages, \.pages)
        read(.hiddenPages, \.hiddenPages)
        read(.hiddenControls, \.hiddenControls)
        read(.opensOnHover, \.opensOnHover)
        read(.hoverDelay, \.hoverDelay)
        read(.stays, \.stays)
        read(.style, \.style)
        read(.glowsWhenClosed, \.glowsWhenClosed)
        read(.size, \.size)
        read(.display, \.display)
        read(.showsInFullScreen, \.showsInFullScreen)
        read(.extraHeight, \.extraHeight)
        read(.extraWidth, \.extraWidth)
        (extraHeight, extraWidth) = (min(12, max(-4, extraHeight)), min(24, max(-8, extraWidth)))
        read(.showsMusicWhenClosed, \.showsMusicWhenClosed)
        read(.showsClaudeWhenClosed, \.showsClaudeWhenClosed)
        read(.showsBubbles, \.showsBubbles)
        read(.speaksUp, \.speaksUp)
        read(.opensOnWhatsUp, \.opensOnWhatsUp)
        read(.answersHere, \.answersHere)
        read(.meetingLead, \.meetingLead)
        meetingLead = min(60, max(0, meetingLead))
        read(.announcesMeetings, \.announcesMeetings)
        read(.clearsAfterDragging, \.clearsAfterDragging)
        read(.showsFilesWhenClosed, \.showsFilesWhenClosed)
        read(.showsLevels, \.showsLevels)
        // Every page once, whatever was saved.
        pages = pages.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        pages += IslandPage.allCases.filter { !pages.contains($0) }
    }

    static let key = "island"

    static func load(from defaults: UserDefaults) -> IslandSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(IslandSettings.self, from: $0) } ?? IslandSettings()
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
