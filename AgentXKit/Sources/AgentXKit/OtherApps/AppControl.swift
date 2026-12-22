import AppKit
import Observation

/// Claude using other apps on your Mac, one you've allowed at a time and only in that chat.
///
/// It works through Accessibility (what's in a window, pressing a button, filling in a field), mostly without
/// bringing the app forward. AgentX looks at every step just before it happens: some need your OK, and some
/// apps and fields are never touched. See AppRules.
@MainActor
@Observable
final class AppControl {
    struct Grant: Equatable, Identifiable, Sendable {
        let bundleID: String
        let name: String
        let access: AppRules.Access
        var id: String { bundleID }
    }

    enum Decision: Equatable, Sendable {
        case allow, ask(String), deny(String)
    }

    /// The apps each running chat may use.
    private(set) var grants: [String: [Grant]] = [:]
    /// Elements keep their numbers while a chat uses an app, and the newest reading says what each was.
    @ObservationIgnored private var numbers: [String: [AXItem: Int]] = [:]
    @ObservationIgnored private var readings: [String: AppReading] = [:]
    /// Steps you were asked about: they run only after you've said yes.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored var isTrusted: () -> Bool = { AXReader.isTrusted }

    func apps(in chat: String) -> [Grant] { grants[chat] ?? [] }

    func stop(chat: String) {
        guard grants[chat] != nil || asked.contains(where: { $0.hasPrefix(chat + "|") }) else { return }
        grants[chat] = nil
        numbers = numbers.filter { !$0.key.hasPrefix(chat + "|") }
        readings = readings.filter { !$0.key.hasPrefix(chat + "|") }
        asked = asked.filter { !$0.hasPrefix(chat + "|") }
    }

    func stopAll() {
        for chat in Array(grants.keys) { stop(chat: chat) }
        asked = []
    }

    // MARK: Before a step

    /// What AgentX says about a step Claude is about to take. agent-core asks this before every one, and
    /// shows you the card when the answer is "ask".
    func check(_ tool: String, _ args: ToolArguments, chat: String) async -> Decision {
        do {
            let verdict = try await verdict(tool, args, chat: chat)
            switch verdict {
            case .fine:
                asked.remove(Self.key(tool, args, chat))
                return .allow
            case .never(let reason): return .deny(reason)
            case .ask(let reason):
                asked.insert(Self.key(tool, args, chat))
                return .ask(reason + (await written(tool, args, chat: chat)))
            }
        } catch {
            return .deny(error.localizedDescription)
        }
    }

    /// What's in the field with the cursor, for the card: what a Send button or Return would send.
    private func written(_ tool: String, _ args: ToolArguments, chat: String) async -> String {
        guard tool == "app_click" || tool == "app_key", let grant = try? grant(args, chat: chat), let pid = try? running(grant).processIdentifier,
              let text = await Task.detached(operation: { AppWindow.focusedText(pid: pid) }).value else { return "" }
        return " Written there now: “\(text)”"
    }

    private static func key(_ tool: String, _ args: ToolArguments, _ chat: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return "\(chat)|\(tool)|\((try? encoder.encode(args.values)).map { String(decoding: $0, as: UTF8.self) } ?? "")"
    }

    /// Whether this step may run now: it needs no OK, or it's one you were asked about. A step that has become
    /// riskier since AgentX looked at it doesn't.
    private func confirm(_ tool: String, _ args: ToolArguments, chat: String) async throws {
        let wasAsked = asked.remove(Self.key(tool, args, chat)) != nil
        switch try await verdict(tool, args, chat: chat) {
        case .fine: return
        case .never(let reason): throw ToolError(reason)
        case .ask: guard wasAsked else { throw ToolError("The window changed since you read it. Read it again with app_read.") }
        }
    }

    private func verdict(_ tool: String, _ args: ToolArguments, chat: String) async throws -> AppRules.Verdict {
        if tool == "app_use" {
            let name = try args.string("app"), found = try find(name)
            if case .never(let reason) = found.access { return .never(reason) }
            if grants[chat]?.contains(where: { $0.bundleID == found.bundleID }) == true { return .fine }
            guard isTrusted() else { return .never("AgentX needs Accessibility to use other apps. The user can allow it in Settings → Assistant → What's on your screen.") }
            return .ask(found.access == .readOnly
                        ? "Claude can read and see its window in this chat, not click or type in it."
                        : "Claude can read its windows, click and type in it, in this chat. It asks again before sending, deleting or paying.")
        }
        let grant = try grant(args, chat: chat)
        if ["app_read", "app_look"].contains(tool) { return .fine }
        guard grant.access == .full else { return .never("Claude can only read \(grant.name), not click or type in it. Tell the user what to do there instead.") }
        let pid = try running(grant).processIdentifier
        switch tool {
        case "app_click", "app_type":
            let item = try await item(args, grant: grant, chat: chat)
            if tool == "app_type" {
                if item.role == "AXSecureTextField" { return .never(AppRules.passwords) }
                guard AppRules.textRoles.contains(item.role) else { throw ToolError("“\(item.label ?? "It")” isn't something to type in.") }
                return .fine
            }
            return AppRules.click(role: item.role, label: item.label, inDialog: item.inDialog, app: grant.name)
        case "app_menu":
            return AppRules.menu(try Self.path(args), app: grant.name)
        case "app_key":
            let key = try Self.key(args)
            guard key == .return || key == .delete else { return .fine }
            let now = try await look(grant, chat: chat, pid: pid), at = now.focused
            return AppRules.key(key, focusedRole: at?.role, isSearch: at?.isSearch ?? false, defaultButton: now.defaultButton, inDialog: now.inDialog, bundleID: grant.bundleID, app: grant.name)
        default: return .never("AgentX has no tool named \(tool).")
        }
    }

    // MARK: The steps

    func run(_ tool: String, _ args: ToolArguments, chat: String) async throws -> ToolOutput {
        try await confirm(tool, args, chat: chat)
        if tool == "app_use" { return try await use(args, chat: chat) }
        let grant = try grant(args, chat: chat), app = try running(grant), pid = app.processIdentifier
        switch tool {
        case "app_read":
            var text = Self.describe(try await look(grant, chat: chat, pid: pid, find: args.optionalString("find")), of: grant, find: args.optionalString("find"))
            if args.bool("menus", default: false) {
                let commands = await Task.detached { ScreenTargets.menuCommands(pid: pid).map { AppWindow.shown($0.path.joined(separator: " > "), limit: 120) } }.value
                text += "\n\nMenu commands:\n" + commands.joined(separator: "\n")
            }
            return ToolOutput(text: text)
        case "app_look":
            let picture = try await ScreenGrabber.captureFrontWindow(of: app)
            return ToolOutput(text: "A picture of \(grant.name)'s window.", image: ToolImage(data: picture.jpeg, mediaType: "image/jpeg"))
        case "app_click":
            let item = try await item(args, grant: grant, chat: chat)
            show(item, in: app)
            if !(try await Task.detached { try AppWindow.press(item) }.value) {
                // It takes only a real click.
                guard let frame = item.frame, frame.width > 1 else { throw ToolError("“\(item.label ?? "It")” can't be clicked.") }
                try await inFront(app) { try ScreenActions.click(at: frame, pid: pid) }
            }
            return try await after("Clicked “\(item.label ?? "it")”.", grant, chat: chat, pid: pid)
        case "app_type":
            let item = try await item(args, grant: grant, chat: chat), text = args.values["text"]?.string ?? ""
            guard text.count <= 10_000 else { throw ToolError("That's too much text to type at once.") }
            let replacing = args.bool("replace", default: item.role != "AXTextArea")
            show(item, in: app)
            if !(await Task.detached { AppWindow.fill(item, with: text, replacing: replacing) }.value) {
                // As key presses, a line break could send what's written.
                guard !text.contains(where: \.isNewline) else { throw ToolError("\(grant.name) doesn't take line breaks from AgentX. Type one line at a time.") }
                guard !replacing || (ScreenTargets.value(item.element.ref, kAXValueAttribute) as String? ?? "").isEmpty else { throw ToolError("\(grant.name) doesn't let AgentX replace what's in there.") }
                try await inFront(app) { AppWindow.type(text, pid: pid) }
            }
            return try await after("Typed it in “\(item.label ?? "the field")”.", grant, chat: chat, pid: pid)
        case "app_menu":
            let path = try Self.path(args)
            try await Task.detached { try ScreenActions.chooseMenu(path, pid: pid) }.value
            return try await after("Chose \(path.joined(separator: " > ")).", grant, chat: chat, pid: pid)
        case "app_key":
            let key = try Self.key(args), times = min(30, max(1, args.int("times", default: 1)))
            let done = times == 1 ? await Task.detached { AppWindow.key(key, pid: pid) }.value : false
            if !done { try await inFront(app) { AppWindow.press(key, times: times, pid: pid) } }
            return try await after("Pressed \(key.rawValue).", grant, chat: chat, pid: pid)
        default: throw ToolError("AgentX has no tool named \(tool).")
        }
    }

    private func use(_ args: ToolArguments, chat: String) async throws -> ToolOutput {
        let found = try find(try args.string("app"))
        if !apps(in: chat).contains(where: { $0.bundleID == found.bundleID }) {
            grants[chat, default: []].append(Grant(bundleID: found.bundleID, name: found.name, access: found.access))
        }
        let grant = try grant(args, chat: chat)
        if Self.instance(of: grant.bundleID) == nil {
            let how = NSWorkspace.OpenConfiguration()
            how.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: found.url, configuration: how)
        }
        // An app that just opened needs a moment for its window.
        for _ in 0..<20 {
            if let app = Self.instance(of: grant.bundleID), let reading = try? await look(grant, chat: chat, pid: app.processIdentifier) {
                return ToolOutput(text: "You can use \(grant.name) in this chat now.\n\n" + Self.describe(reading, of: grant))
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return ToolOutput(text: "You can use \(grant.name) in this chat now. It has no window open: open one from its menus (app_read with menus lists them).")
    }

    /// What changed, so Claude doesn't have to read the whole window again.
    private func after(_ done: String, _ grant: Grant, chat: String, pid: pid_t) async throws -> ToolOutput {
        let before = Set(readings["\(chat)|\(grant.bundleID)"]?.lines ?? []), title = readings["\(chat)|\(grant.bundleID)"]?.title
        try? await Task.sleep(for: .milliseconds(400))
        guard let now = try? await look(grant, chat: chat, pid: pid) else { return ToolOutput(text: "\(done) \(grant.name) has no window open now.") }
        var text = done
        if now.title != title, now.title?.isEmpty == false { text += " The window is now “\(AppWindow.shown(now.title ?? "", limit: 120))”." }
        let new = now.lines.filter { !before.contains($0) }
        text += new.isEmpty ? " Nothing else in the window changed." : "\nNew or changed in the window:\n" + new.prefix(60).joined(separator: "\n") + (new.count > 60 ? "\n… (app_read shows the rest)" : "")
        if now.inDialog { text += "\nIt's asking something, and waits for an answer." }
        return ToolOutput(text: text)
    }

    static func describe(_ reading: AppReading, of grant: Grant, find: String? = nil) -> String {
        var text = "\(grant.name)\(reading.title.flatMap { $0.isEmpty ? nil : ", window “\(AppWindow.shown($0, limit: 120))”" } ?? "")"
        if reading.inDialog { text += ", asking something" }
        text += reading.lines.isEmpty ? (find.map { ": nothing with “\($0)”." } ?? ": nothing AgentX can read. Try app_look.") : ":\n" + reading.lines.joined(separator: "\n")
        if reading.isCut { text += "\n… There's more: pass `find` to look for something." }
        return text
    }

    // MARK: Helpers

    private func look(_ grant: Grant, chat: String, pid: pid_t, find: String? = nil) async throws -> AppReading {
        let place = "\(chat)|\(grant.bundleID)", known = numbers[place] ?? [:]
        let (reading, names) = await Task.detached { () -> (AppReading?, [AXItem: Int]) in
            var names = known
            return (AppWindow.read(pid: pid, numbers: &names, find: find), names)
        }.value
        // Stopped meanwhile.
        guard grants[chat]?.contains(grant) == true else { throw ToolError("The user stopped this.") }
        guard var reading else { throw ToolError("\(grant.name) has no window open.") }
        numbers[place] = names
        let found = reading
        // What was read earlier can still be named.
        reading.items.merge(readings[place]?.items ?? [:]) { new, _ in new }
        if find != nil, let old = readings[place] { reading.lines = old.lines }
        readings[place] = reading
        return found
    }

    /// The item Claude means, checked against what it is now: the card you approve names it.
    private func item(_ args: ToolArguments, grant: Grant, chat: String) async throws -> AppItem {
        guard let number = args.values["item"]?.int, var item = readings["\(chat)|\(grant.bundleID)"]?.items[number] else { throw ToolError("There's no item with that number. Read the window with app_read first.") }
        let known = item
        guard let now = await Task.detached(operation: { AppWindow.current(known) }).value else { throw ToolError("That's no longer in the window. Read it again with app_read.") }
        guard now.role == item.role else { throw ToolError("The window changed. Read it again with app_read.") }
        item.label = now.label
        let said = NameMatch.fold(args.optionalString("name") ?? ""), really = NameMatch.fold(now.label ?? "")
        guard said == really || (said.count >= 3 && really.contains(said) && AppRules.click(role: item.role, label: said, inDialog: item.inDialog, app: "") == AppRules.click(role: item.role, label: really, inDialog: item.inDialog, app: "")) || (really.isEmpty && said == "no name") else {
            throw ToolError("Item \(number) is \(now.label.map { "“\($0)”" } ?? "something without a name (say “no name”)"). Pass its name as `name`.")
        }
        return item
    }

    private func grant(_ args: ToolArguments, chat: String) throws -> Grant {
        let name = NameMatch.fold(try args.string("app"))
        guard let grant = apps(in: chat).first(where: { NameMatch.fold($0.name) == name || $0.bundleID.lowercased() == name }) else {
            throw ToolError("You can't use that app in this chat yet. Call app_use first: the user decides.")
        }
        guard isTrusted() else { throw ToolError("AgentX isn't allowed to use other apps any more (Accessibility is off).") }
        return grant
    }

    private func running(_ grant: Grant) throws -> NSRunningApplication {
        guard let app = Self.instance(of: grant.bundleID) else { throw ToolError("\(grant.name) isn't open. Call app_use to open it.") }
        return app
    }

    private static func instance(of bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    /// The app with exactly this name (or bundle id), open or in one of the usual folders. The name is what the card shows you.
    private func find(_ name: String) throws -> (bundleID: String, name: String, url: URL, access: AppRules.Access) {
        let wanted = NameMatch.fold(name)
        var bundle: (id: String, name: String, url: URL)?
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy != .prohibited && (NameMatch.fold($0.localizedName ?? "") == wanted || $0.bundleIdentifier?.lowercased() == wanted) }),
           let id = app.bundleIdentifier, let url = app.bundleURL {
            bundle = (id, app.localizedName ?? name, url)
        } else if let url = Self.folders.lazy.map({ URL(fileURLWithPath: $0).appending(path: "\(name).app") }).first(where: { !name.contains("/") && FileManager.default.fileExists(atPath: $0.path) })
                    ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: name), let id = Bundle(url: url)?.bundleIdentifier {
            bundle = (id, url.deletingPathExtension().lastPathComponent, url)
        }
        guard let bundle else { throw ToolError("There's no app named “\(name)”. Use its exact name, as shown in the Dock.") }
        return (bundle.id, bundle.name, bundle.url, AppRules.access(to: bundle.id, named: bundle.name))
    }
    private static let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    private static func path(_ args: ToolArguments) throws -> [String] {
        let path = try args.string("command").split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard path.count > 1 else { throw ToolError("Write a command with its menu, like File > New Note.") }
        return path
    }

    private static func key(_ args: ToolArguments) throws -> AppRules.Key {
        guard let key = AppRules.Key(rawValue: try args.string("key")) else { throw ToolError("Keys: \(AppRules.Key.allCases.map(\.rawValue).joined(separator: ", ")).") }
        return key
    }

    /// Some things need the app in front for a moment. Then whatever you were using comes back.
    private func inFront(_ app: NSRunningApplication, _ work: @escaping @Sendable () throws -> Void) async throws {
        let before = NSWorkspace.shared.frontmostApplication
        if !app.isActive {
            ScreenActions.bringForward(app)
            for _ in 0..<20 where !app.isActive { try? await Task.sleep(for: .milliseconds(50)) }
            guard app.isActive else { throw ToolError("Couldn't bring \(app.localizedName ?? "the app") to the front.") }
        }
        defer { if let before, before != app { ScreenActions.bringForward(before) } }
        try await Task.detached(operation: work).value
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// You see where Claude clicks when the app is in front of you.
    private func show(_ item: AppItem, in app: NSRunningApplication) {
        guard app.isActive, let frame = item.frame, frame.width > 1 else { return }
        PointerOverlay.shared.point(at: frame, label: nil)
    }
}
