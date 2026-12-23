import SwiftUI

/// Sessions section: every Claude Code session on this Mac on the left,
/// the selected conversation on the right.
struct SessionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HSplitView {
            SessionListView()
                .frame(minWidth: 260, idealWidth: 320, maxWidth: 440)
            Group {
                if let conversation = model.sessions.selectedConversation {
                    ConversationView(conversation: conversation)
                        .id(conversation.id)
                } else {
                    ContentUnavailableView {
                        Label("No session selected", systemImage: "terminal")
                    } description: {
                        Text("Pick a session on the left, or start a new one.")
                    } actions: {
                        Button("New Session", systemImage: "plus") { model.showNewSession = true }
                            .primaryButton()
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Sessions")
    }
}

struct SessionListView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    /// Projects you folded or unfolded; others follow `defaultExpanded`.
    @State private var expandedOverride: [String: Bool] = [:]
    @State private var showArchived = false

    private var store: SessionStore { model.sessions }

    /// Recently active projects start open; older ones start folded.
    private func defaultExpanded(_ sessions: [SessionSummary]) -> Bool {
        guard let latest = sessions.first?.modifiedDate else { return false }
        return Date().timeIntervalSince(latest) < 14 * 86_400
    }

    private func isExpanded(_ group: (project: String, sessions: [SessionSummary])) -> Binding<Bool> {
        Binding(
            get: { !search.isEmpty || (expandedOverride[group.project] ?? defaultExpanded(group.sessions)) },
            set: { expandedOverride[group.project] = $0 }
        )
    }

    private func filtered(_ sessions: [SessionSummary]) -> [SessionSummary] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return sessions }
        return sessions.filter {
            $0.title.lowercased().contains(q) || ($0.cwd ?? "").lowercased().contains(q) || ($0.gitBranch ?? "").lowercased().contains(q)
        }
    }

    /// Group by project folder, most recently active project first.
    private var groups: [(project: String, sessions: [SessionSummary])] {
        var order: [String] = []
        var byProject: [String: [SessionSummary]] = [:]
        for s in filtered(store.codingSessions) {
            let key = s.cwd ?? "Unknown"
            if byProject[key] == nil { order.append(key) }
            byProject[key, default: []].append(s)
        }
        return order.map { ($0, byProject[$0]!) }
    }

    /// Live conversations that aren't in the on-disk list yet (brand-new sessions).
    private var newLive: [Conversation] {
        let known = Set(store.sessions.map(\.sessionId))
        return store.liveConversations.filter { $0.kind == .coding && ($0.sessionId.map { !known.contains($0) } ?? true) }
    }

    var body: some View {
        let selection = Binding<String?>(get: { store.selectedKey }, set: { store.select($0) })
        List(selection: selection) {
            let phoneFolders = model.phone.folders.filter(model.phone.isRunning)
            if !phoneFolders.isEmpty {
                Section("On your phone") {
                    ForEach(phoneFolders, id: \.self) { folder in
                        SettingsLink { Label((folder as NSString).lastPathComponent, systemImage: "iphone.radiowaves.left.and.right").lineLimit(1) }
                            .buttonStyle(.plain)
                            .help("You can start sessions here from your phone")
                    }
                }
            }
            if !newLive.isEmpty {
                Section("Running") {
                    ForEach(newLive) { c in
                        LiveRow(conversation: c).tag(c.id as String?)
                    }
                }
            }
            ForEach(groups, id: \.project) { group in
                Section(isExpanded: isExpanded(group)) {
                    ForEach(group.sessions) { row($0) }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        Text((group.project as NSString).lastPathComponent)
                        Spacer()
                        Text("\(group.sessions.count)").monospacedDigit().foregroundStyle(.tertiary)
                    }
                    .help(group.project.abbreviatingHome)
                }
            }
            let archived = filtered(store.archivedSessions)
            if !archived.isEmpty {
                Section(isExpanded: Binding(get: { showArchived || !search.isEmpty }, set: { showArchived = $0 })) {
                    ForEach(archived) { row($0) }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                        Text("Archived")
                        Spacer()
                        Text("\(archived.count)").monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)   // the page's light shows through
        .safeAreaPadding(.top, 10)   // its first header clear of the toolbar
        .searchable(text: $search, placement: .sidebar, prompt: "Search sessions")
        .overlay {
            if store.codingSessions.isEmpty {
                if store.isRefreshing { ProgressView() }
                else if let error = store.refreshError {
                    ContentUnavailableView("Couldn't load sessions", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if model.client.status == .ready {
                    ContentUnavailableView("No sessions yet", systemImage: "terminal")
                }
            }
        }
        .modifier(RenamesSessions())
        .toolbar {
            ToolbarItemGroup {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                    .disabled(store.isRefreshing)
                Button("New Session", systemImage: "plus") { model.showNewSession = true }
            }
        }
    }
}

extension SessionListView {
    private func row(_ s: SessionSummary) -> some View {
        let live = store.conversation(forSessionId: s.sessionId)
        return SessionRow(summary: s, live: live)
            .tag(s.sessionId as String?)
            .contextMenu { SessionActions(id: s.sessionId, title: s.title, isArchived: s.archived == true, isWorking: live?.isWorking == true) }
    }
}

/// Rename and archive, for a session's row and the ⋯ menu of its chat.
struct SessionActions: View {
    @Environment(AppModel.self) private var model
    let id: String
    let title: String
    let isArchived: Bool
    let isWorking: Bool

    var body: some View {
        Button("Rename…", systemImage: "pencil") { model.pendingRename = (id, title) }
        Button(isArchived ? "Unarchive" : "Archive", systemImage: isArchived ? "tray.and.arrow.up" : "archivebox") {
            Task { await model.sessions.setArchived(!isArchived, id) }
        }
        .disabled(isWorking)
    }
}

/// Asks for a session's new title.
struct RenamesSessions: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Session", isPresented: Binding(get: { model.pendingRename != nil }, set: { if !$0 { model.pendingRename = nil } })) {
                TextField("Title", text: $title)
                Button("Rename") {
                    guard let id = model.pendingRename?.id else { return }
                    let title = title
                    Task { await model.sessions.rename(id, to: title) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: model.pendingRename?.id) { if let pending = model.pendingRename { title = pending.title } }
    }
}

/// On the right of a session's or chat's row while it's running: how it's going, and
/// whether it's on your phone too.
struct LiveMark: View {
    let conversation: Conversation?

    var body: some View {
        if let conversation, let state = conversation.liveState {
            HStack(spacing: 5) {
                if conversation.phone == .on {
                    Image(systemName: "iphone").foregroundStyle(.secondary).accessibilityLabel("On your phone")
                }
                Image(systemName: state.symbol)
                    .foregroundStyle(state == .waiting ? .orange : .blue)
                    .symbolEffect(.pulse, isActive: state == .running || state == .waiting)
                    .help(state.label)
            }
            .font(.caption)
            .padding(.top, 2)
        }
    }
}

private struct SessionRow: View {
    let summary: SessionSummary
    let live: Conversation?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title)
                    .fontWeight(live?.liveState != nil ? .medium : .regular)
                    .lineLimit(2)
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            LiveMark(conversation: live)
        }
        .padding(.vertical, 3)
    }

    /// "2h ago · main" (a detached HEAD isn't worth showing).
    private var meta: String {
        var parts = [summary.modifiedDate.relative]
        if let branch = summary.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        return parts.joined(separator: " · ")
    }
}

private struct LiveRow: View {
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(conversation.title).lineLimit(2)
            HStack {
                Text(conversation.projectName)
                if let state = conversation.liveState { StateBadge(state: state) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
