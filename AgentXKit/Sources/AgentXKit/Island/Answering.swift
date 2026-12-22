import AppKit
import SwiftUI

/// A session or chat Claude finished while you were somewhere else. You can answer it in the island.
struct FinishedWork: Identifiable, Equatable {
    /// The session's or chat's key.
    let id: String
    var title: String
    /// Claude's last words, in full.
    var text: String
    var isError = false
    var date = Date()

    /// nil when you stopped it yourself.
    init?(_ title: String, result: JSONValue, conversation: String) {
        let isError = result["is_error"]?.bool ?? false, text = (result["result"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if isError, text.isEmpty { return nil }
        self.init(id: conversation, title: title, text: text.isEmpty ? "Done" : text, isError: isError)
    }

    init(id: String, title: String, text: String, isError: Bool = false) {
        (self.id, self.title, self.text, self.isError) = (id, title, text, isError)
    }

    /// The newest first, each conversation once, and only the last few.
    static func adding(_ new: FinishedWork, to list: [FinishedWork]) -> [FinishedWork] {
        Array(([new] + list.filter { $0.id != new.id }).prefix(3))
    }
}

extension AppModel {
    /// Whether a message can simply go on in this conversation from the island. Not an automation's run,
    /// nor one you've switched to the other assistant: what it gets to see is shown in AgentX first.
    static func canAnswer(_ c: Conversation) -> Bool { c.automationRunID == nil && (c.nextEngine ?? c.engine) == c.engine }

    func conversation(_ key: String) -> Conversation? { sessions.conversations[key] ?? sessions.conversation(forSessionId: key) }
}

/// What Claude said when it finished, and a field to answer in.
struct FinishedCard: View {
    let island: Island
    let work: FinishedWork
    @Environment(AppModel.self) private var model
    @State private var textHeight: CGFloat = 20

    private var isExpanded: Bool { island.answering == work.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: isExpanded ? .top : .center, spacing: 13) {
                LightMark(symbol: work.isError ? "exclamationmark" : "checkmark", light: work.isError ? .failed : .claude, size: isExpanded ? 40 : 28)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: isExpanded ? 4 : 1) {
                    Text(work.title).font(.system(size: isExpanded ? 18 : 14, weight: isExpanded ? .bold : .semibold)).lineLimit(1)
                    if isExpanded {
                        ScrollView {
                            MarkdownText(text: work.text, size: 13.5)
                                .foregroundStyle(.white.opacity(0.85))
                                .onGeometryChange(for: CGFloat.self, of: \.size.height) { textHeight = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(textHeight, 170))
                    } else {
                        Text(IslandNotice.firstLine(of: work.text) ?? "Done").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    SmallButton(symbol: "arrow.up.forward.app", label: "Open in AgentX") { island.leave { $0.openSession(work.id) } }
                    SmallButton(symbol: "xmark", label: "Dismiss") { withAnimation(Motion.quick) { island.dismiss(work.id) } }
                }
            }
            .contentShape(.rect)
            .onTapGesture { withAnimation(Motion.quick) { island.answering = isExpanded ? nil : work.id } }
            if isExpanded { AnswerField(island: island, key: work.id, name: name) }
        }
    }

    private var name: String { model.conversation(work.id)?.engine.name ?? "Claude" }
}

/// Type an answer, or say it. Return sends.
private struct AnswerField: View {
    let island: Island
    let key: String
    let name: String
    @State private var voice = VoiceInput.shared
    @FocusState private var isTyping: Bool

    private var isListening: Bool { island.listeningFor == key }
    private var text: Binding<String> { Binding(get: { island.drafts[key] ?? "" }, set: { island.drafts[key] = $0 }) }
    private var isEmpty: Bool { text.wrappedValue.isBlank && !(isListening && !voice.text.isBlank) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 4) {
                Group {
                    if isListening {
                        Text(island.heard(key).isEmpty ? "Listening…" : island.heard(key))
                            .foregroundStyle(.white.opacity(island.heard(key).isEmpty ? 0.5 : 1))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField("Reply to \(name)…", text: text, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...5)
                            .focused($isTyping)
                            .onSubmit(send)
                            .onExitCommand { island.close() }
                    }
                }
                .font(.system(size: 14))
                .padding(.leading, 18)
                .padding(.vertical, 12)
                .contentShape(.rect)
                .onTapGesture(perform: type)
                SmallButton(symbol: isListening ? "stop.fill" : "mic.fill", label: isListening ? "Stop listening" : "Say your answer", tint: isListening ? .red : .white) {
                    Task { await island.toggleListening(for: key) }
                }
                .padding(.vertical, 7)
                SmallButton(symbol: "arrow.up", label: "Send", isStrong: !isEmpty, action: send)
                    .disabled(isEmpty)
                    .padding(.vertical, 7)
                    .padding(.trailing, 7)
            }
            .frosted(.rect(cornerRadius: 21, style: .continuous), isBright: isTyping || isListening)
            if let problem = island.answerProblem[key] { Text(problem).font(.system(size: 12)).foregroundStyle(IslandLight.claude.first).fixedSize(horizontal: false, vertical: true) }
        }
        .onChange(of: isTyping) { if isTyping { island.takeKeyboard() } }
    }

    private func type() {
        island.takeKeyboard()
        isTyping = true
    }

    private func send() { Task { await island.sendAnswer(to: key) } }
}

/// A round button inside a card.
private struct SmallButton: View {
    let symbol: String
    let label: String
    var tint = Color.white
    var isStrong = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isStrong ? .black : tint.opacity(isEnabled ? (isHovered ? 1 : 0.7) : 0.3))
                .frame(width: 28, height: 28)
                .background(.white.opacity(isStrong ? 1 : isHovered && isEnabled ? 0.18 : 0), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help(label)
        .accessibilityLabel(label)
    }
}
