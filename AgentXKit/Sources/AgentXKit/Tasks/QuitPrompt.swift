import AppKit

/// Who asked AgentX to quit, which decides whether to ask about running tasks.
enum QuitKind: Equatable {
    /// ⌘Q, the menu bar's Quit, or the Dock's Quit: ask.
    case user
    /// Logging out, restarting or shutting down: no time to ask. Tasks carry on next time.
    case system
    /// Another program asked (the installer): don't hold it up. Tasks carry on next time.
    case script

    /// The quit reasons macOS sends when you log out, restart or shut down.
    static let systemReasons: Set<OSType> = [
        OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog),
        OSType(kAERestart), OSType(kAEShowShutdownDialog), OSType(kAEShutDown),
    ]

    /// - Parameters:
    ///   - hasEvent: whether the quit came as an Apple event (⌘Q and NSApp.terminate don't).
    ///   - reason: the event's quit reason, if any.
    ///   - senderPID: the process that sent the event, if known.
    ///   - sender: its bundle id (command-line tools like osascript have none).
    static func from(hasEvent: Bool, reason: OSType?, senderPID: pid_t?, sender: String?) -> QuitKind {
        guard hasEvent else { return .user }
        if let reason, systemReasons.contains(reason) { return .system }
        guard let senderPID, senderPID != getpid(), sender != "com.apple.dock" else { return .user }
        return .script
    }

    /// The quit under way.
    @MainActor static var current: QuitKind {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication) else {
            return .user
        }
        let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let sender = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        return from(hasEvent: true, reason: reason, senderPID: pid, sender: sender)
    }
}

/// The question ⌘Q asks while a long task works.
enum QuitPrompt {
    enum Choice { case background, whenDone, quit, cancel }

    @MainActor static func ask(tasks: Int) -> Choice {
        let alert = NSAlert()
        alert.messageText = tasks == 1 ? "A long task is still working" : "\(tasks) long tasks are still working"
        alert.informativeText = "Keep running in the background and AgentX stays in the menu bar while Claude works. If you quit, Claude carries on from where it got to the next time you open AgentX."
        alert.addButton(withTitle: "Keep Running in Background")
        alert.addButton(withTitle: tasks == 1 ? "Quit When It's Done" : "Quit When They're Done")
        alert.addButton(withTitle: "Pause and Quit")
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .background
        case .alertSecondButtonReturn: return .whenDone
        case .alertThirdButtonReturn: return .quit
        default: return .cancel
        }
    }
}
