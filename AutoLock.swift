import CoreGraphics
import Darwin
import Foundation
import IOKit

@MainActor
final class AutoLock {
    /// Supported inactivity timeouts in minutes; nil disables inactivity auto-lock.
    static let idleMinuteOptions: [Int] = [1, 5, 10, 15, 30, 60]
    /// Supported lid-close lock delays in seconds (0 = immediately); nil disables lid-close auto-lock.
    static let lidCloseSecondOptions: [Int] = [0, 60, 300, 900]

    private static let idleDefaultsKey = "autoLock.idleMinutes"
    private static let lidCloseDefaultsKey = "autoLock.lidCloseSeconds"
    private static let lidOpenDefaultsKey = "autoLock.lockOnLidOpen"
    private static let lockCooldown: TimeInterval = 5

    private(set) var idleMinutes: Int?
    private(set) var lidCloseSeconds: Int?
    private(set) var lockOnLidOpen: Bool = false
    private(set) var lastError: String?
    var onChange: (() -> Void)?

    var isEnabled: Bool {
        idleMinutes != nil || lidCloseSeconds != nil || lockOnLidOpen
    }

    private let defaults: UserDefaults
    private let now: () -> Date
    private let idleSeconds: () -> TimeInterval
    private let isLidClosed: () -> Bool
    private let isScreenLocked: () -> Bool
    private let lockAction: () -> String?
    private let observeSystemNotifications: Bool

    private var timer: Timer?
    private var clamshellWatcher: ClamshellWatcher?
    private var notificationObservers: [NSObjectProtocol] = []
    private var wasLocked: Bool
    private var lastUnlockDate: Date
    private var idleArmedDate: Date
    private var lastLockTriggerDate: Date?
    private var wasLidClosed: Bool
    private var lidClosedAt: Date?
    private var lidLockArmed = false

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        idleSeconds: @escaping () -> TimeInterval = AutoLock.systemIdleSeconds,
        isLidClosed: @escaping () -> Bool = AutoLock.systemIsLidClosed,
        isScreenLocked: @escaping () -> Bool = AutoLock.systemIsScreenLocked,
        lockAction: @escaping () -> String? = AutoLock.systemLockScreen,
        observeSystemNotifications: Bool = true
    ) {
        self.defaults = defaults
        self.now = now
        self.idleSeconds = idleSeconds
        self.isLidClosed = isLidClosed
        self.isScreenLocked = isScreenLocked
        self.lockAction = lockAction
        self.observeSystemNotifications = observeSystemNotifications

        let currentTime = now()
        self.wasLocked = isScreenLocked()
        self.lastUnlockDate = currentTime
        self.idleArmedDate = currentTime
        self.wasLidClosed = isLidClosed()

        if let storedIdle = defaults.object(forKey: Self.idleDefaultsKey) as? Int,
           Self.idleMinuteOptions.contains(storedIdle) {
            self.idleMinutes = storedIdle
        }
        if let storedLid = defaults.object(forKey: Self.lidCloseDefaultsKey) as? Int,
           Self.lidCloseSecondOptions.contains(storedLid) {
            self.lidCloseSeconds = storedLid
        }
        self.lockOnLidOpen = defaults.bool(forKey: Self.lidOpenDefaultsKey)

        if observeSystemNotifications {
            registerNotifications()
        }
        updateMonitoring()
    }

    deinit {
        timer?.invalidate()
        clamshellWatcher = nil
        for observer in notificationObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    func setIdle(minutes: Int?) {
        if let minutes {
            guard Self.idleMinuteOptions.contains(minutes) else { return }
            defaults.set(minutes, forKey: Self.idleDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.idleDefaultsKey)
        }
        idleMinutes = minutes
        idleArmedDate = now()
        lastError = nil
        updateMonitoring()
        onChange?()
    }

    func setLidClose(seconds: Int?) {
        if let seconds {
            guard Self.lidCloseSecondOptions.contains(seconds) else { return }
            defaults.set(seconds, forKey: Self.lidCloseDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.lidCloseDefaultsKey)
        }
        lidCloseSeconds = seconds
        wasLidClosed = isLidClosed()
        lidClosedAt = nil
        lidLockArmed = false
        lastError = nil
        updateMonitoring()
        onChange?()
    }

    func setLockOnLidOpen(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.lidOpenDefaultsKey)
        lockOnLidOpen = enabled
        wasLidClosed = isLidClosed()
        lastError = nil
        updateMonitoring()
        onChange?()
    }

    func lockNow() {
        triggerLock(at: now())
    }

    func evaluate() {
        let currentTime = now()
        let locked = isScreenLocked()
        let lidClosed = isLidClosed()

        if locked {
            wasLocked = true
            if lidClosed {
                lidLockArmed = false
            }
            wasLidClosed = lidClosed
            return
        } else if wasLocked {
            wasLocked = false
            lastUnlockDate = currentTime
            lastLockTriggerDate = nil
        }

        let lidJustClosed = lidClosed && !wasLidClosed
        let lidJustOpened = !lidClosed && wasLidClosed

        if lidJustClosed {
            lidClosedAt = currentTime
            lidLockArmed = true
        } else if !lidClosed {
            lidClosedAt = nil
            lidLockArmed = false
        }
        wasLidClosed = lidClosed

        guard isEnabled else { return }

        if let triggered = lastLockTriggerDate,
           currentTime.timeIntervalSince(triggered) < Self.lockCooldown {
            return
        }

        let effectiveIdle = min(
            max(0, idleSeconds()),
            max(0, currentTime.timeIntervalSince(lastUnlockDate))
        )

        var shouldLock = false

        if lockOnLidOpen && lidJustOpened {
            shouldLock = true
        }

        if !shouldLock, let lidDelay = lidCloseSeconds, lidClosed, lidLockArmed, let closedAt = lidClosedAt {
            let sinceClosed = max(0, currentTime.timeIntervalSince(closedAt))
            if lidDelay == 0 {
                shouldLock = true
            } else if min(effectiveIdle, sinceClosed) >= TimeInterval(lidDelay) {
                shouldLock = true
            }
        }

        if !shouldLock, let idleMin = idleMinutes {
            let threshold = TimeInterval(idleMin) * 60
            let sinceArmed = max(0, currentTime.timeIntervalSince(idleArmedDate))
            if min(effectiveIdle, sinceArmed) >= threshold {
                shouldLock = true
            }
        }

        if shouldLock {
            if lidClosed {
                lidLockArmed = false
            }
            triggerLock(at: currentTime)
        }
    }

    private func triggerLock(at currentTime: Date) {
        lastLockTriggerDate = currentTime
        let error = lockAction()
        if lastError != error {
            lastError = error
            onChange?()
        }
    }

    private func updateMonitoring() {
        let needsClamshell = observeSystemNotifications && (lidCloseSeconds != nil || lockOnLidOpen)
        if needsClamshell {
            if clamshellWatcher == nil {
                clamshellWatcher = ClamshellWatcher { [weak self] in
                    MainActor.assumeIsolated {
                        self?.evaluate()
                    }
                }
            }
        } else {
            clamshellWatcher = nil
        }

        if isEnabled {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.evaluate()
                }
            }
            timer.tolerance = 0.25
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func registerNotifications() {
        let center = DistributedNotificationCenter.default()
        let lockedObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.wasLocked = true
                if self.isLidClosed() {
                    self.lidLockArmed = false
                }
            }
        }
        let unlockedObserver = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.wasLocked = false
                self.lastUnlockDate = self.now()
                self.lastLockTriggerDate = nil
            }
        }
        notificationObservers = [lockedObserver, unlockedObserver]
    }

    private nonisolated static let lockScreenSymbol: (@convention(c) () -> Void)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let sym = dlsym(handle, "SACLockScreenImmediate") else {
            return nil
        }
        return unsafeBitCast(sym, to: (@convention(c) () -> Void).self)
    }()

    nonisolated static func systemLockScreen() -> String? {
        if let lock = lockScreenSymbol {
            lock()
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? nil : "Couldn’t lock the screen."
        } catch {
            return "Couldn’t lock the screen: \(error.localizedDescription)"
        }
    }

    nonisolated static func systemIdleSeconds() -> TimeInterval {
        let anyEvent = CGEventType(rawValue: UInt32.max)!
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    nonisolated static func systemIsLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }
        return (property as? Bool) ?? ((property as? NSNumber)?.boolValue ?? false)
    }

    nonisolated static func systemIsScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let locked = session["CGSSessionScreenIsLocked"] else {
            return false
        }
        return (locked as? Bool) ?? ((locked as? NSNumber)?.boolValue ?? false)
    }
}

/// Delivers immediate callbacks on the main queue whenever IOPMrootDomain state (including lid clamshell state) changes.
private final class ClamshellWatcher {
    private var notifyPort: IONotificationPortRef?
    private var notification: io_object_t = 0
    private let onChange: () -> Void

    init?(onChange: @escaping () -> Void) {
        self.onChange = onChange
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else {
            IONotificationPortDestroy(port)
            return nil
        }
        defer { IOObjectRelease(service) }

        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceInterestCallback = { refCon, _, _, _ in
            guard let refCon else { return }
            let watcher = Unmanaged<ClamshellWatcher>.fromOpaque(refCon).takeUnretainedValue()
            watcher.onChange()
        }
        var interest: io_object_t = 0
        let status = IOServiceAddInterestNotification(
            port,
            service,
            kIOGeneralInterest,
            callback,
            refCon,
            &interest
        )
        guard status == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return nil
        }
        self.notifyPort = port
        self.notification = interest
    }

    deinit {
        if notification != 0 {
            IOObjectRelease(notification)
        }
        if let notifyPort {
            IONotificationPortDestroy(notifyPort)
        }
    }
}
