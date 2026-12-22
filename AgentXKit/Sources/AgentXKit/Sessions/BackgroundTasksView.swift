import SwiftUI

/// One thing that ran beside the chat: its name, and how long it took or how it ended. Click for what it wrote.
struct BackgroundTaskRow: View {
    let task: SideTask
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(.tertiary).frame(width: 16)
                    Text(task.title).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 8)
                    ending.font(.callout).monospacedDigit().fixedSize()
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(task.title)
            .accessibilityLabel("\(task.title), \(spoken)")

            if expanded {
                BackgroundTaskDetail(task: task).padding([.horizontal, .bottom], 12)
            }
        }
        .background(Color.secondary.opacity(hovering ? 0.12 : 0.08), in: .rect(cornerRadius: Radius.inset))
    }

    private var symbol: String {
        switch task.kind {
        case .command: "terminal"
        case .helper: "person.2"
        case .message: "bubble.left"
        }
    }

    @ViewBuilder private var ending: some View {
        switch task.state {
        case .running: ProgressView().controlSize(.mini)
        case .failed: Text("Failed").foregroundStyle(.red)
        case .stopped: Text("Stopped").foregroundStyle(.secondary)
        case .done:
            if let seconds = task.seconds { Text(SideTask.time(seconds)).foregroundStyle(.secondary) } else if task.kind != .message { Text("Done").foregroundStyle(.secondary) }
        }
    }

    private var spoken: String {
        switch task.state {
        case .running: "running"
        case .failed: "failed"
        case .stopped: "stopped"
        case .done: task.seconds.map { "done in \(SideTask.time($0))" } ?? "done"
        }
    }
}

/// The command and what it printed, or what a helper reported.
private struct BackgroundTaskDetail: View {
    let task: SideTask
    /// Nil until it's been looked for.
    @State private var output: String??

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let command = task.command { OutputBlock(text: "$ " + command, isError: false, maxLines: 12) }
            if let report = task.report {
                MarkdownText(text: report)
            } else if let text = output {
                if let text, !text.isEmpty { OutputBlock(text: text, isError: false, maxLines: 400) } else { note(text == nil ? "Its output isn't kept anymore." : "It printed nothing.") }
            } else if task.state == .running {
                note("Still running.")
            }
            if let code = task.exitCode, code != 0 { note("It ended with exit code \(code).") }
        }
        .font(.callout)
        .task {
            guard task.report == nil, task.state != .running else { return }
            guard let path = task.outputPath else { return output = .some(nil) }
            output = .some(await Task.detached { SideTask.output(at: path) }.value)
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

/// Everything Claude left running in this chat, newest first. Only there once there's something.
struct BackgroundTasksButton: View {
    let tasks: [SideTask]
    /// Some app has this chat open. What never said it ended isn't running once nobody has.
    let isOpen: Bool
    @State private var isShowing = false

    var body: some View {
        let running = isOpen ? tasks.count { $0.state == .running } : 0, shown = tasks.filter { isOpen || $0.state != .running }
        if !shown.isEmpty {
            Button { isShowing = true } label: {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(running > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .symbolEffect(.pulse, isActive: running > 0)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Background tasks")
            .help(running > 0 ? "Background tasks: \(running) running" : "Background tasks")
            .popover(isPresented: $isShowing, arrowEdge: .bottom) { BackgroundTaskList(tasks: shown.reversed()) }
        }
    }
}

struct BackgroundTaskList: View {
    let tasks: [SideTask]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Background tasks").font(.headline)
            UpTo(height: 420) {
                ScrollView {
                    LazyVStack(spacing: 6) { ForEach(tasks) { BackgroundTaskRow(task: $0) } }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(14)
        .frame(width: 440)
    }
}
