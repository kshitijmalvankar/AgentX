import MarkdownUI
import SwiftUI

/// Claude's reply text, rendered as Markdown.
struct MarkdownText: View {
    let text: String
    /// Smaller where there's little room.
    var size: CGFloat?

    var body: some View {
        Markdown(text)
            .markdownTheme(size.map { size in Theme.agentX.text { ForegroundColor(.primary); FontSize(size) } } ?? .agentX)
            .outsideContent()
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One tool call as a quiet activity line ("Changed appearance · Dark").
/// Click to see the details (diff, command, output).
struct ToolCallCard: View {
    let call: ToolCall
    let cwd: String
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        let activity = ToolPresentation.outcome(of: call, cwd: cwd) ?? ToolPresentation.activity(name: call.name, input: call.input, cwd: cwd)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    status.frame(width: 16)
                    (Text(title(activity.title)).foregroundStyle(call.isError ? Color.red : Color.secondary)
                        + Text(activity.detail.isEmpty ? "" : "  \(activity.detail)").foregroundStyle(Color.secondary.opacity(0.7)))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.tertiary)
                        .opacity(hovering || expanded ? 1 : 0)
                }
                .font(.callout)
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(hovering ? Color.secondary.opacity(0.08) : .clear, in: .rect(cornerRadius: Radius.inset))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("\(ToolPresentation.displayName(call.name)): \(activity.title) \(activity.detail)")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ToolInputView(name: call.name, input: call.input)
                    if let result = call.result, !result.isEmpty {
                        OutputBlock(text: result, isError: call.isError)
                    }
                }
                .font(.callout)
                .padding(.leading, 32)
                .padding(.bottom, 4)
            }
        }
        .padding(.horizontal, -8)   // line the text up with the reply text
    }

    /// Pictures take about half a minute, so say how it's going.
    private func title(_ usual: String) -> String {
        guard call.name == "MakePicture" else { return usual }
        return !call.isFinished ? "Making a picture…" : call.isError ? "Couldn't make the picture" : usual
    }

    @ViewBuilder private var status: some View {
        if !call.isFinished {
            ProgressView().controlSize(.mini)
        } else if call.isError {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        } else {
            Image(systemName: ToolPresentation.symbol(for: call.name)).foregroundStyle(.tertiary)
        }
    }
}

/// Human-friendly rendering of a tool's input (diffs for edits, the command for Bash, ...).
struct ToolInputView: View {
    let name: String
    let input: JSONValue
    /// Labelled rows instead of JSON, for tools whose input isn't code (approval cards).
    var plain = false
    /// All of it, nothing cut (approval cards: you can't approve what you can't see).
    var whole = false

    var body: some View {
        switch name {
        case "Edit":
            diff(input)
        case "MultiEdit":
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array((input["edits"]?.array ?? []).enumerated()), id: \.offset) { _, edit in
                    diff(edit)
                }
            }
        case "Write":
            OutputBlock(text: input["content"]?.string ?? "", isError: false, maxLines: whole ? nil : 40)
        case "Bash":
            OutputBlock(text: "$ " + (input["command"]?.string ?? ""), isError: false, maxLines: whole ? nil : 60)
        case "ExitPlanMode":
            PlanDocument(plan: input["plan"]?.string ?? "", path: input["planFilePath"]?.string)
        case "AskUserQuestion":
            QuestionsAnswered(input: input)
        case "TodoWrite":
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array((input["todos"]?.array ?? []).enumerated()), id: \.offset) { _, todo in
                    let status = todo["status"]?.string
                    Label(todo["content"]?.string ?? "", systemImage: status == "completed" ? "checkmark.square" : status == "in_progress" ? "arrow.right.square" : "square")
                }
            }
        default:
            if plain { InputFields(input: input) } else { OutputBlock(text: input.prettyPrinted(), isError: false, maxLines: whole ? nil : 30) }
        }
    }

    @ViewBuilder private func diff(_ edit: JSONValue) -> some View {
        let old = edit["old_string"]?.string ?? "", new = edit["new_string"]?.string ?? ""
        if whole {
            UpTo(height: 320) { ScrollView { DiffView(old: ToolPresentation.visible(old), new: ToolPresentation.visible(new), maxLines: 3_000) } }
        } else {
            DiffView(old: old, new: new)
        }
    }
}

/// As tall as what's in it, up to a height (then what's in it scrolls).
struct UpTo: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Monospaced, scrollable text (tool output, file contents).
struct OutputBlock: View {
    let text: String
    let isError: Bool
    /// Nil: all of it, for approving. Lines wrap, so nothing hides off to the side.
    var maxLines: Int? = 60

    /// More than this is slow to draw, and says so.
    static let mostCharacters = 100_000

    static func shown(_ text: String, maxLines: Int?) -> String {
        guard let maxLines else {
            let whole = ToolPresentation.visible(String(text.prefix(mostCharacters)))
            let left = text.count - mostCharacters
            return left > 0 ? whole + "\n\n… \(left.formatted()) more characters that don't fit here. Don't allow this unless you know what they are." : whole
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(maxLines).joined(separator: "\n"), cut = String(shown.prefix(12_000))
        if cut.count < shown.count { return cut + "\n… more" }
        return lines.count > maxLines ? shown + "\n… \(lines.count - maxLines) more lines" : shown
    }

    var body: some View {
        let shown = Self.shown(text, maxLines: maxLines), lines = shown.count { $0.isNewline } + 1
        VStack(alignment: .leading, spacing: 4) {
            UpTo(height: 260) {
                ScrollView(maxLines == nil ? .vertical : [.vertical, .horizontal]) {
                    Text(shown)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(isError ? .red : .primary)
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(.background.opacity(0.6), in: .rect(cornerRadius: Radius.inset))
            if maxLines == nil, lines > 15 || shown.count > 1_500 {
                Text(lines > 15 ? "\(lines) lines. Scroll to see all of it." : "Scroll to see all of it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Shown on a conversation that has read untrusted content.
struct TaintBadge: View {
    let reason: String

    var body: some View {
        Label("Untrusted content", systemImage: "checkmark.shield")
            .labelStyle(.iconOnly)
            .foregroundStyle(.orange)
            .help("This conversation read \(reason). Anything that could send your data out now asks first.")
            .accessibilityLabel("Read untrusted content: \(reason)")
    }
}

/// "Claude wants to run …" with Allow / Always allow / Deny.
struct ApprovalCard: View {
    let approval: ApprovalRequest
    let answer: (ApprovalAnswer) -> Void
    /// Nil: shown when the sentence above doesn't say everything.
    @State private var wantsDetails: Bool?
    @State private var denyReason = ""
    @State private var showDenyReason = false

    var body: some View {
        switch approval.toolName {
        // A plan to approve, and questions to answer, aren't permissions: they get their own cards.
        case "ExitPlanMode": PlanApprovalCard(approval: approval, answer: answer)
        case "AskUserQuestion": QuestionCard(approval: approval, answer: answer)
        default: permissionCard
        }
    }

    /// AgentX's own words for the request; for a tool it doesn't know, Claude Code's title
    /// ("Claude wants to read foo.txt") without the "Claude wants to" the card already says.
    private func title(_ request: (title: String, detail: String?)) -> String {
        guard request.title == ToolPresentation.displayName(approval.toolName), let given = approval.title else { return request.title }
        let rest = given.hasPrefix("Claude wants to ") ? String(given.dropFirst("Claude wants to ".count)) : given
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    private var showDetails: Bool {
        wantsDetails ?? ToolPresentation.leavesOut(name: approval.toolName, input: approval.input, cwd: approval.cwd)
    }

    /// Code is the point of these, so it shows; for everything else the sentence says it.
    private var showsCode: Bool { ["Bash", "Edit", "MultiEdit", "Write", "NotebookEdit"].contains(approval.toolName) }

    private var permissionCard: some View {
        let request = ToolPresentation.request(name: approval.toolName, input: approval.input, cwd: approval.cwd)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                RequestIcon(toolName: approval.toolName, input: approval.input)
                VStack(alignment: .leading, spacing: 2) {
                    Text(approval.automationName.map { "\($0) wants to" } ?? "Claude wants to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(title(request))
                        .font(.headline)
                        .lineLimit(2)
                    if let detail = request.detail ?? approval.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }

            if let reason = approval.decisionReason, reason != approval.policyReason {
                Text(reason).font(.callout).foregroundStyle(.secondary)
            }
            if let path = approval.blockedPath {
                Label(path.abbreviatingHome, systemImage: "folder").font(.callout).foregroundStyle(.secondary)
            }
            if let taint = approval.taint, approval.policyReason != nil {
                Label("Asking first because this chat has read \(taint).", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("AgentX's security policy: after reading text other people wrote, anything that could send data out asks you first. See Settings → Security.")
            } else if let reason = approval.policyReason {
                Label(reason, systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
            }
            if approval.automationName != nil {
                Label("It runs on its own, so nobody else saw this.", systemImage: "clock.arrow.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if approval.recentRiskyActions > 3 {
                Label("This is request \(approval.recentRiskyActions) in the last 10 minutes. Check it's what you expect.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if showsCode || showDetails {
                ToolInputView(name: approval.toolName, input: approval.input, plain: !showsCode, whole: true)
            }

            if showDenyReason {
                TextField("Tell Claude what to do instead", text: $denyReason)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { answer(.deny(denyReason)) }
            }

            HStack(spacing: 8) {
                Button("Don't Allow", role: .destructive) { answer(.deny(showDenyReason ? denyReason : nil)) }
                    .secondaryButton()
                    .keyboardShortcut(approval.defaultToNo ? .defaultAction : .cancelAction)
                Menu {
                    if !showsCode { Button(showDetails ? "Hide Details" : "Show Details") { wantsDetails = !showDetails } }
                    Button("Tell Claude What to Do Instead…") { showDenyReason = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                Spacer()
                if approval.canAlwaysAllow || approval.canTrustTool {
                    Button(approval.canAlwaysAllow ? approval.alwaysAllowLabel ?? "Always Allow" : "Always Allow") { answer(.allowAlways) }
                        .secondaryButton()
                        .help(approval.canTrustTool && !approval.canAlwaysAllow
                              ? "Let \(SecuritySettings.displayName(ofTool: approval.toolName)) run without asking, even after untrusted content. It only reads. Undo in Settings → Security."
                              : approval.alwaysAllowDetail ?? "Don't ask again for this kind of action")
                }
                Button("Allow") { answer(.allow) }
                    .primaryButton()
                    .keyboardShortcut(approval.defaultToNo ? .init("y", modifiers: .command) : .defaultAction)
            }
        }
        .padding(14)
        .glassEffect(.regular.tint(.orange.opacity(0.08)), in: .agentCard)
    }
}

/// The thing a request is about: the file's or app's own icon, or a symbol for the action.
private struct RequestIcon: View {
    let toolName: String
    let input: JSONValue

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: Self.symbol(for: toolName))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.orange)
                    .frame(width: 36, height: 36)
                    .background(.orange.opacity(0.15), in: .rect(cornerRadius: 9))
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private var image: NSImage? {
        let usesApp = toolName.hasPrefix("mcp__agentx__app_")
        let path = usesApp ? input["app"]?.string : input["target"]?.string ?? input["path"]?.string ?? input["file_path"]?.string ?? input["from"]?.string
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("/") || path.hasPrefix("~") || path.hasPrefix("file://") {
            let full = path.hasPrefix("file://") ? (URL(string: path)?.path ?? path) : (path as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: full) ? NSWorkspace.shared.icon(forFile: full) : nil
        }
        // An app by name ("Safari").
        guard usesApp || toolName.hasSuffix("apps_open") || toolName.hasSuffix("apps_quit"), !path.contains(":"),
              let app = AppIndex.shared.matches(path, limit: 1).first, app.1 >= 90 else { return nil }
        return AppIndex.shared.icon(for: app.0.url)
    }

    static func symbol(for tool: String) -> String {
        let name = tool.hasPrefix("mcp__agentx__") ? String(tool.dropFirst("mcp__agentx__".count)) : tool
        switch name {
        case "calendar_create_event": return "calendar.badge.plus"
        case "reminders_create", "reminders_complete": return "checklist"
        case "files_trash": return "trash"
        case "files_move": return "folder"
        case "apps_open": return "arrow.up.forward.app"
        case "apps_quit": return "xmark.app"
        case "shortcuts_run": return "square.stack.3d.up"
        case "mail_draft", "mail_send": return "envelope"
        case "messages_send": return "message"
        case "notes_create": return "note.text"
        case "clipboard_read", "clipboard_write": return "doc.on.clipboard"
        case "memory_save", "memory_forget": return "brain"
        case "system_appearance": return "circle.lefthalf.filled"
        case "system_volume": return "speaker.wave.2"
        case "ui_type", "app_type", "app_key": return "keyboard"
        case "ui_click", "app_click", "screen_point": return "cursorarrow.click"
        case "app_use", "app_menu": return "macwindow"
        case "task_finished": return "flag.checkered"
        default: return ToolPresentation.symbol(for: tool)
        }
    }
}

/// A tool's input as labelled rows in ordinary type ("Target  ~/Downloads/Report.docx"),
/// for tools whose input isn't code.
struct InputFields: View {
    let input: JSONValue

    var body: some View {
        if let fields = input.object, !fields.isEmpty, fields.values.allSatisfy({ Self.simple($0) != nil }) {
            UpTo(height: 260) {
                ScrollView {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(fields.keys.sorted(), id: \.self) { key in
                            GridRow {
                                Text(Self.label(key)).foregroundStyle(.secondary)
                                Text(OutputBlock.shown(Self.simple(fields[key]!) ?? "", maxLines: nil)).textSelection(.enabled)
                            }
                        }
                    }
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(.background.opacity(0.35), in: .rect(cornerRadius: Radius.inset))
        } else {
            OutputBlock(text: input.prettyPrinted(), isError: false, maxLines: nil)
        }
    }

    /// A value as words, or nil when it has parts of its own. A list of words ("to") is simple.
    static func simple(_ v: JSONValue) -> String? {
        if let list = v.array {
            let words = list.compactMap(\.string)
            return words.count == list.count ? words.joined(separator: ", ") : nil
        }
        return v.object == nil ? value(v) : nil
    }

    /// "durationMinutes" → "Duration minutes", "file_path" → "File path".
    static func label(_ key: String) -> String {
        var words = ""
        for c in key { if c.isUppercase { words.append(" ") }; words.append(c == "_" ? " " : c) }
        let lower = words.lowercased().trimmingCharacters(in: .whitespaces)
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }

    static func value(_ v: JSONValue) -> String {
        if let s = v.string { return s.hasPrefix("/") ? (s as NSString).abbreviatingWithTildeInPath : s }
        if let b = v.bool { return b ? "Yes" : "No" }
        if let n = v.number { return n == n.rounded() ? Int(exactly: n).map(String.init) ?? String(n) : String(n) }
        return ""
    }
}


// MARK: - Plans

/// A plan Claude wrote, rendered as a document (not the raw text), with its file.
struct PlanDocument: View {
    let plan: String
    let path: String?
    var maxHeight: CGFloat? = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if plan.isEmpty {
                Text("The plan is in the next message.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    MarkdownText(text: plan).padding(14)
                }
                .frame(maxHeight: maxHeight)
                .background(.background.opacity(0.5), in: .rect(cornerRadius: Radius.inset))
            }
            if let path {
                HStack(spacing: 10) {
                    Label(path.abbreviatingHome, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(plan, forType: .string)
                    }
                    .buttonStyle(.link)
                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// Approving a plan, like the Claude app: edit automatically, approve but keep asking, or keep planning.
private struct PlanApprovalCard: View {
    let approval: ApprovalRequest
    let answer: (ApprovalAnswer) -> Void
    @State private var feedback = ""
    @State private var givingFeedback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Claude has a plan", systemImage: "list.bullet.clipboard")
                .font(.headline)
            PlanDocument(plan: approval.input["plan"]?.string ?? "", path: approval.input["planFilePath"]?.string)
            if givingFeedback {
                TextField("What should change? (optional)", text: $feedback, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit(keepPlanning)
            }
            HStack {
                Button(givingFeedback ? "Send to Claude" : "Keep Planning…", action: keepPlanning)
                    .secondaryButton()
                    .help("Claude keeps planning, with your notes")
                Spacer()
                Button("Approve, Ask Before Edits") { answer(.allowWith(input: nil, mode: .default)) }
                    .secondaryButton()
                    .help("Start, and ask before each file edit and command")
                Button("Approve and Edit Automatically") { answer(.allowWith(input: nil, mode: .acceptEdits)) }
                    .primaryButton()
                    .keyboardShortcut(.defaultAction)
                    .help("Start, editing files without asking (commands still ask). Same as Accept edits mode.")
            }
        }
        .padding(14)
        .glassEffect(.regular.tint(.blue.opacity(0.12)), in: .agentCard)
    }

    private func keepPlanning() {
        guard givingFeedback else { givingFeedback = true; return }
        let note = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        answer(.deny(note.isEmpty ? "The user wants to keep planning. Don't start yet." : "Keep planning. The user says: \(note)"))
    }
}

// MARK: - Questions

/// One of Claude's questions, as AskUserQuestion sends it.
struct ClaudeQuestion: Identifiable, Equatable {
    struct Option: Equatable { var label: String; var description: String }
    var id: String { question }
    var question: String
    var header: String
    var multiSelect: Bool
    var options: [Option]

    static func all(in input: JSONValue) -> [ClaudeQuestion] {
        (input["questions"]?.array ?? []).compactMap { q in
            guard let text = q["question"]?.string else { return nil }
            return ClaudeQuestion(question: text, header: q["header"]?.string ?? "", multiSelect: q["multiSelect"]?.bool ?? false,
                                  options: (q["options"]?.array ?? []).compactMap { o in
                                      o["label"]?.string.map { Option(label: $0, description: o["description"]?.string ?? "") }
                                  })
        }
    }

    /// The tool's input with the answers added, as Claude Code expects: question → answer
    /// (several picks separated by commas; your own words for "Other").
    static func answered(_ input: JSONValue, picks: [String: [String]], other: [String: String]) -> JSONValue {
        guard case .object(var fields) = input else { return input }
        var answers: [String: JSONValue] = [:]
        for q in all(in: input) {
            var chosen = picks[q.question] ?? []
            if let own = other[q.question]?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { chosen.append(own) }
            if !chosen.isEmpty { answers[q.question] = .string(chosen.joined(separator: ", ")) }
        }
        fields["answers"] = .object(answers)
        return .object(fields)
    }
}

private struct QuestionBackground: ViewModifier {
    @Environment(\.isOnIsland) private var isOnIsland

    func body(content: Content) -> some View {
        if isOnIsland {
            content.font(.system(size: 13)).padding(16).frosted(.rect(cornerRadius: 22, style: .continuous))
        } else {
            content.padding(14).glassEffect(.regular.tint(.purple.opacity(0.12)), in: .agentCard)
        }
    }
}

/// Claude's questions as a card you answer, not a permission to allow.
struct QuestionCard: View {
    let approval: ApprovalRequest
    let answer: (ApprovalAnswer) -> Void
    @Environment(\.isOnIsland) private var isOnIsland
    @State private var picks: [String: [String]] = [:]
    @State private var other: [String: String] = [:]

    private var accent: Color { isOnIsland ? IslandLight.claude.first : .accentColor }

    private var questions: [ClaudeQuestion] { ClaudeQuestion.all(in: approval.input) }

    private var complete: Bool {
        questions.allSatisfy { q in
            !(picks[q.question] ?? []).isEmpty || !(other[q.question] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Claude has \(questions.count == 1 ? "a question" : "\(questions.count) questions")", systemImage: "questionmark.bubble")
                .font(.headline)
            ForEach(questions) { q in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if !q.header.isEmpty {
                            Text(q.header).font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                                .background(isOnIsland ? AnyShapeStyle(accent.opacity(0.3)) : AnyShapeStyle(.tint.opacity(0.15)), in: .capsule)
                        }
                        Text(q.question).fontWeight(.medium)
                    }
                    if q.multiSelect { Text("Pick any").font(.caption).foregroundStyle(.secondary) }
                    ForEach(q.options, id: \.label) { option in
                        optionRow(option, in: q)
                    }
                    let field = TextField("Other…", text: Binding(get: { other[q.question] ?? "" }, set: { other[q.question] = $0 }))
                    if isOnIsland {
                        field.textFieldStyle(.plain).padding(.horizontal, 13).frame(height: 32).frosted(.capsule)
                    } else {
                        field.textFieldStyle(.roundedBorder)
                    }
                }
            }
            HStack {
                Button("Skip") { answer(.deny("The user skipped these questions. Carry on with your best judgement, or ask in chat.")) }
                    .secondaryButton()
                Spacer()
                Button("Answer") { answer(.allowWith(input: ClaudeQuestion.answered(approval.input, picks: picks, other: other), mode: nil)) }
                    .primaryButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!complete)
            }
        }
        .modifier(QuestionBackground())
    }

    private func optionRow(_ option: ClaudeQuestion.Option, in q: ClaudeQuestion) -> some View {
        let chosen = (picks[q.question] ?? []).contains(option.label)
        return Button {
            var list = picks[q.question] ?? []
            if q.multiSelect {
                if chosen { list.removeAll { $0 == option.label } } else { list.append(option.label) }
            } else {
                list = chosen ? [] : [option.label]
            }
            picks[q.question] = list
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: q.multiSelect ? (chosen ? "checkmark.square.fill" : "square") : (chosen ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(chosen ? accent : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).fontWeight(.medium)
                    if !option.description.isEmpty {
                        Text(option.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(chosen ? accent.opacity(isOnIsland ? 0.28 : 0.12) : Color.secondary.opacity(isOnIsland ? 0.12 : 0.06), in: .rect(cornerRadius: Radius.inset))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A finished question in the transcript: what was asked, and what you answered.
private struct QuestionsAnswered: View {
    let input: JSONValue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ClaudeQuestion.all(in: input)) { q in
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.question).fontWeight(.medium)
                    // Answers given in AgentX are in the input; otherwise they're in the result below.
                    if let answer = input["answers"]?[q.question]?.string { Text(answer).foregroundStyle(.secondary) }
                }
            }
        }
    }
}
