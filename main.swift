import AppKit
import Combine

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coffee = Coffee()
    private let doorstopper = Doorstopper()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let coffeeStatus = NSMenuItem()
    private let coffeeError = NSMenuItem()
    private let stopCoffeeItem = NSMenuItem()
    private let doorStatus = NSMenuItem()
    private let doorError = NSMenuItem()
    private let stopDoorItem = NSMenuItem()
    private var coffeeChoices: [NSMenuItem] = []
    private let startDoorItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private let loginError = NSMenuItem()
    private var loginErrorText: String?
    private var doorObservation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        menu.addItem(header("Caffeinate"))
        coffeeStatus.isEnabled = false
        coffeeError.isEnabled = false
        menu.addItem(coffeeStatus)
        menu.addItem(coffeeError)
        for mode in Coffee.Mode.allCases {
            let choices = NSMenu()
            choices.autoenablesItems = false
            for (title, minutes) in [("15 Minutes", 15), ("30 Minutes", 30), ("1 Hour", 60), ("2 Hours", 120), ("Until Stopped", nil)] {
                let item = action(title, #selector(startCoffee(_:)))
                item.representedObject = CoffeeChoice(mode: mode, minutes: minutes)
                choices.addItem(item)
            }
            let item = NSMenuItem(title: mode.title, action: nil, keyEquivalent: "")
            item.submenu = choices
            menu.addItem(item)
            coffeeChoices.append(item)
        }
        configure(stopCoffeeItem, "Stop Caffeinate", #selector(stopCoffee))
        menu.addItem(stopCoffeeItem)

        menu.addItem(.separator())
        menu.addItem(header("Doorstopper"))
        doorStatus.isEnabled = false
        doorError.isEnabled = false
        menu.addItem(doorStatus)
        menu.addItem(doorError)
        let durationsMenu = NSMenu()
        durationsMenu.autoenablesItems = false
        for minutes in Doorstopper.minuteOptions {
            let item = action(durationTitle(minutes), #selector(startDoor(_:)))
            item.tag = minutes ?? 0
            durationsMenu.addItem(item)
        }
        startDoorItem.title = "Keep Awake with Lid Closed"
        startDoorItem.submenu = durationsMenu
        menu.addItem(startDoorItem)
        configure(stopDoorItem, "Stop Doorstopper", #selector(stopDoor))
        menu.addItem(stopDoorItem)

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
        coffeeStatus.title = "Off"
        if let coffeeSession {
            let duration = coffeeSession.until.map { "Until \(formatted($0))" } ?? "Until stopped"
            coffeeStatus.title = "\(coffeeSession.mode.title) · \(duration)"
        }
        coffeeError.title = coffee.lastError ?? ""
        coffeeError.isHidden = coffee.lastError == nil
        coffeeChoices.forEach { $0.isEnabled = coffeeSession == nil }
        stopCoffeeItem.isEnabled = coffeeSession != nil

        let doorActive: Bool
        let doorCanStart: Bool
        switch doorstopper.status {
        case .off:
            doorStatus.title = "Off"
            doorActive = false
            doorCanStart = true
        case .on(let until):
            doorStatus.title = until.map { "On until \(formatted($0))" } ?? "On until stopped"
            doorActive = true
            doorCanStart = false
        case .unavailable(let reason):
            doorStatus.title = reason
            doorActive = false
            doorCanStart = false
        }
        doorError.title = doorstopper.lastError ?? ""
        doorError.isHidden = doorstopper.lastError == nil
        if doorstopper.isBusy {
            doorStatus.title = "Waiting for Doorstopper…"
        }
        startDoorItem.isEnabled = doorCanStart && !doorstopper.isBusy
        stopDoorItem.isEnabled = doorActive && !doorstopper.isBusy

        let loginStatus = LoginItem.status
        loginItem.title = loginStatus == .requiresApproval ? "Approve Open at Login in System Settings…" : "Open at Login"
        loginItem.state = loginStatus == .enabled ? .on : .off
        loginError.title = loginErrorText ?? ""
        loginError.isHidden = loginErrorText == nil

        let isActive = coffeeSession != nil || doorActive
        let name = isActive ? "AwakeMenu, active" : "AwakeMenu"
        let button = statusItem.button
        button?.image = NSImage(systemSymbolName: isActive ? "cup.and.saucer.fill" : "cup.and.saucer", accessibilityDescription: name)
        button?.toolTip = name
        button?.setAccessibilityLabel(name)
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
