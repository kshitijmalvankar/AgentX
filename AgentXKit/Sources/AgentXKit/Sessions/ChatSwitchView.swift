import SwiftUI

/// Claude or ChatGPT for your next message, in the box of a chat that's under way.
struct EngineSwitch: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    /// Only your own chats on this Mac: not coding sessions, automations, or a long task that's under way.
    static func isShown(for c: Conversation, chatGPTReady: Bool) -> Bool {
        c.kind == .assistant && c.automationRunID == nil && (chatGPTReady || c.engine == .chatgpt)
    }

    var body: some View {
        let busy = conversation.isWorking || conversation.isLoadingHistory
        let task = model.tasks.task(forConversation: conversation.id, sessionId: conversation.sessionId) != nil
        Picker("Who answers next", selection: Binding {
            conversation.nextEngine ?? conversation.engine
        } set: { engine in
            conversation.nextEngine = engine == conversation.engine ? nil : engine
            conversation.isYourSwitch = conversation.nextEngine != nil
        }) {
            Text(ChatEngine.claude.name).tag(ChatEngine.claude)
            Text(ChatEngine.chatgpt.name).tag(ChatEngine.chatgpt)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .disabled(busy || task)
        .help(task ? "Claude is working on a long task here" : "Who answers your next message. The chat stays one chat.")
    }
}

/// Above the box: what the other assistant gets of this chat before it joins in, or a hint that it's the better one to ask.
struct ChatSwitchCard: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @Binding var draft: String
    /// What the next one hasn't seen (nil: nothing).
    let unseen: SharedChat?
    @Binding var share: Bool

    private var next: ChatEngine { conversation.nextEngine ?? conversation.engine }

    var body: some View {
        Group {
            if let shared = unseen?.asking(draft) {
                card(shared)
            } else if conversation.nextEngine == nil, !conversation.isWorking, EngineSwitch.isShown(for: conversation, chatGPTReady: model.chatGPT.isReady),
                      let suggestion = ChatSwitch.suggestion(for: draft, talkingTo: conversation.engine, in: model.chatSituation, chatGPTIsOut: model.chatGPT.isOut) {
                hint(suggestion)
            }
        }
        .readingColumn()
        .padding(.horizontal, 28)
        .animation(Motion.arrive, value: unseen == nil)
    }

    private func card(_ shared: SharedChat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.title(shared, for: next, isNew: conversation.part(of: next) == nil, share: share)).fontWeight(.medium)
                Spacer(minLength: 8)
                Toggle("Share this chat", isOn: $share).toggleStyle(.switch).controlSize(.mini)
            }
            if share {
                ScrollView {
                    Text(shared.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 130)
                .fixedSize(horizontal: false, vertical: true)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                Text(Self.footnote(shared, for: next)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.field))
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    static func title(_ shared: SharedChat, for engine: ChatEngine, isNew: Bool, share: Bool) -> String {
        guard share else { return "\(engine.name) gets only your message" }
        return isNew ? "\(engine.name) hasn't seen this chat yet. It gets this with your message:"
                     : "\(engine.name) missed \(SharedChat.count(shared.messages.count)). It gets this with your message:"
    }

    static func footnote(_ shared: SharedChat, for engine: ChatEngine) -> String {
        let older = shared.leftOut == 0 ? nil : "\(shared.leftOut) older \(shared.leftOut == 1 ? "message doesn't" : "messages don't") fit and \(shared.leftOut == 1 ? "stays" : "stay") out."
        let what = engine == .chatgpt ? "This goes to OpenAI with your message. What Claude's tools returned stays out."
                                      : "ChatGPT may be quoting web pages, so Claude will ask before anything that sends data out."
        return [older, what].compactMap { $0 }.joined(separator: " ")
    }

    private func hint(_ suggestion: ChatSwitch.Suggestion) -> some View {
        HStack(spacing: 8) {
            Text(text(suggestion)).foregroundStyle(.secondary)
            Button("Ask \(suggestion.engine.name)") {
                // The question that got no answer is asked again, unless you've typed another.
                if draft.isEmpty, let question = conversation.unanswered { draft = question }
                conversation.nextEngine = suggestion.engine
                conversation.isYourSwitch = false
            }
            .buttonStyle(.link)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.leading, 6)
        .padding(.top, 8)
        .transition(.opacity)
    }

    private func text(_ suggestion: ChatSwitch.Suggestion) -> String {
        switch suggestion {
        case .picture: return "Claude can't make pictures."
        case .mac: return "ChatGPT can't see or use your Mac."
        case .limit(let engine):
            let windows = engine == .claude ? model.usage.usage?.windows : model.chatGPT.usage?.windows
            let reset = windows?.first { $0.fraction >= 1 }?.resetLabel
            return "\(engine.name)'s limit is used up.\(reset.map { " It \($0)." } ?? "")"
        }
    }
}
