import KeyboardShortcuts
import SwiftUI

/// The tabs that something else in AgentX opens.
enum SettingsTab: String, Hashable {
    case general, account, assistant, island, phone, memory, library, security, activity, diagnostics

    @MainActor @Observable final class Selection { var tab = SettingsTab.general }
    @MainActor static let selection = Selection()

    /// Show this tab, now or when Settings opens.
    @MainActor static func open(_ tab: SettingsTab) { selection.tab = tab }
}

struct SettingsView: View {
    @Bindable private var selection = SettingsTab.selection

    var body: some View {
        TabView(selection: $selection.tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) { GeneralSettings() }
            Tab("Account", systemImage: "person.crop.circle", value: SettingsTab.account) { AccountSettings() }
            Tab("Assistant", systemImage: "sparkles", value: SettingsTab.assistant) { AssistantSettings() }
            Tab("Island", systemImage: "macbook", value: SettingsTab.island) { IslandSettingsView() }
            Tab("Phone", systemImage: "iphone", value: SettingsTab.phone) { PhoneSettings() }
            Tab("Memory", systemImage: "brain", value: SettingsTab.memory) { MemorySettingsView() }
            Tab("Library", systemImage: "books.vertical", value: SettingsTab.library) { LibrarySettingsView() }
            Tab("Security", systemImage: "lock.shield", value: SettingsTab.security) { SecuritySettingsView() }
            Tab("Activity", systemImage: "list.bullet.rectangle", value: SettingsTab.activity) { ActivitySettingsView() }
            Tab("Diagnostics", systemImage: "stethoscope", value: SettingsTab.diagnostics) { DiagnosticsSettings() }
        }
        .frame(width: 760, height: 580)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PermissionModeOption.startKey) private var startMode: PermissionModeOption = .auto
    @AppStorage(ToolLocator.nodePathOverrideKey) private var nodeOverride = ""
    @AppStorage(ToolLocator.agentCorePathOverrideKey) private var coreOverride = ""

    var body: some View {
        Form {
            Section("Launcher") {
                KeyboardShortcuts.Recorder("Open the launcher:", name: .toggleLauncher)
                ShortcutClashNote(name: .toggleLauncher)
                Text("Ask the assistant from anywhere, or type /code <project> <task> to start a coding session.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Sessions") {
                Picker("New sessions start in", selection: $startMode) {
                    ForEach(PermissionModeOption.allCases) { Text($0.label).tag($0) }
                }
                Text("A session you continue keeps the mode it was last in, here or in another app. You can change it under the message field at any time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Agent engine") {
                LabeledContent("Status", value: model.client.statusMessage)
                LabeledContent("Agent SDK", value: model.client.sdkVersion ?? "—")
                Button("Restart Engine") { Task { await model.restartEngine() } }
            }
            Section("Programs") {
                LabeledContent("Node.js", value: model.client.paths?.node?.abbreviatingHome ?? "Not found")
                if let node = model.client.paths?.node, let trust = model.client.nodeTrust {
                    NodeTrustRow(node: node, trust: trust)
                }
                LabeledContent("agent-core", value: model.client.paths?.agentCore?.abbreviatingHome ?? "Not found")
                LabeledContent("claude CLI", value: model.client.paths?.claude?.abbreviatingHome ?? "Not found")
                TextField("Node.js path override", text: $nodeOverride, prompt: Text("Automatic"))
                TextField("agent-core path override", text: $coreOverride, prompt: Text("Automatic"))
                Text("Changes apply after Restart Engine.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Whether the engine's Node.js is trusted, and a way to trust one AgentX can't check
/// (Homebrew's isn't signed).
private struct NodeTrustRow: View {
    @Environment(AppModel.self) private var model
    let node: String
    let trust: NodeTrust.Verdict
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        LabeledContent("Node.js check") {
            HStack {
                Label(trust.label, systemImage: trust.isTrusted ? "checkmark.shield" : "exclamationmark.shield")
                    .foregroundStyle(trust.isTrusted ? Color.secondary : Color.orange)
                switch trust {
                case .untrusted:
                    Button("Trust This Node.js…") { confirming = true }
                case .trustedByYou:
                    Button("Stop Trusting") {
                        KeychainNodeTrust().remove(NodeTrust.resolve(node))
                        Task { await model.restartEngine() }
                    }
                default:
                    EmptyView()
                }
            }
        }
        .confirmationDialog("Trust this Node.js?", isPresented: $confirming) {
            Button("Trust and Restart Engine") {
                do {
                    try NodeTrust.trust(node)
                    Task { await model.restartEngine() }
                } catch let failure {
                    error = failure.localizedDescription
                }
            }
        } message: {
            Text("\(NodeTrust.resolve(node)) isn't signed by the Node.js project. AgentX will run its engine with this exact file. If the file changes (an update, or another program replacing it), AgentX asks again.")
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Claude Code login") {
                if let a = model.account?.account {
                    LabeledContent("Plan", value: a.planLabel)
                    LabeledContent("Email", value: a.email ?? "—")
                    LabeledContent("Organization", value: a.organization ?? "—")
                    LabeledContent("Provider", value: a.apiProvider ?? "—")
                } else {
                    Text(model.accountError ?? "Loading…").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Sign In / Switch Account…") { model.showLogin = true }
                    Button("Reload") { Task { await model.reloadAccount() } }
                }
            }
            ChatGPTAccountSection()
            Section {
                Text("AgentX uses the Claude Code login on this Mac and never stores credentials itself. Builds shared with other people will need their own Anthropic API key for the native chat, per Anthropic's Agent SDK terms; the Terminal tab always works with their own Claude login.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Every Mac tool the assistant has, and whether it asks first.
private struct AssistantSettings: View {
    private var areas: [(String, [MacTool])] {
        var order: [String] = []
        var byArea: [String: [MacTool]] = [:]
        for tool in MacToolbox.tools {
            if byArea[tool.area] == nil { order.append(tool.area) }
            byArea[tool.area, default: []].append(tool)
        }
        return order.map { ($0, byArea[$0]!) }
    }

    var body: some View {
        Form {
            PermissionsSection()
            ChatChoiceSection()
            LauncherSettingsSection()
            ScreenContextSection()
            Section {
                Text("Reading and creating things run on their own and appear as cards in the conversation. Sending, deleting, moving, quitting and running Shortcuts always ask you first. Other apps are used only when you've allowed one in that chat. macOS also asks once before AgentX can use Calendar, Reminders, Mail, Notes, Messages or System Events.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(areas, id: \.0) { area, tools in
                Section(area) {
                    ForEach(tools) { tool in
                        LabeledContent(tool.summary) {
                            Label(tool.tierLabel, systemImage: tool.risk == .ask || tool.name == "app_use" ? "hand.raised" : tool.risk == .create ? "plus.circle" : "eye")
                                .foregroundStyle(tool.risk == .ask ? .primary : .secondary)
                        }
                        .help(tool.description)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DiagnosticsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading) {
            Text("agent-core log").font(.headline)
            ScrollView {
                Text(model.client.recentLog.suffix(200).joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: Radius.inset))
        }
        .padding()
    }
}
