import SwiftUI

/// How full the chat is and how much of your plan is used, at the end of the row under the message field.
/// A click shows both in full.
struct LimitsButton: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var isOpen = false

    private var context: ContextUsage? { conversation.engine == .claude ? conversation.context : nil }
    private var plan: PlanUsage? { conversation.engine == .chatgpt ? model.chatGPT.usage : model.usage.usage }

    var body: some View {
        if context != nil || plan?.highest != nil {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 14) {
                    if let context {
                        if let fraction = context.fraction {
                            Gauge(name: "Context", fraction: fraction)
                        } else {
                            Text("Context \(ContextUsage.short(context.used)) tokens")
                        }
                    }
                    if let used = plan?.highest { Gauge(name: "Plan", fraction: used) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help("How full this chat is, and how much of your plan you've used")
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                LimitsDetail(conversation: conversation, context: context, plan: plan, close: { isOpen = false })
            }
        }
    }

    /// A small ring and "Plan 61%".
    private struct Gauge: View {
        let name: String
        let fraction: Double

        var body: some View {
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 2.5)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(tint, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)
                Text("\(name) \(Format.percent(fraction))").monospacedDigit()
            }
            .animation(Motion.quick, value: fraction)
            .accessibilityElement(children: .combine)
        }

        private var tint: AnyShapeStyle {
            switch fraction {
            case 0.95...: AnyShapeStyle(.red)
            case 0.8...: AnyShapeStyle(.orange)
            default: AnyShapeStyle(.secondary)
            }
        }
    }
}

private struct LimitsDetail: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    let context: ContextUsage?
    let plan: PlanUsage?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let context {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("This chat").font(.headline)
                        Spacer()
                        Text(size(context)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    if let fraction = context.fraction { CapacityBar(fraction: fraction, height: 8) }
                    ForEach(context.parts) { part in
                        HStack {
                            Text(part.name).foregroundStyle(.secondary)
                            Spacer()
                            Text(ContextUsage.short(part.tokens)).monospacedDigit()
                        }
                        .font(.callout)
                    }
                    Text(explanation(context)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Sum Up Now") {
                        close()
                        Task { await model.sessions.send("/compact", in: conversation) }
                    }
                    .controlSize(.small)
                    .disabled(conversation.isWorking || !conversation.items.contains(where: \.isYours))
                    .help("Claude replaces the chat so far with a summary and goes on from that. It uses some of your plan.")
                }
            }
            if let plan, !plan.windows.isEmpty {
                if context != nil { Divider() }
                VStack(alignment: .leading, spacing: 8) {
                    Text(conversation.engine == .chatgpt ? "Your ChatGPT plan" : "Your Claude plan").font(.headline)
                    UsageMeter(usage: plan)
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        .task { if conversation.engine == .claude { await model.usage.refresh() } }
    }

    private func size(_ c: ContextUsage) -> String {
        c.max.map { "\(ContextUsage.short(c.used)) of \(ContextUsage.short($0))" } ?? "\(ContextUsage.short(c.used)) tokens"
    }

    private func explanation(_ c: ContextUsage) -> String {
        let rest = "A shorter chat also uses less of your plan per message."
        guard let at = c.compactsAt, let max = c.max else { return "Everything Claude keeps in mind here. " + rest }
        return "Everything Claude keeps in mind here. At \(Format.percent(Double(at) / Double(max))) it sums up the chat by itself and goes on. " + rest
    }
}
