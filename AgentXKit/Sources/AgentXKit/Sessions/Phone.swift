import AppKit
import Observation
import SwiftUI

/// Which chats the Claude app on your phone can show and continue (Claude Code's Remote Control).
enum PhoneSync: String, CaseIterable, Identifiable {
    case picked, sessions, everything

    static let key = "phoneSync"
    static func current(_ defaults: UserDefaults = .standard) -> PhoneSync {
        defaults.string(forKey: key).flatMap(PhoneSync.init) ?? .picked
    }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .picked: "Only the ones I turn on"
        case .sessions: "All sessions"
        case .everything: "All sessions and chats on this Mac"
        }
    }

    /// Whether `c` belongs on your phone. What you chose for a chat itself comes first.
    @MainActor func wants(_ c: Conversation) -> Bool {
        guard c.engine == .claude, c.automationRunID == nil else { return false }
        return c.wantsPhone ?? (self == .everything || (self == .sessions && c.kind == .coding))
    }
}

/// How a chat's connection to your phone is doing.
enum PhoneState: Equatable {
    case off, connecting, on
    /// Dropped, with what Claude Code said about it.
    case lost(String?)
}

/// Folders where you can start new sessions from your phone. Claude Code waits in each of them
/// (`claude remote-control`) as long as AgentX is open. Its first questions are yours to answer.
@MainActor
@Observable
final class PhoneFolders {
    static let key = "phoneFolders"
    private(set) var folders: [String]
    /// The one whose terminal is showing.
    var showing: String?

    @ObservationIgnored private let terminals: TerminalStore
    @ObservationIgnored private let defaults: UserDefaults
    /// The claude CLI and its environment, or nil when it isn't there.
    @ObservationIgnored var program: () -> (path: String, environment: [String: String])? = { nil }
    @ObservationIgnored private var started: [String: Date] = [:]
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(terminals: TerminalStore, defaults: UserDefaults = .standard) {
        self.terminals = terminals
        self.defaults = defaults
        folders = defaults.stringArray(forKey: Self.key) ?? []
    }

    static func id(_ folder: String) -> String { "phone:" + folder }
    static func arguments(for folder: String, mode: PermissionModeOption) -> [String] {
        ["remote-control", "--name", (folder as NSString).lastPathComponent, "--spawn", "same-dir", "--no-create-session-in-dir", "--permission-mode", mode.rawValue]
    }

    func terminal(for folder: String) -> TerminalSession? { terminals.session(for: Self.id(folder)) }
    func isRunning(_ folder: String) -> Bool { terminal(for: folder)?.isRunning == true }

    func add(_ folder: String) {
        guard !folders.contains(folder) else { showing = folder; return }
        folders.append(folder)
        save()
        start(folder)
        showing = folder   // it may have something to ask
    }

    func remove(_ folder: String) {
        terminals.stop(Self.id(folder))
        folders.removeAll { $0 == folder }
        save()
    }

    func start(_ folder: String) {
        guard let program = program(), FileManager.default.fileExists(atPath: folder) else { return }
        started[folder] = Date()
        terminals.start(id: Self.id(folder), executable: program.path, arguments: Self.arguments(for: folder, mode: .start(defaults)),
                        directory: folder, environment: program.environment, remoteControl: true)
    }

    /// When AgentX opens. One that stops after it had been running (the network was gone for long, say) is started again.
    func startAll() {
        for folder in folders where !isRunning(folder) { start(folder) }
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.restartStopped()
            }
        }
    }

    func restartStopped(now: Date = Date()) {
        for folder in folders where !isRunning(folder) {
            guard let began = started[folder], now.timeIntervalSince(began) > 300 else { continue }
            start(folder)
        }
    }

    /// Stop Everything: they wait again when you start them, or when AgentX opens next.
    func stopAll() {
        watch?.cancel()
        started = [:]
        for folder in folders { terminals.stop(Self.id(folder)) }
    }

    private func save() { defaults.set(folders, forKey: Self.key) }
}

// MARK: - Views

/// Puts a chat on your phone, or shows how it's doing there.
struct PhoneButton: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var isShowing = false

    var body: some View {
        let phone = conversation.phone
        Button {
            if phone == .off { Task { await model.sessions.setPhone(true, for: conversation) } } else { isShowing = true }
        } label: {
            Image(systemName: phone == .off ? "iphone" : "iphone.radiowaves.left.and.right")
                .foregroundStyle(phone == .on ? AnyShapeStyle(.green) : phone == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .symbolEffect(.pulse, isActive: phone == .connecting)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(phone == .off ? "Continue on phone" : "On your phone")
        .help(phone == .off ? "Continue this chat from the Claude app on your phone" : "On your phone")
        .disabled(phone == .off && conversation.claudeId == nil && !conversation.isLive)
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let url = conversation.phoneURL { Link("Open in Browser", destination: url) }
                    Spacer()
                    if case .lost = phone {
                        Button("Reconnect") { run { await model.sessions.reconnectPhone(conversation) } }.primaryButton()
                    }
                    Button("Turn Off") { run { await model.sessions.setPhone(false, for: conversation) } }.secondaryButton()
                }
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 300)
        }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        isShowing = false
        Task { await work() }
    }

    private var title: String {
        switch conversation.phone {
        case .off: "Not on your phone"
        case .connecting: "Connecting…"
        case .on: "On your phone"
        case .lost: "Connection lost"
        }
    }

    private var detail: String {
        if case .lost(let why) = conversation.phone { return why ?? "Claude Code lost the connection. It works on here as before." }
        return "Open the Claude app, then Code. You can read along, send messages and answer approvals, while Claude keeps working on this Mac."
    }
}

struct PhoneSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PhoneSync.key) private var sync: PhoneSync = .picked
    /// Folders whose program waits for your answer.
    @State private var asking: Set<String> = []

    var body: some View {
        @Bindable var phone = model.phone
        Form {
            Section("Your chats") {
                Picker("Show on your phone", selection: $sync) {
                    ForEach(PhoneSync.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: sync) { Task { await model.sessions.applyPhoneSync() } }
                note("In the Claude app, open Code. You can read along, send messages and answer approvals there, while Claude keeps working on this Mac. A chat appears once you've used it here, and the \(SessionStore.phoneLimit) you used last stay reachable while AgentX is open.")
                note("While a chat is on your phone, Anthropic also keeps a copy of it, so your devices show the same.")
            }
            Section("Start new sessions from your phone") {
                ForEach(phone.folders, id: \.self) { folder in
                    LabeledContent {
                        HStack {
                            if phone.isRunning(folder) {
                                Button(asking.contains(folder) ? "Answer…" : "Show") { phone.showing = folder }
                            } else {
                                Button("Start") { phone.start(folder); phone.showing = folder }
                            }
                            Button("Remove", systemImage: "minus.circle", role: .destructive) { phone.remove(folder) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        .controlSize(.small)
                    } label: {
                        Text((folder as NSString).lastPathComponent)
                        Text(!phone.isRunning(folder) ? "Stopped" : asking.contains(folder) ? "Needs your answer" : "Waiting for your phone")
                    }
                    .help(folder.abbreviatingHome)
                }
                Menu("Add Folder") {
                    ForEach(model.sessions.recentProjects.filter { !phone.folders.contains($0) }.prefix(12), id: \.self) { path in
                        Button(path.abbreviatingHome) { phone.add(path) }
                    }
                    Divider()
                    Button("Choose…", action: choose)
                }
                .fixedSize()
                .disabled(model.client.paths?.claude == nil)
                note("Claude Code waits in these folders, so the Claude app can start a session there. The first time it asks whether that's OK: answer in the window that opens. It works while AgentX is open and your Mac is awake.")
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                asking = Set(phone.folders.filter { phone.terminal(for: $0)?.isAsking == true })
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .sheet(isPresented: Binding(get: { phone.showing != nil }, set: { if !$0 { phone.showing = nil } })) {
            if let folder = phone.showing { PhoneFolderSheet(folder: folder) }
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add Folder"
        if panel.runModal() == .OK, let url = panel.url { model.phone.add(url.path) }
    }
}

/// The program waiting in a folder, for its first questions.
private struct PhoneFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let folder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New sessions in \((folder as NSString).lastPathComponent)").font(.title2.bold())
            Text("If Claude Code asks something below, type your answer. Once it's waiting, start a session from the Claude app on your phone, under Code. You can close this window.")
                .foregroundStyle(.secondary)
            if let terminal = model.phone.terminal(for: folder) {
                TerminalView(session: terminal)
                    .id(ObjectIdentifier(terminal))
                    .frame(minHeight: 300)
                    .clipShape(.rect(cornerRadius: Radius.inset))
            } else {
                Text("The Claude Code CLI wasn't found.").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.primaryButton().keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 480)
    }
}
