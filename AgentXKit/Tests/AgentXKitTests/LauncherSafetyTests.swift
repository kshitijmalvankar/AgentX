import Foundation
import Testing
@testable import AgentXKit

/// What "Ask AgentX" from Siri, Shortcuts or Spotlight may do without you seeing it first.
@Suite("Ask AgentX from outside")
struct LauncherSafetyTests {
    @Test func onlySafeRowsRunByThemselves() {
        #expect(LauncherController.runsByItself(.open(URL(fileURLWithPath: "/Applications/Safari.app"))))
        #expect(LauncherController.runsByItself(.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)))
        #expect(!LauncherController.runsByItself(.open(URL(string: "https://example.com/login")!)), "a web page waits for you")
        #expect(!LauncherController.runsByItself(.tool(name: "apps_quit", args: ["name": "Xcode"], done: "Quit Xcode")))
        #expect(!LauncherController.runsByItself(.code("/code agentx delete the tests")))
        #expect(LauncherController.runsByItself(.askClaude("what's on my calendar?")))
        #expect(LauncherController.runsByItself(.local(LocalPlan(action: .showCalendar))))
        #expect(!LauncherController.runsByItself(.local(LocalPlan(action: .quitApp))))
        #expect(LauncherController.runsByItself(.copy("42")))
    }
    /// A file that runs when it's opened waits for you, whatever a Shortcut asked for.
    @Test func filesThatRunWaitForYou() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-open-\(UUID().uuidString)", isDirectory: true)
        let apps = folder.appendingPathComponent("Tool.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, executable: Bool = false) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return url
        }
        for name in ["report.pdf", "photo.jpg", "notes.txt", "list.csv", "letter.docx", "budget.xlsx", "talk.key", "song.mp3", "clip.mov"] {
            #expect(LauncherController.runsByItself(.open(try file(name))), "\(name) just opens")
        }
        #expect(LauncherController.runsByItself(.open(folder)), "a folder just opens")
        for name in ["setup.command", "setup.tool", "setup.terminal", "setup.sh", "setup.py", "setup.pkg", "setup.dmg", "setup.jar",
                     "setup.workflow", "setup.shortcut", "setup.mobileconfig", "setup.webloc", "setup.inetloc", "setup.fileloc", "page.html", "drawing.svg", "mystery"] {
            #expect(!LauncherController.runsByItself(.open(try file(name))), "\(name) waits")
        }
        #expect(!LauncherController.runsByItself(.open(try file("report", executable: true))))
        #expect(!LauncherController.runsByItself(.open(try file("notes2.txt", executable: true))))
        #expect(!LauncherController.runsByItself(.open(folder.appendingPathComponent("Tool.app"))), "an app outside Applications")
        let link = folder.appendingPathComponent("harmless.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try file("hidden.command"))
        #expect(!LauncherController.runsByItself(.open(link)), "what a link leads to counts")
    }
}
