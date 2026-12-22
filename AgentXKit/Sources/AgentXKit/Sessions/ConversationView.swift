import SwiftUI

/// One session: chat transcript (or the real terminal), approvals, and composer.
struct ConversationView: View {
    @Environment(AppModel.self) private var model
    @Bindable var conversation: Conversation

    enum Tab: String, CaseIterable, Identifiable {
        case chat = "Chat", plan = "Plan", terminal = "Terminal"
        var id: String { rawValue }
    }

    /// The Plan tab shows only once Claude has proposed one.
    private var tabs: [Tab] { conversation.latestPlan == nil ? [.chat, .terminal] : Tab.allCases }

    /// ChatGPT chats have no terminal, phone sync or long tasks: those are Claude Code's.
    private var isChatGPT: Bool { conversation.engine == .chatgpt }

    @State private var tab: Tab = .chat
    @State private var draft = ""
    /// What the assistant you're about to write to hasn't seen, and whether it gets that.
    @State private var unseen: SharedChat?
    @State private var share = true
    @State private var showTaskSheet = false

    private var store: SessionStore { model.sessions }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            OpenElsewhereBanner(owners: store.externalOwners(of: conversation))
            if let task = model.tasks.latestTask(forConversation: conversation.id, sessionId: conversation.sessionId) {
                TaskBanner(task: task)
                Divider()
            }
            switch tab {
            case .chat:
                TranscriptView(conversation: conversation)
                approvals
                if let terminal, terminal.isRunning {
                    TerminalHostedNote(phoneSync: terminal.remoteControl) { tab = .terminal }
                } else {
                    ChatSwitchCard(conversation: conversation, draft: $draft, unseen: unseen, share: $share)
                    Composer(text: $draft, isWorking: conversation.isWorking, recipient: next.name,
                             skills: next == .claude ? SkillSource(folder: conversation.cwd, handle: conversation.liveHandle) : nil, send: send,
                             stop: { Task { await store.interrupt(conversation) } }) {
                        HStack(spacing: 14) {
                            if EngineSwitch.isShown(for: conversation, chatGPTReady: model.chatGPT.isReady) { EngineSwitch(conversation: conversation) }
                            // The other one's model and effort come back once it has answered.
                            if conversation.nextEngine == nil { SessionControls(conversation: conversation) }
                        }
                    }
                    .onChange(of: [next.rawValue, String(conversation.items.count), String(conversation.isLive)], initial: true) {
                        unseen = conversation.unseen(by: next)
                    }
                    .onChange(of: next) { share = true }
                    .task(id: model.chatGPT.setup) { if conversation.kind == .assistant { await model.chatGPT.refreshIfNeeded() } }
                }
            case .plan:
                PlanTab(conversation: conversation)
            case .terminal:
                TerminalTab(conversation: conversation, startPhoneSync: startPhoneSync)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)   // keeps the header at the top
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(conversation.title)
        .navigationSubtitle(isChatGPT ? "ChatGPT" : conversation.kind == .assistant ? "On this Mac" : conversation.cwd.abbreviatingHome)
        .sheet(isPresented: $showTaskSheet) { TaskSheet(conversation: conversation) }
    }

    /// Who gets your next message.
    private var next: ChatEngine { conversation.nextEngine ?? conversation.engine }

    private func send(_ text: String) {
        // Exactly what the card shows.
        let shared = share ? unseen?.asking(text) : nil, to = next
        // Asking Claude about your Mac isn't a matter of taste: ChatGPT can't.
        let isTaste = conversation.isYourSwitch && !conversation.hasTaughtPick && !(to == .claude && ChatRouter.needsMac(text))
        Task {
            let sent = await store.send(text, in: conversation, to: to, sharing: shared)
            if !sent, draft.isEmpty { draft = text }
            guard sent, isTaste else { return }
            conversation.hasTaughtPick = true
            await model.learnPick(to, for: text)
        }
    }

    private var hasActiveTask: Bool {
        model.tasks.task(forConversation: conversation.id, sessionId: conversation.sessionId) != nil
    }

    // MARK: Header

    /// One row that never forces the pane wider than the window: the title
    /// truncates, and secondary settings live in the ⋯ menu.
    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let taint = conversation.taint { TaintBadge(reason: taint) }
            if let state = conversation.liveState { StateBadge(state: state) }

            if !isChatGPT { claudeCodeControls }

            Menu {
                if conversation.kind == .assistant {
                    if !isChatGPT {
                        Button("Continue in claude.ai", systemImage: "cloud") { model.continueInClaudeAI(conversation) }
                            .help("Copy this conversation and open a new claude.ai chat to paste it into (claude.ai can't act on your Mac).")
                    }
                    Button("Move to Trash…", systemImage: "trash", role: .destructive) {
                        model.pendingTrash = (conversation.sessionId ?? conversation.id, conversation.title)
                    }
                }
                if !isChatGPT {
                    Button("Keep Going Until Done…", systemImage: "checklist") { showTaskSheet = true }
                        .disabled(conversation.isWorking || hasActiveTask || phoneSyncOn)
                        .help("Let Claude work on this until it's finished, checking in only when it needs you")
                    Button(phoneSyncOn ? "Show Phone Sync" : "Continue on Phone", systemImage: "iphone") {
                        if phoneSyncOn { tab = .terminal } else { startPhoneSync() }
                    }
                }
                if conversation.isLive {
                    Divider()
                    Button("End Session", systemImage: "stop.circle", role: .destructive) {
                        Task { await store.stop(conversation) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(isChatGPT ? "Move to Trash, end session" : "Phone sync, end session and more")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Phone sync, and the plan and terminal tabs.
    @ViewBuilder private var claudeCodeControls: some View {
        Button {
            if phoneSyncOn { tab = .terminal } else { startPhoneSync() }
        } label: {
            Image(systemName: phoneSyncOn ? "iphone.radiowaves.left.and.right" : "iphone")
                .foregroundStyle(phoneSyncOn ? Color.green : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(phoneSyncOn ? "Phone sync is on: open the Claude app on your phone, then Code."
                          : conversation.kind == .assistant
                            ? "Continue on phone: run this conversation with Remote Control so you can keep going from the Claude app (Code). On your phone it's a plain Claude Code session: AgentX's Mac tools stay on the Mac."
                            : "Continue on phone: run this session with Remote Control so you can keep going from the Claude app.")

        Picker("View", selection: $tab) {
            ForEach(tabs) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder private func checked(_ on: Bool, _ title: String) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    /// "AgentX · main · Opus": project, branch (not a detached HEAD), and any non-default settings.
    private var subtitle: String {
        if isChatGPT { return "Can search the web and make pictures. Can't see or use your Mac." }
        if conversation.kind == .assistant {
            let parts = ["On this Mac · Calendar, files, apps, Mail and more"] + (conversation.model != nil ? [modelLabel] : [])
            return parts.joined(separator: " · ")
        }
        var parts = [conversation.projectName]
        if let branch = conversation.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        if conversation.model != nil { parts.append(modelLabel) }
        if conversation.permissionMode != .default { parts.append(conversation.permissionMode.shortLabel) }
        return parts.joined(separator: " · ")
    }

    private var terminal: TerminalSession? { model.terminals.session(for: conversation.id) }
    private var phoneSyncOn: Bool { terminal?.remoteControl == true && terminal?.isRunning == true }

    /// Hand the session to the real Claude Code CLI with Remote Control on.
    /// The chat process (if any) is ended first so only one process writes to it.
    private func startPhoneSync() {
        tab = .terminal
        Task {
            if conversation.isLive {
                await store.stop(conversation)
                for _ in 0..<40 where conversation.isLive { try? await Task.sleep(for: .milliseconds(100)) }
            }
            model.openTerminal(for: conversation, remoteControl: true)
        }
    }

    private var modelLabel: String {
        guard let m = conversation.model else { return "Default" }
        return model.models.model(m)?.displayName ?? m
    }

    // MARK: Approvals

    /// Approval, plan and question cards spring up from the message box, and shrink away once answered.
    private var approvals: some View {
        let pending = store.approvals(for: conversation)
        return VStack(spacing: 8) {
            ForEach(pending) { approval in
                ApprovalCard(approval: approval) { answer in store.answer(approval, answer) }
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .opacity.combined(with: .scale(scale: 0.96))))
            }
        }
        .readingColumn()
        .padding(.horizontal, 28)
        .padding(.top, pending.isEmpty ? 0 : 8)
        .animation(Motion.arrive, value: pending.map(\.id))
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    let conversation: Conversation
    /// Messages from this index on arrived while you watched, so they ease in (history doesn't).
    @State private var settledFor: String?
    @State private var settledCount = Int.max

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if conversation.isLoadingHistory && conversation.items.isEmpty {
                        ProgressView("Loading history…").frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    let items = conversation.items, both = conversation.claudeId != nil && conversation.chatGPTId != nil
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        // Finished rows don't change: skip re-rendering them (Markdown is costly).
                        VStack(alignment: .leading, spacing: 6) {
                            if Self.isFirst(item, after: index == 0 ? nil : items[index - 1], both: both) { EngineMark(engine: item.engine ?? .claude) }
                            TranscriptRow(item: item, cwd: conversation.cwd).equatable()
                        }
                        .arrives(distance: 8, enabled: settledFor == conversation.id && index >= settledCount)
                        .padding(.top, index == 0 ? 0 : Self.gap(after: items[index - 1].kind, before: item.kind))
                    }
                    // Streaming text redraws only this part of the transcript.
                    LiveTail(conversation: conversation, proxy: proxy)
                    // Under your latest message, where you're looking: at the top of a long
                    // session it was out of sight, so a failed send looked like nothing happened.
                    if let error = conversation.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                            .textSelection(.enabled)
                            .padding(.top, 12)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .readingColumn()
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
            // Short conversations start at the top; new messages keep the view at the bottom.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onChange(of: conversation.error) { _, error in
                if error != nil { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear(perform: settle)
            .onChange(of: conversation.id) { settle() }
            .onChange(of: conversation.isLoadingHistory) { settle() }
            .onChange(of: conversation.items.count) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    /// Tool calls sit close together; messages get room to breathe.
    /// What's there now (or once history has loaded) stays put; anything after it eases in.
    private func settle() {
        settledFor = conversation.id
        settledCount = conversation.isLoadingHistory ? Int.max : conversation.items.count
    }

    /// ChatGPT's name goes above the first thing it did after your message. In a chat with `both`, Claude's does too.
    static func isFirst(_ item: TranscriptItem, after previous: TranscriptItem?, both: Bool = false) -> Bool {
        switch item.kind {
        case .user: return false
        case .notice, .result: guard item.engine == .chatgpt else { return false }
        default: guard item.engine == .chatgpt || both else { return false }
        }
        return previous == nil || previous?.engine != item.engine || previous?.isYours == true
    }

    static func gap(after previous: TranscriptKind, before item: TranscriptKind) -> CGFloat {
        switch (previous, item) {
        case (.tool, .tool), (.thinking, .tool), (.tool, .thinking): 2
        case (_, .result): 4
        case (.user, _), (_, .user): 22
        default: 12
        }
    }
}

/// Shown when another app (the Claude app, a terminal, ...) has this session open.
private struct OpenElsewhereBanner: View {
    let owners: [ExternalSession]

    var body: some View {
        if !owners.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also open in \(names)").fontWeight(.medium)
                    Text("Messages you send here continue this same session from its newest message, but that app won't show them until the session is reopened there. Use one app at a time: whichever sends last becomes the newest point.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.orange.opacity(0.08))
        }
    }

    private var names: String {
        let unique = Array(Set(owners.map(\.appName))).sorted()
        return ListFormatter.localizedString(byJoining: unique)
    }
}

/// What's streaming in right now (its own view, so typing-speed updates
/// don't re-render the rest of the transcript).
private struct LiveTail: View {
    let conversation: Conversation
    let proxy: ScrollViewProxy

    var body: some View {
        Group {
            if !conversation.draftText.isEmpty {
                if conversation.engine == .chatgpt || conversation.chatGPTId != nil, conversation.items.last?.isYours == true {
                    EngineMark(engine: conversation.engine).padding(.top, 22).padding(.bottom, -6)
                }
                Text(conversation.draftText)
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
            } else if conversation.liveState == .running || conversation.liveState == .starting {
                WorkingIndicator(text: conversation.draftThinking.isEmpty ? "Working…" : "Thinking…")
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .onChange(of: conversation.draftText.count / 200) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
}

struct TranscriptRow: View, Equatable {
    let item: TranscriptItem
    let cwd: String

    var body: some View {
        switch item.kind {
        case .user(let text):
            UserBubble(text: text)
        case .assistant(let text):
            MarkdownText(text: text)
        case .thinking(let text):
            ThinkingRow(text: text)
        case .tool(let call):
            ToolCallCard(call: call, cwd: cwd)
        case .picture(let path, let description):
            PictureView(path: path, description: description)
        case .notice(let text, let isError):
            Text(text)
                .font(.caption)
                .foregroundStyle(isError ? Color.red : Color.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
        case .result(let summary):
            ResultFooter(summary: summary)
        }
    }
}

/// Your message, right-aligned. Long ones (like a pasted report) fold to 8 lines.
private struct UserBubble: View {
    private let text: String
    /// What AgentX sent along ("Shared from Chrome: …"), drawn under the bubble.
    private let notes: [String]
    @State private var expanded = false

    init(text: String) {
        (self.text, self.notes) = ScreenContext.notes(in: text)
    }

    private var isLong: Bool { text.count > 600 || text.filter { $0 == "\n" }.count > 8 }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if !text.isEmpty { bubble }
            ForEach(notes, id: \.self) { note in
                Label(note, systemImage: note.hasPrefix("With a picture") ? "photo" : "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 520, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var bubble: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .lineLimit(isLong && !expanded ? 8 : nil)
                    .textSelection(.enabled)
                if isLong {
                    Button(expanded ? "Show less" : "Show more") {
                        withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: Radius.field))
            .frame(maxWidth: 560, alignment: .trailing)
        }
    }
}

/// Claude's reasoning summary, folded away.
private struct ThinkingRow: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle").frame(width: 16)
                    Text("Thought it through")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.callout)
                .foregroundStyle(.tertiary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if expanded {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.leading, 24)
            }
        }
    }
}

/// "Done in 8s" under a finished reply (errors stand out).
private struct ResultFooter: View {
    let summary: RunSummary

    var body: some View {
        if summary.isError, summary.subtype == "success" {
            // Claude Code ended the turn by saying what went wrong, right above.
            EmptyView()
        } else if summary.isError, summary.subtype == "error_during_execution" {
            // You stopped it, or something went wrong and is right below.
            Text("Stopped").font(.caption2).foregroundStyle(.tertiary)
        } else if summary.isError {
            Label("Stopped: \(summary.subtype.replacingOccurrences(of: "_", with: " "))", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.red)
        } else if let duration {
            Text("Done in \(duration)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
    @Environment(AppModel.self) private var model
                .help(summary.costUSD.map { String(format: "Estimated API-equivalent cost: $%.4f (your plan covers this)", $0) } ?? "")
        }
    }

    /// Where "/" finds skills; nil where there are none (ChatGPT).
    var skills: SkillSource?
    private var duration: String? {
        guard let ms = summary.durationMs else { return nil }
        let seconds = max(1, Int(ms / 1000))
        return seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
    }
}
    /// The skill Return picks.
    @State private var selected = 0
    /// You closed the list with Esc: it stays closed for this message.
    @State private var closed = false
    /// Opened with the button over a message you've already begun: the skill goes in front of it.
    @State private var browsing = false

    /// What to look for among the skills; nil when the list is closed.
    private var query: String? {
        guard skills != nil, !closed else { return nil }
        return browsing ? "" : ChatCommand.query(in: text)
    }

    private var matches: [ChatCommand] {
        guard let query, let skills else { return [] }
        return model.skills.commands(in: skills.folder).matching(query)
    }

// MARK: - Composer

struct Composer<Controls: View>: View {
    @Binding var text: String
    let isWorking: Bool
    /// Whose name the empty field shows.
    var recipient = "Claude"
    let send: (String) -> Void
    let stop: () -> Void
    /// A row under the field (the model and mode menus for sessions).
    @ViewBuilder var controls: Controls
    @FocusState private var focused: Bool
    @State private var sent = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field
                .overlay(alignment: .top) {
                    // Grows upwards from a line along the field's top edge.
                    Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                        if query != nil {
                            SkillList(commands: matches, selected: selected, isLoading: model.skills.isLoading, pick: pick)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 8)
                        }
                    }
                }
            HStack(spacing: 14) {
        .zIndex(1)   // the skills list lies over what's above
                if skills != nil {
        .onChange(of: text) {
            selected = 0
            browsing = false
            if ChatCommand.query(in: text) == nil { closed = false }
        }
        .task(id: query == nil ? nil : skills) {
            guard query != nil, let skills else { return }
            await model.skills.refresh(skills.folder, handle: skills.handle)
        }
                    Button("Skills", systemImage: "wand.and.stars", action: toggleSkills)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Skills (type /)")
                }
                controls
            }
            .padding(.leading, 8)
        }
        .readingColumn()
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.tab) {
                    guard matches.indices.contains(selected) else { return .ignored }
                    pick(matches[selected])
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard query != nil else { return .ignored }
                    closeSkills()
                    return .handled
                }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .onAppear { focused = true }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(isWorking ? "Send a follow-up…" : "Message \(recipient)", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...10)
                .focused($focused)
                .onSubmit(submit)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: Radius.field))
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.field)
                        .strokeBorder(Color.accentColor.opacity(focused ? 0.5 : 0), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
                .animation(Motion.quick, value: focused)
            if isWorking {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .secondaryButton()
        // Return takes the selected skill first, unless its name is already typed out.
        if query != nil, matches.indices.contains(selected), text != "/" + matches[selected].name {
            pick(matches[selected])
            return
        }
                    .controlSize(.large)
                    .help("Stop \(recipient) (⌘.)")
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button("Send", systemImage: "arrow.up", action: submit)
                .symbolEffect(.bounce.up, value: sent)

    private func move(_ by: Int) -> KeyPress.Result {
        let count = matches.count
        guard query != nil, count > 0 else { return .ignored }
        selected = (selected + by + count) % count
        return .handled
    }

    private func pick(_ command: ChatCommand) {
        text = "/\(command.name) " + (browsing ? text : "")
        focused = true
    }

    private func toggleSkills() {
        focused = true
        if query != nil { return closeSkills() }
        closed = false
        selected = 0
        if text.isEmpty { text = "/" } else { browsing = true }
    }

    private func closeSkills() {
        if text == "/" { text = "" } else { closed = !browsing }
        browsing = false
    }
                .labelStyle(.iconOnly)
                .primaryButton()
                .controlSize(.large)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submit() {
        let value = text
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = ""
        sent += 1
        send(value)
    }
}

extension Composer where Controls == EmptyView {
    init(text: Binding<String>, isWorking: Bool, recipient: String = "Claude", send: @escaping (String) -> Void, stop: @escaping () -> Void) {
        self.init(text: text, isWorking: isWorking, recipient: recipient, send: send, stop: stop) { EmptyView() }
    }
}

/// The model, and for coding sessions the permission mode, under the message field.
/// Changes apply to the running session right away, or to the next message.
struct SessionControls: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    private var store: SessionStore { model.sessions }
    private var models: [ModelInfo] { conversation.engine == .chatgpt ? model.chatGPT.models : model.models }

    var body: some View {
        HStack(spacing: 14) {
            Menu {
                Button { Task { await model.change(conversation, model: nil, effort: conversation.effort) } } label: {
                    checked(conversation.model == nil, "Default")
                }
                ForEach(models) { m in
                    Button { Task { await model.change(conversation, model: m.value, effort: conversation.effort) } } label: {
                        checked(conversation.model == m.value, m.displayName)
                    }
                }
            } label: {
                Label(modelLabel, systemImage: "cpu")
            }
            .help("Model for this session")

            // Permission modes are for coding sessions; Mac conversations follow AgentX's own rules.
            if conversation.kind == .coding {
                Menu {
                    ForEach(PermissionModeOption.allCases) { mode in
                        Button { Task { await store.setPermissionMode(mode, for: conversation) } } label: {
                            checked(conversation.permissionMode == mode, mode.label)
                        }
                    }
                } label: {
                    Label(conversation.permissionMode.shortLabel, systemImage: conversation.permissionMode.symbol)
                }
                .help("What Claude may do without asking: \(conversation.permissionMode.label)")
            }

            Menu {
                Button { Task { await model.change(conversation, model: conversation.model, effort: nil) } } label: {
                    checked(conversation.effort == nil, "Default")
                }
                ForEach(EffortOption.levels(for: currentModel)) { level in
                    Button { Task { await model.change(conversation, model: conversation.model, effort: level) } } label: {
                        checked(conversation.effort == level, level.label)
                    }
                }
            } label: {
                Label(conversation.effort.map { "Effort: \($0.label)" } ?? "Default effort", systemImage: "gauge.with.dots.needle.50percent")
            }
            .help("How hard \(conversation.engine.name) thinks. Higher effort uses more of your plan.")

            if conversation.kind == .coding {
                Toggle(isOn: Binding(get: { conversation.ultracode },
                                     set: { on in Task { await store.setEffort(conversation.effort, ultracode: on, for: conversation) } })) {
                    Label("Ultracode", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .foregroundStyle(conversation.ultracode ? Color.accentColor : Color.secondary)
                .help("Ultracode: Claude plans the work and runs it as workflows of agents, at any effort. Uses more of your plan; needs a model that supports it.")
            }
            Spacer()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .font(.callout)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }

    /// The chosen model, or the default entry when none is chosen.
    private var currentModel: ModelInfo? {
        let m = conversation.model ?? "default"
        return models.model(m)
    }

    private var modelLabel: String {
        guard let m = conversation.model else { return "Default model" }
        return models.model(m)?.displayName ?? m
    }

    @ViewBuilder private func checked(_ on: Bool, _ title: String) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

// MARK: - Plan tab

/// The newest plan in this conversation, as a document (like the Claude app's plan view).
private struct PlanTab: View {
    let conversation: Conversation

    var body: some View {
        if let plan = conversation.latestPlan {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Plan", systemImage: "list.bullet.clipboard").font(.title3.weight(.semibold))
                        Spacer()
                        if conversation.permissionMode == .plan {
                            Text("Plan mode: Claude is still planning").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    PlanDocument(plan: plan.text, path: plan.path, maxHeight: nil)
                }
                .readingColumn()
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
        } else {
            ContentUnavailableView("No plan yet", systemImage: "list.bullet.clipboard",
                                   description: Text("Switch the mode to Plan, and Claude writes a plan here before changing anything."))
        }
    }
}

// MARK: - Terminal tab

/// Shown under the chat while the Terminal tab hosts this session.
private struct TerminalHostedNote: View {
    let phoneSync: Bool
    let show: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: phoneSync ? "iphone.radiowaves.left.and.right" : "terminal")
                .foregroundStyle(.secondary)
            Text(phoneSync
                 ? "Running in the Terminal tab with phone sync. Type there or in the Claude app on your phone; messages appear here as they're saved."
                 : "Running in the Terminal tab. Type there; messages appear here as they're saved.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Show Terminal", action: show).secondaryButton()
        }
        .padding(12)
    }
}

private struct TerminalTab: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    let startPhoneSync: () -> Void

    private var terminal: TerminalSession? { model.terminals.session(for: conversation.id) }

    var body: some View {
        if conversation.isLive {
            ContentUnavailableView {
                Label("Session is running in Chat", systemImage: "bubble.left.and.text.bubble.right")
            } description: {
                Text("Opening it in the terminal at the same time would start a second Claude Code process on this session.")
            } actions: {
                Button("End chat process and open terminal") {
                    Task {
                        await model.sessions.stop(conversation)
                        for _ in 0..<40 where conversation.isLive { try? await Task.sleep(for: .milliseconds(100)) }
                        launch(remoteControl: false)
                    }
                }
            }
        } else if model.client.paths?.claude == nil {
            ContentUnavailableView("Claude Code CLI not found", systemImage: "terminal",
                                   description: Text("Install it with: curl -fsSL https://claude.ai/install.sh | bash"))
        } else if let terminal {
            VStack(spacing: 0) {
                statusBar(terminal)
                TerminalView(session: terminal)
                    .id(ObjectIdentifier(terminal))
            }
        } else {
            ContentUnavailableView {
                Label("Open in Claude Code", systemImage: "terminal")
            } description: {
                Text("Runs the real claude CLI on this session, for slash commands and anything the chat view doesn't cover. With phone sync, you can also keep going from the Claude app on your phone.")
            } actions: {
                Button("Open Terminal") { launch(remoteControl: false) }.secondaryButton()
                Button("Open with Phone Sync", systemImage: "iphone", action: startPhoneSync)
                    .primaryButton()
            }
        }
    }

    private func statusBar(_ terminal: TerminalSession) -> some View {
        HStack(spacing: 8) {
            if let code = terminal.exitCode {
                Image(systemName: "stop.circle").foregroundStyle(.secondary)
                Text("claude exited\(code.map { " (code \($0))" } ?? "").")
                Spacer()
                Button("Restart") { launch(remoteControl: terminal.remoteControl) }.secondaryButton().controlSize(.small)
                Button("Close") { model.terminals.stop(conversation.id) }.secondaryButton().controlSize(.small)
            } else if terminal.remoteControl {
                Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.green)
                Text("Phone sync on. On your phone, open the Claude app, then Code. The first time, answer Claude Code's Remote Control prompt below.")
                Spacer()
                Button("Stop") { model.terminals.stop(conversation.id) }.secondaryButton().controlSize(.small)
            } else {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                Text("Running claude in \(conversation.projectName).")
                Spacer()
                Button("Stop") { model.terminals.stop(conversation.id) }.secondaryButton().controlSize(.small)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func launch(remoteControl: Bool) {
        model.openTerminal(for: conversation, remoteControl: remoteControl)
    }
}
