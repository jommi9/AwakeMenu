import Foundation
import IOKit.pwr_mgt

@main
struct CoffeeTests {
    @MainActor
    static func main() {
        let coffee = Coffee()
        precondition(coffee.session == nil)
        coffee.start(.idle, duration: 0)
        precondition(coffee.session == nil && coffee.lastError != nil)

        coffee.start(.idle, duration: nil)
        precondition(coffee.session?.mode == .idle && coffee.session?.until == nil)
        precondition(coffee.lastError == nil)
        precondition(assertions().contains(kIOPMAssertionTypePreventUserIdleSystemSleep))
        coffee.start(.display, duration: nil)
        precondition(coffee.session?.mode == .display)
        precondition(assertions() == [kIOPMAssertionTypePreventUserIdleDisplaySleep as String])
        coffee.stop()
        precondition(coffee.session == nil && assertions().isEmpty)

        coffee.start(.display, duration: 0.75)
        precondition(coffee.session?.mode == .display && coffee.session?.until != nil)
        precondition(assertions().contains(kIOPMAssertionTypePreventUserIdleDisplaySleep))
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        precondition(coffee.session == nil && assertions().isEmpty)
        coffee.stop()
        precondition(coffee.lastError == nil)
        print("Passed idle assertion, session switch, manual stop, display assertion, and timed expiration.")
    }

    private static func assertions() -> [String] {
        var result: Unmanaged<CFDictionary>?
        precondition(IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess)
        let processes = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        return (processes?[NSNumber(value: getpid())] ?? []).compactMap { assertion in
            guard let name = assertion[kIOPMAssertionNameKey] as? String, name.hasPrefix("AwakeMenu") else { return nil }
            return assertion[kIOPMAssertionTypeKey] as? String
        }
    }
}
