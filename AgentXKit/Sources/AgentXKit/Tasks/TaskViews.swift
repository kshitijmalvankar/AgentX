import SwiftUI

/// At the top of a conversation that works on a long task: the goal, where it got
/// to, how long it has worked, and Pause / Resume / Stop.
struct TaskBanner: View {
    @Environment(AppModel.self) private var model
    let task: LongTask

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: task.isWorking)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.goal)
                        .fontWeight(.medium)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Text(task.statusLine)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                controls
            }
            if task.progress.total > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: task.progress.fraction)
                        .tint(tint)
                    Text(task.progress.countLabel ?? "")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Text(details)
                .font(.caption)
                .foregroundStyle(.tertiary)
            if case .finished(let summary, _) = task.status {
                // The opening of Claude's summary: the whole of it is its last message below.
                let opening = Self.firstParagraph(summary)
                Text(Self.markdown(opening.isEmpty ? summary : opening))
                    .outsideContent()
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .padding(.top, 2)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08))
        .animation(Motion.arrive, value: task.progress.done)
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 6) {
            if task.isActive {
                Button("Pause", systemImage: "pause.fill") { Task { await model.taskRunner.pause(task.id) } }
                    .help("Pause the task. It carries on when you press Resume.")
                Button("Stop", systemImage: "stop.fill") { Task { await model.taskRunner.stop(task.id) } }
                    .help("Stop the task for good. The conversation stays.")
            } else if !task.isOver {
                Button("Resume", systemImage: "play.fill") { Task { await model.taskRunner.resume(task.id) } }
                    .help("Carry on with the task")
                Button("Stop", systemImage: "stop.fill") { Task { await model.taskRunner.stop(task.id) } }
            } else {
                if case .stopped = task.status {
                    Button("Resume", systemImage: "play.fill") { Task { await model.taskRunner.resume(task.id) } }
                        .help("Start the task again where it left off")
                }
                Button("Hide", systemImage: "xmark") { model.tasks.remove(task.id) }
                    .help("Hide this. The conversation stays.")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    /// Up to the first blank line or list.
    static func firstParagraph(_ text: String) -> String {
        var lines: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if lines.isEmpty { continue } else { break }
            }
            lines.append(line)
        }
        return lines.joined(separator: " ")
    }

    /// Bold, code and links shown as such.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    /// "Worked 1 h 20 min · No time limit · Started 9:40 am"
    private var details: String {
        var parts = ["Worked \(task.workTimeLabel)"]
        if let limit = task.limits.maxWorkMinutes {
            parts.append("Limit \(LongTask.Limits.describe(minutes: limit))")
        }
        parts.append("Started \(task.startedAt.formatted(.relative(presentation: .named)))")
        return parts.joined(separator: " · ")
    }

    private var symbol: String { Self.symbol(for: task) }
    private var tint: Color { Self.tint(for: task) }

    static func symbol(for task: LongTask) -> String {
        switch task.status {
        case .working: "checklist"
        case .needsYou: "hand.raised.fill"
        case .waitingForPlan: "hourglass"
        case .paused: "pause.circle"
        case .finished(_, let blocked): blocked ? "exclamationmark.circle" : "checkmark.circle.fill"
        case .stopped: "stop.circle"
        }
    }

    static func tint(for task: LongTask) -> Color {
        switch task.status {
        case .working: .blue
        case .needsYou, .waitingForPlan: .orange
        case .paused, .stopped: .secondary
        case .finished(_, let blocked): blocked ? .orange : .green
        }
    }
}

/// A short status capsule for a task, for lists (dashboard, menu bar).
struct TaskBadge: View {
    let task: LongTask

    var body: some View {
        Label(label, systemImage: TaskBanner.symbol(for: task))
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(TaskBanner.tint(for: task).opacity(0.18), in: .capsule)
            .foregroundStyle(TaskBanner.tint(for: task))
    }

    private var label: String {
        switch task.status {
        case .working: task.progress.countLabel ?? "Working"
        case .needsYou: "Needs you"
        case .waitingForPlan(let until): "Resumes \(until.formatted(date: .omitted, time: .shortened))"
        case .paused: "Paused"
        case .finished(_, let blocked): blocked ? "Blocked" : "Done"
        case .stopped: "Stopped"
        }
    }
}

/// "Keep Going Until Done…": turn a conversation into a long task.
struct TaskSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation

    @State private var goal = ""
    @State private var minutes: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keep Going Until It's Done").font(.title2.bold())
            Text("Claude works on this without stopping to report back. It asks you only when it can't go on, and tells you when it's done.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("What should be done?").font(.headline)
                TextEditor(text: $goal)
                    .font(.body)
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.field))
            }

            TaskLimitsPicker(minutes: $minutes)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.secondaryButton()
                    .keyboardShortcut(.cancelAction)
                Button("Start", action: start)
                    .primaryButton()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || conversation.isWorking)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { if goal.isEmpty { goal = lastPrompt } }
    }

    /// Your last message, as a starting point for the goal.
    private var lastPrompt: String {
        for item in conversation.items.reversed() {
            if case .user(let text) = item.kind, !text.isEmpty { return text }
        }
        return ""
    }

    private func start() {
        let (goal, minutes) = (goal, minutes)
        dismiss()
        Task { await model.taskRunner.makeTask(of: conversation, goal: goal, limits: .init(maxWorkMinutes: minutes)) }
    }
}

/// The time limit, and a line on what happens at your plan's limits.
struct TaskLimitsPicker: View {
    @Binding var minutes: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Time limit", selection: $minutes) {
                ForEach(LongTask.Limits.timeChoices, id: \.self) { choice in
                    Text(LongTask.Limits.describe(minutes: choice)).tag(choice)
                }
            }
            .fixedSize()
            Text("If your plan's 5-hour limit runs out, it waits and carries on. It stops when your weekly usage reaches 75%. The Mac stays awake while it works.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
