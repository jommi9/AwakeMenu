import Foundation
import IOKit.pwr_mgt

@MainActor
final class Coffee {
    enum Mode: CaseIterable {
        case idle, display

        var title: String {
            switch self {
            case .idle: "Mac"
            case .display: "Mac + screen"
            }
        }

        var detail: String {
            switch self {
            case .idle: "Screen may turn off"
            case .display: "Screen stays on"
            }
        }

        fileprivate var assertionType: CFString {
            switch self {
            case .idle: kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
            case .display: kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
            }
        }
    }

    struct Session {
        let mode: Mode
        let until: Date?
    }

    private(set) var session: Session?
    private(set) var lastError: String?
    var onChange: (() -> Void)?

    private var assertionID: IOPMAssertionID?
    private var expiration: Timer?

    /// Starts a session, replacing any running one. The new assertion is taken
    /// before the old one is released, so the Mac is never left unprotected.
    func start(_ mode: Mode, duration: TimeInterval?) {
        guard duration.map({ $0.isFinite && $0 > 0 }) ?? true else {
            lastError = "Choose a duration greater than zero."
            onChange?()
            return
        }

        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            mode.assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "AwakeMenu — \(mode.title)" as CFString,
            &id
        )
        guard result == kIOReturnSuccess else {
            lastError = "Couldn’t keep the Mac awake (\(result))."
            onChange?()
            return
        }

        expiration?.invalidate()
        expiration = nil
        if let previous = assertionID {
            IOPMAssertionRelease(previous)
        }
        assertionID = id
        lastError = nil
        let until = duration.map { Date().addingTimeInterval($0) }
        session = Session(mode: mode, until: until)
        if let until {
            let timer = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.stop()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            expiration = timer
        }
        onChange?()
    }

    func stop() {
        guard let assertionID else { return }
        expiration?.invalidate()
        expiration = nil

        let result = IOPMAssertionRelease(assertionID)
        guard result == kIOReturnSuccess else {
            lastError = "Couldn’t stop keeping the Mac awake (\(result)). Try again or quit AwakeMenu."
            onChange?()
            return
        }

        self.assertionID = nil
        session = nil
        lastError = nil
        onChange?()
    }
}
