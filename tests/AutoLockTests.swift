import Foundation

@main
struct AutoLockTests {
    @MainActor
    static func main() {
        let suiteName = "local.awakemenu.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var clock = Date(timeIntervalSince1970: 1_000_000)
        var idle: TimeInterval = 0
        var lidClosed = false
        var screenLocked = false
        var lockCount = 0

        func makeAutoLock() -> AutoLock {
            AutoLock(
                defaults: defaults,
                now: { clock },
                idleSeconds: { idle },
                isLidClosed: { lidClosed },
                isScreenLocked: { screenLocked },
                lockAction: {
                    lockCount += 1
                    return nil
                },
                observeSystemNotifications: false
            )
        }

        // 1. Idle timeout triggers lock once threshold is reached.
        let lock = makeAutoLock()
        precondition(!lock.isEnabled)
        lock.setIdle(minutes: 5)
        precondition(lock.idleMinutes == 5 && lock.isEnabled)

        clock = clock.addingTimeInterval(299)
        idle = 299
        lock.evaluate()
        precondition(lockCount == 0)

        clock = clock.addingTimeInterval(1)
        idle = 300
        lock.evaluate()
        precondition(lockCount == 1)

        // 2. Cooldown prevents double-triggering while macOS transitions to lock screen.
        clock = clock.addingTimeInterval(2)
        idle = 302
        lock.evaluate()
        precondition(lockCount == 1)

        // 3. While already locked, never re-trigger.
        screenLocked = true
        clock = clock.addingTimeInterval(600)
        idle = 902
        lock.evaluate()
        precondition(lockCount == 1)

        // 4. Unlocking with stale HID idle (e.g. Touch ID / Apple Watch) must not re-lock immediately.
        screenLocked = false
        lock.evaluate()
        precondition(lockCount == 1)

        clock = clock.addingTimeInterval(299)
        idle = 1201
        lock.evaluate()
        precondition(lockCount == 1)

        clock = clock.addingTimeInterval(1)
        idle = 1202
        lock.evaluate()
        precondition(lockCount == 2)

        // 5. Lid-close Immediate locks only on open -> closed transition.
        lock.setIdle(minutes: nil)
        screenLocked = false
        lidClosed = true
        lock.setLidClose(seconds: 0)
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 2) // Already closed when enabled: must not lock.

        lidClosed = false
        lock.evaluate()
        precondition(lockCount == 2)

        lidClosed = true
        lock.evaluate()
        precondition(lockCount == 3) // Transitioned open -> closed: locked immediately.

        // Unlocking while lid stays closed (clamshell mode) must not re-lock.
        screenLocked = true
        lock.evaluate()
        screenLocked = false
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 3)

        // 6. Lid-close delayed respects active external input and locks once idle for full delay.
        lidClosed = false
        lock.evaluate()
        lock.setLidClose(seconds: 60)
        lidClosed = true
        idle = 0
        clock = clock.addingTimeInterval(1)
        lock.evaluate()
        precondition(lockCount == 3)

        // User is actively typing on an external keyboard 65 s after closing the lid.
        clock = clock.addingTimeInterval(65)
        idle = 5
        lock.evaluate()
        precondition(lockCount == 3)

        // Once inactive for 60 s with the lid closed, it locks.
        clock = clock.addingTimeInterval(55)
        idle = 60
        lock.evaluate()
        precondition(lockCount == 4)

        // 7. Lock on Lid Open locks immediately on closed -> open transition only.
        lock.setIdle(minutes: nil)
        lock.setLidClose(seconds: nil)
        screenLocked = false
        lidClosed = false
        lock.setLockOnLidOpen(true)
        precondition(lock.lockOnLidOpen && lock.isEnabled)
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 4) // Lid stayed open: must not lock.

        lidClosed = true
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 4) // Lid closed: stays unlocked for unattended work.

        lidClosed = false
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 5) // Lid opened: locked immediately.

        // Unlocking while lid remains open must not re-lock.
        screenLocked = true
        lock.evaluate()
        screenLocked = false
        clock = clock.addingTimeInterval(10)
        lock.evaluate()
        precondition(lockCount == 5)

        // If already locked when lid opens, do not fire a redundant lock.
        lidClosed = true
        lock.evaluate()
        screenLocked = true
        lidClosed = false
        lock.evaluate()
        precondition(lockCount == 5)
        screenLocked = false
        lock.evaluate()
        precondition(lockCount == 5)

        // 8. Settings persist across relaunches.
        lock.setIdle(minutes: 15)
        lock.setLidClose(seconds: 300)
        lock.setLockOnLidOpen(true)
        let restored = makeAutoLock()
        precondition(restored.idleMinutes == 15 && restored.lidCloseSeconds == 300 && restored.lockOnLidOpen)

        // 9. Manual Lock Screen Now works immediately.
        restored.lockNow()
        precondition(lockCount == 6)

        print("Passed idle lock, unlock guard, cooldown, lid-close, lid-open, persistence, and manual lock.")
    }
}
