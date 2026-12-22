import SwiftUI

/// What Claude is doing on this Mac: what needs you, what's running, and your plan.
struct ClaudePage: View {
    let island: Island
    @Environment(AppModel.self) private var model
    @State private var listHeight: CGFloat = 60

    /// One line of the list.
    struct Work: Identifiable, Equatable {
        var id: String
        var title: String
        var detail: String
        var progress: Double?
        var isWaiting: Bool
        var isWorking: Bool
        /// Set when it runs in another app.
        var external: ExternalWork?
    }

    /// Long tasks first, then the other chats that are working. A chat with a long task is that task.
    static func work(tasks: [LongTask], conversations: [Conversation], elsewhere: [ExternalWork] = []) -> [Work] {
        let long = tasks.map { task in
            Work(id: task.sessionId ?? task.conversationID, title: task.title, detail: [task.progress.countLabel, task.statusLine].compactMap(\.self).joined(separator: " · "),
                 progress: task.progress.total > 0 ? task.progress.fraction : nil,
                 isWaiting: { if case .needsYou = $0 { true } else { false } }(task.status), isWorking: task.isWorking)
        }
        let taken = Set(tasks.flatMap { [$0.sessionId, $0.conversationID].compactMap(\.self) })
        let others = conversations.filter { c in
            (c.isWorking || c.sending != nil) && !taken.contains(c.id) && !(c.sessionId.map(taken.contains) ?? false)
        }.map { c in
            Work(id: c.sessionId ?? c.id, title: c.title, detail: c.kind == .coding ? c.projectName : "Chat", progress: nil,
                 isWaiting: c.liveState == .waiting, isWorking: true)
        }.sorted { $0.title < $1.title }
        let away = elsewhere.filter { !taken.contains($0.id) }.map { work in
            Work(id: work.id, title: work.title, detail: ["In \(work.session.appName)", work.folder].compactMap(\.self).joined(separator: " · "),
                 isWaiting: work.isWaiting, isWorking: !work.isWaiting, external: work)
        }
        return long + others + away
    }

    var body: some View {
        let approvals = model.sessions.approvals, finished = island.shownFinished(model), work = Self.work(tasks: model.tasks.active, conversations: model.sessions.liveOrStarting, elsewhere: model.sessions.externalWork)
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(approvals) { approval in
                        if approval.isQuestion, island.settings.answersHere {
                            QuestionCard(approval: approval, isOnIsland: true) { answer in
                                model.sessions.answer(approval, answer)
                                island.doneTyping()
                            }
                        } else {
                            QuickApproval(approval: approval, open: { answer in island.leave { $0.openConversation(of: answer) } })
                                .padding(12)
                                .background(.orange.opacity(0.14), in: .rect(cornerRadius: 16, style: .continuous))
                        }
                    }
                    ForEach(finished) { FinishedCard(island: island, work: $0) }
                    ForEach(work) { item in
                        WorkRow(item: item) {
                            if let work = item.external {
                                island.close()
                                model.openExternal(work)
                            } else {
                                island.leave { $0.openSession(item.id) }
                            }
                        }
                    }
                    if approvals.isEmpty, work.isEmpty, finished.isEmpty {
                        EmptyPage(symbol: "sparkle", title: "All quiet", detail: "Claude isn't working on anything.")
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight, 380))

            if let usage = model.usage.usage, !usage.windows.isEmpty {
                HStack(spacing: 18) {
                    ForEach(usage.windows.prefix(2)) { PlanBar(window: $0) }
                }
            }
            HStack(spacing: 8) {
                IslandButton("Ask", symbol: "sparkle") {
                    island.close()
                    LauncherController.shared.show()
                }
                IslandButton("New Chat", symbol: "bubble.left") { island.leave { $0.newChat() } }
                IslandButton("New Session", symbol: "terminal") { island.leave { $0.showNewSession = true } }
                Spacer(minLength: 0)
                // It can only stop what runs in AgentX.
                if work.contains(where: { $0.external == nil }) {
                    IslandButton("Stop All", symbol: "stop.fill") { Task { await model.stopEverything(source: "the island") } }
                }
            }
        }
    }
}

private struct WorkRow: View {
    let item: ClaudePage.Work
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                ActivityRing(style: item.isWaiting ? .glowing : item.progress.map { .progress($0) } ?? (item.isWorking ? .turning : .steady),
                             color: item.isWorking || item.isWaiting ? .orange : .gray, lineWidth: 3)
                    .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(item.detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(isHovered ? 0.7 : 0.25))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.white.opacity(isHovered ? 0.14 : 0.08), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .accessibilityHint(item.external.map { "Opens \($0.session.appName)" } ?? "Opens it in AgentX")
    }
}

private struct PlanBar: View {
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.label).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(Format.percent(window.fraction)).monospacedDigit().fontWeight(.semibold)
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(window.fraction >= 0.95 ? .red : window.fraction >= 0.8 ? .orange : .white)
                        .frame(width: max(5, area.size.width * min(1, window.fraction)))
                }
            }
            .frame(height: 5)
            Text(window.resetLabel ?? " ").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct IslandButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        (self.title, self.symbol, self.action) = (title, symbol, action)
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 11)
                .frame(height: 27)
                .background(.white.opacity(isHovered ? 0.2 : 0.11), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
    }
}
