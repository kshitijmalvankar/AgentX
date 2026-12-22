import AppKit
import ApplicationServices

/// An Accessibility element that can be told apart from others and passed between threads.
struct AXItem: Hashable, @unchecked Sendable {
    let ref: AXUIElement
    static func == (a: AXItem, b: AXItem) -> Bool { CFEqual(a.ref, b.ref) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(ref)) }
}

/// Something in another app's window that Claude can name by its number.
struct AppItem: Equatable, Sendable {
    var number: Int
    var element: AXItem
    var role: String
    var label: String?
    var frame: CGRect?
    var isSearch = false
    var inDialog = false
}

/// The front window of an app, as Accessibility describes it: each thing you could use, with a number, and the text around it.
struct AppReading: Sendable {
    var title: String?
    var lines: [String] = []
    var items: [Int: AppItem] = [:]
    /// It has more than fits.
    var isCut = false
    var focused: AppItem?
    var defaultButton: String?
    var inDialog = false
}

/// Reads and works another app's window through Accessibility. Call these off the main thread: a busy app answers slowly.
enum AppWindow {
    static let lineLimit = 160, textLimit = 12_000

    /// `numbers`: what earlier readings called things, so a button keeps its number.
    static func read(pid: pid_t, numbers: inout [AXItem: Int], find: String? = nil) -> AppReading? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        ScreenTargets.switchOnTree(app, pid: pid)
        guard let window = ScreenTargets.frontWindow(of: app) else { return nil }
        var out = AppReading(title: ScreenTargets.value(window, kAXTitleAttribute))
        let subrole: String? = ScreenTargets.value(window, kAXSubroleAttribute)
        var root = window
        // A sheet covers the rest: nothing else can be used until it's answered.
        if let sheet = (ScreenTargets.value(window, kAXChildrenAttribute) as [AXUIElement]?)?.first(where: { (ScreenTargets.value($0, kAXRoleAttribute) as String?) == "AXSheet" }) {
            root = sheet
            out.inDialog = true
        }
        // Often the sheet itself is what Accessibility calls the front window.
        let role: String? = ScreenTargets.value(window, kAXRoleAttribute), isModal: Bool? = ScreenTargets.value(window, kAXModalAttribute)
        if role == "AXSheet" || isModal == true || [kAXDialogSubrole, kAXSystemDialogSubrole].contains(subrole) { out.inDialog = true }
        let button: AXUIElement? = ScreenTargets.value(root, kAXDefaultButtonAttribute) ?? ScreenTargets.value(window, kAXDefaultButtonAttribute)
        out.defaultButton = button.flatMap { ScreenTargets.label(of: $0, role: "AXButton") }
        let focused: AXUIElement? = ScreenTargets.value(app, kAXFocusedUIElementAttribute)
        let bounds = ScreenTargets.frame(of: window), wanted = find.map(NameMatch.fold)

        var length = 0, visited = 0
        let deadline = Date().addingTimeInterval(3)
        func add(_ line: String) {
            guard wanted.map({ NameMatch.fold(line).contains($0) }) ?? true else { return }
            guard out.lines.count < lineLimit, length < textLimit else { out.isCut = true; return }
            out.lines.append(line)
            length += line.count
        }
        func number(_ element: AXItem) -> Int {
            if let known = numbers[element] { return known }
            numbers[element] = numbers.count + 1
            return numbers.count
        }
        func walk(_ element: AXUIElement, depth: Int, inRow: Bool) {
            visited += 1
            guard depth < 60, visited < 5_000, Date() < deadline, !out.isCut else { out.isCut = out.isCut || depth < 60; return }
            guard let part = Part(element) else { return }
            // Scrolled away: only when it was asked for by name.
            if wanted == nil, let f = part.frame, f.width > 0, f.height > 0, let bounds, !bounds.intersects(f) { return }
            // A closed menu has no size.
            if part.role == "AXMenu", (part.frame?.height ?? 0) < 2 { return }
            let isFocused = focused.map { CFEqual($0, element) } ?? false
            if let kind = Self.kinds[part.role], !Self.windowButtons.contains(part.subrole ?? "") {
                let isRow = part.role == "AXRow" || part.role == "AXCell"
                let label = isRow ? rowText(element, own: part) : part.label(isField: kind == "text field" || kind == "text")
                // A row inside a row (a cell) says the same again.
                if !(isRow && (inRow || label == nil)) {
                    let item = AppItem(number: number(AXItem(ref: element)), element: AXItem(ref: element), role: part.role == "AXTextField" && part.subrole == kAXSecureTextFieldSubrole ? "AXSecureTextField" : part.role,
                                       label: label, frame: part.frame, isSearch: part.subrole == kAXSearchFieldSubrole, inDialog: out.inDialog)
                    out.items[item.number] = item
                    if isFocused { out.focused = item }
                    add("[\(item.number)] \(item.isSearch ? "search field" : kind)\(label.map { " “\($0)”" } ?? " (no name)")\(part.state(kind: kind, isSecret: item.role == "AXSecureTextField"))\(isFocused ? " (has the cursor)" : "")")
                }
                if ["button", "checkbox", "text field", "text", "link", "slider"].contains(kind) { return }
                part.children.forEach { walk($0, depth: depth + 1, inRow: inRow || isRow) }
                return
            }
            if part.role == "AXStaticText" || part.role == "AXHeading" {
                if !inRow, let text = part.text { add(shown(text)) }
                return
            }
            part.children.forEach { walk($0, depth: depth + 1, inRow: inRow) }
        }
        walk(root, depth: 0, inRow: false)
        return out
    }

    private static let windowButtons: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
    private static let kinds: [String: String] = [
        "AXButton": "button", "AXMenuButton": "menu", "AXPopUpButton": "menu", "AXMenuItem": "menu item", "AXCheckBox": "checkbox", "AXRadioButton": "option",
        "AXTextField": "text field", "AXSecureTextField": "text field", "AXSearchField": "text field", "AXComboBox": "text field", "AXTextArea": "text", "AXLink": "link", "AXTab": "tab", "AXTabButton": "tab",
        "AXSlider": "slider", "AXDisclosureTriangle": "button", "AXRow": "row", "AXCell": "row",
    ]

    /// Text from an app, on one line and without anything that looks like a password.
    static func shown(_ text: String, limit: Int = 400) -> String {
        if let secret = SecretDetector.find(in: text) { return "(not shown: looks like \(secret))" }
        let line = text.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces)
        return line.count > limit ? line.prefix(limit) + "…" : line
    }

    /// What a list row says.
    private static func rowText(_ row: AXUIElement, own: Part) -> String? {
        var texts = [own.title, own.description].compactMap { $0 }
        func collect(_ element: AXUIElement, depth: Int) {
            guard depth < 7, texts.count < 8, let part = Part(element) else { return }
            if ["AXStaticText", "AXTextField", "AXHeading"].contains(part.role), let text = part.text ?? part.title { texts.append(text) }
            part.children.prefix(12).forEach { collect($0, depth: depth + 1) }
        }
        if texts.isEmpty { own.children.prefix(12).forEach { collect($0, depth: 0) } }
        let text = shown(texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · "), limit: 160)
        return text.isEmpty ? nil : text
    }

    /// What a reading needs to know about an element, asked for in one go.
    private struct Part {
        var role = "", subrole: String?, title: String?, description: String?, help: String?, placeholder: String?, value: AnyObject?
        var isEnabled = true, isSelected = false, frame: CGRect?, children: [AXUIElement] = []

        private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXPlaceholderValue",
                                         kAXValueAttribute, kAXEnabledAttribute, kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]

        init?(_ element: AXUIElement) {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as [AnyObject]?, values.count == Self.attributes.count else { return nil }
            func text(_ i: Int) -> String? { (values[i] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
            func axValue(_ i: Int, _ type: AXValueType) -> AXValue? {
                guard CFGetTypeID(values[i]) == AXValueGetTypeID() else { return nil }
                let v = unsafeDowncast(values[i], to: AXValue.self)
                return AXValueGetType(v) == type ? v : nil
            }
            role = text(0) ?? ""
            subrole = text(1)
            (title, description, help, placeholder) = (text(2), text(3), text(4), text(5))
            value = axValue(6, .axError) == nil ? values[6] : nil
            isEnabled = (values[7] as? Bool) ?? true
            isSelected = (values[8] as? Bool) ?? false
            var point = CGPoint.zero, size = CGSize.zero
            if let p = axValue(9, .cgPoint), let s = axValue(10, .cgSize), AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &size) { frame = CGRect(origin: point, size: size) }
            if CFGetTypeID(values[11]) == CFArrayGetTypeID() { children = values[11] as? [AXUIElement] ?? [] }
        }

        var text: String? { (value as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? title ?? description }

        func label(isField: Bool) -> String? {
            let name = title ?? description ?? placeholder ?? (isField ? nil : value as? String) ?? help
            return name.map { shown($0, limit: 100) }.flatMap { $0.isEmpty ? nil : $0 }
        }

        func state(kind: String, isSecret: Bool) -> String {
            var out = ""
            switch kind {
            case "text field", "text":
                if isSecret { return " (password: the user's to fill in)" }
                if let text = value as? String { out = text.isEmpty ? ", empty" : ": “\(shown(text, limit: 2_000))”" }
            case "checkbox", "option":
                if let on = (value as? NSNumber)?.intValue { out = on == 0 ? " (off)" : " (on)" }
            case "menu", "slider":
                if let text = (value as? String) ?? (value as? NSNumber)?.stringValue, text != title { out = ": \(shown(text, limit: 80))" }
            case "row", "tab": if isSelected { out = " (selected)" }
            default: break
            }
            return isEnabled ? out : out + " (greyed out)"
        }
    }

    /// The text in the field with the cursor, unless it's a password.
    static func focusedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let focused: AXUIElement = ScreenTargets.value(app, kAXFocusedUIElementAttribute), let part = Part(focused),
              part.subrole != kAXSecureTextFieldSubrole, AppRules.textRoles.contains(part.role), let text = part.value as? String else { return nil }
        let line = shown(text, limit: 600)
        return line.isEmpty ? nil : line
    }

    // MARK: Doing things

    /// The element as it is now, or nil when it's gone.
    static func current(_ item: AppItem) -> (role: String, label: String?)? {
        guard let part = Part(item.element.ref), !part.role.isEmpty else { return nil }
        let isSecure = part.subrole == kAXSecureTextFieldSubrole, isRow = part.role == "AXRow" || part.role == "AXCell"
        let kind = kinds[part.role] ?? ""
        return (isSecure ? "AXSecureTextField" : part.role, isRow ? rowText(item.element.ref, own: part) : part.label(isField: kind == "text field" || kind == "text"))
    }

    /// Press it, or select it. False when only a real click would do.
    static func press(_ item: AppItem) throws -> Bool {
        let element = item.element.ref
        AXUIElementSetMessagingTimeout(element, 1.5)
        if (ScreenTargets.value(element, kAXEnabledAttribute) as Bool?) == false { throw ToolError("“\(item.label ?? "It")” is greyed out right now.") }
        if AppRules.textRoles.contains(item.role) { return AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success }
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        for action in [kAXPressAction, kAXPickAction] where (names as? [String] ?? []).contains(action) {
            // An alert or a menu that opens holds the app up, so it doesn't answer: that worked too.
            return [.success, .cannotComplete].contains(AXUIElementPerformAction(element, action as CFString))
        }
        var canSelect = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedAttribute as CFString, &canSelect) == .success, canSelect.boolValue {
            return AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
        }
        return false
    }

    /// Put text in a field. False when the app doesn't take it this way.
    static func fill(_ item: AppItem, with text: String, replacing: Bool) -> Bool {
        let element = item.element.ref
        AXUIElementSetMessagingTimeout(element, 1.5)
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let before: String? = ScreenTargets.value(element, kAXValueAttribute)
        let attribute = replacing ? kAXValueAttribute : kAXSelectedTextAttribute
        guard AXUIElementSetAttributeValue(element, attribute as CFString, text as CFString) == .success else { return false }
        // Some apps say yes and do nothing.
        let after: String? = ScreenTargets.value(element, kAXValueAttribute)
        return replacing ? after == text || (after?.contains(text) ?? false) : after != before || text.isEmpty
    }

    /// A key, without the keyboard where the app allows it. False when it has to be a real key press.
    static func key(_ key: AppRules.Key, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        let focused: AXUIElement? = ScreenTargets.value(app, kAXFocusedUIElementAttribute)
        func perform(_ action: String) -> Bool {
            var names: CFArray?
            guard let focused, AXUIElementCopyActionNames(focused, &names) == .success, (names as? [String] ?? []).contains(action) else { return false }
            return [.success, .cannotComplete].contains(AXUIElementPerformAction(focused, action as CFString))
        }
        guard let window = ScreenTargets.frontWindow(of: app) else { return false }
        let sheet = (ScreenTargets.value(window, kAXChildrenAttribute) as [AXUIElement]?)?.first { (ScreenTargets.value($0, kAXRoleAttribute) as String?) == "AXSheet" }
        func button(_ attribute: String) -> Bool {
            guard let button: AXUIElement = ScreenTargets.value(sheet ?? window, attribute) else { return false }
            return [.success, .cannotComplete].contains(AXUIElementPerformAction(button, kAXPressAction as CFString))
        }
        switch key {
        case .return:
            if focused.flatMap({ ScreenTargets.value($0, kAXRoleAttribute) as String? }) == "AXTextArea" { return false }
            return button(kAXDefaultButtonAttribute) || perform(kAXConfirmAction)
        case .escape: return button(kAXCancelButtonAttribute) || perform(kAXCancelAction)
        default: return false
        }
    }

    /// Real key presses, to that app only.
    static func press(_ key: AppRules.Key, times: Int, pid: pid_t) {
        for _ in 0..<times {
            for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down)?.postToPid(pid) }
            usleep(12_000)
        }
    }

    static func type(_ text: String, pid: pid_t) {
        // A few characters at a time: an event holds only so many.
        var rest = Array(text.utf16)[...]
        while !rest.isEmpty {
            var count = min(16, rest.count)
            if count < rest.count, UTF16.isLeadSurrogate(rest[rest.startIndex + count - 1]) { count -= 1 }
            let part = Array(rest.prefix(count))
            rest = rest.dropFirst(count)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
                event?.postToPid(pid)
            }
            usleep(8_000)
        }
    }
}
