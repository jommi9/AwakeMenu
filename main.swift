import AppKit
import Combine

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coffee = Coffee()
    private let doorstopper = Doorstopper()
    private let autoLock = AutoLock()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let coffeeError = NSMenuItem()
    private let stopCoffeeItem = NSMenuItem()
    private let doorError = NSMenuItem()
    private let stopDoorItem = NSMenuItem()
    private var coffeeChoices: [(mode: Coffee.Mode, item: NSMenuItem, note: NSMenuItem, stopSeparator: NSMenuItem)] = []
    private let doorItem = NSMenuItem()
    private let doorNote = NSMenuItem()
    private let doorStopSeparator = NSMenuItem.separator()
    private let autoLockError = NSMenuItem()
    private let idleLockItem = NSMenuItem()
    private var idleLockChoices: [(minutes: Int?, item: NSMenuItem)] = []
    private let lidLockItem = NSMenuItem()
    private var lidLockChoices: [(seconds: Int?, item: NSMenuItem)] = []
    private let lidOpenLockItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private let loginError = NSMenuItem()
    private var loginErrorText: String?
    private var doorObservation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        menu.addItem(header("Keep awake"))
        configure(stopCoffeeItem, "Stop", #selector(stopCoffee))
        for mode in Coffee.Mode.allCases {
            let choices = NSMenu()
            choices.autoenablesItems = false
            // Explanations sit inside the submenu: a tooltip on the parent would cover it.
            let note = NSMenuItem()
            note.isEnabled = false
            choices.addItem(note)
            for (title, minutes) in [("15 Minutes", 15), ("30 Minutes", 30), ("1 Hour", 60), ("2 Hours", 120), ("Until Stopped", nil)] {
                let item = action(title, #selector(startCoffee(_:)))
                item.representedObject = CoffeeChoice(mode: mode, minutes: minutes)
                choices.addItem(item)
            }
            let separator = NSMenuItem.separator()
            choices.addItem(separator)
            let item = NSMenuItem(title: mode.title, action: nil, keyEquivalent: "")
            item.submenu = choices
            menu.addItem(item)
            coffeeChoices.append((mode, item, note, separator))
        }

        let durationsMenu = NSMenu()
        durationsMenu.autoenablesItems = false
        doorNote.isEnabled = false
        durationsMenu.addItem(doorNote)
        for minutes in Doorstopper.minuteOptions {
            let item = action(durationTitle(minutes), #selector(startDoor(_:)))
            item.tag = minutes ?? 0
            durationsMenu.addItem(item)
        }
        durationsMenu.addItem(doorStopSeparator)
        configure(stopDoorItem, "Stop", #selector(stopDoor))
        durationsMenu.addItem(stopDoorItem)
        doorItem.submenu = durationsMenu
        menu.addItem(doorItem)

        // Errors appear only when something failed.
        coffeeError.isEnabled = false
        doorError.isEnabled = false
        menu.addItem(coffeeError)
        menu.addItem(doorError)
        menu.addItem(.separator())

        menu.addItem(header("Auto-lock"))
        let idleLockMenu = NSMenu()
        idleLockMenu.autoenablesItems = false
        let idleOffItem = action("Off", #selector(selectIdleLock(_:)))
        idleOffItem.tag = 0
        idleLockMenu.addItem(idleOffItem)
        idleLockChoices.append((nil, idleOffItem))
        for minutes in AutoLock.idleMinuteOptions {
            let item = action(idleDurationTitle(minutes), #selector(selectIdleLock(_:)))
            item.tag = minutes
            idleLockMenu.addItem(item)
            idleLockChoices.append((minutes, item))
        }
        idleLockItem.submenu = idleLockMenu
        menu.addItem(idleLockItem)

        let lidLockMenu = NSMenu()
        lidLockMenu.autoenablesItems = false
        let lidOffItem = action("Off", #selector(selectLidLock(_:)))
        lidOffItem.tag = -1
        lidLockMenu.addItem(lidOffItem)
        lidLockChoices.append((nil, lidOffItem))
        for seconds in AutoLock.lidCloseSecondOptions {
            let item = action(lidDelayTitle(seconds), #selector(selectLidLock(_:)))
            item.tag = seconds
            lidLockMenu.addItem(item)
            lidLockChoices.append((seconds, item))
        }
        lidLockItem.submenu = lidLockMenu
        menu.addItem(lidLockItem)

        configure(lidOpenLockItem, "On lid open", #selector(toggleLidOpenLock))
        menu.addItem(lidOpenLockItem)
        menu.addItem(action("Lock Screen Now", #selector(lockScreenNow)))
        autoLockError.isEnabled = false
        menu.addItem(autoLockError)
        menu.addItem(.separator())

        configure(loginItem, "Open at Login", #selector(toggleLogin))
        loginError.isEnabled = false
        menu.addItem(loginItem)
        menu.addItem(loginError)
        menu.addItem(action("Quit AwakeMenu", #selector(quit)))

        if CommandLine.arguments.contains("--enable-login") {
            setLoginEnabled(true)
        }

        coffee.onChange = { [weak self] in self?.updateStatus() }
        autoLock.onChange = { [weak self] in self?.updateStatus() }
        doorObservation = doorstopper.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        updateStatus()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateStatus()
        doorstopper.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coffee.stop()
    }

    private struct CoffeeChoice {
        let mode: Coffee.Mode
        let minutes: Int?
    }

    @objc private func startCoffee(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? CoffeeChoice else { return }
        coffee.start(choice.mode, duration: choice.minutes.map { TimeInterval($0) * 60 })
    }

    @objc private func stopCoffee() {
        coffee.stop()
    }

    @objc private func startDoor(_ sender: NSMenuItem) {
        doorstopper.start(minutes: sender.tag == 0 ? nil : sender.tag)
    }

    @objc private func stopDoor() {
        doorstopper.stop()
    }

    @objc private func selectIdleLock(_ sender: NSMenuItem) {
        autoLock.setIdle(minutes: sender.tag == 0 ? nil : sender.tag)
    }

    @objc private func selectLidLock(_ sender: NSMenuItem) {
        autoLock.setLidClose(seconds: sender.tag < 0 ? nil : sender.tag)
    }

    @objc private func toggleLidOpenLock() {
        autoLock.setLockOnLidOpen(!autoLock.lockOnLidOpen)
    }

    @objc private func lockScreenNow() {
        autoLock.lockNow()
    }

    @objc private func toggleLogin() {
        switch LoginItem.status {
        case .enabled: setLoginEnabled(false)
        case .requiresApproval: LoginItem.openSettings()
        case .notRegistered, .notFound: setLoginEnabled(true)
        @unknown default: break
        }
        updateStatus()
    }

    private func setLoginEnabled(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
            loginErrorText = nil
        } catch {
            loginErrorText = error.localizedDescription
        }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func updateStatus() {
        let coffeeSession = coffee.session
        show(coffee.lastError, in: coffeeError)
        for choice in coffeeChoices {
            let session = coffeeSession?.mode == choice.mode ? coffeeSession : nil
            choice.item.title = choice.mode.title + (session.map { timeLeft($0.until) } ?? "")
            choice.note.title = session.map { remaining($0.until) } ?? choice.mode.detail
            choice.item.state = session == nil ? .off : .on
            // One Stop item, moved into the submenu of the running mode.
            choice.stopSeparator.isHidden = session == nil
            if session != nil, stopCoffeeItem.menu !== choice.item.submenu {
                stopCoffeeItem.menu?.removeItem(stopCoffeeItem)
                choice.item.submenu?.addItem(stopCoffeeItem)
            }
        }
        if coffeeSession == nil {
            stopCoffeeItem.menu?.removeItem(stopCoffeeItem)
        }

        var doorTitle = "Lid closed…"
        var doorDetail = "Asks for your password"
        var doorActive = false
        var doorCanStart = true
        var doorReason: String?
        switch doorstopper.status {
        case .off:
            break
        case .on(let until):
            doorTitle = "Lid closed" + timeLeft(until)
            doorDetail = remaining(until)
            doorActive = true
        case .disabledElsewhere:
            doorTitle = "Lid closed · set elsewhere"
            doorDetail = "Turned off outside AwakeMenu"
            doorActive = true
        case .unavailable(let reason):
            doorReason = reason
            doorCanStart = false
        }
        show(doorReason ?? doorstopper.lastError, in: doorError)
        doorItem.title = doorstopper.isBusy ? "Lid closed · waiting…" : doorTitle
        doorNote.title = doorDetail
        doorItem.state = doorActive ? .on : .off
        doorItem.isEnabled = doorCanStart && !doorstopper.isBusy
        stopDoorItem.title = doorstopper.status == .disabledElsewhere ? "Turn Sleep Back On" : "Stop"
        stopDoorItem.isHidden = !doorActive
        doorStopSeparator.isHidden = !doorActive

        show(autoLock.lastError, in: autoLockError)
        if let minutes = autoLock.idleMinutes {
            idleLockItem.title = "After inactivity · \(shortMinutes(minutes))"
            idleLockItem.state = .on
        } else {
            idleLockItem.title = "After inactivity"
            idleLockItem.state = .off
        }
        for choice in idleLockChoices {
            choice.item.state = autoLock.idleMinutes == choice.minutes ? .on : .off
        }
        if let seconds = autoLock.lidCloseSeconds {
            lidLockItem.title = seconds == 0 ? "On lid close · immediately" : "On lid close · \(shortMinutes(seconds / 60))"
            lidLockItem.state = .on
        } else {
            lidLockItem.title = "On lid close"
            lidLockItem.state = .off
        }
        for choice in lidLockChoices {
            choice.item.state = autoLock.lidCloseSeconds == choice.seconds ? .on : .off
        }
        lidOpenLockItem.state = autoLock.lockOnLidOpen ? .on : .off

        let loginStatus = LoginItem.status
        loginItem.title = loginStatus == .requiresApproval ? "Approve Open at Login in System Settings…" : "Open at Login"
        loginItem.state = loginStatus == .enabled ? .on : .off
        show(loginErrorText, in: loginError)

        // The door shows whenever the Mac won't sleep with the lid closed; it outranks the cup.
        let symbol: String
        var parts: [String] = []
        if doorActive { parts.append("lid closed") }
        if let coffeeSession { parts.append(coffeeSession.mode.title) }
        if autoLock.isEnabled { parts.append("auto-lock") }
        if doorActive {
            symbol = "door.left.hand.open"
        } else {
            symbol = coffeeSession == nil ? "cup.and.saucer" : "cup.and.saucer.fill"
        }
        let name = parts.isEmpty ? "AwakeMenu" : "AwakeMenu: " + parts.joined(separator: ", ")
        let button = statusItem.button
        // Default symbol size (~13pt) looks undersized next to other menu bar extras; 16pt matches them.
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        button?.toolTip = name
        button?.setAccessibilityLabel(name)
    }

    /// "45 min left · until 08:12", "2 h 5 min left · until 10:30", or "until stopped".
    private func remaining(_ until: Date?) -> String {
        guard let until else { return "until stopped" }
        return "\(duration(until)) left · until \(formatted(until))"
    }

    /// " · 42 min" for a menu title; nothing for a session without a deadline.
    private func timeLeft(_ until: Date?) -> String {
        guard let until else { return "" }
        return " · " + duration(until)
    }

    private func duration(_ until: Date) -> String {
        let minutes = max(0, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Shows an error on one short line; the full text is in the tooltip so the menu stays narrow.
    private func show(_ message: String?, in item: NSMenuItem) {
        item.isHidden = message == nil
        guard let message else { return }
        let limit = 48
        item.title = message.count > limit ? String(message.prefix(limit - 1)) + "…" : message
        item.toolTip = message
    }

    private func formatted(_ date: Date) -> String {
        let dateStyle: DateFormatter.Style = Calendar.current.isDateInToday(date) ? .none : .short
        return DateFormatter.localizedString(from: date, dateStyle: dateStyle, timeStyle: .short)
    }

    private func durationTitle(_ minutes: Int?) -> String {
        guard let minutes else { return "Until Stopped" }
        if minutes < 60 { return "\(minutes) Minutes" }
        return minutes == 60 ? "1 Hour" : "\(minutes / 60) Hours"
    }

    private func idleDurationTitle(_ minutes: Int) -> String {
        if minutes == 1 { return "1 Minute" }
        return durationTitle(minutes)
    }

    private func lidDelayTitle(_ seconds: Int) -> String {
        if seconds == 0 { return "Immediately" }
        let minutes = seconds / 60
        return minutes == 1 ? "After 1 Minute" : "After \(minutes) Minutes"
    }

    private func shortMinutes(_ minutes: Int) -> String {
        minutes == 60 ? "1 h" : "\(minutes) min"
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        ])
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem()
        configure(item, title, selector)
        return item
    }

    private func configure(_ item: NSMenuItem, _ title: String, _ selector: Selector) {
        item.title = title
        item.action = selector
        item.target = self
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = MenuController()
    app.delegate = controller
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(controller) { app.run() }
}
