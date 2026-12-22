import SwiftUI

/// The models to choose from: the newest of each kind, then the older ones.
///
/// Claude Code's list has an entry of its own for "default", next to the model it stands for. Here that
/// model is there once, marked as the default. It's still "no choice made" when picked, so it moves along
/// when Claude Code's default does.
struct ModelChoices: Equatable {
    /// The model you get without choosing. Nil when the list doesn't say (ChatGPT's plan picks its own).
    let usual: ModelInfo?
    let newest: [ModelInfo]
    let older: [ModelInfo]

    init(_ models: [ModelInfo]) {
        func id(_ m: ModelInfo) -> String? { m.resolvedModel?.replacing(#/\[.*\]$/#, with: "") }
        let entry = models.first { $0.value == "default" }
        let listed = models.filter { $0.value != "default" }
        let usual = entry.flatMap(id).flatMap { wanted in listed.first { id($0) == wanted } }
        // The newest of a kind goes by a short name ("opus"), an older one by its full id.
        func isNew(_ m: ModelInfo) -> Bool { !m.value.hasPrefix("claude-") || m == usual }
        self.usual = usual
        newest = listed.filter(isNew)
        older = listed.filter { !isNew($0) }
    }

    /// Whether `m` is what a chat with this choice uses (nil: none made). A running chat says so with the
    /// full id ("claude-opus-5-6"), a choice from this menu with the short name ("opus").
    func isChosen(_ m: ModelInfo, _ choice: String?) -> Bool {
        guard let choice else { return m == usual }
        return (newest + older).model(choice) == m
    }

    /// What to store when you pick `m`.
    func value(for m: ModelInfo) -> String? { m == usual ? nil : m.value }

    func title(_ m: ModelInfo) -> String { m == usual ? "\(m.displayName) (default)" : m.displayName }
}

/// The model, how hard it thinks, and Ultracode: one quiet menu under the message field.
/// Changes apply to the running session right away, or to the next message.
struct ModelMenu: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    private var models: [ModelInfo] { conversation.engine == .chatgpt ? model.chatGPT.models : model.models }

    var body: some View {
        let choices = ModelChoices(models)
        Menu {
            Section("Model") {
                if choices.usual == nil {
                    toggle("Default", on: conversation.currentModel == nil) { pick(nil) }
                }
                ForEach(choices.newest) { row($0, choices) }
                if !choices.older.isEmpty {
                    Menu("Older Models") { ForEach(choices.older) { row($0, choices) } }
                }
            }
            Section("Thinking") {
                Menu("Effort: \(conversation.effort?.label ?? "Default")") {
                    toggle("Default", on: conversation.effort == nil) { pick(effort: nil) }
                    ForEach(EffortOption.levels(for: models.model(conversation.currentModel ?? "default"))) { level in
                        toggle(level.label, on: conversation.effort == level) { pick(effort: level) }
                    }
                }
                if conversation.kind == .coding {
                    Toggle(isOn: Binding(get: { conversation.ultracode },
                                         set: { on in Task { await model.sessions.setEffort(conversation.effort, ultracode: on, for: conversation) } })) {
                        Text("Ultracode")
                        Text("Works as a team of agents. Uses more of your plan.")
                    }
                }
            }
        } label: {
            Text(label)
        }
        .help("The model, and how hard it thinks. More effort uses more of your plan.")
    }

    /// "Opus 5.6 · High · Ultracode"
    private var label: String {
        let name = conversation.currentModel.map { models.model($0)?.displayName ?? $0 } ?? ModelChoices(models).usual?.displayName ?? "Default model"
        return [name, conversation.effort?.label, conversation.ultracode ? "Ultracode" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ m: ModelInfo, _ choices: ModelChoices) -> some View {
        toggle(choices.title(m), m.description, on: choices.isChosen(m, conversation.currentModel)) { pick(choices.value(for: m)) }
    }

    /// A menu row with a checkmark. Picking the one that's on keeps it on.
    private func toggle(_ title: String, _ subtitle: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in action() })) {
            Text(title)
            if let subtitle, !subtitle.isEmpty { Text(subtitle) }
        }
    }

    private func pick(_ choice: String?) {
        Task { await model.change(conversation, model: choice, effort: conversation.effort) }
    }

    private func pick(effort: EffortOption?) {
        Task { await model.change(conversation, model: conversation.currentModel, effort: effort) }
    }
}
