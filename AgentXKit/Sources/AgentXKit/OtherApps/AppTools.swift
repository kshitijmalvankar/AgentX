import Foundation

/// Using other apps, for Mac chats. AppControl decides about every call before it runs.
enum AppTools {
    private static let app = ToolParameter("app", .string, "The app's name, as you passed it to app_use.")
    private static let item = ToolParameter("item", .integer, "Its number in the newest reading.")
    private static let name = ToolParameter("name", .string, "Its name in the reading, as the user will see it (\"no name\" if it has none).")

    static var all: [MacTool] {[
        tool("app_use", "Use an app", .create,
             "Start using a Mac app that the other tools don't cover, to read its window, click and type in it. The user is asked once per app in this chat. Opens the app if needed (without bringing it forward) and returns what's in its window.",
             [.init("app", .string, "The app's exact name, e.g. \"Notes\".")]),
        tool("app_read", "Read an app's window", .read,
             "What's in the app's front window: text, and everything that can be used with its number.",
             [app, .init("find", .string, "Only lines with these words, also ones that are scrolled away.", required: false),
              .init("menus", .boolean, "Also list the commands in its menus.", required: false)]),
        tool("app_look", "See an app's window", .read, "A picture of the app's front window, when its text isn't enough.", [app]),
        tool("app_click", "Click in an app", .create, "Click or select an item of the app's window. Says what changed. The user is asked first when it sends, deletes, pays or answers a question.", [app, item, name]),
        tool("app_type", "Type in an app", .create, "Put text in a field of the app. Never passwords.",
             [app, item, name, .init("text", .string, "The text."), .init("replace", .boolean, "Replace what's in it (usual for fields), or add at the cursor (usual for long text).", required: false)]),
        tool("app_key", "Press a key in an app", .create, "Press a key in the app. For shortcuts, use the menu command instead.",
             [app, .init("key", .choice(AppRules.Key.allCases.map(\.rawValue)), "The key."), .init("times", .integer, "How often, 1 to 30.", required: false)]),
        tool("app_menu", "Choose a menu command in an app", .create, "Choose a command from the app's menus.",
             [app, .init("command", .string, "The menu and the command, e.g. \"File > New Note\".")]),
    ]}

    private static func tool(_ name: String, _ summary: String, _ risk: ToolRisk, _ description: String, _ parameters: [ToolParameter]) -> MacTool {
        MacTool(name, area: "Other apps", summary: summary, risk: risk, description: description, parameters: parameters,
                untrustedSource: "another app's window", attendedOnly: true, isChecked: true) { args in
            guard let chat = await chat(args) else { throw ToolError("Only a chat on this Mac can use other apps.") }
            return try await AppModel.shared.appControl.run(name, args, chat: chat)
        }
    }

    @MainActor static func chat(_ args: ToolArguments) -> String? {
        args.handle.flatMap { AppModel.shared.sessions.conversation(forHandle: $0) }.flatMap { $0.kind == .assistant ? $0.id : nil }
    }

    /// agent-core asks this before each of these tools runs.
    @MainActor static func check(name: String, arguments: JSONValue, handle: String?) async -> JSONValue {
        let args = ToolArguments(values: arguments, handle: handle)
        guard MacToolbox.tool(named: name)?.isChecked == true, let chat = chat(args) else { return ["decision": "deny", "reason": "Only a chat on this Mac can use other apps."] }
        switch await AppModel.shared.appControl.check(name, args, chat: chat) {
        case .allow: return ["decision": "allow"]
        case .ask(let reason): return ["decision": "ask", "reason": .string(reason)]
        case .deny(let reason): return ["decision": "deny", "reason": .string(reason)]
        }
    }
}
