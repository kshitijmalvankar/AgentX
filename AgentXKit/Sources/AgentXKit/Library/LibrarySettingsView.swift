import AppKit
import SwiftUI

/// Settings → Library: what AgentX indexes on this Mac, how far along it is,
/// and a search box to see what Claude and the launcher would find.
struct LibrarySettingsView: View {
    @State private var query = ""
    @State private var hits: [LibraryHit] = []
    @State private var searching = false
    @State private var folderProblem: String?
    @State private var confirmDelete = false

    private var library: LibraryStore { LibraryStore.shared }

    var body: some View {
        @Bindable var library = library
        Form {
            Section {
                Toggle("Search my files, notes and conversations", isOn: $library.isEnabled)
                Text("AgentX keeps an index on this Mac of what you choose below, and finds passages by their words and by what they mean, using Apple's on-device models. The launcher answers from it without Claude when it can; Claude gets only the passages it searches for, not whole files. Nothing is uploaded, and passages that look like passwords, keys or card numbers are left out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Folders") {
                ForEach(library.folders, id: \.self) { path in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                        Text(PathGuard.display(path)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { library.removeFolder(path) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Take this folder out of the Library")
                    }
                }
                if library.folders.isEmpty {
                    Text("No folders yet. PDFs, Word, RTF, OpenDocument, web pages, text and Markdown files are read; scans and pictures aren't.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Add Folder…", systemImage: "plus") { chooseFolder() }
                    if !library.folders.contains(FolderAccess.Folder.documents.url.path) {
                        Button("Add Documents") { add(FolderAccess.Folder.documents.url) }
                    }
                }
                if let folderProblem {
                    Text(folderProblem).font(.caption).foregroundStyle(.orange)
                }
            }
            .disabled(!library.isEnabled)

            Section("Also") {
                Toggle(isOn: $library.includeConversations) {
                    Text("Conversations with Claude")
                    Text("Your AgentX chats and Claude Code sessions: what you typed and Claude's replies, never tool output.")
                }
                Toggle(isOn: $library.includeNotes) {
                    Text("Apple Notes")
                    Text("Read through Notes (macOS asks once). Locked notes are skipped. Notes are checked every 30 minutes while Notes is open.")
                }
                if library.includeNotes, !library.notesAllowed {
                    HStack {
                        Label("AgentX isn't allowed to read Notes.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        Button("Open Automation Settings") { AutomationAccess.openSystemSettings() }
                    }
                }
            }
            .disabled(!library.isEnabled)

            Section("Status") {
                LabeledContent("Indexed", value: library.summary)
                HStack(spacing: 8) {
                    switch library.activity {
                    case .reading(let name):
                        ProgressView().controlSize(.small)
                        Text("Reading \(name)…").lineLimit(1).truncationMode(.middle)
                    case .understanding(let left):
                        ProgressView().controlSize(.small)
                        Text("Learning what \(left.formatted()) passages mean…")
                    case .paused:
                        Image(systemName: "pause.circle")
                        Text("Paused while the Mac is in Low Power Mode or running hot")
                    case .idle:
                        if let updated = library.lastUpdated {
                            Text("Up to date (\(updated.formatted(.relative(presentation: .named))))")
                        } else {
                            Text(library.isEnabled ? "Starting…" : "Off")
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if let problem = library.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Refresh Now") { library.refresh() }.disabled(!library.isEnabled)
                    Button(library.isEnabled ? "Rebuild Index…" : "Delete Index…") { confirmDelete = true }
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.directory]) }
                }
            }

            Section("Try a search") {
                TextField("What would you ask?", text: $query)
                    .task(id: query) {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        searching = true
                        let found = await library.search(query, related: true)
                        guard !Task.isCancelled else { return }
                        hits = found
                        searching = false
                    }
                if searching {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Searching…")
                    }
                    .foregroundStyle(.secondary)
                } else if !query.isEmpty, hits.isEmpty {
                    Text(library.isEnabled ? "Nothing found." : "Turn the Library on to search.").foregroundStyle(.secondary)
                }
                ForEach(hits) { hit in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Image(systemName: hit.kind.symbol).foregroundStyle(.secondary)
                            Text(hit.title).fontWeight(.medium).lineLimit(1)
                            if let locator = hit.locator { Text(locator).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer()
                            Button("Open") { LibraryOpener.open(hit.ref) }.buttonStyle(.borderless)
                        }
                        Text(hit.text).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(library.isEnabled ? "Rebuild the Library's index?" : "Delete the Library's index?", isPresented: $confirmDelete) {
            Button(library.isEnabled ? "Rebuild" : "Delete", role: .destructive) { library.deleteIndex() }
        } message: {
            Text(library.isEnabled
                 ? "The index is deleted and read again from your folders, notes and conversations. Your files aren't touched."
                 : "The index file is deleted from this Mac. Your files, notes and conversations aren't touched.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        panel.message = "Choose folders for AgentX to index on this Mac."
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(add)
    }

    private func add(_ url: URL) {
        do {
            try library.addFolder(url)
            folderProblem = nil
        } catch {
            folderProblem = error.localizedDescription
        }
    }
}

/// Opens what a passage came from: the file, the note in Notes, or the conversation in AgentX.
@MainActor
enum LibraryOpener {
    static func open(_ ref: String) {
        if ref.hasPrefix("note:") {
            Task { try? await LibraryNotes.show(ref: ref) }
        } else if let sessionId = LibraryConversations.sessionId(ref: ref) {
            AppModel.shared.openSession(sessionId)
            AppModel.shared.showMainWindow()
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: ref))
        }
    }
}
