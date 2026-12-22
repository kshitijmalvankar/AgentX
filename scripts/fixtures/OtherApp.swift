// A small app for scripts/test-other-apps.sh: the kinds of things Claude meets in other apps.
import AppKit

final class Delegate: NSObject, NSApplicationDelegate, NSTableViewDataSource {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 520, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let status = NSTextField(labelWithString: "Ready"), name = NSTextField(), secret = NSSecureTextField(), search = NSSearchField(), body = NSTextView(), table = NSTableView()
    var rows = ["Milk", "Eggs", "Tea"]

    func applicationDidFinishLaunching(_ note: Notification) {
        window.title = "Fixture"
        name.setAccessibilityLabel("Title"); secret.setAccessibilityLabel("Passcode"); secret.stringValue = "hunter2-very-secret"
        body.setAccessibilityLabel("Body"); body.isRichText = false
        let color = NSPopUpButton(title: "", target: nil, action: nil); color.addItems(withTitles: ["Red", "Green"]); color.setAccessibilityLabel("Color")
        let unnamed = NSButton(title: "", target: self, action: #selector(mystery)); unnamed.bezelStyle = .rounded
        let column = NSTableColumn(identifier: .init("a")); column.width = 200; table.addTableColumn(column); table.dataSource = self; table.headerView = nil
        let list = NSScrollView(); list.documentView = table
        let text = NSScrollView(); text.documentView = body; body.autoresizingMask = [.width]; body.frame = NSRect(x: 0, y: 0, width: 200, height: 80)
        let stack = NSStackView(views: [status, name, secret, search, text, list, NSStackView(views: [button("Add", #selector(add)), button("Send", #selector(send)), button("Delete…", #selector(remove)), unnamed]),
                                        NSStackView(views: [color, NSButton(checkboxWithTitle: "Pinned", target: nil, action: nil)])])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        for view in [text, list] { view.heightAnchor.constraint(equalToConstant: 80).isActive = true; view.widthAnchor.constraint(equalToConstant: 420).isActive = true }
        for view in [name, secret, search] { view.widthAnchor.constraint(equalToConstant: 420).isActive = true }
        window.contentView = stack
        window.orderFront(nil)
        let bar = NSMenu()
        for (title, items) in [("Fixture", [("Quit Fixture", #selector(NSApplication.terminate(_:)))]), ("File", [("New Note", #selector(add)), ("Delete Note", #selector(remove))]), ("Edit", [("Paste", #selector(NSText.paste(_:)))])] {
            let menu = NSMenu(title: title), item = NSMenuItem()
            item.submenu = menu
            for (name, action) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: "") }
            bar.addItem(item)
        }
        NSApp.mainMenu = bar
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { NSApp.terminate(nil) }   // never left behind
    }

    func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
    @objc func add() { rows.append(name.stringValue.isEmpty ? "New" : name.stringValue); table.reloadData(); status.stringValue = "\(rows.count) notes" }
    @objc func send() { status.stringValue = "Sent: \(body.string)" }
    @objc func mystery() { status.stringValue = "Mystery" }
    @objc func remove() {
        let alert = NSAlert()
        alert.messageText = "Remove this note?"
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { self.status.stringValue = $0 == .alertFirstButtonReturn ? "Removed" : "Kept" }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? { rows[row] }
}

let app = NSApplication.shared, delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
