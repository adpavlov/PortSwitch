import AppKit
import Carbon
import ServiceManagement

enum PortSwitchLogin {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static var requested: Bool { enabled || needsApproval }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != requested else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                if needsApproval { showApprovalPrompt() }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            if enabled && needsApproval {
                showApprovalPrompt()
                return
            }
            let alert = NSAlert(error: error)
            alert.messageText = enabled ? "Couldn’t turn on Open at Login" : "Couldn’t turn off Open at Login"
            alert.runModal()
        }
    }

    static func isLoginLaunch() -> Bool {
        isLoginEvent(NSAppleEventManager.shared().currentAppleEvent)
    }

    static func isLoginEvent(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    private static func showApprovalPrompt() {
        let alert = NSAlert()
        alert.messageText = "Approve Open at Login"
        alert.informativeText = "Allow PortSwitch in Login Items to start it when you sign in."
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
