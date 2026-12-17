import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac from going to sleep on its own while something important runs.
/// The display can still sleep, and closing the lid still sleeps the Mac.
/// Shows in `pmset -g assertions` under AgentX with its reason.
@MainActor
final class KeepAwake {
    private let reason: String
    private var assertion: IOPMAssertionID = 0
    private(set) var isHeld = false

    init(reason: String) { self.reason = reason }

    isolated deinit {
        if isHeld { IOPMAssertionRelease(assertion) }
    }

    func set(_ on: Bool) {
        if on, !isHeld {
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertion)
            isHeld = result == kIOReturnSuccess
        } else if !on, isHeld {
            IOPMAssertionRelease(assertion)
            isHeld = false
        }
    }
}
