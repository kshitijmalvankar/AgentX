import AppKit
import Observation
import SwiftTerm
import SwiftUI

/// One terminal running one program (usually the real `claude` CLI). It lives
/// in `TerminalStore`, not in a view, so it keeps running when you switch tabs
/// or sessions: important for phone sync, which needs the process alive.
@MainActor
@Observable
public final class TerminalSession: Identifiable {
    public let id: String
    public let remoteControl: Bool
    /// nil while running; set (possibly to nil inside) when the program exits.
    public private(set) var exitCode: Int32??
    public var isRunning: Bool { exitCode == nil }

    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private var delegate: Delegate?
    @ObservationIgnored private var gate: ClipboardGate?

    init(id: String, executable: String, arguments: [String], directory: String, environment: [String: String], remoteControl: Bool) {
        self.id = id
        self.remoteControl = remoteControl
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.nativeBackgroundColor = NSColor.textBackgroundColor
        view.nativeForegroundColor = NSColor.textColor
        let delegate = Delegate { [weak self] code in self?.exitCode = .some(code) }
        self.delegate = delegate
        view.processDelegate = delegate
        let gate = ClipboardGate(view)
        self.gate = gate
        view.terminalDelegate = gate
        view.startProcess(
            executable: executable,
            args: arguments,
            environment: environment.map { "\($0.key)=\($0.value)" },
            execName: nil,
            currentDirectory: directory
        )
    }

    /// The program is waiting for a yes or no from you.
    var isAsking: Bool {
        guard isRunning else { return false }
        let text = String(decoding: view.getBufferAsData(), as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(12).lowercased().contains(#/[\[(]y/n[\])]/#)
    }

    func terminate() {
        if isRunning { view.terminate() }
    }

    private final class Delegate: NSObject, LocalProcessTerminalViewDelegate {
        let onExit: @MainActor (Int32?) -> Void
        init(onExit: @escaping @MainActor (Int32?) -> Void) { self.onExit = onExit }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
        func processTerminated(source: SwiftTerm.TerminalView, exitCode: Int32?) {
            let onExit = self.onExit
            Task { @MainActor in onExit(exitCode) }
        }
    }
}

/// Stands between a terminal and what its output asks for. SwiftTerm answers a request for
/// the clipboard (OSC 52) by typing it into the program, and any text the program shows can
/// make that request, so it never gets an answer. Copying to the clipboard still works
/// (Claude Code does that), and so does your own ⌘V. Everything else goes on to the view.
@MainActor
private final class ClipboardGate: TerminalViewDelegate {
    private weak var view: LocalProcessTerminalView?
    init(_ view: LocalProcessTerminalView) { self.view = view }

    func clipboardRead(source: SwiftTerm.TerminalView) -> Data? { nil }

    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) { view?.clipboardCopy(source: source, content: content) }
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { view?.send(source: source, data: data) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) { view?.sizeChanged(source: source, newCols: newCols, newRows: newRows) }
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) { view?.setTerminalTitle(source: source, title: title) }
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) { view?.hostCurrentDirectoryUpdate(source: source, directory: directory) }
    func scrolled(source: SwiftTerm.TerminalView, position: Double) { view?.scrolled(source: source, position: position) }
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) { view?.rangeChanged(source: source, startY: startY, endY: endY) }
    func bell(source: SwiftTerm.TerminalView) { view?.bell(source: source) }
    func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) { view?.iTermContent(source: source, content: content) }

    /// SwiftTerm checks the link: it blocks unsafe files and asks before another app's link.
    func requestOpenLink(source: SwiftTerm.TerminalView, request: TerminalLinkRequest) { request.openDefault() }
    /// Only called when the one above isn't there.
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {}
}

/// All terminals AgentX is running, keyed by conversation id (or "login").
@MainActor
@Observable
public final class TerminalStore {
    public private(set) var sessions: [String: TerminalSession] = [:]

    public init() {}

    public func session(for id: String) -> TerminalSession? { sessions[id] }

    /// Running terminals that have phone sync (Remote Control) on.
    public var remoteControlled: [TerminalSession] {
        sessions.values.filter { $0.remoteControl && $0.isRunning }.sorted { $0.id < $1.id }
    }

    @discardableResult
    public func start(id: String, executable: String, arguments: [String], directory: String,
                      environment: [String: String], remoteControl: Bool = false) -> TerminalSession {
        sessions[id]?.terminate()
        let session = TerminalSession(id: id, executable: executable, arguments: arguments, directory: directory,
                                      environment: environment, remoteControl: remoteControl)
        sessions[id] = session
        return session
    }

    public func stop(_ id: String) {
        sessions[id]?.terminate()
        sessions[id] = nil
    }

    public func stopAll() {
        sessions.values.forEach { $0.terminate() }
        sessions.removeAll()
    }
}

/// Shows a `TerminalSession`'s terminal. Removing this view doesn't stop the program.
struct TerminalView: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = session.view
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
}
