import AppKit
import ApplicationServices
import Synchronization

/// Finding something on screen by its label (Accessibility), or by a spot in
/// the last picture AgentX took (Look at Window or screen_look).
enum ScreenTargets {
    struct Match: Equatable, Sendable {
        var label: String
        var role: String
        /// Global, origin at the top-left of the main screen.
        var frame: CGRect
    }

    /// Roles worth pointing at, ahead of plain text.
    static let actionable: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem", "AXMenuItem", "AXCheckBox", "AXRadioButton",
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXLink", "AXTab", "AXTabButton", "AXSlider",
        "AXDisclosureTriangle", "AXRow", "AXCell", "AXImage", "AXToolbarButton", "AXSegmentedControl",
    ]

    /// How well `label` matches `query`: 3 exact, 2 starts with, 1 contains, 0 no match (case and accents ignored).
    static func score(_ label: String, _ query: String) -> Int {
        let l = label.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
        let q = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty, !q.isEmpty else { return 0 }
        if l == q || l.trimmingCharacters(in: CharacterSet(charactersIn: "….:")) == q { return 3 }
        if l.hasPrefix(q) { return 2 }
        return l.contains(q) ? 1 : 0
    }

    /// The best match for `query` in the app's focused window and menu bar,
    /// plus some labels that are there (so Claude can try again with one).
    static func find(_ query: String, pid: pid_t) -> (best: Match?, seen: [String]) {
        let app = AXUIElementCreateApplication(pid)
        // Short waits: a busy app shouldn't hold the search up (each element asks several things).
        AXUIElementSetMessagingTimeout(app, 0.2)
        switchOnTree(app, pid: pid)
        var roots: [AXUIElement] = []
        func add(_ element: AXUIElement?) {
            guard let element, !roots.contains(where: { CFEqual($0, element) }) else { return }
            roots.append(element)
        }
        // AgentX itself: its main window, not the launcher (which has the keyboard).
        if pid != ProcessInfo.processInfo.processIdentifier { add(value(app, kAXFocusedWindowAttribute)) }
        add(value(app, kAXMainWindowAttribute))
        add(value(app, kAXMenuBarAttribute))

        var best: (match: Match, score: Int)?
        var seen: [String] = []
        var queue = roots.map { ($0, 0) }
        var visited = 0
        let deadline = Date().addingTimeInterval(1.0)
        while !queue.isEmpty, visited < 4_000, Date() < deadline {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let role: String = value(element, kAXRoleAttribute) ?? ""
            if let label = label(of: element, role: role), let frame = frame(of: element), frame.width > 1, frame.height > 1 {
                if actionable.contains(role), seen.count < 40, !seen.contains(label) { seen.append(label) }
                let s = score(label, query)
                if s > 0 {
                    let total = s * 10 + (actionable.contains(role) ? 5 : 0)
                    if total > (best?.score ?? 0) { best = (Match(label: label, role: role, frame: frame), total) }
                    if total >= 35 { break }   // exact and clickable: that's it
                }
            }
            // Menus that aren't open have no place on screen: don't descend into them.
            if depth < 30, role != "AXMenu", let children: [AXUIElement] = value(element, kAXChildrenAttribute) {
                queue += children.map { ($0, depth + 1) }
            }
        }
        return (best?.match, seen)
    }

    /// The labelled controls in the app's front window that are on screen (buttons, links,
    /// fields, tabs…), so "how do I…" can pick one. Not rows of lists, and not the menu bar
    /// (see `menuCommands`).
    static func controls(pid: pid_t, limit: Int = 80) -> [Match] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        switchOnTree(app, pid: pid)
        let mine = pid == ProcessInfo.processInfo.processIdentifier
        guard let window = frontWindow(of: app, skipFocused: mine) else { return [] }
        let bounds = frame(of: window)
        let skipped: Set<String> = ["AXRow", "AXCell", "AXMenuBarItem", "AXMenuItem"]
        let titleBar: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
        var out: [Match] = [], labels = Set<String>()
        var queue = [(window, 0)], next = 0
        let deadline = Date().addingTimeInterval(1.5)
        while next < queue.count, next < 6_000, Date() < deadline, out.count < limit {
            let (element, depth) = queue[next]
            next += 1
            guard let node = node(element) else { continue }
            // Scrolled out of view (earlier messages, the rest of a long page): nothing in it is on screen.
            if let f = node.frame, f.width > 0, f.height > 0, let bounds, !bounds.intersects(f) { continue }
            if actionable.contains(node.role), !skipped.contains(node.role), !titleBar.contains(node.subrole ?? ""),
               let label = label(of: node, element: element), label.count <= (isTab(node.role) ? 100 : 60),
               let f = node.frame, f.width > 1, f.height > 1,
               labels.insert(label.lowercased()).inserted {
                out.append(Match(label: label, role: node.role, frame: f))
            }
            if depth < 40, node.role != "AXMenu", node.role != "AXStaticText" {
                queue += node.children.map { ($0, depth + 1) }
            }
        }
        return out
    }

    /// The control in the app's front window with this label at (about) this place, found by
    /// walking the window (so it's found even with other windows on top of it).
    static func control(_ wanted: String, at place: CGRect, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let window = frontWindow(of: app) else { return nil }
        var queue = [(window, 0)], next = 0
        let deadline = Date().addingTimeInterval(1.5)
        while next < queue.count, next < 6_000, Date() < deadline {
            let (element, depth) = queue[next]
            next += 1
            guard let node = node(element) else { continue }
            if let f = node.frame, f.width > 0, f.height > 0 {
                // Not where the control was: neither it nor anything in it.
                if !f.insetBy(dx: -8, dy: -8).contains(CGPoint(x: place.midX, y: place.midY)) { continue }
                if abs(f.midX - place.midX) < 8, abs(f.midY - place.midY) < 8, label(of: node, element: element) == wanted { return element }
            }
            if depth < 40, node.role != "AXMenu", node.role != "AXStaticText" {
                queue += node.children.map { ($0, depth + 1) }
            }
        }
        return nil
    }

    /// The window to look in: the focused one, else the main one, else the first ordinary
    /// one (an app in the background may report neither, Electron apps especially).
    static func frontWindow(of app: AXUIElement, skipFocused: Bool = false) -> AXUIElement? {
        if !skipFocused, let window: AXUIElement = value(app, kAXFocusedWindowAttribute) { return window }
        if let window: AXUIElement = value(app, kAXMainWindowAttribute) { return window }
        let windows: [AXUIElement] = value(app, kAXWindowsAttribute) ?? []
        return windows.first { (value($0, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole } ?? windows.first
    }

    /// Electron apps (the Claude app, Slack, VS Code…) build their accessibility tree only
    /// when asked, and the first time it takes a moment: ask, and wait once per app.
    static func switchOnTree(_ app: AXUIElement, pid: pid_t) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard isElectron(pid), treesSwitchedOn.withLock({ $0.insert(pid).inserted }) else { return }
        Thread.sleep(forTimeInterval: 0.5)
    }

    private static let treesSwitchedOn = Mutex<Set<pid_t>>([])

    static func isElectron(_ pid: pid_t) -> Bool {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
    }

    /// A browser tab (Chrome and Safari tabs are radio buttons to Accessibility).
    static func isTab(_ role: String) -> Bool { role == "AXRadioButton" || role == "AXTab" || role == "AXTabButton" }

    /// A tab's page title without what the browser adds about the tab's state ("… - YouTube
    /// - Inactive tab - 330 MB freed up" → "… - YouTube"), which made long names too long to list.
    static func tabTitle(_ name: String) -> String {
        let states = #"\s+-\s+(Inactive tab|Memory usage|Audio playing|Audio muted|Network error|Crashed|Pinned|Recording|Camera in use|Microphone in use|Sharing your screen|Sharing screen|Picture in picture|Bluetooth device connected|Connected to)\b.*$"#
        guard let cut = name.range(of: states, options: [.regularExpression, .caseInsensitive]) else { return name }
        let title = String(name[..<cut.lowerBound]).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? name : title
    }

    /// What a walk needs to know about an element.
    struct Node {
        var role: String
        var subrole: String?
        var title: String?
        var description: String?
        var help: String?
        var frame: CGRect?
        var children: [AXUIElement]
    }

    private static let nodeAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                         kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]

    /// An element's role, labels, place and children in one round trip: in Electron and
    /// Chromium apps each question goes to another process, so asking one by one is slow.
    static func node(_ element: AXUIElement) -> Node? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, nodeAttributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
              let values = raw as [AnyObject]?, values.count == 8 else { return nil }
        func text(_ i: Int) -> String? { (values[i] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func axValue(_ i: Int, _ type: AXValueType) -> AXValue? {
            guard CFGetTypeID(values[i]) == AXValueGetTypeID() else { return nil }
            let v = unsafeBitCast(values[i], to: AXValue.self)
            return AXValueGetType(v) == type ? v : nil
        }
        var place: CGRect?
        if let p = axValue(5, .cgPoint), let s = axValue(6, .cgSize) {
            var point = CGPoint.zero, size = CGSize.zero
            if AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &size) { place = CGRect(origin: point, size: size) }
        }
        let children = CFGetTypeID(values[7]) == CFArrayGetTypeID() ? (values[7] as? [AXUIElement] ?? []) : []
        return Node(role: text(0) ?? "", subrole: text(1), title: text(2), description: text(3), help: text(4), frame: place, children: children)
    }

    /// The same label as `label(of:role:)`, asking only for what the node doesn't have.
    static func label(of node: Node, element: AXUIElement) -> String? {
        let typed = ["AXSecureTextField", "AXTextField", "AXTextArea"].contains(node.role)
        for text in [node.title, node.description] {
            if let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty, trimmed.count <= 120 {
                return isTab(node.role) ? tabTitle(trimmed) : trimmed
            }
        }
        if let text: String = value(element, typed ? "AXPlaceholderValue" : kAXValueAttribute) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.count <= 120 { return trimmed }
        }
        if let trimmed = node.help?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty, trimmed.count <= 120 { return trimmed }
        return nil
    }

    /// The commands in the app's menus, as paths ("File", "Export as PDF…"; one level of
    /// submenus: "Format", "Font", "Show Fonts"), each with where its menu is in the menu
    /// bar: a closed menu has no place on screen, so the pointer starts at the menu.
    /// Not the Apple menu. Greyed-out commands too: an app in the background often shows
    /// them greyed out until its menu opens.
    static func menuCommands(pid: pid_t, perMenu: Int = 30, limit: Int = 150) -> [(path: [String], frame: CGRect)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar: AXUIElement = value(app, kAXMenuBarAttribute),
              let menus: [AXUIElement] = value(bar, kAXChildrenAttribute) else { return [] }
        var out: [(path: [String], frame: CGRect)] = []
        let deadline = Date().addingTimeInterval(1.0)
        for item in menus.dropFirst() {
            guard let title: String = value(item, kAXTitleAttribute), !title.isEmpty, let place = frame(of: item) else { continue }
            var taken = 0
            for (command, name) in menuItems(of: item) {
                guard out.count < limit, Date() < deadline else { return out }
                guard taken < perMenu else { break }
                // A submenu: its commands instead of its name.
                let inner = menuItems(of: command).prefix(12)
                if inner.isEmpty {
                    out.append(([title, name], place)); taken += 1
                } else {
                    for (_, sub) in inner where taken < perMenu { out.append(([title, name, sub], place)); taken += 1 }
                }
            }
        }
        return out
    }

    /// The titled items of a menu bar item's (or a submenu item's) menu.
    private static func menuItems(of element: AXUIElement) -> [(AXUIElement, String)] {
        guard let menu = (value(element, kAXChildrenAttribute) as [AXUIElement]?)?.first,
              (value(menu, kAXRoleAttribute) as String?) == "AXMenu",
              let items: [AXUIElement] = value(menu, kAXChildrenAttribute) else { return [] }
        return items.compactMap { item in
            guard let name: String = value(item, kAXTitleAttribute), !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  !name.hasPrefix("<<") else { return nil }
            return (item, name)
        }
    }

    /// The elements along a menu path: the menu bar item, then each command in it.
    /// Fewer than the path when a title isn't there.
    static func menuPath(_ path: [String], pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar: AXUIElement = value(app, kAXMenuBarAttribute),
              let menus: [AXUIElement] = value(bar, kAXChildrenAttribute), let first = path.first,
              let top = menus.dropFirst().first(where: { (value($0, kAXTitleAttribute) as String?) == first }) else { return [] }
        var out = [top]
        for name in path.dropFirst() {
            guard let next = menuItems(of: out[out.count - 1]).first(where: { $0.1 == name })?.0 else { break }
            out.append(next)
        }
        return out
    }

    /// Where each step of a menu path is on screen while its menu is open: the menu bar
    /// item always, then each command whose menu is showing (nil once one isn't).
    static func openMenuFrames(_ path: [String], pid: pid_t) -> [CGRect] {
        var out: [CGRect] = []
        for element in menuPath(path, pid: pid) {
            guard let f = frame(of: element), f.width > 1, f.height > 1, f.minX > -10_000 else { break }
            out.append(f)
        }
        return out
    }

    /// The text that names an element. Never a secure field's value.
    static func label(of element: AXUIElement, role: String) -> String? {
        let keys = role == "AXSecureTextField" || role == "AXTextField" || role == "AXTextArea"
            ? [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute]
            : [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
        for key in keys {
            if let text: String = value(element, key) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.count <= 120 { return isTab(role) ? tabTitle(trimmed) : trimmed }
            }
        }
        return nil
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let position: AXValue = value(element, kAXPositionAttribute),
              let size: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(size, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw else { return nil }
        if T.self == AXUIElement.self, CFGetTypeID(raw) == AXUIElementGetTypeID() { return (raw as! AXUIElement) as? T }
        if T.self == AXValue.self, CFGetTypeID(raw) == AXValueGetTypeID() { return (raw as! AXValue) as? T }
        return raw as? T
    }

    /// A spot in the last picture (in its pixels) → a small rectangle on screen.
    static func spot(x: Double, y: Double, in look: ScreenGrabber.LastLook) -> CGRect? {
        guard x >= 0, y >= 0, x <= look.imageSize.width, y <= look.imageSize.height, look.imageSize.width > 0 else { return nil }
        let sx = look.windowFrame.width / look.imageSize.width, sy = look.windowFrame.height / look.imageSize.height
        let center = CGPoint(x: look.windowFrame.minX + x * sx, y: look.windowFrame.minY + y * sy)
        return CGRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36)
    }
}
