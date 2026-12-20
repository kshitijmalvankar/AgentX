import QuickLook
import SwiftUI

/// Settings → Account → ChatGPT.
struct ChatGPTAccountSection: View {
    @Environment(AppModel.self) private var model

    private var store: ChatGPTStore { model.chatGPT }

    var body: some View {
        Section {
            switch store.setup {
            case .checking:
                LabeledContent("Codex") { ProgressView().controlSize(.small) }
            case .missing:
                LabeledContent("Codex", value: "Not installed")
                Text("ChatGPT answers through Codex, OpenAI's own program. Install it in Terminal with this command, then check again:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Text("npm install -g @openai/codex").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button("Check Again") { store.check() }
                }
            case .untrusted(let path, let why):
                Label("The Codex at \(path.abbreviatingHome) isn't the program OpenAI signed, so AgentX won't run it (\(why)).", systemImage: "exclamationmark.shield")
                    .foregroundStyle(.orange)
                Button("Check Again") { store.check() }
            case .ready:
                account
            }
            if let error = store.error { Text(error).font(.callout).foregroundStyle(.red) }
        } header: {
            Text("ChatGPT")
        } footer: {
            Text("ChatGPT sees only what you write to it and today's date. If you bring it into a chat with Claude, it also gets what was said so far: you see that text first and can leave it out. It can search the web and make pictures. It can't see or use your Mac, files, Library or memories. Codex keeps your sign-in in the Keychain; AgentX never sees it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: store.setup) { await store.refreshIfNeeded() }
    }

    @ViewBuilder private var account: some View {
        if store.isSignedIn {
            LabeledContent("Plan", value: store.planLabel)
            if let email = store.email { LabeledContent("Email", value: email) }
            if let usage = store.usage, !usage.windows.isEmpty { UsageMeter(usage: usage) }
            HStack {
                Button("Sign Out") { Task { await store.signOut() } }
                Button("Reload") { Task { await store.refresh() } }
                if store.isLoading { ProgressView().controlSize(.small) }
            }
        } else if store.isSigningIn {
            HStack {
                ProgressView().controlSize(.small)
                Text("Finish signing in on OpenAI's page in your browser.")
                Spacer()
                Button("Cancel") { Task { await store.cancelSignIn() } }
            }
        } else {
            HStack {
                Text("Use your ChatGPT plan in Chats, next to Claude.")
                Spacer()
                Button("Sign In with ChatGPT…") { Task { await store.signIn() } }
            }
        }
    }
}

/// Settings → Assistant → Claude or ChatGPT.
struct ChatChoiceSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ChatChoiceSettings.onKey) private var isOn = true
    @AppStorage(ChatChoiceSettings.everydayKey) private var everyday = ChatChoiceSettings.Everyday.claudeFirst.rawValue
    @AppStorage(ChatChoiceSettings.limitKey) private var limit = ChatChoiceSettings.defaultLimit
    @AppStorage(ChatChoiceSettings.fallbackKey) private var fallsBack = true
    @AppStorage(ChatChoiceSettings.modelKey) private var matchesModel = true
    @AppStorage(ChatChoiceSettings.learnKey) private var learns = true

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let AgentX choose for new chats")
                    Text("Apple's on-device model sorts your question on this Mac as you type. You see who will answer before you send, and one click changes it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if isOn {
                Picker("Everyday questions", selection: $everyday) {
                    ForEach(ChatChoiceSettings.Everyday.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if everyday == ChatChoiceSettings.Everyday.claudeFirst.rawValue {
                    Picker("Switch to ChatGPT at", selection: $limit) {
                        ForEach([0.5, 0.6, 0.7, 0.8, 0.9], id: \.self) { Text("\(Int($0 * 100))% of Claude's 5-hour limit").tag($0) }
                    }
                }
                Toggle(isOn: $matchesModel) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Match the model to the question")
                        Text("A quick question gets a smaller, faster Claude model, and a hard one gets Opus with more effort. Anything about you or your Mac keeps your usual model.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $learns) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Learn from what I change")
                        Text("When you pick the other assistant or another model twice for the same subject, AgentX starts with that. It keeps a count for each subject on this Mac, not your questions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if learns { learned }
            }
            Toggle(isOn: $fallsBack) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask ChatGPT when Claude's limit runs out")
                    Text("Only for a question that isn't personal, in a chat ChatGPT has already seen the rest of. Otherwise you see what it would get and send it yourself.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !model.chatGPT.isSignedIn {
                Text("ChatGPT isn't connected, so every chat goes to Claude. Connect it in Account.").font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Claude or ChatGPT")
        } footer: {
            Text("Anything about you or your Mac goes to Claude, and so does anything AgentX isn't sure about. Pictures go to ChatGPT. Code and careful work go to Claude, unless you usually pick ChatGPT for the subject or Claude's limit is used up.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// "Cooking: ChatGPT", each with a way to forget it.
    @ViewBuilder private var learned: some View {
        let habits = model.chatHabits
        if habits.learned.isEmpty {
            Text("Nothing learned yet.").font(.callout).foregroundStyle(.secondary)
        } else {
            ForEach(habits.learned, id: \.subject) { subject, what in
                LabeledContent(subject.name.prefix(1).uppercased() + subject.name.dropFirst()) {
                    HStack(spacing: 10) {
                        Text(what)
                        Button("Forget") { habits.forget(subject) }.buttonStyle(.link)
                    }
                }
            }
            Button("Forget Everything It Learned") { habits.forgetAll() }
        }
    }
}

/// The small name above what ChatGPT wrote, so you always know what came from OpenAI.
struct EngineMark: View {
    let engine: ChatEngine

    var body: some View {
        Text(engine.name)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A picture ChatGPT made: click to see it large, save it, or copy it.
struct PictureView: View {
    let path: String
    let description: String
    @State private var image: NSImage?
    @State private var missing = false
    @State private var preview: URL?
    @State private var copied = false

    private var url: URL? { ChatGPTFiles.standard.picture(at: path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image {
                Button { preview = url } label: {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(.rect(cornerRadius: Radius.field))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: 420, maxHeight: 420, alignment: .leading)
                .help("Show it larger")
                .accessibilityLabel(description.isEmpty ? "Picture made by ChatGPT" : description)
                HStack(spacing: 12) {
                    Button("Save…", systemImage: "square.and.arrow.down", action: save)
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                }
                .buttonStyle(.borderless)
                .font(.callout)
            } else if missing {
                Label("This picture isn't on this Mac any more.", systemImage: "photo.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                RoundedRectangle(cornerRadius: Radius.field).fill(.quaternary).frame(width: 420, height: 420)
            }
        }
        .quickLookPreview($preview)
        .task(id: path) {
            let loaded = await Self.load(url)
            image = loaded.map { NSImage(cgImage: $0.image, size: .zero) }
            missing = loaded == nil
        }
    }

    private struct Loaded: @unchecked Sendable { let image: CGImage }

    /// Small enough for the chat (the file can be several megabytes), read off the main thread.
    private static func load(_ url: URL?) async -> Loaded? {
        guard let url else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return Loaded(image: image)
        }.value
    }

    private func copy() {
        guard let url, let full = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([full])
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func save() {
        guard let url else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.fileName(for: description) + "." + url.pathExtension
        panel.canCreateDirectories = true
        panel.begin { answer in
            guard answer == .OK, let target = panel.url else { return }
            do {
                try Data(contentsOf: url).write(to: target)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// "A small, charming watercolor of a fox sitting and reading" → "A small charming watercolor of a fox".
    static func fileName(for description: String) -> String {
        let words = description.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-")).inverted).filter { !$0.isEmpty }
        let name = words.prefix(7).joined(separator: " ")
        return name.isEmpty ? "ChatGPT picture" : String(name.prefix(60))
    }
}
