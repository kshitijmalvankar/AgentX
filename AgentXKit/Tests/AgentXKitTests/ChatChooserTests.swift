import Foundation
import Testing
@testable import AgentXKit

@MainActor
@Suite("Claude or ChatGPT: choosing as you type")
struct ChatChooserTests {
    private let ready = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.9)

    /// Answers `topic` for everything, and counts how often it's asked.
    private final class Sorter {
        var topic: ChatRouter.Topic?
        var asked: [String] = []
        var warmUps = 0
        init(_ topic: ChatRouter.Topic?) { self.topic = topic }
    }
    private func chooser(_ sorter: Sorter, pause: Duration = .zero) -> ChatChooser {
        ChatChooser(pause: pause, warmUp: { sorter.warmUps += 1 }) { sorter.asked.append($0); return sorter.topic }
    }
    private func wait(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func clearWordsSettleAtOnceAndTheModelDecidesTheRest() async {
        let sorter = Sorter(.everyday), c = chooser(sorter)
        c.textChanged("draw a whale", in: ready)
        #expect(c.choice(in: ready) == .init(engine: .chatgpt, reason: .makesPictures))
        c.textChanged("what's on my calendar", in: ready)
        #expect(c.choice(in: ready) == .init(engine: .claude, reason: .personal))
        #expect(sorter.asked.isEmpty)
        c.textChanged("why is the sky blue", in: ready)
        await wait { c.topic == .everyday }
        #expect(c.choice(in: ready) == .init(engine: .chatgpt, reason: .savesClaude))
        #expect(sorter.asked == ["why is the sky blue"])
        c.textChanged("why is the sky green", in: ready)
        #expect(sorter.warmUps == 1, "once, with the first text that needs the model")
    }

    @Test func nothingYouTypedSinceTheLastLookGoesToChatGPT() async {
        let sorter = Sorter(.everyday), c = chooser(sorter)
        c.textChanged("why is the sky blue", in: ready)
        await wait { c.topic == .everyday }
        #expect(c.engine(for: "why is the sky blue ", in: ready) == .chatgpt)
        let slow = chooser(sorter, pause: .seconds(60))
        slow.textChanged("draw a whale", in: ready)
        slow.textChanged("draw a whale and a secret thing", in: ready)
        #expect(slow.engine(for: "draw a whale and a secret thing", in: ready) == .chatgpt, "still clearly a picture")
        slow.textChanged("the boiler is making a noise", in: ready)
        #expect(slow.choice(in: ready).engine == .chatgpt, "the last choice stays on screen while you type")
        #expect(slow.engine(for: "the boiler is making a noise", in: ready) == nil, "but it's worked out before it's sent")
    }

    @Test func sendingBeforeItsWorkedOutGoesToClaude() {
        let c = chooser(Sorter(.everyday), pause: .seconds(60))
        c.textChanged("why is the sky blue", in: ready)
        #expect(c.engine(for: "why is the sky blue", in: ready) == .claude, "Claude was on screen")
    }

    @Test func yourPickHolds() {
        let c = chooser(Sorter(nil))
        c.pick = .chatgpt
        c.textChanged("what's on my calendar", in: ready)
        #expect(c.choice(in: ready) == .init(engine: .chatgpt, reason: .yours))
        #expect(c.engine(for: "what's on my calendar", in: ready) == .chatgpt)
        c.pick = nil
        #expect(c.choice(in: ready).reason == .personal)
    }

    @Test func theModelIsLeftAloneWhenThereIsNothingToChoose() async {
        let sorter = Sorter(.everyday), c = chooser(sorter)
        c.textChanged("why is the sky blue", in: .init(chatGPTReady: false))
        c.textChanged("why is the sky green", in: .init(isOn: false, chatGPTReady: true))
        try? await Task.sleep(for: .milliseconds(40))
        #expect(sorter.asked.isEmpty)
        c.textChanged("draw a whale", in: .init(chatGPTReady: false))
        #expect(c.choice(in: .init(chatGPTReady: false)).reason == .pictureNeedsChatGPT)
    }

    @Test func settingsAndLimitsMakeTheSituation() {
        let defaults = UserDefaults(suiteName: "chooser-\(UUID().uuidString)")!
        let now = Date()
        func usage(_ session: Double, _ week: Double, resets: TimeInterval = 600) -> PlanUsage {
            PlanUsage(windows: [.init(id: "five_hour", label: "", fraction: session, resetsAt: now + resets),
                                .init(id: "seven_day", label: "", fraction: week, resetsAt: now + 9999)], fetchedAt: now)
        }
        func situation(_ u: PlanUsage?) -> ChatRouter.Situation { .now(claude: u, chatGPTReady: true, defaults: defaults, at: now) }
        #expect(situation(usage(0.79, 0.9)) == .init(isOn: true, chatGPTReady: true, claudeUsed: 0.79, claudeIsOut: false, everydayLimit: 0.8))
        #expect(situation(usage(1, 0.2)).claudeIsOut && situation(usage(0.1, 1)).claudeIsOut && !situation(nil).claudeIsOut)
        let reset = situation(usage(1, 0.2, resets: -60))
        #expect(!reset.claudeIsOut && reset.claudeUsed == 0, "a limit that has reset since is empty again")

        defaults.set("chatgpt", forKey: ChatChoiceSettings.everydayKey)
        #expect(ChatRouter.choose(.everyday, in: situation(usage(0, 0))).engine == .chatgpt)
        defaults.set("claude", forKey: ChatChoiceSettings.everydayKey)
        #expect(ChatRouter.choose(.everyday, in: situation(usage(0.99, 0))).engine == .claude)
        #expect(ChatRouter.choose(.everyday, in: situation(usage(1, 0))).engine == .chatgpt)
        defaults.set("claudeFirst", forKey: ChatChoiceSettings.everydayKey)
        defaults.set(0.5, forKey: ChatChoiceSettings.limitKey)
        #expect(ChatRouter.choose(.everyday, in: situation(usage(0.5, 0))).engine == .chatgpt)
        defaults.set(false, forKey: ChatChoiceSettings.onKey)
        #expect(!situation(nil).isOn)
    }
}
