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
        var takes: Duration?
        init(_ topic: ChatRouter.Topic?) { self.topic = topic }

        var work: ChatWork.Amount?
        var subject: ChatWork.Subject?
        @MainActor func sort(_ text: String, withSubject: Bool) async -> SortedQuestion {
            asked.append(text)
            let question = SortedQuestion(topic: topic, work: work, subject: withSubject ? subject : nil)
            guard let takes else { return question }
            do { try await Task.sleep(for: takes) } catch { return .init() }
            return question
        }
    }
    private func chooser(_ sorter: Sorter, pause: Duration = .zero) -> ChatChooser {
        ChatChooser(pause: pause, warmUp: { sorter.warmUps += 1 }, sort: sorter.sort)
    }
    private func wait(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func clearWordsSettleAtOnceAndTheModelDecidesTheRest() async {
        let sorter = Sorter(.everyday), c = chooser(sorter)
        c.textChanged("draw a whale", in: ready)
        #expect(c.plan(in: ready).choice == .init(engine: .chatgpt, reason: .makesPictures))
        c.textChanged("what's on my calendar", in: ready)
        #expect(c.plan(in: ready).choice == .init(engine: .claude, reason: .personal))
        #expect(sorter.asked.isEmpty)
        c.textChanged("why is the sky blue", in: ready)
        await wait { c.question.topic == .everyday }
        #expect(c.plan(in: ready).choice == .init(engine: .chatgpt, reason: .savesClaude))
        #expect(sorter.asked == ["why is the sky blue"])
        c.textChanged("why is the sky green", in: ready)
        #expect(sorter.warmUps == 1, "once, with the first text that needs the model")
    }

    @Test func aQuickReturnIsStillSortedFirst() async {
        let sorter = Sorter(.everyday), c = chooser(sorter, pause: .seconds(60))
        c.textChanged("why is the sky blue", in: ready)
        #expect(c.plan(in: ready).choice.engine == .claude, "nothing has been worked out yet")
        #expect(await c.plan(for: "why is the sky blue ", in: ready).engine == .chatgpt)
        #expect(sorter.asked == ["why is the sky blue"])

        // What's on screen is for the text before; what you send is looked at again.
        c.textChanged("draw a whale", in: ready)
        sorter.topic = .personal
        c.textChanged("the boiler is making a noise", in: ready)
        #expect(c.plan(in: ready).choice.engine == .chatgpt, "the last choice stays on screen while you type")
        #expect(await c.plan(for: "the boiler is making a noise", in: ready).engine == .claude)
        // Not sure is Claude's.
        sorter.topic = nil
        #expect(await c.plan(for: "hmm", in: ready).engine == .claude)
    }

    @Test func returnUsesTheLookThatsUnderWay() async {
        let sorter = Sorter(.everyday)
        sorter.takes = .milliseconds(60)
        let c = chooser(sorter)
        c.textChanged("why is the sky blue", in: ready)
        await wait { !sorter.asked.isEmpty }
        async let plan = c.plan(for: "why is the sky blue", in: ready)
        c.textChanged("", in: ready)   // the box empties when you send
        #expect(await plan.engine == .chatgpt)
        #expect(sorter.asked.count == 1, "it isn't looked at twice")
        // And what's settled already needs no look at all.
        c.textChanged("why is the sky green", in: ready)
        await wait { c.question.topic == .everyday }
        #expect(await c.plan(for: "why is the sky green", in: ready).engine == .chatgpt)
        #expect(sorter.asked.count == 2)
    }

    @Test func aStuckModelDoesntHoldYourMessage() async {
        let sorter = Sorter(.everyday)
        sorter.takes = .seconds(60)
        let c = ChatChooser(pause: .zero, patience: .milliseconds(30), warmUp: {}, sort: sorter.sort)
        #expect(await c.plan(for: "why is the sky blue", in: ready).engine == .claude)
    }

    @Test func yourPickHolds() async {
        let c = chooser(Sorter(nil))
        c.pick(.chatgpt)
        c.textChanged("what's on my calendar", in: ready)
        #expect(c.plan(in: ready).choice == .init(engine: .chatgpt, reason: .yours))
        #expect(await c.plan(for: "what's on my calendar", in: ready).engine == .chatgpt)
        c.pick(nil)
        #expect(c.plan(in: ready).choice.reason == .personal)
    }

    @Test func theModelIsLeftAloneWhenThereIsNothingToChoose() async {
        let sorter = Sorter(.everyday), c = chooser(sorter)
        c.textChanged("why is the sky blue", in: .init(chatGPTReady: false, matchesModel: false))
        c.textChanged("why is the sky green", in: .init(isOn: false, chatGPTReady: true))
        try? await Task.sleep(for: .milliseconds(40))
        #expect(sorter.asked.isEmpty)
        c.textChanged("draw a whale", in: .init(chatGPTReady: false))
        #expect(c.plan(in: .init(chatGPTReady: false)).choice.reason == .pictureNeedsChatGPT)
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
