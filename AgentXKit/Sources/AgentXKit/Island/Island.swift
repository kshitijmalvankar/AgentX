import AppKit
import Observation
import SwiftUI

/// Something that's going on: the first one is beside the camera, the others are bubbles next to it.
enum IslandActivity: Equatable {
    /// How many things Claude waits for you with.
    case needsYou(Int)
    /// Minutes until it starts.
    case meeting(Int)
    case music
    /// Claude at work, and how far along it is when that's known.
    case claude(Double?)
    /// How many are on the shelf.
    case files(Int)

    var page: IslandPage {
        switch self {
        case .needsYou, .claude: .claude
        case .meeting: .calendar
        case .music: .nowPlaying
        case .files: .shelf
        }
    }

    /// What needs you comes first, then a meeting that's about to start; then what plays, Claude at work, and files on the shelf.
    static func going(claude: BubbleStatus, waiting: Int, isMusicPlaying: Bool, minutesToMeeting: Int? = nil, files: Int = 0, settings: IslandSettings) -> [IslandActivity] {
        var all: [IslandActivity] = []
        if settings.showsClaudeWhenClosed, claude.tone == .needsYou { all.append(.needsYou(max(1, waiting))) }
        if let minutesToMeeting, settings.meetingLead > 0 { all.append(.meeting(minutesToMeeting)) }
        if settings.showsMusicWhenClosed, isMusicPlaying { all.append(.music) }
        if settings.showsClaudeWhenClosed, claude.tone == .working { all.append(.claude(claude.progress)) }
        if settings.showsFilesWhenClosed, files > 0 { all.append(.files(files)) }
        return all.filter { settings.shownPages.contains($0.page) }
    }
}

/// What the closed island shows beside the camera: something on its left, something on its right.
struct IslandGlance: Equatable {
    enum Left: Equatable { case cover, claude, hand, meeting, files }
    enum Right: Equatable { case bars, working(Double?), count(Int), minutes(Int), files(Int) }
    var left: Left
    var right: Right
}

extension IslandGlance {
    /// Without bubbles, music shares its place with Claude at work.
    init?(_ activities: [IslandActivity], hasBubbles: Bool) {
        switch activities.first {
        case nil: return nil
        case .needsYou(let count): self.init(left: .hand, right: .count(count))
        case .meeting(let minutes): self.init(left: .meeting, right: .minutes(minutes))
        case .claude(let progress): self.init(left: .claude, right: .working(progress))
        case .files(let count): self.init(left: .files, right: .files(count))
        case .music:
            if !hasBubbles, activities.count > 1, case .claude(let progress) = activities[1] { self.init(left: .cover, right: .working(progress)) } else { self.init(left: .cover, right: .bars) }
        }
    }
}

/// Something the closed island says for a few seconds.
struct IslandNotice: Equatable, Identifiable {
    enum Kind: Equatable { case needsYou, done, failed, meeting }
    let id = UUID()
    var kind: Kind
    var title: String
    var detail: String
    /// The session or chat it's about.
    var conversation: String?
    /// The same, when it's in another app.
    var external: ExternalWork?
    /// Set when it's about a meeting that's about to start.
    var meeting: Meeting?

    static func == (a: IslandNotice, b: IslandNotice) -> Bool { a.id == b.id }

    /// "Fix the login bug" and the first line of what Claude said. nil when you stopped it yourself.
    static func finished(_ title: String, result: JSONValue, conversation: String) -> IslandNotice? {
        let isError = result["is_error"]?.bool ?? false
        let line = firstLine(of: result["result"]?.string ?? "")
        if isError, line == nil { return nil }
        return IslandNotice(kind: isError ? .failed : .done, title: title, detail: line ?? "Done", conversation: conversation)
    }

    /// Without Markdown's signs.
    static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.replacing(/[*`#>]+/, with: "").trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }.map { String($0.prefix(140)) }
    }
}

/// The island around the camera: a window at the top of the screen that opens when you
/// point at it. It takes the keyboard only while you type in it, and lets clicks through everywhere but on itself.
@MainActor
@Observable
final class Island {
    static let shared = Island()

    enum Phase: Equatable { case closed, notice(IslandNotice), open }
    /// Where something it has to say goes: in the island itself, or on a line under the page you keep open.
    enum Spot: Equatable { case island, line, nowhere }

    private(set) var phase = Phase.closed
    private(set) var geometry = IslandGeometry(screen: .zero, notch: CGSize(width: 180, height: 32), hasNotch: true)
    var page = IslandPage.claude {
        didSet { if page != oldValue { defaults.set(page.rawValue, forKey: "islandPage") } }
    }
    /// You clicked this page's button, and it's one that stays when you leave: the shelf for a while, or any page (Settings → Island).
    private(set) var isKept = false
    /// Seconds the shelf waits while you fetch a file.
    static let shelfWaits = 20.0
    /// The page you clicked last. Point at the island again soon, and you're back on it.
    @ObservationIgnored private var picked: (page: IslandPage, date: Date)?
    /// What there's to say meanwhile, under that page.
    private(set) var line: IslandNotice?
    var settings: IslandSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
            settingsChanged()
        }
    }
    /// The volume or brightness you're changing with its keys, for a moment. It's beside the camera whatever else is going on.
    private(set) var level: IslandLevel?
    /// It can't get those keys yet.
    private(set) var needsAccessibility = false
    /// You're matching it to the camera in Settings: it shows its outline meanwhile.
    var isFitting = false
    /// How tall the open page turned out to be.
    var openHeight: CGFloat = 190

    let nowPlaying = NowPlaying()
    let controls = SystemControls()
    let sound = SoundMixer()
    let shelf: Shelf
    let meetings = Meetings()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var panel: IslandPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var noticeEnds: Task<Void, Never>?
    @ObservationIgnored private var levelEnds: Task<Void, Never>?
    @ObservationIgnored private var isPointerInside = false
    @ObservationIgnored private lazy var keys = LevelKeys { [weak self] in self?.pressed($0) }

    /// A file from somewhere else is being held over it.
    private(set) var isFileOver = false
    /// A file from the shelf is on its way out.
    @ObservationIgnored var isDraggingOut = false
    @ObservationIgnored private var dragCount = NSPasteboard(name: .drag).changeCount

    /// What Claude finished while you were elsewhere, newest first.
    private(set) var finished: [FinishedWork] = []
    /// The one that's opened up, to read and answer.
    var answering: String?
    /// Answers you've begun, by conversation. They stay when the island closes.
    var drafts: [String: String] = [:]
    private(set) var answerProblem: [String: String] = [:]
    /// Since when AgentX is the app in front.
    @ObservationIgnored private var inFrontSince: Date?
    /// The conversation you're saying an answer to.
    private(set) var listeningFor: String?
    @ObservationIgnored private weak var model: AppModel?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = IslandSettings.load(from: defaults)
        page = defaults.string(forKey: "islandPage").flatMap(IslandPage.init) ?? .nowPlaying
        shelf = Shelf(defaults: defaults)
        sound.nowPlaying = { [nowPlaying] in nowPlaying.track?.app }
    }

    // MARK: On and off

    func start(model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        settingsChanged()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.place()
                self?.refreshKeys()
            }
        })
        // You allowed or stopped it in System Settings. macOS says so a moment before it's true.
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                for wait in [0.2, 1, 3] {
                    try? await Task.sleep(for: .seconds(wait))
                    self?.refreshKeys()
                }
            }
        })
        sound.outputChanged = { [weak self] in self?.refreshKeys() }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookAtOthers() }
            })
        }
        // Back in AgentX, with that conversation on screen: you've seen it. (Typing in a panel of ours makes
        // AgentX "active" too, but not the app in front.)
        if AppModel.isInFront { inFrontSince = .now }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.cameToFront(app == ProcessInfo.processInfo.processIdentifier) }
        })
        meetings.onStarting = { [weak self] in self?.announce($0) }
        lookAtOthers()
    }

    /// AgentX Dev hides its island while the installed AgentX shows one: there's one camera.
    private(set) var isSteppingAside = false
    /// Another app that puts an island there.
    private(set) var otherIsland: String?

    private static let islands = ["com.vorssaint.utils": "Vorssaint", "theboringteam.boringnotch": "boring.notch", "lo.cafe.NotchNook": "NotchNook"]

    private func lookAtOthers() {
        let running = NSWorkspace.shared.runningApplications
        otherIsland = running.lazy.compactMap { $0.bundleIdentifier.flatMap { Self.islands[$0] } }.first
        let installed = AppChannel.current.isDev ? running.first { $0.bundleIdentifier == "dev.agentx.AgentX" } : nil
        let hasIsland = installed?.bundleURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/\(NowPlaying.libraryName)").path) } ?? false
        let steps = hasIsland && UserDefaults(suiteName: "dev.agentx.AgentX").map { IslandSettings.load(from: $0).isOn } == true
        guard steps != isSteppingAside else { return }
        isSteppingAside = steps
        settingsChanged()
    }

    /// What it takes to show itself: its pages' helpers only run while they're used.
    private func settingsChanged() {
        guard model != nil else { return }
        let isOn = settings.isOn && !isSteppingAside
        if isOn { show() } else { hide() }
        if isOn, settings.shownPages.contains(.nowPlaying) { nowPlaying.start() } else { nowPlaying.stop() }
        if isOn, settings.shownPages.contains(.controls) { sound.start() } else if isOn, settings.showsLevels { sound.start(apps: false) } else { sound.stop() }
        refreshKeys()
        meetings.lead = settings.meetingLead
        if isOn, settings.shownPages.contains(.calendar) { meetings.start() } else { meetings.stop() }
        if isOn, settings.shownPages.contains(.shelf) { shelf.load() }
        if !settings.answersHere || !settings.shownPages.contains(.claude) { finished = [] }
        if !settings.shownPages.contains(page), let first = settings.shownPages.first { page = first }
        if isKept, !settings.keeps(page) { close() }
    }

    private func show() {
        guard let model else { return }
        let panel = panel ?? makePanel(model)
        self.panel = panel
        chooseSpaces()
        place()
        panel.orderFrontRegardless()
        guard monitors.isEmpty else { return }
        // Where the pointer is, in other apps and in AgentX, and whether it holds a file. No keys, and nothing about what you click.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let other = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            let kind = event.type
            MainActor.assumeIsolated { self?.pointer(kind) }
        }) {
            monitors.append(other)
        }
        if let own = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            let kind = event.type
            MainActor.assumeIsolated { self?.pointer(kind) }
            return event
        }) { monitors.append(own) }
    }

    private func hide() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pending?.cancel()
        noticeEnds?.cancel()
        levelEnds?.cancel()
        level = nil
        stopListening()
        isFileOver = false
        (isKept, line) = (false, nil)
        phase = .closed
        panel?.orderOut(nil)
        panel = nil
    }

    private func chooseSpaces() {
        guard let panel else { return }
        // Also over a full-screen film while you turn it up: macOS's bubble would be there too.
        let wanted: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, settings.showsInFullScreen || level != nil ? .fullScreenAuxiliary : .fullScreenNone]
        guard panel.collectionBehavior != wanted else { return }
        panel.collectionBehavior = wanted
        if level != nil { panel.orderFrontRegardless() }
    }

    private func place() {
        guard let panel, let screen = IslandGeometry.screen(for: settings.display) else { return }
        geometry = IslandGeometry(screen, fit: CGSize(width: settings.extraWidth, height: settings.extraHeight))
        if panel.frame != geometry.windowFrame { panel.setFrame(geometry.windowFrame, display: true) }
    }

    private func makePanel(_ model: AppModel) -> IslandPanel {
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Over the menu bar, under the screen saver and Claude's pointer.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.lostKeyboard = { [weak self] in self?.lostKeyboard() }
        panel.cancelled = { [weak self] in self?.close() }
        panel.contentView = IslandHostingView(rootView: IslandView(island: self).environment(model))
        return panel
    }

    // MARK: Opening

    /// The part of the screen it covers now.
    private var area: CGRect {
        switch phase {
        case .closed: geometry.hotArea(isBusy: glance != nil, showsLevel: level != nil, bubbles: bubbles.count)
        case .notice: geometry.frame(of: IslandView.noticeSize(geometry)).insetBy(dx: 0, dy: -1)
        case .open: geometry.frame(of: CGSize(width: settings.size.width, height: openHeight)).insetBy(dx: -10, dy: -10)
        }
    }

    var activities: [IslandActivity] {
        guard let model else { return [] }
        return IslandActivity.going(claude: model.claudeStatus, waiting: model.waitingForYou,
                                    isMusicPlaying: nowPlaying.track?.isPlaying == true,
                                    minutesToMeeting: meetings.soon.map { Meetings.minutes(until: $0, at: meetings.now) }, files: shelf.items.count, settings: settings)
    }

    var glance: IslandGlance? { IslandGlance(activities, hasBubbles: settings.showsBubbles) }

    /// What else is going on, while it's closed. The level of a key you're pressing has the place to itself.
    var bubbles: [IslandActivity] {
        guard settings.showsBubbles, phase == .closed, level == nil else { return [] }
        return Array(activities.dropFirst().prefix(IslandGeometry.mostBubbles))
    }

    /// The page of the bubble you're pointing at.
    private var pageUnderPointer: IslandPage? {
        let pointer = NSEvent.mouseLocation
        return bubbles.enumerated().first { geometry.bubble($0.offset).insetBy(dx: -IslandGeometry.bubbleGap / 2, dy: -12).contains(pointer) }?.element.page
    }

    private func pointer(_ kind: NSEvent.EventType) {
        switch kind {
        case .leftMouseDown: dragCount = NSPasteboard(name: .drag).changeCount
        case .leftMouseDragged: noticeFile()
        default: if isFileOver { isFileOver = false }   // the button is up
        }
        pointerMoved()
    }

    /// You're bringing a file: open for it. What a drag carries is put on its pasteboard after you press
    /// the button, so an unchanged one means you're only selecting text or moving a window.
    private func noticeFile() {
        let target = phase == .open && page == .shelf ? area : geometry.dropArea
        guard !isFileOver, !isDraggingOut, target.contains(NSEvent.mouseLocation), settings.shownPages.contains(.shelf) else { return }
        let board = NSPasteboard(name: .drag)
        guard board.changeCount != dragCount, Shelf.canTake(board) else { return }
        pending?.cancel()
        isFileOver = true
        open(.shelf)
    }

    func pointerMoved() {
        guard let panel else { return }
        let pointer = NSEvent.mouseLocation
        // Nearly every move is somewhere else on the screen: nothing to work out then.
        let inside = geometry.windowFrame.insetBy(dx: -1, dy: -1).contains(pointer) && area.contains(pointer)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        guard inside != isPointerInside else { return }
        isPointerInside = inside
        pending?.cancel()
        if inside {
            guard settings.opensOnHover, phase != .open else { return }
            // Passing over it on the way to a menu doesn't open it.
            after(settings.hoverDelay) { self.open(self.pageUnderPointer) }
        } else if phase == .open {
            closeSoon()
        }
    }

    private func closeSoon() {
        if isKept, settings.stays == .every { return }
        after(isKept ? Self.shelfWaits : 0.22) {
            // Not in the middle of dragging a slider. A file you carry elsewhere is another matter: it's in the way then.
            if NSEvent.pressedMouseButtons != 0, !self.isFileOver, !self.isDraggingOut { self.closeSoon(); return }
            // Not while you're answering either: that ends with a click somewhere else, or Esc.
            if self.panel?.isKeyWindow == true || self.listeningFor != nil { return }
            if !self.area.contains(NSEvent.mouseLocation) { self.close() }
        }
    }

    private func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            if !Task.isCancelled { action() }
        }
    }

    func open(_ wanted: IslandPage? = nil) {
        guard !settings.shownPages.isEmpty else { return }
        noticeEnds?.cancel()
        line = nil
        controls.refresh()
        if case .notice(let notice) = phase, wanted == nil, let about = page(for: notice) { page = about } else if let wanted { page = wanted } else if settings.opensOnWhatsUp, let now = whatsUp { page = now }
        isKept = isKept && settings.keeps(page)
        phase = .open
        panel?.takesKeyboard = true
        isPointerInside = true   // so that moving away closes it, however it was opened
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// A click on a page's button. One that stays closes with another click.
    func pick(_ wanted: IslandPage) {
        guard phase == .open else { return }
        if isKept, page == wanted { close(); return }
        (page, line) = (wanted, nil)
        picked = (wanted, .now)
        isKept = settings.keeps(wanted)
        // It counts from now: the pointer may have been elsewhere already, with VoiceOver for one.
        pending?.cancel()
        if !isPointerInside { closeSoon() }
    }

    func close() {
        guard phase == .open else { return }
        stopListening()
        phase = .closed
        (isKept, line) = (false, nil)
        isPointerInside = false
        isFileOver = false
        panel?.ignoresMouseEvents = true
        panel?.giveKeyboardBack()
    }

    /// What a notice was about, when it has a place in the island.
    private func page(for notice: IslandNotice) -> IslandPage? {
        if notice.meeting != nil { return .calendar }
        if let key = notice.conversation, finished.contains(where: { $0.id == key }) { answering = key }
        return settings.shownPages.contains(.claude) ? .claude : nil
    }

    private var whatsUp: IslandPage? {
        let shown = settings.shownPages
        if level != nil, shown.contains(.controls) { return .controls }
        if shown.contains(.claude), model?.claudeStatus.tone == .needsYou { return .claude }
        if let picked, picked.date.timeIntervalSinceNow > -120, shown.contains(picked.page) { return picked.page }
        if shown.contains(.calendar), settings.meetingLead > 0, meetings.soon != nil { return .calendar }
        // Something it finished while you were away, for a few minutes.
        if shown.contains(.claude), let last = finished.first, last.date.timeIntervalSinceNow > -300 { return .claude }
        if shown.contains(.nowPlaying), nowPlaying.track?.isPlaying == true { return .nowPlaying }
        if shown.contains(.claude), model?.claudeStatus.tone == .working { return .claude }
        return nil
    }

    // MARK: Volume and brightness keys

    /// Takes the keys it can do something with, and leaves the rest to macOS: a display with its own volume buttons, say.
    private func refreshKeys() {
        guard panel != nil, settings.showsLevels, AXReader.isTrusted else {
            keys.stop()
            needsAccessibility = panel != nil && settings.showsLevels && !AXReader.isTrusted
            return
        }
        controls.refresh()
        var takes: Set<LevelKeys.Key> = []
        if sound.volume != nil, sound.canSetVolume { takes.formUnion([.volumeUp, .volumeDown]) }
        if sound.canMute { takes.insert(.mute) }
        if controls.brightness != nil { takes.formUnion([.brightnessUp, .brightnessDown]) }
        keys.takes = takes
        needsAccessibility = !keys.start()
    }

    func show(_ level: IslandLevel) {
        self.level = level
        chooseSpaces()
        levelEnds?.cancel()
        levelEnds = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self.level = nil
            try? await Task.sleep(for: .seconds(0.4))   // once it's gone
            if !Task.isCancelled { chooseSpaces() }
        }
    }

    /// Its slider is on the page you have open: that moves already.
    var levelBesideCamera: IslandLevel? {
        guard phase == .open, page == .controls, let level else { return level }
        return settings.shows(level.kind == .volume ? .volume : .brightness) ? nil : level
    }

    // MARK: Files

    /// A drop on the page: it stays until you drag it out.
    func keep(_ board: NSPasteboard) -> Bool {
        take(board) { island, files in
            withAnimation(Motion.arrive) { _ = island.shelf.add(files) }
        }
    }

    /// A drop on Ask Claude: a new chat with it, for you to say what it's about.
    func askClaude(about board: NSPasteboard) -> Bool {
        take(board) { island, files in island.askClaude(about: files) }
    }

    func askClaude(about files: [URL]) {
        guard !files.isEmpty else { return }
        leave { $0.newChat(about: files) }
    }

    private func take(_ board: NSPasteboard, _ then: @escaping (Island, [URL]) -> Void) -> Bool {
        let dropped = Shelf.read(board)
        isFileOver = false
        guard !dropped.isEmpty else { return false }
        Task {
            let files = await shelf.files(of: dropped)
            if !files.isEmpty { then(self, files) }
        }
        return true
    }

    func draggedOut(_ items: [Shelf.Item], wasTaken: Bool) {
        isDraggingOut = false
        if wasTaken, settings.clearsAfterDragging {
            withAnimation(Motion.quick) { shelf.remove(Set(items.map(\.id))) }
        } else if wasTaken {
            shelf.refresh()   // it may be somewhere else now
        }
        pointerMoved()
        if phase == .open, !isPointerInside { closeSoon() }
    }

    // MARK: Meetings

    private func announce(_ meeting: Meeting) {
        guard settings.announcesMeetings else { return }
        let minutes = Meetings.minutes(until: meeting, at: .now)
        say(IslandNotice(kind: .meeting, title: meeting.title, detail: minutes == 0 ? "Starts now" : "Starts in \(minutes) minute\(minutes == 1 ? "" : "s")", meeting: meeting))
    }

    func join(_ meeting: Meeting) {
        guard let call = meeting.call else { return }
        noticeEnds?.cancel()
        if phase == .open { close() } else { phase = .closed }
        NSWorkspace.shared.open(call.url)
    }

    // MARK: Answering Claude

    /// Claude finished in a conversation you aren't looking at.
    func tell(_ work: FinishedWork) {
        guard settings.answersHere, settings.shownPages.contains(.claude) else { return }
        finished = FinishedWork.adding(work, to: finished)
        if finished.count == 1 || answering == nil { answering = work.id }
    }

    /// The ones to show: not while Claude is at it again, and not once it's gone.
    func shownFinished(_ model: AppModel) -> [FinishedWork] {
        finished.filter { work in model.conversation(work.id).map { !$0.isWorking && $0.sending == nil } ?? false }
    }

    func dismiss(_ key: String) {
        finished.removeAll { $0.id == key }
        drafts[key] = nil
        answerProblem[key] = nil
        if answering == key { answering = finished.first?.id }
    }

    /// You opened it in AgentX. An answer you've begun here isn't thrown away for that.
    func seen(_ c: Conversation) {
        for key in Set([c.id, c.sessionId].compactMap(\.self)) where drafts[key]?.isBlank != false && finished.contains(where: { $0.id == key }) { dismiss(key) }
    }

    /// What's on screen in AgentX, once it has been in front for a second: clicking past it isn't reading.
    func lookedAtAgentX() {
        guard let inFrontSince, inFrontSince.timeIntervalSinceNow < -0.9, let c = model?.conversationOnScreen else { return }
        seen(c)
    }

    private func cameToFront(_ isAgentX: Bool) {
        guard isAgentX else {
            lookedAtAgentX()
            inFrontSince = nil
            return
        }
        inFrontSince = .now
        Task {
            try? await Task.sleep(for: .seconds(1))
            lookedAtAgentX()
        }
    }

    /// For a field that gets the cursor without a click. (A click on one does this by itself.)
    func takeKeyboard() {
        guard phase == .open, let panel, !panel.isKeyWindow else { return }
        panel.makeKey()
    }

    /// The answer is on its way: what you type goes to the app you were in again.
    func doneTyping() {
        panel?.giveKeyboardBack()
        panel?.takesKeyboard = phase == .open
    }

    /// You clicked somewhere else while typing here.
    private func lostKeyboard() {
        guard phase == .open, !isKept, listeningFor == nil, !area.contains(NSEvent.mouseLocation) else { return }
        close()
    }

    /// What you've written so far and what's heard now.
    func heard(_ key: String) -> String {
        [drafts[key] ?? "", listeningFor == key ? VoiceInput.shared.text : ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func toggleListening(for key: String) async {
        if listeningFor == key { return await finishListening() }
        stopListening()
        SpeechOutput.shared.stop()
        answerProblem[key] = nil
        listeningFor = key
        if await !VoiceInput.shared.start(), listeningFor == key {
            listeningFor = nil
            answerProblem[key] = VoiceInput.shared.error
        } else if listeningFor != key {
            VoiceInput.shared.cancel()   // closed while macOS was still asking
        }
    }

    /// The words go into the field, for you to read before they're sent.
    private func finishListening() async {
        guard let key = listeningFor else { return }
        _ = await VoiceInput.shared.stop()
        guard listeningFor == key else { return }
        drafts[key] = heard(key)
        listeningFor = nil
    }

    /// Stops right away and keeps what was heard.
    func stopListening() {
        guard let key = listeningFor else { return }
        drafts[key] = heard(key)
        listeningFor = nil
        VoiceInput.shared.cancel()
    }

    func sendAnswer(to key: String) async {
        await finishListening()
        guard let model, let text = drafts[key], !text.isBlank else { return }
        guard let c = model.conversation(key), AppModel.canAnswer(c) else {
            answerProblem[key] = "This one has to be answered in AgentX."
            return
        }
        answerProblem[key] = nil
        drafts[key] = nil
        doneTyping()
        await model.sessions.send(text, in: c)
        if let problem = c.error {
            answerProblem[key] = problem
            if drafts[key] == nil { drafts[key] = text }
        } else {
            finished.removeAll { $0.id == key }
            if answering == key { answering = finished.first?.id }
        }
    }

    // MARK: Speaking up

    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    /// The apps they run in, looked up while they run: a session that has quit can't say.
    @ObservationIgnored private var hosts: [String: pid_t] = [:]

    /// Claude started, finished or got stuck in another app. Between two steps it can look
    /// idle for a moment, so "finished" waits to see whether it stays that way.
    func externalWorkChanged(from before: [ExternalWork], to now: [ExternalWork]) {
        for work in now {
            checks.removeValue(forKey: work.id)?.cancel()
            if hosts[work.id] == nil { hosts[work.id] = SessionRegistry.hostApp(of: work.session.pid)?.processIdentifier }
            if work.isWaiting, before.first(where: { $0.id == work.id })?.isWaiting != true {
                sayUnlessInFront(IslandNotice(kind: .needsYou, title: work.title, detail: "Needs you in \(work.session.appName)", external: work), work)
            }
        }
        for work in before where !now.contains(where: { $0.id == work.id }) {
            checks[work.id] = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                checks[work.id] = nil
                sayUnlessInFront(IslandNotice(kind: .done, title: work.title, detail: "Finished in \(work.session.appName)", external: work), work)
            }
        }
    }

    /// You can see it yourself while you're in that app.
    private func sayUnlessInFront(_ notice: IslandNotice, _ work: ExternalWork) {
        let host = hosts.removeValue(forKey: work.id) ?? SessionRegistry.hostApp(of: work.session.pid)?.processIdentifier
        guard host == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier != host else { return }
        say(notice)
    }

    static func spot(for notice: IslandNotice, phase: Phase, page: IslandPage, isKept: Bool) -> Spot {
        guard phase == .open else { return .island }
        // Its own page says it already. And one that's only open while you point at it closes in a moment.
        return isKept && page != (notice.meeting == nil ? .claude : .calendar) ? .line : .nowhere
    }

    func say(_ notice: IslandNotice) {
        guard settings.isOn, notice.meeting != nil || settings.speaksUp && settings.shownPages.contains(.claude), panel != nil else { return }
        let seconds: Double = notice.kind == .meeting ? 12 : notice.kind == .needsYou ? 6 : 4
        switch Self.spot(for: notice, phase: phase, page: page, isKept: isKept) {
        case .nowhere: return
        case .line:
            withAnimation(Motion.arrive) { line = notice }
            noticeEnds?.cancel()
            noticeEnds = Task {
                try? await Task.sleep(for: .seconds(seconds * 2))   // it's small, and you're busy elsewhere
                if !Task.isCancelled, line == notice { withAnimation(Motion.settle) { line = nil } }
            }
            return
        case .island: phase = .notice(notice)
        }
        noticeEnds?.cancel()
        noticeEnds = Task {
            try? await Task.sleep(for: .seconds(seconds))
            // Not under your pointer, on the way to its button.
            while !Task.isCancelled, isPointerInside, phase == .notice(notice) { try? await Task.sleep(for: .seconds(0.5)) }
            if !Task.isCancelled, phase == .notice(notice) { phase = .closed }
        }
    }

    /// A click on what it said: go there.
    func follow(_ notice: IslandNotice) {
        noticeEnds?.cancel()
        // What can be answered or joined here opens here.
        if notice.meeting != nil || notice.conversation.map({ key in finished.contains { $0.id == key } }) == true { open(page(for: notice)); return }
        if phase == .open { close() } else { phase = .closed }
        if let work = notice.external { model?.openExternal(work); return }
        if let key = notice.conversation { model?.openSession(key) }
        model?.showMainWindow()
    }

    /// Leave the island and show something in AgentX.
    func leave(_ action: (AppModel) -> Void) {
        guard let model else { return }
        close()
        action(model)
        model.showMainWindow()
    }
}

/// What you type stays in the app you're in, until you click into a field here (that's `becomesKeyOnlyIfNeeded`).
/// AgentX itself stays in the background then too.
private final class IslandPanel: NSPanel {
    var takesKeyboard = false
    var lostKeyboard: () -> Void = {}
    var cancelled: () -> Void = {}
    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { cancelled() }

    override func resignKey() {
        super.resignKey()
        lostKeyboard()
    }

    /// Back to the window you came from: macOS picks that one when this one goes, so it goes for a moment.
    func giveKeyboardBack() {
        takesKeyboard = false
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }
}

/// Its buttons work with the first click, though another app is in front.
private final class IslandHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Only its text fields take the keyboard, not its buttons.
    override var needsPanelToBecomeKey: Bool { false }
}

extension AppModel {
    /// All of Claude's work at once: sessions, chats and automations here, and Claude Code in other apps.
    var claudeStatus: BubbleStatus {
        let conversations = sessions.liveOrStarting, elsewhere = sessions.externalWork
        return .conversations(waiting: waitingForYou, working: conversations.count { $0.isWorking || $0.sending != nil } + elsewhere.count { !$0.isWaiting },
                              tasks: tasks.active)
    }

    var waitingForYou: Int { sessions.approvals.count + sessions.externalWork.count(where: \.isWaiting) }

    /// Bring up the app a session runs in, or the session here when that app can't be found.
    func openExternal(_ work: ExternalWork) {
        if let app = SessionRegistry.hostApp(of: work.session.pid), app != .current, let url = app.bundleURL {
            // Not activate(): macOS ignores that from an app that isn't in front itself.
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else {
            openSession(work.id)
            showMainWindow()
        }
    }
}
