import CoreGraphics
import Foundation

/// What Claude may do in another app once you've let it use that app in a chat, and where it has to ask again.
enum AppRules {
    enum Verdict: Equatable, Sendable {
        case fine
        /// You decide each time.
        case ask(String)
        case never(String)
    }

    enum Access: Equatable, Sendable {
        case full
        /// Claude may read it and see it, not click or type.
        case readOnly
        case never(String)
    }

    // MARK: Which apps

    /// Typing there runs commands, which would go around AgentX's rules for them. Or it's another computer.
    private static let runsCommands: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.apple.ScriptEditor2", "com.apple.Automator",
        "com.apple.shortcuts", "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova", "com.google.android.studio",
        "com.raycast.macos", "com.runningwithcrayons.Alfred", "com.apple.RemoteDesktop", "com.microsoft.rdc.macos",
        "com.teamviewer.TeamViewer", "com.philandro.anydesk", "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBox",
    ]
    private static let keepsPasswords: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal",
        "com.lastpass.LastPass", "com.lastpass.lastpassmacdesktop", "in.sinew.Enpass-Desktop", "com.nordpass.macos.NordPass", "me.proton.pass.electron", "com.strongbox.mac.strongbox",
        "com.authy.authy-mac",
    ]
    /// They ask you for permissions themselves.
    private static let otherAgents: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat"]
    /// AgentX has its own tools for files, with rules about which. And this one can erase a disk.
    private static let covered: [String: String] = [
        "com.apple.finder": "Use the file tools for Finder.", "com.apple.DiskUtility": "Disk Utility is yours to use.",
        "com.apple.ActivityMonitor": "Activity Monitor is yours to use.",
    ]
    static let browsers: Set<String> = Set(ContextCapture.browsers.keys).union([
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "com.operasoftware.Opera", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "com.microsoft.edgemac.Beta", "org.chromium.Chromium", "com.apple.SafariTechnologyPreview", "com.kagi.kagimacOS", "app.zen-browser.zen", "company.thebrowser.dia",
        "com.duckduckgo.macos.browser", "net.imput.helium", "com.openai.atlas",
    ])

    static func access(to bundleID: String?, named name: String) -> Access {
        guard let id = bundleID, !id.isEmpty else { return .never("AgentX can't tell which app \(name) is.") }
        if ScreenActions.neverActIn.contains(id) || keepsPasswords.contains(id) { return .never("\(name) is yours to use: it holds passwords or permissions.") }
        if id.hasPrefix("dev.agentx.") || otherAgents.contains(id) { return .never("Claude can't use \(name): it asks you for permissions.") }
        if runsCommands.contains(id) || id.hasPrefix("com.jetbrains.") { return .never("Claude can't use \(name): what's typed there can run as a command.") }
        if let reason = covered[id] { return .never(reason) }
        return browsers.contains(id) ? .readOnly : .full
    }

    // MARK: What needs your OK

    /// Choosing one of these only selects it.
    private static let selects: Set<String> = ["AXRow", "AXCell", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXTab", "AXTabButton"]
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    static let passwords = "That's a password field. It's the user's to fill in."

    static func click(role: String, label: String?, inDialog: Bool, app: String) -> Verdict {
        if role == "AXSecureTextField" { return .never(passwords) }
        if selects.contains(role) { return .fine }
        guard let label, !label.isEmpty else { return .ask("It has no name in \(app), so AgentX can't tell what it does.") }
        if ScreenActions.isRisky(words: label) { return .ask("“\(label)” may send, delete, pay for or change something for good.") }
        if !canJudge(label) { return .ask("AgentX can't judge what “\(label)” does.") }
        if inDialog, !steps(back: label) { return .ask("It answers a question \(app) is asking.") }
        return .fine
    }

    /// The words AgentX watches for are English.
    static func canJudge(_ label: String, languages: [String] = Locale.preferredLanguages) -> Bool {
        let letters = NameMatch.fold(label).unicodeScalars.filter { $0.properties.isAlphabetic }
        return letters.isEmpty || (languages.first?.hasPrefix("en") == true && letters.allSatisfy(\.isASCII))
    }

    /// Buttons that leave things as they are.
    private static func steps(back label: String) -> Bool {
        ["cancel", "close", "not now", "later", "remind me later", "dismiss", "back", "no", "no thanks", "keep editing", "keep", "show details", "hide details", "help"]
            .contains(NameMatch.fold(label).trimmingCharacters(in: CharacterSet(charactersIn: ".… ")))
    }

    static func menu(_ path: [String], app: String) -> Verdict {
        if path.contains(where: { NameMatch.fold($0) == "services" }) { return .never("Services belong to other apps.") }
        // Submenus count too: Share › Mail.
        if let word = path.dropFirst().first(where: { ScreenActions.isRisky(words: $0) }) { return .ask("“\(word)” may send, delete, pay for or change something for good.") }
        if let name = path.last, !canJudge(name) { return .ask("AgentX can't judge what “\(name)” does.") }
        // What you copied is private until you say so.
        if path.dropFirst().contains(where: { NameMatch.fold($0).hasPrefix("paste") }) { return .ask("It puts what you last copied into \(app).") }
        return .fine
    }

    enum Key: String, CaseIterable, Sendable {
        case `return`, tab, escape, delete, up, down, left, right, pageUp = "page_up", pageDown = "page_down", home, end

        var code: CGKeyCode {
            switch self {
            case .return: 36
            case .tab: 48
            case .escape: 53
            case .delete: 51
            case .up: 126
            case .down: 125
            case .left: 123
            case .right: 124
            case .pageUp: 116
            case .pageDown: 121
            case .home: 115
            case .end: 119
            }
        }
    }

    /// Return makes a new line here instead of sending what's written.
    private static let writesOnly: Set<String> = [
        "com.apple.Notes", "com.apple.TextEdit", "com.apple.Stickies", "com.apple.iWork.Pages", "com.apple.iWork.Keynote", "com.apple.freeform", "com.apple.journal",
        "com.microsoft.Word", "com.microsoft.Powerpoint", "net.shinyfrog.bear", "md.obsidian",
    ]

    static func key(_ key: Key, focusedRole: String?, isSearch: Bool, defaultButton: String?, inDialog: Bool, bundleID: String, app: String) -> Verdict {
        switch key {
        case .return:
            if focusedRole == "AXSecureTextField" { return .never(passwords) }
            if let defaultButton, focusedRole != "AXTextArea" { return click(role: "AXButton", label: defaultButton, inDialog: inDialog, app: app) }
            if isSearch || (focusedRole == "AXTextArea" && writesOnly.contains(bundleID)) { return .fine }
            return .ask("Return can send or confirm what's in \(app).")
        case .delete:
            return focusedRole.map(textRoles.contains) == true ? .fine : .ask("Delete can remove what's selected in \(app).")
        default: return .fine
        }
    }
}
