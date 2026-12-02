import AppKit

/// User-facing visibility preferences for the menu-bar utility.
enum PortSwitchAppearance {
    private static let menuBarKey = "appearance.showMenuBar"
    private static let dockKey = "appearance.showDock"

    static var showMenuBar: Bool {
        get { UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: menuBarKey) }
    }

    static var showDock: Bool {
        get { UserDefaults.standard.object(forKey: dockKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: dockKey) }
    }

    static func apply(to item: NSStatusItem) {
        item.isVisible = showMenuBar
        NSApp.setActivationPolicy(showDock ? .regular : .accessory)
        if showDock { installApplicationMenuIfNeeded() }
    }

    static func showEditor(for item: NSStatusItem) {
        let menuBar = NSButton(checkboxWithTitle: "Show in Menu Bar", target: nil, action: nil)
        menuBar.state = showMenuBar ? .on : .off
        let dock = NSButton(checkboxWithTitle: "Show in Dock", target: nil, action: nil)
        dock.state = showDock ? .on : .off
        let panel = NSStackView(views: [menuBar, dock])
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 8
        panel.frame = NSRect(x: 0, y: 0, width: 240, height: 52)

        let alert = NSAlert()
        alert.messageText = "Appearance"
        alert.informativeText = "Choose where PortSwitch appears. Double-click the app to reopen its controls when both icons are hidden."
        alert.accessoryView = panel
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        showMenuBar = menuBar.state == .on
        showDock = dock.state == .on
        apply(to: item)
    }

    private static func installApplicationMenuIfNeeded() {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()
        let appMenu = NSMenu(title: "PortSwitch")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)
        let about = NSMenuItem(title: "About PortSwitch", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApp
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit PortSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]
        quit.target = NSApp
        appMenu.addItem(quit)
        NSApp.mainMenu = main
    }
}
