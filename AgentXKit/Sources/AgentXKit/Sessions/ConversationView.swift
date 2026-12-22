import SwiftUI

/// One session: chat transcript (or the real terminal), approvals, and composer.
struct ConversationView: View {
    @Environment(AppModel.self) private var model
    @Bindable var conversation: Conversation

    enum Tab: String, CaseIterable, Identifiable {
        case chat = "Chat", plan = "Plan", preview = "Preview", terminal = "Terminal"
        var id: String { rawValue }
    }

    /// The Plan tab shows only once Claude has proposed one, and the preview is for coding.
    private var tabs: [Tab] {
        Tab.allCases.filter { ($0 != .plan || conversation.latestPlan != nil) && ($0 != .preview || conversation.kind == .coding) }
    }

    /// ChatGPT chats have no terminal, phone sync or long tasks: those are Claude Code's.
    private var isChatGPT: Bool { conversation.engine == .chatgpt }

    @State private var tab: Tab = .chat
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    /// What the assistant you're about to write to hasn't seen, and whether it gets that.
    @State private var unseen: SharedChat?
    @State private var share = true
    @State private var showTaskSheet = false

    private var store: SessionStore { model.sessions }

    var body: some View {
        VStack(spacing: 0) {
            header
            OpenElsewhereBanner(owners: store.externalOwners(of: conversation))
            AppControlBanner(apps: model.appControl.apps(in: conversation.id).map(\.name)) {
                model.appControl.stop(chat: conversation.id)
                Task { await store.interrupt(conversation) }
            }
            Divider()
            if let task = model.tasks.latestTask(forConversation: conversation.id, sessionId: conversation.sessionId) {
                TaskBanner(task: task)
                Divider()
            }
            switch tab {
            // The message box stays under the preview, so you can say what to change while you look at it.
            case .chat, .preview:
                if tab == .preview {
                    PreviewPane(conversation: conversation)
                } else {
                    TranscriptView(conversation: conversation)
                    if let page = conversation.preview, page.isNews { PreviewNote(page: page) { tab = .preview } }
                }
                approvals
                if let terminal, terminal.isRunning {
                    TerminalHostedNote { tab = .terminal }
                } else {
                    ChatSwitchCard(conversation: conversation, draft: $draft, unseen: unseen, share: $share)
                    Composer(text: $draft, isWorking: conversation.isWorking, recipient: next.name,
                             skills: next == .claude ? SkillSource(folder: conversation.cwd, handle: conversation.liveHandle) : nil,
                             project: next == .claude && conversation.kind == .coding ? conversation.cwd : nil,
                             attachments: $attachments, takesAttachments: next == .claude, send: send,
                             stop: { Task { await store.interrupt(conversation) } }) {
                        HStack(spacing: 14) {
                            if EngineSwitch.isShown(for: conversation, chatGPTReady: model.chatGPT.isReady) { EngineSwitch(conversation: conversation) }
                            // The other one's model and effort come back once it has answered.
                            if conversation.nextEngine == nil { SessionControls(conversation: conversation) }
                            Spacer(minLength: 8)
                            LimitsButton(conversation: conversation)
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
                TerminalTab(conversation: conversation)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)   // keeps the header at the top
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.arrive, value: conversation.preview?.isNews)
        .sheet(isPresented: $showTaskSheet) { TaskSheet(conversation: conversation) }
    }

    /// Who gets your next message.
    private var next: ChatEngine { conversation.nextEngine ?? conversation.engine }

    private func send(_ text: String) {
        // Exactly what the card shows.
        let shared = share ? unseen?.asking(text) : nil, to = next, attached = attachments
        attachments = []
        // Asking Claude about your Mac isn't a matter of taste: ChatGPT can't.
        let isTaste = conversation.isYourSwitch && !conversation.hasTaughtPick && !(to == .claude && ChatRouter.needsMac(text))
        Task {
            let sent = await store.send(text, in: conversation, to: to, sharing: shared, attachments: attached)
            if !sent, draft.isEmpty, attachments.isEmpty { (draft, attachments) = (text, attached) }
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
                if conversation.kind == .coding, let id = conversation.claudeId {
                    SessionActions(id: id, title: conversation.title, isArchived: store.summary(id)?.archived == true, isWorking: conversation.isWorking)
                    Divider()
                }
                if !isChatGPT {
                    Button("Keep Going Until Done…", systemImage: "checklist") { showTaskSheet = true }
                        .disabled(conversation.isWorking || hasActiveTask)
                        .help("Let Claude work on this until it's finished, checking in only when it needs you")
                    Button(conversation.phone == .off ? "Continue on Phone" : "Stop Phone Sync", systemImage: "iphone") {
                        Task { await store.setPhone(conversation.phone == .off, for: conversation) }
                    }
                    .disabled(conversation.claudeId == nil && !conversation.isLive)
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
        BackgroundTasksButton(tasks: conversation.backgroundTasks, isOpen: conversation.isLive || !store.externalOwners(of: conversation).isEmpty)
        PhoneButton(conversation: conversation)

        Picker("View", selection: $tab) {
            ForEach(tabs) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    /// "AgentX · main": project and branch (not a detached HEAD). The model and mode are under the message field.
    private var subtitle: String {
        if isChatGPT { return "Can search the web and make pictures. Can't see or use your Mac." }
        if conversation.kind == .assistant { return "On this Mac · Calendar, files, apps, Mail and more" }
        var parts = [conversation.projectName]
        if let branch = conversation.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        return parts.joined(separator: " · ")
    }

    private var terminal: TerminalSession? { model.terminals.session(for: conversation.id) }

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
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var isLoadingEarlier = false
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
                    if conversation.startsWithSummary != nil {
                        Button(isLoadingEarlier ? "Loading…" : "Show Earlier Messages") {
                            isLoadingEarlier = true
                            Task {
                                await model.sessions.loadEarlier(conversation)
                                isLoadingEarlier = false
                            }
                        }
                        .secondaryButton()
                        .controlSize(.small)
                        .disabled(isLoadingEarlier)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 14)
                    }
                    let items = conversation.earlier + conversation.items, both = conversation.claudeId != nil && conversation.chatGPTId != nil
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        // Finished rows don't change: skip re-rendering them (Markdown is costly).
                        VStack(alignment: .leading, spacing: 6) {
                            if Self.isFirst(item, after: index == 0 ? nil : items[index - 1], both: both) { EngineMark(engine: item.engine ?? .claude) }
                            TranscriptRow(item: item, cwd: conversation.cwd).equatable()
                        }
                        .arrives(distance: 8, enabled: settledFor == conversation.id && index - conversation.earlier.count >= settledCount)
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
        case .user, .background: return false
        case .notice, .result: guard item.engine == .chatgpt else { return false }
        default: guard item.engine == .chatgpt || both else { return false }
        }
        return previous == nil || previous?.engine != item.engine || previous?.isYours == true
    }

    static func gap(after previous: TranscriptKind, before item: TranscriptKind) -> CGFloat {
        switch (previous, item) {
        case (.tool, .tool), (.thinking, .tool), (.tool, .thinking): 2
        case (.background, .background): 6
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
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(.orange)
                Text("Also open in \(names). Use one app at a time.")
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .help("Messages you send here continue this same session from its newest message, but that app won't show them until the session is reopened there. Whichever app sends last becomes the newest point.")
        }
    }

    private var names: String {
        let unique = Array(Set(owners.map(\.appName))).sorted()
        return ListFormatter.localizedString(byJoining: unique)
    }
}

/// Which other apps Claude may use in this chat.
struct AppControlBanner: View {
    let apps: [String]
    let stop: () -> Void

    var body: some View {
        if !apps.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.motionlines").foregroundStyle(.tint)
                Text("Claude can use \(ListFormatter.localizedString(byJoining: apps)) in this chat.").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Stop", action: stop).secondaryButton().controlSize(.small)
            }
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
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
                WorkingIndicator(text: conversation.isSummingUp ? "Summing up the chat…" : conversation.draftThinking.isEmpty ? "Working…" : "Thinking…")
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
        case .background(let task):
            BackgroundTaskRow(task: task)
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
            if text == TranscriptBuilder.picture {
                Label("Picture", systemImage: "photo").font(.callout).foregroundStyle(.secondary)
            } else if !text.isEmpty {
                bubble
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Label(note, systemImage: note.hasPrefix("With a picture") || note.contains(#/^Attached (picture|a picture$|\d+ pictures$)/#) ? "photo" : "paperclip")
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
                ForEach(Array(QuotedText.parts(of: text).enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .quote(let quote):
                        Text(quote)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .lineLimit(expanded ? nil : 3)
                            .textSelection(.enabled)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Capsule().fill(.tint.opacity(0.5)).frame(width: 3) }
                    case .words(let words):
                        Text(words)
                            .font(.system(size: 14))
                            .lineSpacing(3)
                            .lineLimit(isLong && !expanded ? 8 : nil)
                            .textSelection(.enabled)
                    }
                }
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
                .help(summary.costUSD.map { String(format: "Estimated API-equivalent cost: $%.4f (your plan covers this)", $0) } ?? "")
        }
    }

    private var duration: String? {
        guard let ms = summary.durationMs else { return nil }
        return SideTask.time(ms / 1000)
    }
}

// MARK: - Composer

struct Composer<Controls: View>: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    let isWorking: Bool
    /// Whose name the empty field shows.
    var recipient = "Claude"
    /// Where "/" finds skills; nil where there are none (ChatGPT).
    var skills: SkillSource?
    /// The folder whose files "@" finds; nil where there's no project.
    var project: String?
    /// What goes along with the message.
    @Binding var attachments: [Attachment]
    /// Files and pictures go to Claude only.
    var takesAttachments = true
    let send: (String) -> Void
    let stop: () -> Void
    /// A row under the field (the model and mode menus for sessions).
    @ViewBuilder var controls: Controls
    @FocusState private var focused: Bool
    @State private var sent = 0
    /// The skill or file Return picks.
    @State private var selected = 0
    /// You closed the list with Esc: it stays closed for this message.
    @State private var closed = false
    /// Opened with the button over a message you've already begun: the skill goes in front of it.
    @State private var browsing = false
    /// The project's files that fit what follows "@".
    @State private var files: [String] = []
    /// Why something couldn't be attached.
    @State private var problem: String?

    /// What to look for among the skills or the project's files.
    private enum Search: Hashable { case skill(String), file(String) }

    /// nil when the list is closed.
    private var search: Search? {
        guard !closed else { return nil }
        if skills != nil, let query = browsing ? "" : ChatCommand.query(in: text) { return .skill(query) }
        if project != nil, let query = ProjectFiles.query(in: text) { return .file(query) }
        return nil
    }

    private var matches: [ChatSuggestion] {
        switch search {
        case .skill(let query): skills.map { model.skills.commands(in: $0.folder).matching(query).map(ChatSuggestion.skill) } ?? []
        case .file: files.map(ChatSuggestion.file)
        case nil: []
        }
    }

    private var isLooking: Bool { if case .file = search { model.projectFiles.isLoading } else { model.skills.isLoading } }
    private var nothing: String {
        if case .file = search { return isLooking ? "Finding files…" : "No file here has that name." }
        return isLooking ? "Finding your skills…" : "No skill has that name."
    }

    private var skillSearch: SkillSource? { if case .skill = search { skills } else { nil } }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }
    private var problemShown: String? {
        !takesAttachments && !attachments.isEmpty ? "Files and pictures can only go to Claude. Remove them, or ask Claude." : problem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty || problem != nil { AttachmentRow(attachments: $attachments, problem: problemShown) }
            field
                .overlay(alignment: .top) {
                    // Grows upwards from a line along the field's top edge.
                    Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                        if search != nil {
                            SuggestionList(suggestions: matches, selected: selected, empty: nothing, isLoading: isLooking, pick: pick)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 8)
                        }
                    }
                }
            HStack(spacing: 14) {
                if takesAttachments { AttachButton(attachments: $attachments, problem: $problem) }
                if skills != nil {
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
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .modifier(TakesAttachments(attachments: $attachments, problem: $problem, isOn: takesAttachments, isFocused: focused))
        .zIndex(1)   // the list lies over what's above
        .onAppear { focused = true }
        .onChange(of: text) {
            selected = 0
            browsing = false
            if ChatCommand.query(in: text) == nil, ProjectFiles.query(in: text) == nil { closed = false }
        }
        .onChange(of: attachments) { if attachments.isEmpty { problem = nil } }
        .task(id: skillSearch) {
            guard let skills = skillSearch else { return }
            await model.skills.refresh(skills.folder, handle: skills.handle)
        }
        .task(id: search) {
            guard case .file(let query) = search, let project else { return }
            // What's known from last time right away, then the project as it is now.
            for isFresh in [false, true] {
                if isFresh { await model.projectFiles.refresh(project) }
                let all = model.projectFiles.byFolder[project] ?? []
                let found = await Task.detached { ProjectFiles.matching(query, in: all) }.value
                guard !Task.isCancelled else { return }
                files = found
            }
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(isWorking ? "Send a follow-up…" : "Message \(recipient)", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...10)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.tab) {
                    guard matches.indices.contains(selected) else { return .ignored }
                    pick(matches[selected])
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard search != nil else { return .ignored }
                    closeList()
                    return .handled
                }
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
                    .controlSize(.large)
                    .help("Stop \(recipient) (⌘.)")
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button("Send", systemImage: "arrow.up", action: submit)
                .symbolEffect(.bounce.up, value: sent)
                .labelStyle(.iconOnly)
                .primaryButton()
                .controlSize(.large)
                .disabled(isEmpty || problemShown != problem)
        }
    }

    private func submit() {
        // Return takes the selected skill or file first, unless its name is already typed out.
        if search != nil, matches.indices.contains(selected), !text.hasSuffix(matches[selected].id) {
            pick(matches[selected])
            return
        }
        let value = text
        guard !isEmpty, problemShown == problem else { return }
        text = ""
        problem = nil
        sent += 1
        send(value)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        let count = matches.count
        guard search != nil, count > 0 else { return .ignored }
        selected = (selected + by + count) % count
        return .handled
    }

    private func pick(_ suggestion: ChatSuggestion) {
        switch suggestion {
        case .skill(let command): text = "/\(command.name) " + (browsing ? text : "")
        case .file(let path): text = ProjectFiles.naming(path, in: text)
        }
        focused = true
    }

    private func toggleSkills() {
        focused = true
        if case .skill = search { return closeList() }
        closed = false
        selected = 0
        if text.isEmpty { text = "/" } else { browsing = true }
    }

    private func closeList() {
        if text == "/" { text = "" } else { closed = !browsing }
        browsing = false
    }
}

extension Composer where Controls == EmptyView {
    init(text: Binding<String>, isWorking: Bool, recipient: String = "Claude", send: @escaping (String) -> Void, stop: @escaping () -> Void) {
        self.init(text: text, isWorking: isWorking, recipient: recipient, attachments: .constant([]), takesAttachments: false, send: send, stop: stop) { EmptyView() }
    }
}

/// The model, and for coding sessions what Claude may do without asking, under the message field.
struct SessionControls: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 14) {
            ModelMenu(conversation: conversation)
            // Permission modes are for coding sessions; Mac conversations follow AgentX's own rules.
            if conversation.kind == .coding {
                Menu {
                    ForEach(PermissionModeOption.available(for: conversation.currentModel.flatMap(model.models.model), in: model.models)) { mode in
                        Toggle(isOn: Binding(get: { conversation.permissionMode == mode },
                                             set: { _ in Task { await model.sessions.setPermissionMode(mode, for: conversation) } })) {
                            Text(mode.shortLabel)
                            Text(mode.explanation)
                        }
                    }
                } label: {
                    Text(conversation.permissionMode.shortLabel)
                }
                .help("What Claude may do without asking: \(conversation.permissionMode.explanation)")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .font(.callout)
        .foregroundStyle(.secondary)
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
    let show: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
            Text("Running in the Terminal tab. Type there; messages appear here as they're saved.")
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
                        launch()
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
                Text("Runs the real claude CLI on this session, for slash commands and anything the chat view doesn't cover.")
            } actions: {
                Button("Open Terminal", action: launch).primaryButton()
            }
        }
    }

    private func statusBar(_ terminal: TerminalSession) -> some View {
        HStack(spacing: 8) {
            if let code = terminal.exitCode {
                Image(systemName: "stop.circle").foregroundStyle(.secondary)
                Text("claude exited\(code.map { " (code \($0))" } ?? "").")
                Spacer()
                Button("Restart", action: launch).secondaryButton().controlSize(.small)
                Button("Close") { model.terminals.stop(conversation.id) }.secondaryButton().controlSize(.small)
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

    private func launch() { model.openTerminal(for: conversation) }
}
