import Foundation

/// How to label and summarize Claude Code's tools in the UI.
enum ToolPresentation {
    static func symbol(for name: String) -> String {
        switch name {
        case "Bash", "BashOutput", "KillShell", "PowerShell": "terminal"
        case "Read", "NotebookRead": "doc.text"
        case "Edit", "MultiEdit", "NotebookEdit": "pencil"
        case "Write": "square.and.pencil"
        case "Grep", "Glob", "ToolSearch": "magnifyingglass"
        case "WebFetch", "WebSearch": "globe"
        case "MakePicture": "photo"
        case "Agent", "Task": "person.2"
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList": "checklist"
        case "Skill": "wand.and.stars"
        case "AskUserQuestion": "questionmark.bubble"
        case "ExitPlanMode", "EnterPlanMode": "list.bullet.clipboard"
        default: name.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench.and.screwdriver"
        }
    }

    /// "mcp__agentx__calendar_list" → "agentx · calendar_list"
    static func displayName(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.dropFirst(5).split(separator: "__", maxSplits: 1)
        return parts.count == 2 ? "\(parts[0]) · \(parts[1])" : name
    }

    /// What a Mac tool did, in plain words ("Changed appearance").
    static let agentxActivity: [String: String] = [
        "calendar_events": "Checked your calendar",
        "calendar_create_event": "Added an event",
        "reminders_list": "Checked reminders",
        "reminders_create": "Added a reminder",
        "reminders_complete": "Completed a reminder",
        "files_search": "Searched files",
        "files_reveal": "Showed in Finder",
        "files_move": "Moved",
        "files_trash": "Moved to Trash",
        "apps_running": "Checked open apps",
        "apps_open": "Opened",
        "apps_quit": "Quit",
        "shortcuts_list": "Checked your Shortcuts",
        "shortcuts_run": "Ran the Shortcut",
        "system_appearance": "Changed appearance",
        "system_volume": "Set the volume",
        "clipboard_read": "Read the clipboard",
        "clipboard_write": "Copied to the clipboard",
        "mail_recent": "Checked mail",
        "mail_draft": "Drafted an email",
        "mail_send": "Sent an email",
        "notes_search": "Searched notes",
        "notes_create": "Created a note",
        "messages_send": "Sent a message",
        "repos_status": "Checked your repositories",
        "memory_save": "Remembered",
        "memory_search": "Checked memory for",
        "memory_read": "Read the memory",
        "memory_forget": "Forgot",
        "library_search": "Searched your Library for",
        "context_now": "Looked at what you're working on",
        "screen_look": "Looked at your screen",
        "screen_point": "Pointed at",
        "task_finished": "Finished the task",
        "app_use": "Started using",
        "app_read": "Read",
        "app_look": "Looked at",
        "app_click": "Clicked",
        "app_type": "Typed in",
        "app_key": "Pressed",
        "app_menu": "Chose",
        "preview_open": "Opened in the preview",
        "preview_look": "Looked at the preview",
        "preview_read": "Read the preview",
        "preview_click": "Clicked in the preview",
        "preview_type": "Filled in",
    ]

    /// A tool call as a short sentence: what Claude did, and to what.
    static func activity(name: String, input: JSONValue, cwd: String?) -> (title: String, detail: String) {
        if name.hasPrefix("mcp__agentx__") {
            let tool = String(name.dropFirst("mcp__agentx__".count))
            return (agentxActivity[tool] ?? tool.replacingOccurrences(of: "_", with: " ").capitalized, agentxDetail(tool, input))
        }
        let summary = summary(name: name, input: input, cwd: cwd)
        switch name {
        case "Bash": return ("Ran a command", summary)
        case "Read", "NotebookRead": return ("Read", summary)
        case "Edit", "MultiEdit", "NotebookEdit": return ("Edited", summary)
        case "Write": return ("Wrote", summary)
        case "Grep": return ("Searched for", summary)
        case "Glob": return ("Looked for files", summary)
        case "WebSearch": return ("Searched the web for", summary)
        case "MakePicture": return ("Made a picture", "")
        case "WebFetch": return ("Read", URL(string: summary)?.host ?? summary)
        case "Agent", "Task": return ("Asked a helper agent to", summary.lowercasedFirst)
        case "TodoWrite": return ("Updated the to-do list", summary)
        case "TaskCreate": return ("Added a to-do", input["subject"]?.string ?? summary)
        case "TaskUpdate": return ("Updated a to-do", input["status"]?.string?.replacingOccurrences(of: "_", with: " ") ?? summary)
        case "Skill": return ("Used the skill", summary)
        case "ToolSearch": return ("Looked up tools", "")
        case "AskUserQuestion": return ("Asked you a question", "")
        case "ExitPlanMode": return ("Proposed a plan", "")
        default: return (name.hasPrefix("mcp__") ? connectorActivity(name) : name, summary)
        }
    }

    /// The Claude app's own housekeeping, in plain words.
    private static let claudeAppActivity: [String: String] = [
        "ccd_turn__update_plan": "Updated the task list",
        "ccd_turn__wrap_up": "Summed up",
        "ccd_session__mark_chapter": "Started a new part",
    ]

    /// "mcp__claude_ai_Gmail__search_threads" → "Search threads". Which server it was is in the row's help text,
    /// and a card that asks you for permission always names it.
    private static func connectorActivity(_ name: String) -> String {
        let full = String(name.dropFirst(5))
        if let known = claudeAppActivity[full] { return known }
        guard let tool = full.range(of: "__").map({ full[$0.upperBound...] }), !tool.isEmpty else { return displayName(name) }
        let words = tool.replacing(#/[_-]+/#, with: " ").trimmingCharacters(in: .whitespaces)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    private static func agentxDetail(_ tool: String, _ input: JSONValue) -> String {
        func s(_ key: String) -> String? { input[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        func day(_ key: String) -> String? {
            s(key).map { raw in ToolDates.parse(raw).map { $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) } ?? raw }
        }
        func when(_ key: String) -> String? {
            s(key).map { raw in ToolDates.parse(raw).map { ToolDates.describe($0) } ?? raw }
        }
        let recipients = (input["to"]?.array?.compactMap(\.string) ?? s("to").map { [$0] } ?? []).joined(separator: ", ")
        switch tool {
        case "calendar_events":
            switch (day("start"), day("end")) {
            case let (start?, end?) where start != end: return "\(start) – \(end)"
            case let (start?, _): return start
            default: return "today"
            }
        case "calendar_create_event": return [s("title"), when("start")].compactMap { $0 }.joined(separator: " · ")
        case "reminders_create": return [s("title"), when("due")].compactMap { $0 }.joined(separator: " · ")
        case "task_finished":
            let summary = s("summary").map { String($0.split(separator: "\n").first ?? "") } ?? ""
            return s("outcome") == "blocked" ? "Blocked: \(summary)" : summary
        case "app_use", "app_read", "app_look": return s("app") ?? ""
        case "app_click", "app_type": return "\(s("name") ?? "") in \(s("app") ?? "")"
        case "app_key": return "\(s("key")?.replacingOccurrences(of: "_", with: " ").capitalized ?? "") in \(s("app") ?? "")"
        case "app_menu": return "\(s("command") ?? "") in \(s("app") ?? "")"
        case "preview_open": return s("address") ?? ""
        case "preview_look": return input["width"]?.int.flatMap { $0 > 0 ? "\($0) wide" : nil } ?? s("show") ?? ""
        case "system_appearance": return s("mode")?.capitalized ?? ""
        case "system_volume": return input["level"]?.int.map { "\($0)%" } ?? ""
        case "mail_draft", "mail_send": return [s("subject"), recipients.isEmpty ? nil : "to \(recipients)"].compactMap { $0 }.joined(separator: " ")
        case "messages_send": return recipients.isEmpty ? "" : "to \(recipients)"
        case "files_move":
            let from = s("from").map { ($0 as NSString).lastPathComponent } ?? ""
            let to = s("to").map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
            return "\(from) → \(to)"
        default:
            for key in ["title", "query", "name", "target", "path", "list"] {
                if let v = s(key) { return key == "path" ? (v as NSString).abbreviatingWithTildeInPath : v }
            }
            return ""
        }
    }

    /// The line for a call that didn't happen or went wrong, so it doesn't say "Moved to Trash" about a file
    /// that's still there. Nil when it worked or is still going.
    static func outcome(of call: ToolCall, cwd: String?) -> (title: String, detail: String)? {
        guard call.isError, let result = call.result, call.name != "MakePicture" else { return nil }
        let refused = ["The user declined", "The user doesn't want", "The user pressed Stop", "hook error: AgentX", "AgentX blocks", "AgentX doesn't"]
            .contains { result.contains($0) }
        let request = request(name: call.name, input: call.input, cwd: cwd)
        return ("\(refused ? "Not allowed" : "Didn't work"): \(request.title)", request.detail ?? "")
    }

    /// What a Mac tool would do, as a request ("Add an event").
    static let agentxRequest: [String: String] = [
        "calendar_create_event": "Add an event", "reminders_create": "Add a reminder", "reminders_complete": "Complete a reminder",
        "files_move": "Move", "files_trash": "Move to the Trash", "apps_open": "Open", "apps_quit": "Quit",
        "shortcuts_run": "Run the Shortcut", "system_appearance": "Change the appearance", "system_volume": "Set the volume",
        "clipboard_read": "Read the clipboard", "clipboard_write": "Copy to the clipboard", "mail_draft": "Draft an email",
        "mail_send": "Send an email", "notes_create": "Create a note", "messages_send": "Send a message", "memory_save": "Remember",
        "memory_forget": "Forget", "ui_type": "Type", "ui_click": "Click", "screen_look": "Look at your screen", "screen_point": "Point at",
        "preview_open": "Open in the preview", "preview_look": "Look at the preview", "preview_read": "Read the preview",
        "preview_click": "Click in the preview", "preview_type": "Fill in",
    ]

    /// A tool call Claude is asking to make, in plain words: a title ("Open “Report.docx”")
    /// and where or what it's about ("in Downloads").
    static func request(name: String, input: JSONValue, cwd: String?) -> (title: String, detail: String?) {
        func s(_ key: String) -> String? { input[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        func file(_ path: String) -> (name: String, folder: String) {
            let full = path.hasPrefix("file://") ? (URL(string: path)?.path ?? path) : (path as NSString).expandingTildeInPath
            let folder = (full as NSString).deletingLastPathComponent
            let shown = cwd.map { folder == $0 ? "this project" : folder.hasPrefix($0 + "/") ? String(folder.dropFirst($0.count + 1)) : nil } ?? nil
            return ((full as NSString).lastPathComponent, shown ?? Self.folderName(folder))
        }
        if name.hasPrefix("mcp__agentx__") {
            let tool = String(name.dropFirst("mcp__agentx__".count))
            let verb = agentxRequest[tool] ?? tool.replacingOccurrences(of: "_", with: " ").capitalized
            switch tool {
            case "apps_open":
                guard let target = s("target") else { return (verb, nil) }
                if let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme != "file", target.contains(":") {
                    return ("Open \(url.host() ?? target)", target)
                }
                if target.hasPrefix("/") || target.hasPrefix("~") || target.hasPrefix("file://") {
                    let f = file(target)
                    return ("Open “\(f.name)”", "in \(f.folder)")
                }
                return ("Open \(target)", nil)
            case "files_trash":
                let f = s("path").map(file)
                return (f.map { "Move “\($0.name)” to the Trash" } ?? verb, f.map { "in \($0.folder)" })
            case "files_move":
                let from = s("from").map(file), to = s("to").map { ($0 as NSString).abbreviatingWithTildeInPath }
                return (from.map { "Move “\($0.name)”" } ?? verb, to.map { "to \($0)" })
            case "app_use": return ("Use \(s("app") ?? "an app")", nil)
            case "app_read": return ("Read \(s("app") ?? "an app")’s window", nil)
            case "app_look": return ("Look at \(s("app") ?? "an app")’s window", nil)
            case "app_click": return ("Click “\(s("name") ?? "")”", "in \(s("app") ?? "")")
            case "app_type": return ("Type in “\(s("name") ?? "")”", "in \(s("app") ?? "")")
            case "app_key": return ("Press \(s("key")?.replacingOccurrences(of: "_", with: " ").capitalized ?? "a key")", "in \(s("app") ?? "")")
            case "app_menu": return ("Choose \(s("command") ?? "a command")", "in \(s("app") ?? "")")
            case "apps_quit": return ("Quit \(s("name") ?? "an app")", nil)
            case "shortcuts_run": return ("Run the Shortcut “\(s("name") ?? "")”", nil)
            default:
                let detail = agentxDetail(tool, input)
                return (verb, detail.isEmpty ? nil : detail)
            }
        }
        switch name {
        case "Bash": return ("Run a command", s("description"))
        case "Edit", "MultiEdit", "NotebookEdit":
            guard let path = s("file_path") ?? s("notebook_path") else { return ("Edit a file", nil) }
            let f = file(path)
            return ("Edit “\(f.name)”", "in \(f.folder)")
        case "Write":
            guard let path = s("file_path") else { return ("Write a file", nil) }
            let f = file(path)
            return ("Write “\(f.name)”", "in \(f.folder)")
        case "Read":
            guard let path = s("file_path") else { return ("Read a file", nil) }
            let f = file(path)
            return ("Read “\(f.name)”", "in \(f.folder)")
        case "WebFetch": return ("Open a web page", s("url").flatMap { URL(string: $0)?.host() } ?? s("url"))
        case "WebSearch": return ("Search the web", s("query"))
        case "Grep", "Glob": return ("Search your files", summary(name: name, input: input, cwd: cwd))
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.dropFirst(5).split(separator: "__", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    let server = parts[0].replacingOccurrences(of: "_", with: " ").capitalized
                    let action = parts[1].replacingOccurrences(of: "_", with: " ")
                    let detail = summary(name: name, input: input, cwd: cwd)
                    return ("\(action.prefix(1).uppercased() + action.dropFirst()) in \(server)", detail.isEmpty ? nil : detail)
                }
            }
            let detail = summary(name: name, input: input, cwd: cwd)
            return (displayName(name), detail.isEmpty ? nil : detail)
        }
    }

    /// "~/Downloads" → "Downloads", "~/Projects/AgentX" → "AgentX", "/" → "/".
    static func folderName(_ folder: String) -> String {
        let shown = (folder as NSString).abbreviatingWithTildeInPath
        if shown == "~" { return "your home folder" }
        return (shown as NSString).lastPathComponent.isEmpty ? shown : (shown as NSString).lastPathComponent
    }

    /// One-line description of what the call does.
    static func summary(name: String, input: JSONValue, cwd: String?) -> String {
        func path(_ key: String) -> String? {
            guard let p = input[key]?.string else { return nil }
            if let cwd, p.hasPrefix(cwd + "/") { return String(p.dropFirst(cwd.count + 1)) }
            return (p as NSString).abbreviatingWithTildeInPath
        }
        switch name {
        case "Bash": return input["description"]?.string ?? input["command"]?.string ?? ""
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": return path("file_path") ?? path("notebook_path") ?? ""
        case "Grep": return [input["pattern"]?.string, path("path")].compactMap { $0 }.joined(separator: " in ")
        case "Glob": return input["pattern"]?.string ?? ""
        case "WebFetch": return input["url"]?.string ?? ""
        case "WebSearch": return input["query"]?.string ?? ""
        case "Agent", "Task": return input["description"]?.string ?? ""
        case "TodoWrite": return "\(input["todos"]?.array?.count ?? 0) items"
        case "Skill": return input["skill"]?.string ?? ""
        default:
            // First short string value is usually the most descriptive.
            let values = input.object?.sorted(by: { $0.key < $1.key }).compactMap { $0.value.string } ?? []
            return values.first { $0.count < 120 } ?? ""
        }
    }

    // MARK: Approving

    /// What you'd be allowing, when all of it fits in a banner or the menu bar. Nil when it doesn't
    /// (a long command, a message, a plan): then you look at it in AgentX. A command is shown itself,
    /// never Claude's description of it, which a web page can talk Claude into getting wrong.
    static func brief(name: String, input: JSONValue, cwd: String?) -> String? {
        func fits(_ text: String) -> String? {
            text.count <= 200 && !text.contains(where: \.isNewline) && visible(text) == text ? text : nil
        }
        switch name {
        case "Bash": return input["command"]?.string.flatMap(fits)
        // These name the file, and say so; the change itself shows in AgentX.
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "Read": return fits(summary(name: name, input: input, cwd: cwd))
        default:
            guard let fields = input.object else { return nil }
            var parts: [String] = []
            for key in fields.keys.sorted() {
                guard let value = InputFields.simple(fields[key]!) else { return nil }
                if !value.isEmpty { parts.append(fields.count == 1 ? value : "\(InputFields.label(key)): \(value)") }
            }
            return fits(parts.joined(separator: " · "))
        }
    }

    /// Whether the request's sentence leaves out something it would do: a message's words, an address
    /// that's cut short. Then the card shows the details without being asked.
    static func leavesOut(name: String, input: JSONValue, cwd: String?) -> Bool {
        let (title, detail) = request(name: name, input: input, cwd: cwd)
        if (detail?.count ?? 0) > 120 || title.count > 90 { return true }
        let said = "\(title) \(detail ?? "")".lowercased()
        func isSaid(_ value: JSONValue) -> Bool {
            if let list = value.array { return list.allSatisfy(isSaid) }
            if value.object != nil { return false }
            // An amount, a switch: AgentX's own tools have none that matter, a connector's might.
            if value.number != nil || value.bool != nil {
                return name.hasPrefix("mcp__agentx__") || !name.hasPrefix("mcp__") || said.contains(InputFields.value(value).lowercased())
            }
            guard let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return true }
            if said.contains(text.lowercased()) || ToolDates.parse(text) != nil { return true }
            // "Move “old.pdf” to the Trash, in Desktop" says the path.
            return (text.hasPrefix("/") || text.hasPrefix("~")) && said.contains((text as NSString).lastPathComponent.lowercased())
        }
        return !(input.object ?? [:]).values.allSatisfy(isSaid)
    }

    /// Text with the characters that show nothing or turn the order of others around written out, so
    /// what you read is what runs. (Joiners stay: Hindi and emoji need them.)
    static func visible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isHidden) else { return text }
        var out = ""
        for scalar in text.unicodeScalars {
            if isHidden(scalar) { out += "⟨U+\(String(format: "%04X", scalar.value))⟩" } else { out.unicodeScalars.append(scalar) }
        }
        return out
    }

    private static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09, 0x0A: false
        case 0x00...0x1F, 0x7F...0x9F, 0xAD, 0x061C, 0x115F, 0x1160, 0x180E, 0x200B, 0x200E, 0x200F, 0x2028...0x202E,
             0x2060...0x206F, 0x3164, 0xFEFF, 0xFFA0, 0xE0000...0xE007F: true
        default: false
        }
    }
}


extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
