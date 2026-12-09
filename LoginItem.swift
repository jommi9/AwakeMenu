import ServiceManagement

enum LoginItem {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        let status = service.status
        let isRegistered = status == .enabled || status == .requiresApproval
        guard enabled != isRegistered else { return }

        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }

    static func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
