import SwiftUI

/// The Chats section's "On this Mac" side: conversations with Claude that
/// can act on your Mac (Calendar, Reminders, files, apps, Shortcuts, Mail,
/// Notes, Messages), and ChatGPT chats, which can't. Claude's are Claude Code
/// sessions, shown with the same view as coding sessions (approvals, phone
/// sync, terminal).
struct MacChatsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HSplitView {
            MacChatList()
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
            Group {
                if let c = model.sessions.selectedAssistantConversation {
                    ConversationView(conversation: c).id(c.id)
                } else {
                    MacChatHome()
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog("Move “\(model.pendingTrash?.title ?? "")” to the Trash?",
                            isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.pendingTrash = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                guard let pending = model.pendingTrash else { return }
                model.pendingTrash = nil
                Task { await model.trashConversation(pending.key, title: pending.title) }
            }
            Button("Cancel", role: .cancel) { model.pendingTrash = nil }
        } message: {
            Text(pendingIsChatGPT
                 ? "It's removed from AgentX, with its pictures. You can put it back from the Trash. Chats on chatgpt.com aren't affected."
                 : pendingIsShared
                 ? "It's removed from AgentX, with ChatGPT's pictures, and from Claude Code's history on this Mac. You can put it back from the Trash. Chats on claude.ai and chatgpt.com aren't affected."
                 : "It's removed from AgentX and from Claude Code's history on this Mac. You can put it back from the Trash. Chats on claude.ai aren't affected.")
        }
    }
}

private extension MacChatsView {
    var pendingIsChatGPT: Bool {
        guard let parts = pendingParts else { return false }
        return parts.claude == nil && parts.chatGPT != nil
    }
    var pendingIsShared: Bool { pendingParts.map { $0.claude != nil && $0.chatGPT != nil } ?? false }

    private var pendingParts: (claude: String?, chatGPT: String?)? {
        guard let key = model.pendingTrash?.key else { return nil }
        if let c = model.sessions.conversations[key] ?? model.sessions.conversation(forSessionId: key) { return (c.claudeId, c.chatGPTId) }
        return model.sessions.summary(key).map { ($0.claudePart, $0.chatGPTPart) }
    }
}

/// Suggestions shown on an empty Mac conversation (also used by the launcher).
enum AssistantSuggestions {
    static let all = [
        "What's on my calendar today?",
        "Remind me to call the bank tomorrow at 10am",
        "Find the PDFs I downloaded this week",
        "Summarize my unread email",
        "Turn on dark mode",
        "Which of my Shortcuts could help me focus?",
    ]
}

private struct MacChatList: View {
    @Environment(AppModel.self) private var model

    private var store: SessionStore { model.sessions }

    /// New conversations not yet in the on-disk list.
    private var unsaved: [Conversation] {
        let known = Set(store.assistantSessions.flatMap { [$0.sessionId, $0.chatgptId].compactMap { $0 } })
        return store.conversations.values
            .filter { c in c.kind == .assistant && !known.contains { c.has($0) } }
            .sorted { $0.title < $1.title }
    }

    var body: some View {
        let selection = Binding<String?>(get: { store.assistantSelectedKey }, set: { store.selectAssistant($0) })
        List(selection: selection) {
            if !unsaved.isEmpty {
                Section("Now") {
                    ForEach(unsaved) { c in
                        row(c.title, by: c.claudeId != nil && c.chatGPTId != nil ? "Claude and ChatGPT" : c.engine == .chatgpt ? "ChatGPT" : nil, detail: c.liveState?.label ?? "", live: c)
                            .tag(c.id as String?)
                            .contextMenu { trashButton(c.id, c.title) }
                    }
                }
            }
            Section("Recent") {
                ForEach(store.assistantSessions) { s in
                    let live = store.conversation(forSessionId: s.sessionId)
                    row(s.title, by: s.isShared ? "Claude and ChatGPT" : s.engine == .chatgpt ? "ChatGPT" : nil, detail: s.modifiedDate.relative, live: live)
                        .tag(s.sessionId as String?)
                        .contextMenu { trashButton(s.sessionId, s.title) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)   // the page's light shows through
        .safeAreaPadding(.top, 10)   // its first header clear of the toolbar
        // The Delete key (and Edit → Delete) on the selected conversation.
        .onDeleteCommand {
            guard let key = store.assistantSelectedKey else { return }
            let title = store.selectedAssistantConversation?.title
                ?? store.assistantSessions.first { $0.sessionId == key }?.title ?? "Conversation"
            model.pendingTrash = (key, title)
        }
        .overlay {
            if store.assistantSessions.isEmpty && unsaved.isEmpty {
                Text("No conversations yet").foregroundStyle(.secondary)
            }
        }
    }

    private func trashButton(_ key: String, _ title: String) -> some View {
        Button("Move to Trash…", systemImage: "trash", role: .destructive) { model.pendingTrash = (key, title) }
    }

    private func row(_ title: String, by: String?, detail: String, live: Conversation?) -> some View {
        let detail = [by, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            LiveMark(conversation: live)
        }
        .padding(.vertical, 2)
    }
}

/// Empty state: a big prompt, suggestions, and what Claude can do on your Mac.
/// Text carried over from claude.ai ("Continue on Mac") lands in the composer.
private struct MacChatHome: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    /// Set while the draft holds text carried over from claude.ai.
    @State private var carriedTaint: String?
    @State private var chooser = ChatChooser()
    /// You pressed Return, and who answers is still being worked out (about a second).
    @State private var isChoosing = false

    private var engine: ChatEngine { chooser.plan(in: model.chatSituation).engine }

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: engine == .claude ? "desktopcomputer" : "bubble.left.and.bubble.right").font(.system(size: 40)).foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
            Text(engine == .claude ? "What can I do on your Mac?" : "What would you like to ask?").font(.largeTitle.bold())
            if carriedTaint != nil {
                HStack(spacing: 8) {
                    Image(systemName: "cloud").foregroundStyle(.secondary)
                    Text("Brought over from claude.ai. Add what you'd like done, then send. Since it may quote web pages or files, Claude will ask before anything that sends data out.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Clear", systemImage: "xmark.circle") {
                        draft = ""
                        carriedTaint = nil
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
                .frame(maxWidth: 640)
            }
            Composer(text: $draft, isWorking: false, recipient: engine.name, skills: SkillSource(folder: AssistantWorkspace.path),
                     attachments: $attachments, takesAttachments: engine == .claude || attachments.isEmpty, send: ask, stop: {}) {
                if isChoosing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Choosing who answers…")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                } else {
                    EnginePicker(chooser: chooser, isEmpty: draft.isEmpty)
                }
            }
            .disabled(isChoosing)
            .frame(maxWidth: 640)
            // The suggestions are things to do on your Mac, so they're Claude's whoever is picked.
            FlowSuggestions(ask: { send($0) })
                .frame(maxWidth: 640)
            Text(engine == .claude
                 ? "Calendar · Reminders · Files · Apps · Shortcuts · Mail · Notes · Messages\nReading and creating run right away; sending, deleting, moving and quitting ask you first."
                 : "ChatGPT can search the web and make pictures.\nIt sees only this chat: not your Mac, files, Library or memories.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
        .navigationSubtitle(engine == .claude ? "Can act on your Mac" : "ChatGPT")
        .onAppear {
            chooser.habits = model.chatHabits
            takeHandoff()
        }
        .task(id: model.chatGPT.setup) { await model.chatGPT.refreshIfNeeded() }
        .onChange(of: draft) { chooser.textChanged(draft, in: model.chatSituation) }
        .onChange(of: model.chatSituation) { chooser.textChanged(draft, in: model.chatSituation) }
        .onChange(of: attachments) { if !attachments.isEmpty, engine != .claude { chooser.pick(.claude, byClick: false) } }
        .onChange(of: model.macHandoff) { takeHandoff() }
    }

    private func ask(_ text: String) {
        // Files, pictures and skills are Claude's, whoever is picked.
        if !attachments.isEmpty { return send(text) }
        if let name = text.split(separator: " ").first, model.skills.commands(in: AssistantWorkspace.path).contains(where: { "/" + $0.name == name }) {
            return send(text)
        }
        isChoosing = true
        Task {
            let byClick = chooser.isYourClick, plan = await chooser.plan(for: text, in: model.chatSituation)
            send(text, plan: plan)
            isChoosing = false
            if byClick, plan.engine != plan.suggested { await model.learnPick(plan.engine, for: text, plan: plan) }
        }
    }

    /// `plan` nil: Claude, with your usual model.
    private func send(_ text: String, plan: ChatPlan? = nil) {
        let engine = plan?.engine ?? .claude
        let taint = engine == .claude ? carriedTaint : nil, attached = attachments
        carriedTaint = nil
        attachments = []
        Task { await model.askAssistant(text, engine: engine, plan: plan, taint: taint, attachments: attached) }
    }

    private func takeHandoff() {
        guard let handoff = model.macHandoff else { return }
        if handoff.files.isEmpty || !handoff.text.isEmpty { draft = handoff.text }
        if !handoff.files.isEmpty { Task { _ = attachments.add(await Attachment.load(handoff.files), asked: handoff.files.count) } }
        carriedTaint = handoff.taint
        chooser.pick(.claude, byClick: false)   // "Continue on Mac" is for Claude's Mac tools
        model.macHandoff = nil
    }
}

/// Who answers a new chat, and why. AgentX moves the switch as you type; a click on it is your own pick.
private struct EnginePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    let chooser: ChatChooser
    let isEmpty: Bool

    private var store: ChatGPTStore { model.chatGPT }

    var body: some View {
        let plan = chooser.plan(in: model.chatSituation), choice = plan.choice
        HStack(spacing: 10) {
            Picker("Who answers", selection: Binding { choice.engine } set: { chooser.pick($0) }) {
                Text(ChatEngine.claude.name).tag(ChatEngine.claude)
                Text(ChatEngine.chatgpt.name).tag(ChatEngine.chatgpt)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Who answers this chat")
            if choice.engine == .chatgpt, !store.isReady {
                if store.isSignedIn, store.isOut {
                    Text("ChatGPT's limit is used up\(store.usage?.windows.first?.resetLabel.map { "; it \($0)" } ?? "").").foregroundStyle(.orange)
                } else {
                    Button("Connect ChatGPT in Settings → Account") { openSettings() }.buttonStyle(.link)
                }
            } else if chooser.pick != nil, ChatChoiceSettings.isOn(), store.isReady {
                Button("Let AgentX choose") { chooser.pick(nil) }
                    .buttonStyle(.link)
                    .help("Go back to AgentX picking for this chat. Settings → Assistant has the rules.")
            } else if !isEmpty, let why = why(plan) {
                Text(why).lineLimit(1).foregroundStyle(choice.reason.needsYou ? .orange : .secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .animation(.snappy(duration: 0.2), value: plan)
    }

    /// "About you or your Mac". When Claude's limit is used up, also when it's back.
    private func why(_ plan: ChatPlan) -> String? {
        guard let text = plan.why(model.setup(plan)) else { return nil }
        let used = model.usage.usage?.windows.first { $0.fraction >= 1 }
        guard plan.choice.reason.needsYou, let reset = used?.resetLabel else { return text }
        return "\(text). It \(reset)."
    }
}

/// Suggestion chips: capsules sized to their text, wrapping onto new lines.
struct FlowSuggestions: View {
    let ask: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(AssistantSuggestions.all, id: \.self) { suggestion in
                Button(suggestion) { ask(suggestion) }
                    .secondaryButton()
                    .lineLimit(1)
            }
        }
    }
}

/// Approval cards for one conversation.
struct ApprovalList: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    var body: some View {
        let pending = model.sessions.approvals(for: conversation)
        if !pending.isEmpty {
            VStack(spacing: 8) {
                ForEach(pending) { approval in
                    ApprovalCard(approval: approval) { answer in model.sessions.answer(approval, answer) }
                }
            }
            .readingColumn()
            .padding(.horizontal, 28)
            .padding(.top, 8)
        }
    }
}
