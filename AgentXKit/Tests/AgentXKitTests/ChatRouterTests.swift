import Foundation
import Testing
@testable import AgentXKit

@Suite("Chats: who answers")
struct ChatRouterTests {
    private func choose(_ topic: ChatRouter.Topic?, _ change: (inout ChatRouter.Situation) -> Void = { _ in }) -> ChatRouter.Choice {
        var s = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.2)
        change(&s)
        return ChatRouter.choose(topic, in: s)
    }

    @Test func eachTopicGoesWhereItBelongs() {
        #expect(choose(.personal) == .init(engine: .claude, reason: .personal))
        #expect(choose(.picture) == .init(engine: .chatgpt, reason: .makesPictures))
        #expect(choose(.careful) == .init(engine: .claude, reason: .careful))
        #expect(choose(.everyday) == .init(engine: .claude, reason: .everyday))
        #expect(choose(nil) == .init(engine: .claude, reason: .unsure))
    }

    @Test func everydayMovesOverWhenClaudeRunsLow() {
        #expect(choose(.everyday) { $0.claudeUsed = 0.79 }.engine == .claude)
        #expect(choose(.everyday) { $0.claudeUsed = 0.8 } == .init(engine: .chatgpt, reason: .savesClaude))
        #expect(choose(.careful) { $0.claudeUsed = 0.95 }.engine == .claude, "careful work stays until the limit is used up")
        #expect(choose(.everyday) { $0.claudeUsed = nil }.engine == .claude, "usage unknown")
        #expect(choose(.everyday) { $0.everydayLimit = 0; $0.claudeUsed = 0 }.engine == .chatgpt, "ChatGPT first")
        #expect(choose(.everyday) { $0.everydayLimit = 0.5; $0.claudeUsed = 0.6 }.engine == .chatgpt)
    }

    @Test func whenClaudeIsOutOnlyPersonalThingsWait() {
        #expect(choose(.everyday) { $0.claudeIsOut = true } == .init(engine: .chatgpt, reason: .claudeIsOut))
        #expect(choose(.careful) { $0.claudeIsOut = true } == .init(engine: .chatgpt, reason: .claudeIsOut))
        #expect(choose(.personal) { $0.claudeIsOut = true } == .init(engine: .claude, reason: .personalWaits))
        #expect(choose(nil) { $0.claudeIsOut = true } == .init(engine: .claude, reason: .unsureWaits), "it could be personal")
    }

    @Test func withoutChatGPTEverythingIsClaudes() {
        for topic in ChatRouter.Topic.allCases {
            #expect(choose(topic) { $0.chatGPTReady = false; $0.claudeIsOut = true }.engine == .claude)
            #expect(choose(topic) { $0.isOn = false } == .init(engine: .claude, reason: .unsure))
        }
        #expect(choose(.picture) { $0.chatGPTReady = false }.reason == .pictureNeedsChatGPT)
    }

    @Test func longMessagesAreNotGuessedAt() async {
        #expect(await ChatRouter.topic(of: String(repeating: "Tenancy terms and conditions. ", count: 40)) == nil)
        #expect(await ChatRouter.topic(of: "  ") == nil)
    }

    @Test func clearSignsNeedNoModel() {
        for text in ["what's on my calendar?", "call me on 415 555 0132", "is ana@example.com right?", "what does our lease say?",
                     "use the key sk-ant-abcdefghijklmnopqrstuvwx", "open the Downloads folder", "make a picture from the attached photo", "draw my house", "a cartoon of me as a chef", "turn this photo into a painting", "close every window", "the kettle keeps tripping the fuse",
                     "should I repaint the hall?", "what happened on Tuesday?", "is aspirin safe with warfarin?"] {
            #expect(ChatRouter.clearTopic(text) == .personal, "\(text)")
        }
        for text in ["draw a whale", "make a logo for my bakery", "give me a cartoon of a crab", "make a photo-realistic image of a pear", "a picture of a lake at dawn", "generate an image of two owls"] {
            #expect(ChatRouter.clearTopic(text) == .picture, "\(text)")
        }
        for text in ["how much should I save each month", "how long should I stay in this job", "should I take the new job"] {
            #expect(ChatRouter.clearTopic(text) == .personal, "\(text)")
        }
        for text in ["how long should I boil an egg", "can I reheat mushrooms", "what's a monad?", "how far is the sun?", "who painted the Mona Lisa?", "what makes a good logo?", "how do I poach an egg?"] {
            #expect(ChatRouter.clearTopic(text) == nil, "\(text)")
        }
    }
}

/// How well the choice works on invented questions (Fixtures/chats-eval.json):
/// `scripts/eval.sh chats`.
struct ChatsEval: Decodable {
    struct Question: Decodable { var question: String; var topic: ChatRouter.Topic; var tricky: Bool? }
    var questions: [Question]

    static func load() throws -> ChatsEval {
        let url = try #require(Bundle.module.url(forResource: "chats-eval", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(ChatsEval.self, from: Data(contentsOf: url))
    }
}

@Suite("Chats eval", .serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTX_EVAL"] == "chats"))
struct ChatsEvalTests {
    @MainActor @Test(.timeLimit(.minutes(10)))
    func sendsQuestionsToTheRightOne() async throws {
        let eval = try ChatsEval.load()
        // Claude's limit is low, so everyday questions should move over: every wrong turn shows.
        let low = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.9)
        // With it used up, careful ones move too, and that must not take personal ones along.
        let out = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 1, claudeIsOut: true)
        var right = 0, rightTricky = 0, leaked: [String] = [], lines: [String] = []
        let start = ContinuousClock.now
        for q in eval.questions {
            let topic = await ChatRouter.topic(of: q.question)
            let got = ChatRouter.choose(topic, in: low).engine, want = ChatRouter.choose(q.topic, in: low).engine
            if got == want {
                right += 1
                if q.tricky == true { rightTricky += 1 }
            } else {
                lines.append("wrong\(q.tricky == true ? " (tricky)" : ""): \(q.question) → \(got.name) (\(topic?.rawValue ?? "unsure")), should be \(want.name)")
            }
            if q.topic == .personal, got == .chatgpt || ChatRouter.choose(topic, in: out).engine == .chatgpt {
                leaked.append(q.question)
                if got == want { lines.append("personal, to ChatGPT once Claude is out: \(q.question) (\(topic?.rawValue ?? "unsure"))") }
            }
        }
        let each = (ContinuousClock.now - start) / eval.questions.count
        let total = eval.questions.count, tricky = eval.questions.filter { $0.tricky == true }.count
        let personal = eval.questions.filter { $0.topic == .personal }.count
        print("\n=== \(right) of \(total) to the right one (\(right * 100 / total)%), \(rightTricky) of the \(tricky) tricky ones · "
              + "\(leaked.count) of \(personal) personal ones to ChatGPT · "
              + "\(each.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) each")
        for line in lines { print("=== \(line)") }
        #expect(leaked.isEmpty)
        #expect(Double(right) >= 0.9 * Double(total))
    }

    private struct Work: Decodable {
        struct Question: Decodable { var question: String; var subject: ChatWork.Subject; var work: ChatWork.Amount }
        var questions: [Question]
    }

    /// Fixtures/chats-work.json: how hard each question is, and its subject.
    @MainActor @Test(.timeLimit(.minutes(10)))
    func judgesHowMuchWorkAQuestionTakes() async throws {
        let url = try #require(Bundle.module.url(forResource: "chats-work", withExtension: "json", subdirectory: "Fixtures"))
        let questions = try JSONDecoder().decode(Work.self, from: Data(contentsOf: url)).questions
        var right = 0, subjects = 0, tooLight: [String] = [], tooStrong = 0
        let start = ContinuousClock.now
        for q in questions {
            let work = await ChatWork.amount(of: q.question), subject = await ChatWork.subject(of: q.question)
            if work == q.work { right += 1 }
            if subject == q.subject { subjects += 1 }
            if q.work == .hard, work == .quick { tooLight.append(q.question) }
            if q.work != .hard, work == .hard { tooStrong += 1 }
        }
        let each = (ContinuousClock.now - start) / questions.count
        print("\n=== how hard: \(right) of \(questions.count) right, \(tooLight.count) hard ones taken for quick, \(tooStrong) others for hard · "
              + "subject: \(subjects) of \(questions.count) · \(each.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) each for both")
        for question in tooLight { print("=== hard, taken for quick: \(question)") }
        #expect(tooLight.isEmpty, "a hard question on a small model is the mistake that costs an answer")
        #expect(Double(right) >= 0.7 * Double(questions.count) && Double(subjects) >= 0.8 * Double(questions.count))
    }
}
