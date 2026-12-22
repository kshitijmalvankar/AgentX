import SwiftUI

/// What Claude is doing on this Mac: what needs you, what's running, and your plan.
struct ClaudePage: View {
    let island: Island
    @Environment(AppModel.self) private var model
    @State private var listHeight: CGFloat = 60
    /// Room for the light around a symbol, which the list would cut off.
    private static let glow: CGFloat = 12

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
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(approvals) { approval in
                        if approval.isQuestion, island.settings.answersHere {
                            QuestionCard(approval: approval) { answer in
                                model.sessions.answer(approval, answer)
                                island.doneTyping()
                            }
                        } else {
                            QuickApproval(approval: approval, open: { answer in island.leave { $0.openConversation(of: answer) } })
                                .padding(14)
                                .frosted(.rect(cornerRadius: 20, style: .continuous))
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
                        EmptyPage(symbol: "sparkle", light: .claude, title: "All quiet", detail: "Claude isn't working on anything.")
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                .padding(Self.glow)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight, 380) + Self.glow * 2)
            .padding(-Self.glow)

            HStack(spacing: 16) {
                if let usage = model.usage.usage {
                    ForEach(usage.windows.prefix(2)) { PlanRing(window: $0) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    // It can only stop what runs in AgentX.
                    if work.contains(where: { $0.external == nil }) {
                        RoundButton(symbol: "stop.fill", label: "Stop everything Claude is doing in AgentX") { Task { await model.stopEverything(source: "the island") } }
                    }
                    RoundButton(symbol: "terminal", label: "New session") { island.leave { $0.showNewSession = true } }
                    RoundButton(symbol: "square.and.pencil", label: "New chat") { island.leave { $0.newChat() } }
                    IslandButton("Ask", symbol: "sparkle") {
                        island.close()
                        LauncherController.shared.show()
                    }
                }
                .layoutPriority(1)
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
            HStack(spacing: 13) {
                ActivityRing(style: item.isWaiting ? .glowing : item.progress.map { .progress($0) } ?? (item.isWorking ? .turning : .steady),
                             color: item.isWorking || item.isWaiting ? IslandLight.claude.first : .gray, lineWidth: 3.5)
                    .frame(width: 26, height: 26)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(item.detail).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(isHovered ? 0.8 : 0.3)).padding(.trailing, 6)
            }
            .padding(.vertical, 6)
            .background(.white.opacity(isHovered ? 0.1 : 0), in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .accessibilityHint(item.external.map { "Opens \($0.session.appName)" } ?? "Opens it in AgentX")
    }
}

/// One of your plan's limits as a small ring. When it's nearly used up it says when it starts over.
private struct PlanRing: View {
    let window: UsageWindow

    var body: some View {
        let isNearlyUsed = window.fraction >= 0.8
        HStack(spacing: 8) {
            AnimatedRing(fraction: window.fraction, color: window.fraction >= 0.95 ? .red : isNearlyUsed ? IslandLight.claude.first : .white, lineWidth: 3.2)
                .frame(width: 22, height: 22)
                .padding(1.6)
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.percent(window.fraction)).font(.system(size: 13, weight: .bold)).monospacedDigit()
                Text(isNearlyUsed ? window.resetLabel ?? name : name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.62))
            }
            .lineLimit(1)
        }
        .help([window.label, window.resetLabel].compactMap(\.self).joined(separator: ", "))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.label): \(Format.percent(window.fraction)) used, \(window.resetLabel ?? "")")
    }

    private var name: String { window.label.replacingOccurrences(of: " limit", with: "") }
}

/// A round button with only a symbol.
struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .frame(width: 32, height: 32)
                .frosted(.circle, isBright: isHovered)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
        .help(label)
        .accessibilityLabel(label)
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
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 13)
                .frame(height: 32)
                .frosted(.capsule, isBright: isHovered)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.quick) { isHovered = hovering } }
    }
}
