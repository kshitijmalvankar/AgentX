import AppKit
import ApplicationServices

/// Doing a step for you, when you ask the guide to ("Do it for me"): pressing a button,
/// choosing a menu command, or clicking words in a web page. Each step is shown with the
/// pointer first. Steps that send, delete, pay, submit, sign in or grant something wait
/// for you, and some apps are never acted in at all.
enum ScreenActions {
    /// Apps AgentX never acts in: its own windows (they hold approvals), macOS's permission
    /// and password prompts, System Settings, and where passwords are kept.
    static let neverActIn: Set<String> = [
        "com.apple.systempreferences", "com.apple.Settings", "com.apple.SecurityAgent", "com.apple.UserNotificationCenter",
        "com.apple.coreautha", "com.apple.LocalAuthentication.UIAgent", "com.apple.Passwords", "com.apple.keychainaccess",
        "com.apple.accessibility.universalAccessAuthWarn", "com.apple.CoreServicesUIAgent", "com.apple.TCC",
        "com.apple.loginwindow", "com.apple.ScreenSharing", "com.apple.installer",
    ]

    /// Whether AgentX may act in `app` at all (it can still point there).
    static func mayAct(in app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        let id = app.bundleIdentifier ?? ""
        return !id.isEmpty && !neverActIn.contains(id) && !id.hasPrefix("dev.agentx.")
    }

    /// Words on a step that mean it sends, deletes, pays, submits, signs in, grants or can't
    /// be undone: the guide stops there and lets you decide.
    static let riskyWords: [String] = [
        "send", "delete", "remove", "erase", "trash", "bin", "empty", "destroy", "discard", "don't save", "do not save",
        "replace", "overwrite", "revert", "reset", "restore", "format", "buy", "purchase", "pay", "payment", "checkout",
        "check out", "order", "subscribe", "donate", "transfer", "withdraw", "submit", "confirm", "post", "publish",
        "share", "reply", "forward", "invite", "call", "sign in", "log in", "login", "sign out", "log out", "sign up",
        "register", "allow", "grant", "approve", "authorize", "authorise", "accept", "agree", "install", "uninstall",
        "unlock", "password", "quit", "shut down", "restart",
    ]

    /// Whether a step's own words (a menu command's, not its menu's) are risky.
    static func isRisky(_ item: ShowHow.Item) -> Bool {
        item.role == "AXSecureTextField" || isRisky(words: item.words)
    }

    static func isRisky(words: String) -> Bool {
        let text = " " + NameMatch.fold(words).replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[^a-z0-9' ]+"#, with: " ", options: .regularExpression) + " "
        return riskyWords.contains { text.contains(" \($0) ") }
    }

    /// Do the step in `app`: choose the menu command, press the control, or click the words.
    /// Brings the app forward first, so its menus and buttons act on its front window. A
    /// risky step only when you've `approved` it (Do this step); never a password field.
    @MainActor
    static func perform(_ item: ShowHow.Item, in app: NSRunningApplication, approved: Bool = false) async throws {
        guard mayAct(in: app) else { throw ToolError("AgentX doesn't act in \(app.localizedName ?? "that app").") }
        guard item.role != "AXSecureTextField" else { throw ToolError("That's a password field: it's yours to fill in.") }
        guard approved || !isRisky(item) else { throw ToolError("“\(item.leaf)” is yours to click.") }
        if !app.isActive {
            bringForward(app)
            try? await Task.sleep(for: .milliseconds(300))
        }
        let pid = app.processIdentifier
        switch item.kind {
        case .menuCommand(let path):
            try await Task.detached(priority: .userInitiated) { try chooseMenu(path, pid: pid) }.value
        case .control:
            let pressed = await Task.detached(priority: .userInitiated) { press(at: item.frame, label: item.label, pid: pid) }.value
            if !pressed { try click(at: item.frame, pid: pid) }
        case .words:
            try click(at: item.frame, pid: pid)
        }
    }

    /// Bring `app` to the front. macOS only lets an app hand the front to another, so
    /// AgentX yields it (it has it while the launcher or the guide's bar is in use).
    @MainActor
    static func bringForward(_ app: NSRunningApplication) {
        guard !app.isActive else { return }
        NSApplication.shared.yieldActivation(to: app)
        app.activate()
    }

    /// Choose a menu command through Accessibility, without opening the menu.
    nonisolated static func chooseMenu(_ path: [String], pid: pid_t) throws {
        let elements = ScreenTargets.menuPath(path, pid: pid)
        guard elements.count == path.count, path.count > 1, let leaf = elements.last else {
            throw ToolError("Couldn't find \(path.joined(separator: " › ")) in the menus.")
        }
        if (ScreenTargets.value(leaf, kAXEnabledAttribute) as Bool?) == false {
            throw ToolError("\(path.joined(separator: " › ")) is greyed out right now.")
        }
        guard AXUIElementPerformAction(leaf, kAXPressAction as CFString) == .success else {
            throw ToolError("Couldn't choose \(path.joined(separator: " › ")).")
        }
    }

    /// Press the control at `frame` whose label is `label`, through Accessibility. False when
    /// there's no such control there that can be pressed (then it's clicked instead).
    nonisolated static func press(at frame: CGRect, label: String, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var hit: AXUIElement?
        if let found = ScreenTargets.control(label, at: frame, pid: pid) {
            hit = found
        } else if AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY), &hit) != .success {
            return false
        }
        guard var element = hit else { return false }
        for _ in 0..<5 {
            let role: String = ScreenTargets.value(element, kAXRoleAttribute) ?? ""
            if role == "AXSecureTextField" { return false }
            var actions: CFArray?
            if let name = ScreenTargets.label(of: element, role: role), ScreenTargets.score(name, label) >= 2,
               AXUIElementCopyActionNames(element, &actions) == .success,
               (actions as? [String] ?? []).contains(kAXPressAction as String) {
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
            guard let parent: AXUIElement = ScreenTargets.value(element, kAXParentAttribute) else { return false }
            element = parent
        }
        return false
    }

    /// Click the middle of `frame` with the mouse, if what's there belongs to the app.
    nonisolated static func click(at frame: CGRect, pid: pid_t) throws {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var hit: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else {
            throw ToolError("Something else is in the way of that spot.")
        }
        if (ScreenTargets.value(hit, kAXRoleAttribute) as String?) == "AXSecureTextField" {
            throw ToolError("That's a password field: it's yours to fill in.")
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }
}
