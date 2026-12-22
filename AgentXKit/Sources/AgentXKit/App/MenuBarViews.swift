import SwiftUI

/// Menu bar icon: changes when Claude is working or needs you.
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let approvals = model.sessions.approvals.count
        let working = model.sessions.liveConversations.contains { $0.liveState == .running }
        Group {
            if approvals > 0 {
                Label("\(approvals)", systemImage: "hand.raised.fill")
            } else if AppChannel.current.isDev {
                // AgentX Dev's icon looks different so you can tell the two apart.
                Image(systemName: working ? "hammer.fill" : "hammer")
            } else {
                Image(systemName: working ? "sparkles" : "sparkle")
            }
        }
        // The status item always exists, so it's where the launcher gets a
        // way to reopen the main window after it was closed.
        .onAppear { model.openMainWindow = { openWindow(id: "main") } }
    }
}

/// The panel that drops down from the menu bar. It looks like the island and glows in the same light.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var island = Island.shared
    private static let width: CGFloat = 380

    var body: some View {
        let approvals = model.sessions.approvals, tasks = model.tasks.shown(), live = model.sessions.liveConversations
        let isBusy = !live.isEmpty || !approvals.isEmpty || tasks.contains { !$0.isOver }
        VStack(spacing: 0) {
            // With a lot going on it scrolls, and the buttons below stay where they are.
            AtMost(height: (NSScreen.main?.visibleFrame.height ?? 900) - 170) {
                ScrollView {
                    details(approvals: approvals, tasks: tasks, live: live, isBusy: isBusy).padding([.horizontal, .top], 18).frame(width: Self.width)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
            }
            actions(isBusy: isBusy).padding(.top, 16).padding([.horizontal, .bottom], 18)
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .frame(width: Self.width)
        .background { PanelLight(island: island) }
        .environment(\.colorScheme, .dark)
        .environment(\.isOnIsland, true)
        .tint(.white)
        .onAppear { model.system.beginWatching() }
        .onDisappear { model.system.endWatching() }
    }

    private func details(approvals: [ApprovalRequest], tasks: [LongTask], live: [Conversation], isBusy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(AppChannel.current.displayName).font(.system(size: 17, weight: .bold))
                if model.automations.isPaused {
                    Label("Automations paused", systemImage: "pause.circle")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.white.opacity(0.65))
                        .help("Automations are paused. Turn them back on in Automations.")
                }
                Spacer()
                Text(model.account?.account.planLabel ?? model.client.statusMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
            }

            ForEach(approvals) { approval in
                QuickApproval(approval: approval, open: answerInApp)
                    .padding(14)
                    .frosted(.rect(cornerRadius: 20, style: .continuous))
            }

            SystemGlance(monitor: model.system) { openMain(); model.section = .system }

            if let usage = model.usage.usage {
                line
                PlanGlance(usage: usage, light: .claude)
            }
            if model.chatGPT.isSignedIn, let usage = model.chatGPT.usage {
                PlanGlance(usage: usage, light: .calendar)
            }
            line

            if model.quitWhenTasksDone {
                HStack {
                    Label("Quits when the tasks are done", systemImage: "power").foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Button("Don't Quit") { model.quitWhenTasksDone = false }.secondaryButton()
                }
            }
            if !tasks.isEmpty {
                section("Long tasks") {
                    ForEach(tasks) { task in
                        row(task.title, detail: task.statusLine) { show(task.sessionId ?? task.conversationID) } badge: { TaskBadge(task: task) }
                    }
                }
            }
            if !live.isEmpty {
                section("Running") {
                    ForEach(live) { c in
                        row(c.title) { show(c.sessionId ?? c.id) } badge: { if let state = c.liveState { StateBadge(state: state) } }
                    }
                }
            }
            if !isBusy { Text("Nothing running.").foregroundStyle(.white.opacity(0.65)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(isBusy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if isBusy {
                Button("Stop Everything", systemImage: "stop.fill") {
                    Task { await model.stopEverything(source: "the menu bar") }
                }
                .secondaryButton()
                .help("Stop every running Claude session and long task, deny what's waiting, and pause automations (⌃⌥⌘. by default)")
            }
            HStack(spacing: 8) {
                Button("Ask…") { LauncherController.shared.show() }
                    .primaryButton()
                    .help("Open the launcher (⌥Space by default)")
                Button("New Chat") { openMain(); model.newChat() }
                    .secondaryButton()
                Button("New Session") { openMain(); model.showNewSession = true }
                    .secondaryButton()
            }
            HStack(spacing: 8) {
                Button("Open AgentX") { openMain() }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                Spacer()
                RoundButton(symbol: "gearshape.fill", label: "Settings") { NSApp.activate(); openSettings() }
                RoundButton(symbol: "power", label: "Quit") { NSApp.terminate(nil) }
            }
        }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fontWeight(.bold)
            content()
        }
    }

    private func row(_ title: String, detail: String? = nil, open: @escaping () -> Void, @ViewBuilder badge: () -> some View) -> some View {
        Button(action: open) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1) }
                }
                Spacer()
                badge()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func openMain() {
        model.restoreDockIcon()
        openWindow(id: "main")
        NSApp.activate()
    }

    private func show(_ key: String) {
        model.openSession(key)
        openMain()
    }

    /// A question is answered on its card in the session.
    private func answerInApp(_ approval: ApprovalRequest) {
        model.openConversation(of: approval)
        openMain()
    }
}

/// As tall as what's in it, up to a height.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// What's behind the panel: the island's black and its light, in the style you chose for it.
private struct PanelLight: View {
    let island: Island

    var body: some View {
        let style = island.settings.style
        ZStack {
            // With Glass, the window's own glass shows through.
            Color.black.opacity(style == .glass ? 0.6 : 1)
            if style != .black {
                // Claude's colours when there's nothing in the island.
                let light = island.light ?? .claude
                IslandGlow(light: light, isPanel: true).animation(.easeInOut(duration: 0.35), value: light)
            }
        }
    }
}

/// A plan's two main limits next to each other.
private struct PlanGlance: View {
    let usage: PlanUsage
    let light: IslandLight

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                ForEach(usage.windows.prefix(2)) { window in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(window.label).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Format.percent(window.fraction)).fontWeight(.bold).monospacedDigit()
                        }
                        Capsule().fill(.white.opacity(0.14))
                            .overlay(alignment: .leading) {
                                GeometryReader { bar in
                                    Capsule().fill(LinearGradient(colors: colors(window), startPoint: .leading, endPoint: .trailing))
                                        .frame(width: window.fraction > 0 ? max(bar.size.height, bar.size.width * min(1, window.fraction)) : 0)
                                }
                            }
                            .frame(height: 6)
                        if let reset = window.resetLabel { Text(reset).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let highest = usage.highest, highest >= 0.8 {
                StatusLabel(level: highest >= 0.95 ? .critical : .warning,
                            text: highest >= 0.95 ? "At your plan limit" : "Close to your plan limit")
            }
        }
        .font(.system(size: 12))
    }

    private func colors(_ window: UsageWindow) -> [Color] {
        let light = window.fraction >= 0.95 ? .failed : light
        return [light.first, light.second]
    }
}

/// "Claude wants to run …" in the menu bar and the island, with Allow and Deny.
struct QuickApproval: View {
    let approval: ApprovalRequest
    /// Show it in its session: a question to answer, or more than fits here.
    let open: (ApprovalRequest) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.isOnIsland) private var isOnIsland

    var body: some View {
        let brief = ToolPresentation.brief(name: approval.toolName, input: approval.input, cwd: approval.cwd)
        VStack(alignment: .leading, spacing: 6) {
            Text(approval.headline).font(isOnIsland ? .system(size: 16, weight: .bold) : .callout).lineLimit(2)
            if let brief, !brief.isEmpty {
                Text(brief)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if approval.isQuestion {
                    Spacer()
                    Button("Answer…") { open(approval) }.primaryButton()
                } else {
                    Button("Deny") { model.sessions.answer(approval, .deny()) }.secondaryButton()
                    Spacer()
                    // Only what you can see here in full can be allowed here.
                    if brief != nil {
                        Button("Allow") { model.sessions.answer(approval, .allow) }.primaryButton()
                    } else {
                        Button("Review…") { open(approval) }.primaryButton()
                    }
                }
            }
        }
    }
}
