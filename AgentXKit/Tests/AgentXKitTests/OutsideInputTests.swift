import Foundation
import Testing
@testable import AgentXKit

@Suite("Secrets in text")
struct SecretKindsTests {
    /// A prefix and how many characters follow it.
    static let kinds: [(String, Int)] = [
        ("sk_live_", 24), ("glpat-", 20), ("npm_", 36), ("hf_", 34), ("GOCSPX-", 28), ("ya29.", 40), ("ASIA", 16), ("AKIA", 16), ("xapp-1-", 16), ("AGE-SECRET-KEY-1", 40),
    ]
    static let examples: [String] = kinds.map { $0.0 + String(repeating: "Q", count: $0.1) }
        + ["-----BEGIN PGP PRIVATE KEY BLOCK-----", "-----BEGIN OPENSSH PRIVATE KEY-----", "card 4242 4242 4242 4242"]

    @Test(arguments: examples)
    func areFound(_ text: String) { #expect(SecretDetector.find(in: "note: \(text) end") != nil) }

    @Test(arguments: ["Buy milk", "npm_config_registry", "hf_hub", "-----BEGIN PUBLIC KEY-----", "ya29", "order 1234 5678", "sk_buff is a struct"])
    func ordinaryTextIsFine(_ text: String) { #expect(SecretDetector.find(in: text) == nil) }
}

@Suite("Numbers from outside")
struct NumberTests {
    @Test func numbersAnIntCantHoldAreIgnored() {
        #expect(JSONValue.number(12.9).int == 12)
        #expect(JSONValue.number(-3.5).int == -3)
        for n in [1e300, -1e300, .infinity, -.infinity, .nan, 9.3e18] as [Double] {
            #expect(JSONValue.number(n).int == nil)
            _ = ToolArguments(values: ["limit": .number(n)]).int("limit", default: 5)
        }
        #expect(ToolArguments(values: ["limit": 1e300]).int("limit", default: 5) == 5)
    }
}
