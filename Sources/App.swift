import AppKit
import Carbon.HIToolbox
import OSLog

private weak var hotKeyOwner: PortSwitchController?
private var hotKeyHandler: EventHandlerRef?

private struct ShortcutBinding: Codable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String
}

private final class ShortcutRecorderField: NSButton {
    var binding = ShortcutBinding(keyCode: 18, modifiers: UInt32(controlKey | optionKey | cmdKey), label: "⌃⌥⌘1")
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); super.mouseDown(with: event) }
    @objc func beginRecording() { window?.makeFirstResponder(self) }
    override func becomeFirstResponder() -> Bool { wantsLayer = true; layer?.borderWidth = 1; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { layer?.borderWidth = 0; return super.resignFirstResponder() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { window?.makeFirstResponder(nil); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let mods = (flags.contains(.control) ? UInt32(controlKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0) | (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0)
        guard mods != 0 else { NSSound.beep(); return }
        let text = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + (event.charactersIgnoringModifiers ?? "?").uppercased()
        binding = ShortcutBinding(keyCode: UInt32(event.keyCode), modifiers: mods, label: text); title = text
    }
}

private final class MenuBrightnessView: NSView {
    let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let label = NSTextField(labelWithString: "Brightness")
    private let detail = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.frame = NSRect(x: 15, y: 33, width: 130, height: 17)
        detail.frame = NSRect(x: 147, y: 33, width: 84, height: 17)
        detail.alignment = .right
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        slider.frame = NSRect(x: 12, y: 5, width: 221, height: 25)
        slider.isContinuous = true
        addSubview(label)
        addSubview(detail)
        addSubview(slider)
    }

    func render(percent: Int?, message: String?) {
        if let percent {
            slider.integerValue = percent
            detail.stringValue = "\(percent)%"
        } else {
            detail.stringValue = message ?? "Unavailable"
        }
        slider.isEnabled = percent != nil
    }

    func displayPercent(_ percent: Int) { detail.stringValue = "\(percent)%" }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func setLabel(_ text: String) { label.stringValue = text; label.sizeToFit(); label.frame.size.width = max(100, label.frame.width) }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private struct DisplayLayoutRequest {
        let builtInID: CGDirectDisplayID
        let externalID: CGDirectDisplayID
        let mirrored: Bool
    }

    private let controller = PortSwitchController()
    private var statusItem: NSStatusItem!
    private var controlsWindow: NSWindow?
    private let statusLabel = NSTextField(wrappingLabelWithString: "Finding monitors")
    private let homeButton = NSButton()
    private let awayButton = NSButton()
    private let panelButton = NSButton()
    private let autoButton = NSButton()
    private let loginButton = NSButton(checkboxWithTitle: "Open at Login", target: nil, action: nil)
    private let statusMenu = NSMenu(title: "PortSwitch")
    private var externalBrightnessViews: [CGDirectDisplayID: MenuBrightnessView] = [:]
    private var externalContrastViews: [CGDirectDisplayID: MenuBrightnessView] = [:]

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchedAsLoginItem = PortSwitchLogin.isLoginLaunch()
        NSApp.setActivationPolicy(PortSwitchAppearance.showDock ? .regular : .accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "PortSwitchStatusItem"
        let image = Bundle.main.url(forResource: "PortSwitchStatus", withExtension: "pdf")
            .flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: "PortSwitch")
        image?.isTemplate = true
        image?.size = NSSize(width: 18, height: 18)
        statusItem.button?.image = image
        statusItem.button?.title = image == nil ? "PS" : ""
        statusItem.button?.toolTip = "PortSwitch"
        statusItem.button?.setAccessibilityLabel("PortSwitch")
        PortSwitchAppearance.apply(to: statusItem)
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        populateStatusMenu()
        statusItem.menu = statusMenu
        controller.onChange = { [weak self] in self?.refresh() }
        controller.start()
        if !launchedAsLoginItem && !CommandLine.arguments.contains("--background") { showControls() }
        if CommandLine.arguments.contains("--setup-brightness-keys") {
            DispatchQueue.main.async { [weak self] in
                self?.controller.showBrightness()
                self?.controller.setBrightnessKeys(true)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        DispatchQueue.main.async { [controller] in
            controller.shutdown { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if controlsWindow?.isVisible == true { refreshLoginCheckbox() }
        controller.refreshBrightnessKeyListener()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showControls()
        return false
    }

    private func refresh() {
        let builtInActive = PanelControl.isBuiltInActive
        statusLabel.stringValue = controller.status
        homeButton.title = controller.switchInputTitle
        awayButton.title = "Monitor Inputs"
        panelButton.title = builtInActive ? "Turn Off Built-in Screen" : "Turn On Built-in Screen"
        panelButton.toolTip = builtInActive ? nil : "Turns off automatic disconnect."
        homeButton.isEnabled = controller.canOpenInputs
        awayButton.isEnabled = controller.canOpenInputs
        panelButton.isEnabled = controller.canTogglePanel
        autoButton.state = controller.autoDisconnect ? .on : .off
        autoButton.isEnabled = controller.canToggleAutomaticScreenOff
        for (displayID, view) in externalBrightnessViews {
            let state = controller.menuBrightness(for: displayID)
            view.render(percent: state.percent, message: state.message)
        }
        for (displayID, view) in externalContrastViews {
            let state = controller.menuContrast(for: displayID)
            view.render(percent: state.percent, message: state.message)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        populateStatusMenu()
    }

    private func populateStatusMenu() {
        statusMenu.removeAllItems()
        externalBrightnessViews.removeAll()
        externalContrastViews.removeAll()

        let inputs = newSubmenu("Inputs", in: statusMenu)
        addInputActions(to: inputs)
        inputs.addItem(.separator())
        add("Monitor Inputs", to: inputs, action: #selector(openInputs), enabled: controller.canOpenInputs)
        add("Input Shortcuts", to: inputs, action: #selector(openInputShortcuts), enabled: controller.canOpenInputs)

        let displays = newSubmenu("Displays", in: statusMenu)
        let online = ResolutionControl.displays()
        let builtIn = online.first(where: \.isBuiltIn)
        let builtInID = builtIn?.id ?? PanelControl.disconnectedBuiltInDisplayID
        let externals = online.filter { !$0.isBuiltIn }
        let layout = DisplayMirroring.states()
        for display in online {
            let title = display.isBuiltIn ? "Built-in Display" : display.name
            let choices = newSubmenu(title, in: displays)
            if let builtInID {
                addLayoutOptions(to: choices, builtInID: builtInID, builtInOnline: builtIn != nil,
                                 externals: display.isBuiltIn ? externals : [display], states: layout)
            }
            addBrightness(for: display, to: choices)
            addContrast(for: display, to: choices)
            if display.isBuiltIn {
                addBuiltInControls(to: choices, screenIsOn: true)
            } else {
                add("Brightness Settings", to: choices, action: #selector(openBrightnessForDisplay))
                    .representedObject = NSNumber(value: display.id)
                if controller.brightnessKeysNeedSetup {
                    add("Set Up Brightness Keys", to: choices, action: #selector(openBrightnessKeyPermission))
                } else if !controller.brightnessKeysEnabled, controller.supportsInputSettings(for: display.id) {
                    add("Enable Brightness Keys", to: choices, action: #selector(enableBrightnessKeys))
                }
                if controller.supportsInputSettings(for: display.id) {
                    let displayInputs = newSubmenu("Inputs", in: choices)
                    if controller.isSelectedInputDisplay(display.id) { addInputActions(to: displayInputs) }
                    add("Monitor Inputs", to: displayInputs, action: #selector(openInputsForDisplay),
                        enabled: controller.canOpenInputs)
                        .representedObject = NSNumber(value: display.id)
                }
            }
            choices.addItem(.separator())
            let modes = ResolutionControl.modes(for: display)
            if modes.isEmpty {
                add(display.isMirrored ? "Mirrored display" : "No selectable resolutions", to: choices)
                continue
            }
            let quick = PortSwitchResolutionWindow.quickModes(modes)
            for mode in quick { addMode(mode, to: choices) }
            let others = modes.filter { mode in !quick.contains { $0.id == mode.id } }
            if !others.isEmpty {
                let more = newSubmenu("Other Resolutions", in: choices)
                for mode in others { addMode(mode, to: more) }
            }
        }
        if builtIn == nil, PanelControl.hasBuiltInDisplay {
            let choices = newSubmenu("Built-in Display", in: displays)
            if let builtInID {
                addLayoutOptions(to: choices, builtInID: builtInID, builtInOnline: false,
                                 externals: externals, states: layout)
            }
            addBuiltInControls(to: choices, screenIsOn: false)
        }
        displays.addItem(.separator())
        add("Open Displays", to: displays, action: #selector(openDisplays))

        statusMenu.addItem(.separator())
        let status = controller.status
        let compactStatus = status == "No controllable monitor selected" ? "No monitor selected" : status
        let statusTitle = compactStatus.count > 26 ? "See PortSwitch for status" : compactStatus
        add(statusTitle, to: statusMenu).toolTip = status
        if controller.hotKeyConflict { add("Shortcut conflict", to: statusMenu) }
        add("Open PortSwitch", to: statusMenu, action: #selector(showControls))
        let appearance = newSubmenu("Appearance", in: statusMenu)
        let menuBar = add("Show in Menu Bar", to: appearance, action: #selector(toggleMenuBar))
        menuBar.state = PortSwitchAppearance.showMenuBar ? .on : .off
        let dock = add("Show in Dock", to: appearance, action: #selector(toggleDock))
        dock.state = PortSwitchAppearance.showDock ? .on : .off
        statusMenu.addItem(.separator())
        add("Quit PortSwitch", to: statusMenu, action: #selector(quit))
    }

    private func addLayoutOptions(to menu: NSMenu, builtInID: CGDirectDisplayID, builtInOnline: Bool,
                                  externals: [ResolutionControl.Display], states: [DisplayMirroring.State]) {
        guard !externals.isEmpty else { return }
        let layout = newSubmenu("Display Layout", in: menu)
        for external in externals {
            let pair = externals.count > 1 ? newSubmenu(external.name, in: layout) : layout
            let mirrored = DisplayMirroring.isMirrored(externalID: external.id, builtInID: builtInID, states: states)
            if !builtInOnline { add("Built-in Screen Off", to: pair).state = .on }
            for (title, shouldMirror) in [("Extend Displays", false), ("Mirror Displays", true)] {
                let item = add(title, to: pair, action: #selector(setDisplayLayout),
                               enabled: controller.canChangeDisplayLayout)
                item.state = builtInOnline && shouldMirror == mirrored ? .on : .off
                item.toolTip = "Uses both screens and turns off automatic disconnect."
                item.representedObject = DisplayLayoutRequest(builtInID: builtInID, externalID: external.id,
                                                             mirrored: shouldMirror)
            }
        }
    }

    private func addInputActions(to menu: NSMenu) {
        add(controller.activeInputTitle, to: menu)
        add(controller.switchInputTitle + "  " + controller.shortcutLabel(3), to: menu,
            action: #selector(switchObservedInput), enabled: controller.canOpenInputs)
        menu.addItem(.separator())
        let ports = controller.detectedInputs
        let recent = ports.filter { controller.isRecentInput($0.value) }
        let other = ports.filter { !controller.isRecentInput($0.value) }
        func addPort(_ port: MonitorInputControl.Port, to destination: NSMenu) {
            let suffix = port.value == controller.currentInput ? " · Active" : ""
            let shortcut = controller.activeTargetID.flatMap {
                controller.inputShortcutLabel(targetID: $0, input: port.value)
            }.map { "  " + $0 } ?? ""
            let item = add(port.name + suffix + shortcut, to: destination, action: #selector(selectMonitorInput),
                           enabled: controller.canChangeInput)
            item.representedObject = NSNumber(value: port.value)
            item.state = port.value == controller.currentInput ? .on : .off
        }
        for port in recent { addPort(port, to: menu) }
        if !other.isEmpty {
            let supported = newSubmenu("Other Supported Ports", in: menu)
            for port in other { addPort(port, to: supported) }
        }
        if ports.isEmpty { add("No input reported", to: menu) }
        menu.addItem(.separator())
        add(controller.previousInputTitle + "  " + controller.shortcutLabel(1), to: menu,
            action: #selector(showPreviousInput), enabled: controller.previousInput != nil && controller.canChangeInput)
    }

    private func addBuiltInControls(to menu: NSMenu, screenIsOn: Bool) {
        let title = screenIsOn ? "Turn Off Built-in Screen" : "Turn On Built-in Screen"
        let power = add(title, to: menu, action: #selector(setBuiltInScreen), enabled: controller.canTogglePanel)
        power.representedObject = NSNumber(value: !screenIsOn)
        if screenIsOn && !power.isEnabled {
            power.toolTip = "The selected external monitor must be showing this Mac."
        }
        if !screenIsOn { power.toolTip = "Turns off automatic disconnect." }
        let auto = add("Turn Off Automatically", to: menu, action: #selector(toggleAuto),
                       enabled: controller.canToggleAutomaticScreenOff)
        auto.state = controller.autoDisconnect ? .on : .off
        auto.toolTip = "Uses the external screen while the selected monitor shows this Mac."
        let keep = add("Keep Built-in Screen Connected", to: menu, action: #selector(recover),
                       enabled: PanelControl.canRestore)
        keep.state = screenIsOn && !controller.autoDisconnect ? .on : .off
        keep.toolTip = "Leaves the built-in screen connected to reduce Spaces changes."
    }

    private func addBrightness(for display: ResolutionControl.Display, to menu: NSMenu) {
        let view = MenuBrightnessView(frame: NSRect(x: 0, y: 0, width: 245, height: 52))
        view.slider.tag = Int(display.id)
        view.slider.target = self
        view.slider.action = #selector(menuBrightnessChanged)
        view.slider.setAccessibilityLabel("Brightness for \(display.name)")
        if display.isBuiltIn {
            view.render(percent: BuiltInBrightness.optionalPercent(for: display.id), message: nil)
        } else {
            let state = controller.menuBrightness(for: display.id)
            view.render(percent: state.percent, message: state.message)
            externalBrightnessViews[display.id] = view
        }
        let item = NSMenuItem(title: "Brightness", action: nil, keyEquivalent: "")
        item.view = view
        menu.addItem(item)
    }

    private func addContrast(for display: ResolutionControl.Display, to menu: NSMenu) {
        let view = MenuBrightnessView(frame: NSRect(x: 0, y: 0, width: 245, height: 52))
        view.setLabel(display.isBuiltIn ? "Contrast (Software)" : "Contrast")
        view.slider.tag = Int(display.id)
        view.slider.target = self
        view.slider.action = #selector(menuContrastChanged)
        view.slider.setAccessibilityLabel("Contrast for \(display.name)")
        if display.isBuiltIn {
            view.slider.toolTip = "50% restores the screen’s original contrast."
            view.render(percent: NativeDisplayContrast.percent(for: display.id), message: nil)
        } else {
            let state = controller.menuContrast(for: display.id)
            view.render(percent: state.percent, message: state.message)
            externalContrastViews[display.id] = view
        }
        let item = NSMenuItem(title: "Contrast", action: nil, keyEquivalent: "")
        item.view = view
        menu.addItem(item)
    }

    @discardableResult
    private func add(_ title: String, to menu: NSMenu, action: Selector? = nil,
                     enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled && action != nil
        menu.addItem(item)
        return item
    }

    private func newSubmenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        item.submenu = menu
        parent.addItem(item)
        return menu
    }

    private func addMode(_ mode: ResolutionControl.Mode, to menu: NSMenu) {
        let preset = mode.isAuthoritativeDefault ? "Default · " : ""
        let item = add(preset + mode.displayLabel, to: menu, action: #selector(selectDisplayMode))
        item.representedObject = mode
        item.state = mode.isCurrent ? .on : .off
    }

    @objc private func showPreviousInput() { controller.selectPreviousInput() }
    @objc private func switchObservedInput() { controller.selectNextInput() }
    @objc private func selectMonitorInput(_ sender: NSMenuItem) {
        guard let value = (sender.representedObject as? NSNumber)?.uint16Value else { return }
        controller.selectInput(value)
    }
    @objc private func togglePanel() { requestPanelState(enabled: !PanelControl.isBuiltInActive) }
    @objc private func setBuiltInScreen(_ sender: NSMenuItem) {
        guard let enabled = sender.representedObject as? NSNumber else { return }
        requestPanelState(enabled: enabled.boolValue)
    }

    private func requestPanelState(enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.controller.setPanel(enabled: enabled, manual: true) { [weak self] changed in
                guard let self, !changed else { return }
                let alert = NSAlert()
                alert.messageText = enabled ? "Could not turn on the built-in screen" : "Could not turn off the built-in screen"
                alert.informativeText = self.controller.status
                alert.runPortSwitchModal()
            }
        }
    }
    @objc private func toggleAuto() { controller.setAutoDisconnect(!controller.autoDisconnect) }
    @objc private func recover() { controller.recover() }
    @objc private func openInputs() { controller.showInputs() }
    @objc private func openInputsForDisplay(_ sender: NSMenuItem) {
        guard let displayID = (sender.representedObject as? NSNumber)?.uint32Value else { return }
        controller.showInputs(for: displayID)
    }
    @objc private func openDisplays() { PortSwitchResolutionWindow.show() }
    @objc private func selectDisplayMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? ResolutionControl.Mode, !mode.isCurrent else { return }
        PortSwitchResolutionWindow.preview(mode)
    }
    @objc private func openBrightness() { controller.showBrightness() }
    @objc private func openBrightnessForDisplay(_ sender: NSMenuItem) {
        guard let displayID = (sender.representedObject as? NSNumber)?.uint32Value else { return }
        controller.showBrightness(for: displayID)
    }
    @objc private func openBrightnessKeyPermission() { controller.openBrightnessKeyPermission() }
    @objc private func enableBrightnessKeys() { controller.setBrightnessKeys(true) }
    @objc private func menuBrightnessChanged(_ sender: NSSlider) {
        let displayID = CGDirectDisplayID(sender.tag)
        let percent = Int(sender.doubleValue.rounded())
        let view = sender.superview as? MenuBrightnessView
        view?.displayPercent(percent)
        if CGDisplayIsBuiltin(displayID) != 0 {
            do { try BuiltInBrightness.setPercent(percent, for: displayID) }
            catch { view?.render(percent: nil, message: "Unavailable") }
        } else {
            controller.setMenuBrightness(percent, for: displayID)
        }
    }
    @objc private func menuContrastChanged(_ sender: NSSlider) {
        let displayID = CGDirectDisplayID(sender.tag)
        let percent = Int(sender.doubleValue.rounded())
        let view = sender.superview as? MenuBrightnessView
        if CGDisplayIsBuiltin(displayID) != 0 {
            if NativeDisplayContrast.setPercent(percent, for: displayID) {
                view?.displayPercent(percent)
            } else {
                view?.render(percent: nil, message: "Unavailable")
            }
        } else {
            view?.displayPercent(percent)
            controller.setMenuContrast(percent, for: displayID)
        }
    }
    @objc private func setDisplayLayout(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? DisplayLayoutRequest else { return }
        DispatchQueue.main.async { [weak self] in
            self?.controller.setDisplayLayout(mirrored: request.mirrored, externalID: request.externalID,
                                              builtInID: request.builtInID) { error in
                guard let error else { return }
                let alert = NSAlert(error: error)
                alert.messageText = "Could not change display layout"
                alert.runPortSwitchModal()
            }
        }
    }
    @objc private func openShortcuts() { controller.showShortcuts() }
    @objc private func openInputShortcuts() { controller.showInputShortcuts() }
    @objc private func openAppearance() { PortSwitchAppearance.showEditor(for: statusItem) }
    @objc private func showAbout() { NSApp.orderFrontStandardAboutPanel(nil) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func toggleMenuBar() {
        PortSwitchAppearance.showMenuBar.toggle()
        PortSwitchAppearance.apply(to: statusItem)
    }

    @objc private func toggleDock() {
        PortSwitchAppearance.showDock.toggle()
        PortSwitchAppearance.apply(to: statusItem)
    }
    @objc private func toggleLogin(_ sender: NSButton) {
        PortSwitchLogin.setEnabled(sender.state == .on)
        refreshLoginCheckbox()
    }

    private func refreshLoginCheckbox() {
        loginButton.state = PortSwitchLogin.requested ? .on : .off
    }

    @objc private func showControls() {
        if controlsWindow == nil { controlsWindow = makeControlsWindow() }
        PortSwitchWindowPresentation.controls = controlsWindow
        refreshLoginCheckbox()
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        controlsWindow?.orderFrontRegardless()
        controlsWindow?.makeKeyAndOrderFront(nil)
    }

    private func makeControlsWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 274),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "PortSwitch"
        window.isReleasedWhenClosed = false
        window.center()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 274))
        window.contentView = content

        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.frame = NSRect(x: 22, y: 223, width: 596, height: 28)
        statusLabel.maximumNumberOfLines = 2
        content.addSubview(statusLabel)

        func place(_ button: NSButton, title: String, action: Selector, frame: NSRect, symbol: String) {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.frame = frame
            if !symbol.isEmpty {
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            button.imagePosition = .imageLeading
            content.addSubview(button)
        }
        place(homeButton, title: "Switch Input", action: #selector(switchObservedInput), frame: NSRect(x: 20, y: 176, width: 290, height: 36), symbol: "arrow.left.arrow.right")
        place(awayButton, title: "Monitor Inputs", action: #selector(openInputs), frame: NSRect(x: 330, y: 176, width: 290, height: 36), symbol: "arrow.right.square")
        place(panelButton, title: "Turn On Built-in Screen", action: #selector(togglePanel), frame: NSRect(x: 20, y: 126, width: 230, height: 32), symbol: "rectangle.inset.filled")

        loginButton.target = self
        loginButton.action = #selector(toggleLogin(_:))
        loginButton.frame = NSRect(x: 334, y: 130, width: 205, height: 24)
        refreshLoginCheckbox()
        content.addSubview(loginButton)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let about = NSButton(title: version.map { "Version \($0)" } ?? "About PortSwitch", target: self, action: #selector(showAbout))
        about.bezelStyle = .rounded
        about.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        about.imagePosition = .imageLeading
        about.toolTip = "About PortSwitch"
        about.setAccessibilityLabel("\(about.title), About PortSwitch")
        about.frame = NSRect(x: 500, y: 90, width: 120, height: 24)
        content.addSubview(about)

        autoButton.setButtonType(.switch)
        autoButton.title = "Turn off built-in screen automatically"
        autoButton.target = self
        autoButton.action = #selector(toggleAuto)
        autoButton.frame = NSRect(x: 24, y: 94, width: 450, height: 24)
        content.addSubview(autoButton)
        let help = NSTextField(wrappingLabelWithString: "The built-in screen returns when you switch away or unplug the monitor. Leave this off to keep it connected and reduce Spaces changes.")
        help.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: 11)
        help.frame = NSRect(x: 43, y: 54, width: 426, height: 32)
        content.addSubview(help)

        for (index, entry) in [("Displays", #selector(openDisplays), "display.2"),
                                ("Brightness", #selector(openBrightness), "sun.max"), ("Shortcuts", #selector(openShortcuts), "keyboard"),
                                ("Input Shortcuts", #selector(openInputShortcuts), ""),
                                ("Appearance", #selector(openAppearance), "gearshape")].enumerated() {
            place(NSButton(), title: entry.0, action: entry.1,
                  frame: NSRect(x: 16 + index * 123, y: 14, width: 117, height: 30), symbol: entry.2)
        }
        return window
    }
}

private final class PortSwitchController: NSObject {
    private struct InputHistory {
        var last: UInt16?
        var previous: UInt16?
        var macObservation: UInt16?
        var pending: UInt16?

        mutating func observe(_ value: UInt16) {
            if let last, last != value { previous = last }
            last = value
            if pending == value { pending = nil }
        }
    }

    private enum LayoutError: LocalizedError {
        case busy, restoreFailed

        var errorDescription: String? {
            switch self {
            case .busy: return "Finish the current display change or resolution preview first."
            case .restoreFailed: return "PortSwitch could not turn on the built-in screen."
            }
        }
    }

    private typealias Target = MonitorInputControl.Target
    private typealias Port = MonitorInputControl.Port
    private static let targetKey = "input.target.id"
    private static let recentKey = "inputs.recentSources"
    private static let labelsKey = "inputs.observedSourceLabels"
    private static let knownInputsKey = "inputs.shortcutCatalog"
    private static let panelLog = Logger(subsystem: "local.portswitch.app", category: "BuiltInDisplay")
    private let io = DispatchQueue(label: "PortSwitch.ddc")
    // Accessed only on the DDC queue.
    private struct CapabilitySnapshot {
        let ports: [Port]
        var refreshAfter: TimeInterval
    }
    private var capabilityCache: [String: CapabilitySnapshot] = [:]
    private let panelQueue = DispatchQueue(label: "PortSwitch.built-in-display", qos: .userInitiated)
    private let displayPower = DisplayPowerMonitor()
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var panelRecoveryTimer: DispatchSourceTimer?
    private var screenObserver: NSObjectProtocol?
    private var screenPowerObservers: [NSObjectProtocol] = []
    private var hotKeys: [UInt32: EventHotKeyRef] = [:]
    private var inputShortcutRoutes: [UInt32: (String, UInt16)] = [:]
    private var endpoint: Target?
    private var ports: [Port] = []
    private var inputChoicesCache: [String: InputChoices] = [:]
    private var discoveredTargets: [Target] = []
    private var activePort: UInt16?
    private var inputHistory: [String: InputHistory] = [:]
    private var refreshing = false
    private var switching = false
    private var configuring = false
    private var panelChangeInFlight = false
    private var restoreRequested = false
    private var panelExternalID: CGDirectDisplayID?
    private var nextAutomaticPanelAttempt: TimeInterval = 0
    private var homeInputStability = PanelInputStability()
    private var shutdownReply: (() -> Void)?
    private let brightnessKeys = BrightnessKeyMonitor()
    private var brightnessWindow: PortSwitchBrightnessWindow?
    private var brightnessWindowTarget: Target?
    private var brightnessRequestedDisplayID: CGDirectDisplayID?
    private var brightnessTargets: [Target] = []
    private var brightnessValues: [String: MonitorInputControl.Brightness] = [:]
    private var contrastValues: [String: MonitorInputControl.Contrast] = [:]
    private var unavailableContrast = Set<String>()
    private var readingContrast = Set<String>()
    private var pendingContrast: [String: (Target, UInt16)] = [:]
    private var writingContrastID: String?
    private var unavailableBrightness: Set<String> = []
    private var readingBrightness: Set<String> = []
    private var pendingBrightness: [String: (Target, UInt16)] = [:]
    private var writingBrightnessID: String?
    private var deferredBrightnessSteps: [String: Int] = [:]
    private var brightnessMessage = ""
    var hotKeyConflict = false
    var onChange: (() -> Void)?
    private(set) var status = "Finding monitors"

    var autoDisconnect: Bool { PanelControl.canRestore && defaults.bool(forKey: "autoDisconnect") }
    var canToggleAutomaticScreenOff: Bool { !panelChangeInFlight && PanelControl.canRestore && displayPower.isRegistered }
    var canChangeDisplayLayout: Bool {
        !panelChangeInFlight && !switching && !PortSwitchResolutionWindow.hasActivePreview
    }
    private var connectedMonitorShowsMac: Bool {
        guard let endpoint, let activePort, let history = inputHistory[endpoint.id] else { return false }
        return history.pending == nil && activePort == history.macObservation
            && endpoint.displayID.map(PanelControl.isAwake) == true
    }

    var currentInput: UInt16? { activePort }
    var activeTargetID: String? { endpoint?.id }

    func isRecentInput(_ value: UInt16) -> Bool {
        guard let endpoint else { return false }
        return value == activePort || recentInputs(for: endpoint).contains(value)
    }

    private func recentInputs(for target: Target) -> Set<UInt16> {
        let saved = defaults.dictionary(forKey: Self.recentKey) as? [String: [Int]]
        return Set(saved?[target.id, default: []].compactMap { UInt16(exactly: $0) } ?? [])
    }

    var activeInputTitle: String {
        activePort.map { "Active Input · \(inputName($0))" } ?? "Active Input Unavailable"
    }
    var detectedInputs: [MonitorInputControl.Port] {
        let current = activePort.map(MonitorInputControl.port)
        let reported = current.map { entry in
            ports.contains(where: { $0.value == entry.value }) ? ports : ports + [entry]
        } ?? ports
        return reported.map { Port(value: $0.value, name: inputName($0.value)) }
    }
    var previousInput: UInt16? {
        guard let endpoint, let history = inputHistory[endpoint.id] else { return nil }
        return history.pending == nil ? history.previous : history.last
    }
    var previousInputTitle: String {
        "Previous Input" + (previousInput.map { " (\(inputName($0)))" } ?? "")
    }
    var switchInputTitle: String {
        "Switch Input" + (previousInput.map { " (\(inputName($0)))" } ?? "")
    }

    private func inputName(_ value: UInt16, on target: Target? = nil) -> String {
        let id = (target ?? endpoint)?.id
        let labels = defaults.dictionary(forKey: Self.labelsKey) as? [String: [String: String]]
        return id.flatMap { labels?[$0]?[String(value)] } ?? MonitorInputControl.port(value).name
    }
    var canOpenInputs: Bool { !switching && !configuring && !panelChangeInFlight }
    var canChangeInput: Bool { endpoint != nil && canOpenInputs }
    var canTogglePanel: Bool {
        guard !panelChangeInFlight else { return false }
        if !PanelControl.isBuiltInActive { return PanelControl.canRestore }
        return PanelControl.canRestore && displayPower.allowsDisconnect && connectedMonitorShowsMac && !switching
    }

    func start() {
        displayPower.onSleep = { [weak self] acknowledge in
            guard let self else { acknowledge(); return }
            self.prepareForSleep(acknowledge: acknowledge)
        }
        displayPower.onWake = { [weak self] generation in self?.recoverAfterWake(generation) }
        displayPower.start()
        let recoveryTimer = DispatchSource.makeTimerSource(queue: panelQueue)
        recoveryTimer.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(150))
        recoveryTimer.setEventHandler {
            if PanelControl.needsRecoveryAfterExternalLoss {
                Self.restoreForPowerTransition("external display unplug")
            }
        }
        panelRecoveryTimer = recoveryTimer
        recoveryTimer.resume()
        installHotKeys()
        brightnessKeys.onStep = { [weak self] direction in self?.stepBrightness(direction) ?? false }
        brightnessKeys.onMappedStep = { [weak self] direction in self?.stepMappedBrightness(direction) ?? false }
        brightnessKeys.refresh()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.topologyChanged() }
        let workspace = NSWorkspace.shared.notificationCenter
        screenPowerObservers = [
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.displayPower.updateScreenSleep(true)
                self.homeInputStability.reset()
                self.panelQueue.async { Self.restoreForPowerTransition("display sleep") }
            },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.displayPower.updateScreenSleep(false)
                self.homeInputStability.reset()
                self.topologyChanged()
            }
        ]
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.pollInputs() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        pollInputs()
    }

    func shutdown(completion: @escaping () -> Void = {}) {
        timer?.invalidate()
        panelRecoveryTimer?.cancel()
        panelRecoveryTimer = nil
        displayPower.stop()
        brightnessKeys.stop()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        for observer in screenPowerObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        screenPowerObservers.removeAll()
        unregisterHotKeys()
        if let handler = hotKeyHandler { RemoveEventHandler(handler); hotKeyHandler = nil }
        hotKeyOwner = nil
        NativeDisplayContrast.restoreAll()
        shutdownReply = completion
        restoreOwnedPanel()
        if panelChangeInFlight {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finishShutdown() }
        } else {
            finishShutdown()
        }
    }

    private func finishShutdown() {
        let completion = shutdownReply
        shutdownReply = nil
        completion?()
    }

    private func prepareForSleep(acknowledge: @escaping () -> Void) {
        Self.panelLog.notice("System will sleep. Checking the built-in display before sleep.")
        panelQueue.async {
            defer { acknowledge() }
            Self.restoreForPowerTransition("sleep")
        }
    }

    private func recoverAfterWake(_ generation: Int) {
        Self.panelLog.notice("System resumed. Checking the built-in display after wake.")
        DispatchQueue.main.async { [weak self] in
            self?.homeInputStability.reset()
        }
        for delay in [0.0, 0.75, 2.0, 4.0] {
            panelQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.displayPower.shouldRecoverWake(generation) else { return }
                Self.restoreForPowerTransition("wake")
                if delay == 4.0 {
                    DispatchQueue.main.async { [weak self] in self?.topologyChanged() }
                }
            }
        }
    }

    private static func restoreForPowerTransition(_ reason: String) {
        guard PanelControl.hasOwnedDisconnect else { return }
        do {
            try PanelControl.setBuiltInEnabled(true)
            panelLog.notice("Restored the built-in display for \(reason, privacy: .public)")
        } catch {
            panelLog.error("Built-in display restore for \(reason, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func topologyChanged() {
        guard !panelChangeInFlight, shutdownReply == nil else { return }
        io.async { [weak self] in
            guard let self else { return }
            for id in Array(self.capabilityCache.keys) { self.capabilityCache[id]?.refreshAfter = 0 }
        }
        unavailableBrightness.removeAll()
        unavailableContrast.removeAll()
        let connected = PanelControl.hasActiveExternal
        if !connected {
            homeInputStability.reset()
            activePort = nil
            if ProcessInfo.processInfo.systemUptime >= nextAutomaticPanelAttempt { restoreOwnedPanel() }
            refreshBrightnessKeyListener()
        }
        onChange?()
        pollInputs()
    }

    private func pollInputs() {
        guard !refreshing, !switching, !configuring, !panelChangeInFlight, shutdownReply == nil else { return }
        refreshing = true
        let savedID = defaults.string(forKey: Self.targetKey)
        io.async { [weak self] in
            let all = (try? MonitorInputControl.displays()) ?? []
            let target = savedID.flatMap { id in all.first { $0.id == id } }
                ?? (savedID == nil && all.count == 1 ? all.first : nil)
            let current = target.flatMap { try? MonitorInputControl.current(for: $0) }
            let found = target.flatMap { self?.discoverPorts(for: $0) } ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing = false
                guard !self.switching, !self.configuring, !self.panelChangeInFlight, self.shutdownReply == nil,
                      self.defaults.string(forKey: Self.targetKey) == savedID else { return }
                self.endpoint = target
                self.discoveredTargets = all
                if let target {
                    let choice = InputChoices(target: target, ports: found, current: current)
                    self.inputChoicesCache[target.id] = choice
                    self.rememberInputs(choice)
                }
                self.brightnessTargets = all.filter { $0.displayID != nil }
                let ids = Set(self.brightnessTargets.map(\.id))
                self.brightnessValues = self.brightnessValues.filter { ids.contains($0.key) }
                self.contrastValues = self.contrastValues.filter { ids.contains($0.key) }
                self.unavailableContrast = self.unavailableContrast.intersection(ids)
                self.pendingContrast = self.pendingContrast.filter { ids.contains($0.key) }
                self.unavailableBrightness = self.unavailableBrightness.intersection(ids)
                self.pendingBrightness = self.pendingBrightness.filter { ids.contains($0.key) }
                self.deferredBrightnessSteps = self.deferredBrightnessSteps.filter { ids.contains($0.key) }
                self.ports = found
                self.activePort = current
                if let target, let current { self.observeInput(current, for: target) }
                if target == nil && all.count > 1 {
                    self.status = "Choose a monitor in Inputs"
                } else {
                    self.updateStatus()
                }
                self.applyPanelPolicy()
                self.refreshBrightness()
                self.onChange?()
            }
        }
    }

    // Called on the DDC queue by both polling and on-demand input controls.
    private func discoverPorts(for target: Target) -> [Port] {
        let previous = capabilityCache[target.id]
        if let previous, ProcessInfo.processInfo.systemUptime < previous.refreshAfter {
            return previous.ports
        }
        let found = MonitorInputControl.availablePorts(for: target, attempts: 1)
        let ports = found.isEmpty ? previous?.ports ?? [] : found
        capabilityCache[target.id] = CapabilitySnapshot(
            ports: ports, refreshAfter: ProcessInfo.processInfo.systemUptime + (found.isEmpty ? 15 : 120)
        )
        return ports
    }

    private func observeInput(_ value: UInt16, for target: Target) {
        if let cached = inputChoicesCache[target.id] {
            inputChoicesCache[target.id] = InputChoices(target: target, ports: cached.ports, current: value)
        }
        var history = inputHistory[target.id, default: InputHistory()]
        if history.macObservation == nil, history.last == nil, history.pending == nil,
           target.displayID.map(PanelControl.isAwake) == true {
            history.macObservation = value
            if let label = MonitorInputControl.connectionLabel(for: target, input: value) {
                var labels = defaults.dictionary(forKey: Self.labelsKey) as? [String: [String: String]] ?? [:]
                if labels[target.id]?[String(value)] != label {
                    labels[target.id, default: [:]][String(value)] = label
                    defaults.set(labels, forKey: Self.labelsKey)
                }
            }
        }
        var recent = defaults.dictionary(forKey: Self.recentKey) as? [String: [Int]] ?? [:]
        if history.last == nil, let saved = recent[target.id] {
            history.last = saved.first.flatMap { UInt16(exactly: $0) }
            history.previous = saved.dropFirst().first.flatMap { UInt16(exactly: $0) }
        }
        history.observe(value)
        inputHistory[target.id] = history
        let observed = [history.last, history.previous].compactMap { $0 }.map(Int.init)
        if recent[target.id] != observed {
            recent[target.id] = observed
            defaults.set(recent, forKey: Self.recentKey)
        }
    }

    private func updateStatus() {
        guard let endpoint else {
            status = "No controllable monitor selected"
            return
        }
        status = "\(inputDisplayName(endpoint)) · \(activeInputTitle)"
    }

    private func inputDisplayName(_ target: Target) -> String {
        let screen = NSScreen.screens.first {
            guard let id = target.displayID else { return false }
            return ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        return screen?.localizedName ?? target.name
    }

    func selectPreviousInput() {
        if let previousInput { selectInput(previousInput) }
    }

    func selectNextInput() {
        if let previousInput {
            selectInput(previousInput)
            return
        }
        guard let activePort, detectedInputs.count == 2,
              let next = detectedInputs.first(where: { $0.value != activePort }) else {
            showInputs()
            return
        }
        selectInput(next.value)
    }

    func selectInput(_ value: UInt16) {
        guard canChangeInput, let target = endpoint,
              detectedInputs.contains(where: { $0.value == value }) || previousInput == value else { return }
        if value == activePort && inputHistory[target.id]?.pending == nil { return }
        switching = true
        if PanelControl.hasOwnedDisconnect {
            setPanel(enabled: true) { [weak self] restored in
                guard let self else { return }
                if restored {
                    self.switchInput(value, for: target)
                } else {
                    self.switching = false
                    self.onChange?()
                }
            }
        } else {
            switchInput(value, for: target)
        }
    }

    private func switchInput(_ value: UInt16, for target: Target) {
        homeInputStability.reset()
        let previousRequest = inputHistory[target.id]?.pending
        inputHistory[target.id, default: InputHistory()].pending = value
        status = "Switching \(target.name) to \(inputName(value))"
        onChange?()
        io.async { [weak self] in
            let result = Result {
                try MonitorInputControl.set(value, for: target)
                Thread.sleep(forTimeInterval: 0.8)
                return try? MonitorInputControl.current(for: target)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.switching = false
                switch result {
                case .success(let current):
                    self.activePort = current
                    if let current { self.observeInput(current, for: target) }
                    self.updateStatus()
                    self.applyPanelPolicy()
                case .failure(let error):
                    self.inputHistory[target.id]?.pending = previousRequest
                    self.status = "Switch failed: \(error.localizedDescription)"
                }
                self.onChange?()
            }
        }
    }

    func recover() {
        defaults.set(false, forKey: "autoDisconnect")
        if !panelChangeInFlight && !PanelControl.isBuiltInActive && PanelControl.canRestore {
            setPanel(enabled: true, manual: true)
        } else {
            restoreOwnedPanel()
        }
        onChange?()
    }

    func setDisplayLayout(mirrored: Bool, externalID: CGDirectDisplayID, builtInID: CGDirectDisplayID,
                          completion: @escaping (Swift.Error?) -> Void) {
        guard canChangeDisplayLayout else { completion(LayoutError.busy); return }
        if !PanelControl.isBuiltInActive {
            setPanel(enabled: true) { [weak self] restored in
                guard let self else { return }
                guard restored, let restoredID = PanelControl.onlineBuiltInDisplayID else {
                    completion(LayoutError.restoreFailed)
                    return
                }
                self.changeDisplayLayout(mirrored: mirrored, externalID: externalID, builtInID: restoredID,
                                         completion: completion)
            }
            return
        }
        changeDisplayLayout(mirrored: mirrored, externalID: externalID, builtInID: builtInID, completion: completion)
    }

    private func changeDisplayLayout(mirrored: Bool, externalID: CGDirectDisplayID, builtInID: CGDirectDisplayID,
                                     completion: @escaping (Swift.Error?) -> Void) {
        panelChangeInFlight = true
        status = mirrored ? "Mirroring displays" : "Extending displays"
        onChange?()
        panelQueue.async { [weak self] in
            let result = Result {
                try DisplayMirroring.setLayout(mirrored: mirrored, externalID: externalID,
                                               builtInID: builtInID, persistence: .permanently)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.panelChangeInFlight = false
                self.homeInputStability.reset()
                let error: Swift.Error?
                switch result {
                case .success:
                    self.defaults.set(false, forKey: "autoDisconnect")
                    self.updateStatus()
                    error = nil
                case .failure(let failure):
                    self.status = "Display layout: \(failure.localizedDescription)"
                    error = failure
                }
                self.onChange?()
                self.finishDisplayChange { completion(error) }
            }
        }
    }

    func setAutoDisconnect(_ enabled: Bool) {
        guard !enabled || (PanelControl.canRestore && displayPower.isRegistered) else { return }
        defaults.set(enabled, forKey: "autoDisconnect")
        homeInputStability.reset()
        nextAutomaticPanelAttempt = 0
        if enabled { applyPanelPolicy() } else { restoreOwnedPanel() }
        onChange?()
    }

    func setPanel(enabled: Bool, manual: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let expectedExternal = endpoint?.displayID
        guard !panelChangeInFlight else {
            status = "A built-in display change is in progress."
            completion?(false)
            return
        }
        guard enabled || displayPower.allowsDisconnect else {
            status = PanelControl.Error.powerChanging.localizedDescription
            onChange?()
            completion?(false)
            return
        }
        guard enabled || (connectedMonitorShowsMac && !switching && !PortSwitchResolutionWindow.hasActivePreview) else {
            status = PortSwitchResolutionWindow.hasActivePreview
                ? "Finish the resolution preview first." : "The selected monitor must show this Mac first."
            onChange?()
            completion?(false)
            return
        }
        if !enabled {
            NativeDisplayContrast.restoreAll()
            panelExternalID = expectedExternal
        }
        panelChangeInFlight = true
        status = enabled ? "Turning on built-in screen" : "Turning off built-in screen"
        onChange?()
        panelQueue.async { [weak self, displayPower] in
            let result = Result {
                try PanelControl.setBuiltInEnabled(enabled, requiringExternal: expectedExternal) { displayPower.allowsDisconnect }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.panelChangeInFlight = false
                self.homeInputStability.reset()
                let success: Bool
                switch result {
                case .success:
                    if enabled {
                        self.panelExternalID = nil
                        if manual { self.defaults.set(false, forKey: "autoDisconnect") }
                    }
                    self.updateStatus()
                    success = true
                case .failure(let error):
                    self.status = "Built-in display: \(error.localizedDescription)"
                    self.nextAutomaticPanelAttempt = ProcessInfo.processInfo.systemUptime + 10
                    success = false
                }
                self.onChange?()
                self.finishDisplayChange { completion?(success) }
            }
        }
    }

    private func finishDisplayChange(completion: () -> Void) {
        if restoreRequested {
            restoreRequested = false
            restoreOwnedPanel()
        }
        if shutdownReply != nil {
            if !panelChangeInFlight { finishShutdown() }
            return
        }
        completion()
        topologyChanged()
    }

    private func restoreOwnedPanel() {
        if panelChangeInFlight {
            restoreRequested = true
        } else if PanelControl.hasOwnedDisconnect {
            setPanel(enabled: true)
        }
    }

    private func applyPanelPolicy() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !panelChangeInFlight, now >= nextAutomaticPanelAttempt else { return }
        guard let endpoint, let displayID = endpoint.displayID, CGDisplayIsOnline(displayID) != 0 else {
            homeInputStability.reset()
            if !PanelControl.hasActiveExternal || panelExternalID.map({ CGDisplayIsOnline($0) == 0 }) == true {
                restoreOwnedPanel()
            }
            return
        }
        guard let activePort, connectedMonitorShowsMac else {
            homeInputStability.reset()
            if activePort != nil { restoreOwnedPanel() }
            return
        }
        guard autoDisconnect, displayPower.allowsDisconnect, PanelControl.isAwake(displayID),
              !PortSwitchResolutionWindow.hasActivePreview,
              PanelControl.isBuiltInActive else { return }
        guard homeInputStability.confirm(displayID: displayID, port: activePort, at: now) else { return }
        setPanel(enabled: false)
    }

    func showInputs(for displayID: CGDirectDisplayID? = nil) {
        guard canOpenInputs else { return }
        configuring = true
        let preferredID = discoveredTargets.first(where: { $0.displayID == displayID && displayID != nil })?.id
            ?? endpoint?.id ?? defaults.string(forKey: Self.targetKey)
        let initial = discoveredTargets.map {
            inputChoicesCache[$0.id] ?? InputChoices(target: $0, ports: [], current: nil)
        }
        chooseInput(initial, preferredID: preferredID, displayID: displayID)
    }

    func showInputShortcuts() {
        guard canOpenInputs else { return }
        configuring = true
        let live = discoveredTargets.map {
            inputChoicesCache[$0.id] ?? InputChoices(target: $0, ports: [], current: nil)
        }
        chooseInput(shortcutEditorChoices(addingTo: live), preferredID: endpoint?.id,
                    displayID: nil, shortcutsOnly: true)
    }

    func selectShortcutInput(targetID: String, value: UInt16) {
        guard canOpenInputs else { return }
        if endpoint?.id == targetID, detectedInputs.contains(where: { $0.value == value }) {
            selectInput(value)
            return
        }
        configuring = true
        io.async { [weak self] in
            let target = (try? MonitorInputControl.displays())?.first { $0.id == targetID }
            let choice = target.map {
                InputChoices(target: $0, ports: self?.discoverPorts(for: $0) ?? [],
                             current: try? MonitorInputControl.current(for: $0))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.configuring = false
                guard self.shutdownReply == nil else { return }
                guard let choice, choice.sources.contains(where: { $0.value == value }) else {
                    self.status = "Shortcut input unavailable"
                    self.onChange?()
                    return
                }
                self.useInputChoice(choice)
                self.selectInput(value)
            }
        }
    }

    private struct InputChoices {
        let target: Target
        let ports: [Port]
        let current: UInt16?

        var sources: [Port] {
            guard let current, !ports.contains(where: { $0.value == current }) else { return ports }
            return ports + [MonitorInputControl.port(current)]
        }
    }

    private struct KnownInputs: Codable, Equatable {
        let name: String
        let values: [UInt16]
    }

    private var knownInputs: [String: KnownInputs] {
        guard let data = defaults.data(forKey: Self.knownInputsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: KnownInputs].self, from: data)) ?? [:]
    }

    private func rememberInputs(_ choice: InputChoices) {
        let observed = choice.sources.map(\.value)
        guard !observed.isEmpty else { return }
        var catalog = knownInputs
        let additional = (catalog[choice.target.id]?.values ?? []).filter { !observed.contains($0) }
        let record = KnownInputs(name: inputDisplayName(choice.target), values: observed + additional)
        guard catalog[choice.target.id] != record else { return }
        catalog[choice.target.id] = record
        if let data = try? JSONEncoder().encode(catalog) { defaults.set(data, forKey: Self.knownInputsKey) }
    }

    private func shortcutEditorChoices(addingTo live: [InputChoices]) -> [InputChoices] {
        let catalog = knownInputs
        let recent = defaults.dictionary(forKey: Self.recentKey) as? [String: [Int]] ?? [:]
        let shortcuts = Dictionary(grouping: savedInputShortcuts, by: \.targetID)
        let liveIDs = Set(live.map { $0.target.id })
        let knownIDs = Set(catalog.keys).union(recent.keys).union(shortcuts.keys)
        let offline = knownIDs.subtracting(liveIDs).sorted().compactMap { id -> InputChoices? in
            let values = Set(catalog[id]?.values ?? [])
                .union((recent[id] ?? []).compactMap { UInt16(exactly: $0) })
                .union((shortcuts[id] ?? []).map(\.input))
            guard !values.isEmpty else { return nil }
            let name = catalog[id]?.name ?? "Previously Seen Monitor"
            let target = Target(id: id, name: name, vendor: 0, model: 0, displayID: nil)
            return InputChoices(target: target, ports: values.sorted().map(MonitorInputControl.port), current: nil)
        }
        return live + offline
    }

    private func useInputChoice(_ choice: InputChoices) {
        defaults.set(choice.target.id, forKey: Self.targetKey)
        endpoint = choice.target
        ports = choice.ports
        activePort = choice.current
        inputChoicesCache[choice.target.id] = choice
        if let current = choice.current { observeInput(current, for: choice.target) }
        updateStatus()
    }

    private func chooseInput(_ initial: [InputChoices], preferredID: String?, displayID: CGDirectDisplayID?,
                             shortcutsOnly: Bool = false) {
        var showing = true
        defer {
            showing = false
            configuring = false
            pollInputs()
            onChange?()
        }
        var choices = initial
        var sources: [Port] = []
        let alert = NSAlert()
        alert.messageText = shortcutsOnly ? "Input Shortcuts" : "Monitor Inputs"
        alert.informativeText = shortcutsOnly ? "Choose a monitor and input, then click Set Shortcut."
            : "DDC/CI verifies the active input. Other ports may be disconnected."

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 376, height: 128))
        let targetPopup = NSPopUpButton(frame: NSRect(x: 94, y: 96, width: 278, height: 26), pullsDown: false)
        let sourcePopup = NSPopUpButton(frame: NSRect(x: 94, y: 30, width: 278, height: 26), pullsDown: false)
        let activity = NSTextField(labelWithString: "Reading active input…")
        activity.frame = NSRect(x: 0, y: 64, width: 372, height: 20)
        accessory.addSubview(activity)

        let includeAll = NSButton(checkboxWithTitle: "Show other supported ports", target: nil, action: nil)
        includeAll.frame = NSRect(x: 90, y: 2, width: 282, height: 24)
        includeAll.isHidden = shortcutsOnly
        accessory.addSubview(includeAll)
        for (index, row) in [("Monitor", targetPopup), ("Input", sourcePopup)].enumerated() {
            let label = NSTextField(labelWithString: row.0)
            label.frame = NSRect(x: 0, y: index == 0 ? 99 : 33, width: 90, height: 20)
            row.1.setAccessibilityLabel(row.0)
            accessory.addSubview(label)
            accessory.addSubview(row.1)
        }

        alert.accessoryView = accessory
        let switchButton = shortcutsOnly ? nil : alert.addButton(withTitle: "Show Input")
        let shortcutButton = alert.addButton(withTitle: "Set Shortcut")
        alert.addButton(withTitle: "Close")

        func populatePorts(keeping selection: UInt16? = nil) {
            sourcePopup.removeAllItems()
            guard choices.indices.contains(targetPopup.indexOfSelectedItem) else {
                sources = []
                activity.stringValue = "Reading monitor inputs…"
                sourcePopup.isEnabled = false
                includeAll.isEnabled = false
                switchButton?.isEnabled = false
                shortcutButton.isEnabled = false
                return
            }
            let choice = choices[targetPopup.indexOfSelectedItem]
            let recent = recentInputs(for: choice.target)
            sources = choice.sources.filter { shortcutsOnly || includeAll.state == .on || $0.value == choice.current || recent.contains($0.value) }
            activity.stringValue = choice.current.map { "Active Input · \(inputName($0, on: choice.target))" }
                ?? "Active input unavailable"
            sourcePopup.addItems(withTitles: sources.map {
                let name = inputName($0.value, on: choice.target)
                let state = $0.value == choice.current ? " · Active" : recent.contains($0.value) ? " · Recent" : ""
                let shortcut = inputShortcutLabel(targetID: choice.target.id, input: $0.value).map { "  " + $0 } ?? ""
                return "\(name)\(state)\(shortcut)"
            })
            if let index = sources.firstIndex(where: { $0.value == (selection ?? choice.current) }) {
                sourcePopup.selectItem(at: index)
            }
            sourcePopup.isEnabled = !sources.isEmpty
            includeAll.isEnabled = choice.sources.contains { $0.value != choice.current && !recent.contains($0.value) }
            switchButton?.isEnabled = !sources.isEmpty
            shortcutButton.isEnabled = !sources.isEmpty
        }

        func populateMonitors(select id: String?, input: UInt16? = nil) {
            targetPopup.removeAllItems()
            let names = choices.map { inputDisplayName($0.target) }
            targetPopup.addItems(withTitles: names.enumerated().map { index, name in
                let duplicate = names.filter { $0 == name }.count > 1
                return duplicate ? "\(name) (\(index + 1))" : name
            })
            if let index = choices.firstIndex(where: { $0.target.id == id }) {
                targetPopup.selectItem(at: index)
            }
            targetPopup.isEnabled = !choices.isEmpty
            populatePorts(keeping: input)
        }

        let action = PopupAction { populatePorts() }
        targetPopup.target = action
        targetPopup.action = #selector(PopupAction.changed)
        includeAll.target = action
        includeAll.action = #selector(PopupAction.changed)
        populateMonitors(select: preferredID)

        io.async { [weak self] in
            let targets = (try? MonitorInputControl.displays()) ?? []
            let refreshed = targets.map { target in
                return InputChoices(target: target,
                                    ports: self?.discoverPorts(for: target) ?? [],
                                    current: try? MonitorInputControl.current(for: target))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, showing else { return }
                let index = targetPopup.indexOfSelectedItem
                let selection = sourcePopup.indexOfSelectedItem
                let selectedID = choices.indices.contains(index) ? choices[index].target.id : preferredID
                let displayedValue = sources.indices.contains(selection) ? sources[selection].value : nil
                let previousCurrent = choices.indices.contains(index) ? choices[index].current : nil
                self.discoveredTargets = targets
                for choice in refreshed {
                    self.inputChoicesCache[choice.target.id] = choice
                    self.rememberInputs(choice)
                    if let current = choice.current { self.observeInput(current, for: choice.target) }
                }
                choices = shortcutsOnly ? self.shortcutEditorChoices(addingTo: refreshed) : refreshed
                let selected = selectedID ?? targets.first(where: { $0.displayID == displayID && displayID != nil })?.id
                populateMonitors(select: selected, input: displayedValue == previousCurrent ? nil : displayedValue)
                if choices.isEmpty {
                    activity.stringValue = shortcutsOnly ? "Connect a monitor to discover its inputs." : "No monitor answered over DDC/CI"
                }
            }
        }

        let response = withExtendedLifetime(action) { alert.runPortSwitchModal() }
        showing = false
        let targetIndex = targetPopup.indexOfSelectedItem
        let sourceIndex = sourcePopup.indexOfSelectedItem
        guard choices.indices.contains(targetIndex), sources.indices.contains(sourceIndex) else { return }
        let choice = choices[targetIndex]
        let source = sources[sourceIndex]
        if shortcutsOnly {
            if response == .alertFirstButtonReturn {
                editInputShortcut(targetID: choice.target.id, input: source.value,
                                  title: inputName(source.value, on: choice.target))
            }
            return
        }
        switch response {
        case .alertFirstButtonReturn:
            useInputChoice(choice)
            configuring = false
            selectInput(source.value)
        case .alertSecondButtonReturn:
            configuring = false
            editInputShortcut(targetID: choice.target.id, input: source.value,
                              title: inputName(source.value, on: choice.target))
        default: break
        }
    }

    private func brightnessTarget(followPointer: Bool) -> Target? {
        let screens = NSScreen.screens
        if let screen = screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
           let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let displayID = number.uint32Value
            if let pointed = brightnessTargets.first(where: { $0.displayID == displayID }) { return pointed }
            if followPointer {
                guard CGDisplayIsInMirrorSet(displayID) != 0 else { return nil }
                let layout = DisplayMirroring.states()
                let mirrors = brightnessTargets.filter { target in
                    guard let externalID = target.displayID, canAdjustBrightness(target),
                          !unavailableBrightness.contains(target.id) else { return false }
                    return DisplayMirroring.isMirrored(externalID: externalID, builtInID: displayID, states: layout)
                }
                return mirrors.first(where: { $0.id == endpoint?.id }) ?? mirrors.first
            }
        }
        return endpoint.flatMap { chosen in brightnessTargets.first { $0.id == chosen.id } }
            ?? brightnessTargets.first
    }

    private func canAdjustBrightness(_ target: Target) -> Bool {
        target.displayID.map { CGDisplayIsOnline($0) != 0 } == true && !switching
    }

    private func refreshBrightness() {
        // DDC brightness discovery must not depend on Accessibility permission
        // or the event tap. The menu and slider remain useful even when global
        // key interception is unavailable; only key consumption is gated.
        for target in brightnessTargets where brightnessValues[target.id] == nil {
            readBrightness(target)
        }
        if let target = brightnessWindowTarget, !brightnessTargets.contains(where: { $0.id == target.id }) {
            brightnessWindowTarget = nil
            brightnessMessage = "Reconnect the monitor to adjust brightness."
        }
        if brightnessWindow?.window?.isVisible == true, brightnessWindowTarget == nil,
           let target = requestedBrightnessWindowTarget() {
            brightnessWindowTarget = target
            brightnessMessage = brightnessValues[target.id] == nil ? "Reading brightness" : ""
            readBrightness(target)
        }
        refreshBrightnessKeyListener()
    }

    func showBrightness(for displayID: CGDirectDisplayID? = nil) {
        if brightnessWindow == nil {
            let window = PortSwitchBrightnessWindow()
            window.onSet = { [weak self] percent in self?.setBrightnessPercent(percent) }
            window.onKeys = { [weak self] enabled in self?.setBrightnessKeys(enabled) }
            window.onSettings = { [weak self] in self?.openBrightnessKeyPermission() }
            window.onAccessibility = { [weak self] in self?.openBrightnessAccessibilityPermission() }
            brightnessWindow = window
        }
        brightnessRequestedDisplayID = displayID
        brightnessWindowTarget = requestedBrightnessWindowTarget()
        brightnessMessage = brightnessWindowTarget == nil ? "Connect a DDC/CI monitor to adjust its brightness." : "Reading brightness"
        if let target = brightnessWindowTarget {
            unavailableBrightness.remove(target.id)
            if canAdjustBrightness(target) {
                readBrightness(target)
            } else {
                brightnessMessage = "Switch the external monitor to this Mac first."
            }
        }
        renderBrightness()
        brightnessWindow?.showWindow(nil)
        if let window = brightnessWindow?.window { PortSwitchWindowPresentation.show(window) }
    }

    private func requestedBrightnessWindowTarget() -> Target? {
        if let displayID = brightnessRequestedDisplayID {
            return brightnessTargets.first { $0.displayID == displayID }
        }
        return brightnessTarget(followPointer: false)
    }

    func setBrightnessKeys(_ enabled: Bool) {
        brightnessKeys.enabled = enabled
        refreshBrightness()
    }

    func refreshBrightnessKeyListener() {
        brightnessKeys.externalBrightnessAvailable = brightnessTargets.contains {
            canAdjustBrightness($0) && brightnessValues[$0.id] != nil && !unavailableBrightness.contains($0.id)
        }
        brightnessKeys.refresh()
        renderBrightness()
    }

    private func readBrightness(_ target: Target) {
        guard canAdjustBrightness(target), !unavailableBrightness.contains(target.id),
              readingBrightness.insert(target.id).inserted else { return }
        io.async { [weak self] in
            let reading = try? MonitorInputControl.brightness(for: target)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingBrightness.remove(target.id)
                let deferredSteps = self.deferredBrightnessSteps.removeValue(forKey: target.id)
                guard self.brightnessTargets.contains(target), self.canAdjustBrightness(target),
                      self.pendingBrightness[target.id] == nil, self.writingBrightnessID != target.id else { return }
                if let reading, reading.maximum > 0 {
                    self.brightnessValues[target.id] = reading
                    if self.brightnessWindowTarget?.id == target.id { self.brightnessMessage = "" }
                    if let deferredSteps { self.stepBrightness(deferredSteps, for: target) }
                } else {
                    self.brightnessValues.removeValue(forKey: target.id)
                    self.unavailableBrightness.insert(target.id)
                    if self.brightnessWindowTarget?.id == target.id {
                        self.brightnessMessage = "This monitor did not report hardware brightness."
                    }
                }
                self.onChange?()
                self.refreshBrightnessKeyListener()
            }
        }
    }

    func menuBrightness(for displayID: CGDirectDisplayID) -> (percent: Int?, message: String?) {
        guard let target = brightnessTargets.first(where: { $0.displayID == displayID }) else {
            return (nil, "Unavailable")
        }
        guard canAdjustBrightness(target) else { return (nil, "Unavailable") }
        if unavailableBrightness.contains(target.id) { return (nil, "Unavailable") }
        guard let reading = brightnessValues[target.id] else {
            readBrightness(target)
            return (nil, "Reading")
        }
        let percent = Int((100 * Double(reading.current) / Double(reading.maximum)).rounded())
        return (percent, nil)
    }

    func menuContrast(for displayID: CGDirectDisplayID) -> (percent: Int?, message: String?) {
        guard let target = brightnessTargets.first(where: { $0.displayID == displayID }),
              canAdjustBrightness(target), !unavailableContrast.contains(target.id) else {
            return (nil, "Unavailable")
        }
        guard let reading = contrastValues[target.id] else {
            readContrast(target)
            return (nil, "Reading")
        }
        return (min(100, Int((100 * Double(reading.current) / Double(reading.maximum)).rounded())), nil)
    }

    func setMenuBrightness(_ percent: Int, for displayID: CGDirectDisplayID) {
        guard let target = brightnessTargets.first(where: { $0.displayID == displayID }) else { return }
        guard canAdjustBrightness(target), !unavailableBrightness.contains(target.id) else { return }
        guard let reading = brightnessValues[target.id] else {
            readBrightness(target)
            return
        }
        queueBrightness(target, value: Int((Double(reading.maximum) * Double(max(0, min(100, percent))) / 100).rounded()))
    }

    func setMenuContrast(_ percent: Int, for displayID: CGDirectDisplayID) {
        guard let target = brightnessTargets.first(where: { $0.displayID == displayID }), canAdjustBrightness(target),
              !unavailableContrast.contains(target.id),
              let reading = contrastValues[target.id] else { return }
        let value = UInt16(clamping: Int((Double(reading.maximum) * Double(max(0, min(100, percent))) / 100).rounded()))
        guard value != reading.current else { return }
        contrastValues[target.id] = MonitorInputControl.Contrast(current: value, maximum: reading.maximum)
        pendingContrast[target.id] = (target, value)
        writeContrast()
    }

    private func readContrast(_ target: Target) {
        guard canAdjustBrightness(target), !unavailableContrast.contains(target.id), readingContrast.insert(target.id).inserted else { return }
        io.async { [weak self] in
            let reading = try? MonitorInputControl.contrast(for: target)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingContrast.remove(target.id)
                guard self.brightnessTargets.contains(target), self.canAdjustBrightness(target),
                      self.pendingContrast[target.id] == nil, self.writingContrastID != target.id else { return }
                if let reading, reading.maximum > 0 {
                    self.contrastValues[target.id] = reading
                } else {
                    self.contrastValues.removeValue(forKey: target.id)
                    self.unavailableContrast.insert(target.id)
                }
                self.onChange?()
            }
        }
    }

    private func writeContrast() {
        guard writingContrastID == nil, let next = pendingContrast.first else { return }
        pendingContrast.removeValue(forKey: next.key)
        let (target, value) = next.value
        guard brightnessTargets.contains(target), canAdjustBrightness(target) else {
            contrastValues.removeValue(forKey: target.id)
            writeContrast()
            return
        }
        writingContrastID = target.id
        io.async { [weak self] in
            let result = Result { try MonitorInputControl.setContrast(value, for: target) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.writingContrastID = nil
                if case .failure = result, self.brightnessTargets.contains(target) {
                    self.pendingContrast.removeValue(forKey: target.id)
                    self.contrastValues.removeValue(forKey: target.id)
                    self.unavailableContrast.insert(target.id)
                    self.onChange?()
                }
                self.writeContrast()
            }
        }
    }

    func supportsInputSettings(for displayID: CGDirectDisplayID) -> Bool {
        brightnessTargets.contains { $0.displayID == displayID }
    }
    func isSelectedInputDisplay(_ displayID: CGDirectDisplayID) -> Bool { endpoint?.displayID == displayID }

    var brightnessKeysEnabled: Bool { brightnessKeys.enabled }
    var brightnessKeysNeedSetup: Bool { brightnessKeys.needsPermissionSetup }
    func openBrightnessKeyPermission() {
        if !brightnessKeys.requestPermission() { brightnessKeys.openPermissionSettings() }
        refreshBrightnessKeyListener()
    }

    private func openBrightnessAccessibilityPermission() {
        if !brightnessKeys.requestAccessibilityPermission() { brightnessKeys.openAccessibilitySettings() }
        refreshBrightnessKeyListener()
    }

    private func stepBrightness(_ direction: Int) -> Bool {
        guard let target = brightnessTarget(followPointer: true) else { return false }
        return requestBrightnessStep(direction, for: target)
    }

    private func stepMappedBrightness(_ direction: Int) -> Bool {
        if stepBrightness(direction) { return true }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
              let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              let brightness = BuiltInBrightness.optionalPercent(for: displayID) else { return false }
        do {
            try BuiltInBrightness.setPercent(max(0, min(100, brightness + direction * 6)), for: displayID)
            return true
        } catch {
            return false
        }
    }

    private func requestBrightnessStep(_ direction: Int, for target: Target) -> Bool {
        guard canAdjustBrightness(target), !unavailableBrightness.contains(target.id) else { return false }
        if brightnessValues[target.id] == nil {
            let steps = deferredBrightnessSteps[target.id, default: 0] + direction
            deferredBrightnessSteps[target.id] = max(-16, min(16, steps))
            readBrightness(target)
            return true
        }
        return stepBrightness(direction, for: target)
    }

    @discardableResult
    private func stepBrightness(_ direction: Int, for target: Target) -> Bool {
        guard canAdjustBrightness(target), let reading = brightnessValues[target.id] else { return false }
        let step = max(1, Int(reading.maximum) / 16)
        queueBrightness(target, value: min(Int(reading.maximum), max(0, Int(reading.current) + direction * step)))
        return true
    }

    private func setBrightnessPercent(_ percent: Int) {
        guard let target = brightnessWindowTarget, canAdjustBrightness(target),
              let reading = brightnessValues[target.id] else { return }
        queueBrightness(target, value: Int((Double(reading.maximum) * Double(percent) / 100).rounded()))
    }

    private func queueBrightness(_ target: Target, value: Int) {
        guard let reading = brightnessValues[target.id] else { return }
        let code = UInt16(clamping: value)
        guard code != reading.current else { return }
        brightnessValues[target.id] = MonitorInputControl.Brightness(current: code, maximum: reading.maximum)
        pendingBrightness[target.id] = (target, code)
        renderBrightness()
        onChange?()
        writeBrightness()
    }

    private func writeBrightness() {
        guard writingBrightnessID == nil, let next = pendingBrightness.first else { return }
        pendingBrightness.removeValue(forKey: next.key)
        let (target, value) = next.value
        guard canAdjustBrightness(target), let maximum = brightnessValues[target.id]?.maximum else {
            writeBrightness()
            return
        }
        writingBrightnessID = target.id
        io.async { [weak self] in
            let result = Result { try MonitorInputControl.setBrightness(value, for: target, maximum: maximum) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.writingBrightnessID = nil
                if case .failure(let error) = result {
                    self.pendingBrightness.removeValue(forKey: target.id)
                    self.brightnessValues.removeValue(forKey: target.id)
                    if self.brightnessWindowTarget?.id == target.id {
                        self.brightnessMessage = error.localizedDescription
                    }
                    self.readBrightness(target)
                    self.refreshBrightnessKeyListener()
                }
                self.renderBrightness()
                self.onChange?()
                self.writeBrightness()
            }
        }
    }

    private func renderBrightness() {
        guard let brightnessWindow else { return }
        let target = brightnessWindowTarget
        let reading = target.flatMap { brightnessValues[$0.id] }
        let percent = reading.map { Int((100 * Double($0.current) / Double($0.maximum)).rounded()) }
        let keyStatus = brightnessKeys.enabled && !brightnessKeys.isActive ? brightnessKeys.status : ""
        let message = brightnessMessage.isEmpty ? keyStatus : brightnessMessage
        brightnessWindow.render(name: target?.name, percent: percent, message: message)
        brightnessWindow.renderKeys(enabled: brightnessKeys.enabled, active: brightnessKeys.isActive,
                                    trusted: brightnessKeys.isTrusted, message: message)
    }

    private static let shortcutEntries: [(id: UInt32, title: String, key: Int, symbol: String)] = [
        (1, "Previous Input", kVK_ANSI_1, "1"),
        (2, "Monitor Inputs", kVK_ANSI_2, "2"),
        (3, "Switch Input", kVK_ANSI_3, "3"),
        (99, "Restore built-in", kVK_ANSI_0, "0")
    ]

    private static let hotKeySignature: OSType = 0x50535754
    private static let factoryBindings: [UInt32: ShortcutBinding] = Dictionary(
        uniqueKeysWithValues: shortcutEntries.map { entry in
            (entry.id, ShortcutBinding(keyCode: UInt32(entry.key), modifiers: UInt32(controlKey | optionKey | cmdKey),
                                       label: "⌃⌥⌘" + entry.symbol))
        }
    )

    private func binding(_ id: UInt32) -> ShortcutBinding {
        guard let factory = Self.factoryBindings[id] else { preconditionFailure("Unknown shortcut ID") }
        let key = (defaults.object(forKey: "shortcut.\(id).key") as? Int).flatMap { UInt32(exactly: $0) }
        let mods = (defaults.object(forKey: "shortcut.\(id).mods") as? Int).flatMap { UInt32(exactly: $0) }
        let label = defaults.string(forKey: "shortcut.\(id).label")
        return ShortcutBinding(keyCode: key ?? factory.keyCode, modifiers: mods ?? factory.modifiers,
                               label: label ?? factory.label)
    }

    func shortcutLabel(_ id: UInt32) -> String { binding(id).label }

    private func save(_ binding: ShortcutBinding, id: UInt32) {
        defaults.set(Int(binding.keyCode), forKey: "shortcut.\(id).key")
        defaults.set(Int(binding.modifiers), forKey: "shortcut.\(id).mods")
        defaults.set(binding.label, forKey: "shortcut.\(id).label")
    }

    private func unregisterHotKeys() {
        for hotKey in hotKeys.values { UnregisterEventHotKey(hotKey) }
        hotKeys.removeAll()
    }

    private func installHotKeys(bindings: [UInt32: ShortcutBinding]? = nil,
                                inputBindings: [InputShortcut]? = nil) {
        let sources = inputBindings ?? savedInputShortcuts
        unregisterHotKeys()
        inputShortcutRoutes.removeAll()
        hotKeyOwner = self
        if hotKeyHandler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, event, _ in
                var eventID = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &eventID)
                guard result == noErr, eventID.signature == PortSwitchController.hotKeySignature,
                      let owner = hotKeyOwner, owner.hotKeys[eventID.id] != nil else {
                    return OSStatus(eventNotHandledErr)
                }
                owner.hotKey(eventID.id)
                return noErr
            }
            InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, &hotKeyHandler)
        }

        if hotKeyHandler != nil {
            var registeredKeys = Set<UInt64>()
            for entry in Self.shortcutEntries {
                let active = bindings?[entry.id] ?? binding(entry.id)
                let identity = UInt64(active.keyCode) << 32 | UInt64(active.modifiers)
                guard registeredKeys.insert(identity).inserted else { continue }
                var ref: EventHotKeyRef?
                let eventID = EventHotKeyID(signature: Self.hotKeySignature, id: entry.id)
                if RegisterEventHotKey(active.keyCode, active.modifiers, eventID, GetApplicationEventTarget(), 0, &ref) == noErr,
                   let ref {
                    hotKeys[entry.id] = ref
                }
            }
            for (index, shortcut) in sources.enumerated() {
                let id = UInt32(index) + 1000
                let eventID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
                let key = shortcut.binding
                let identity = UInt64(key.keyCode) << 32 | UInt64(key.modifiers)
                guard registeredKeys.insert(identity).inserted else { continue }
                var ref: EventHotKeyRef?
                if RegisterEventHotKey(key.keyCode, key.modifiers, eventID, GetApplicationEventTarget(), 0, &ref) == noErr,
                   let ref {
                    hotKeys[id] = ref
                    inputShortcutRoutes[id] = (shortcut.targetID, shortcut.input)
                }
            }
        }
        hotKeyConflict = hotKeys.count < Self.shortcutEntries.count + sources.count
        if hotKeyConflict { status = "Shortcut conflict" }
    }

    private func hotKey(_ id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch id {
            case 1: self.selectPreviousInput()
            case 2: self.showInputs()
            case 3: self.selectNextInput()
            case 99: self.recover()
            default: if let route = self.inputShortcutRoutes[id] { self.selectShortcutInput(targetID: route.0, value: route.1) }
            }
        }
    }

    private struct InputShortcut: Codable {
        let targetID: String
        let input: UInt16
        let binding: ShortcutBinding
    }

    private static let inputShortcutsKey = "shortcut.inputs"

    private var savedInputShortcuts: [InputShortcut] {
        guard let data = defaults.data(forKey: Self.inputShortcutsKey) else { return [] }
        return (try? JSONDecoder().decode([InputShortcut].self, from: data)) ?? []
    }

    func inputShortcutLabel(targetID: String, input: UInt16) -> String? {
        savedInputShortcuts.first { $0.targetID == targetID && $0.input == input }?.binding.label
    }

    func editInputShortcut(targetID: String, input: UInt16, title: String) {
        unregisterHotKeys()
        let current = savedInputShortcuts.first { $0.targetID == targetID && $0.input == input }
        let field = ShortcutRecorderField(title: current?.binding.label ?? "Record shortcut", target: nil, action: nil)
        field.binding = current?.binding ?? ShortcutBinding(keyCode: 0, modifiers: 0, label: "")
        field.frame = NSRect(x: 0, y: 0, width: 215, height: 32)
        field.target = field
        field.action = #selector(ShortcutRecorderField.beginRecording)
        field.setAccessibilityLabel("Shortcut for \(title)")
        let alert = NSAlert()
        alert.messageText = "Shortcut for \(title)"
        alert.informativeText = "Click the field and press a key combination with a modifier."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Remove").isEnabled = current != nil
        alert.addButton(withTitle: "Cancel")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.keyWindow?.firstResponder === field else { return event }
            field.keyDown(with: event)
            return nil
        }
        let response = alert.runPortSwitchModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
        guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else {
            installHotKeys()
            return
        }
        var candidate = savedInputShortcuts.filter { $0.targetID != targetID || $0.input != input }
        if response == .alertFirstButtonReturn {
            guard field.binding.modifiers != 0 else {
                installHotKeys()
                status = "Record a key combination first"
                onChange?()
                return
            }
            candidate.append(InputShortcut(targetID: targetID, input: input, binding: field.binding))
        }
        guard let data = try? JSONEncoder().encode(candidate) else { installHotKeys(); return }
        installHotKeys(inputBindings: candidate)
        if hotKeyConflict && response == .alertFirstButtonReturn {
            installHotKeys()
            let conflict = NSAlert()
            conflict.messageText = "Shortcut already in use"
            conflict.informativeText = "Choose a different key combination."
            conflict.runPortSwitchModal()
        } else {
            defaults.set(data, forKey: Self.inputShortcutsKey)
        }
        onChange?()
    }

    func showShortcuts() {
        unregisterHotKeys()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 185))
        var fields: [(UInt32, ShortcutRecorderField)] = []
        for (index, entry) in Self.shortcutEntries.enumerated() {
            let y = 140 - index * 35
            let label = NSTextField(labelWithString: entry.title)
            label.frame = NSRect(x: 0, y: y, width: 145, height: 22)
            view.addSubview(label)

            let current = binding(entry.id)
            let field = ShortcutRecorderField(title: current.label, target: nil, action: nil)
            field.binding = current
            field.target = field
            field.action = #selector(ShortcutRecorderField.beginRecording)
            field.setAccessibilityLabel(entry.title)
            field.frame = NSRect(x: 155, y: y, width: 130, height: 24)
            fields.append((entry.id, field))
            view.addSubview(field)
        }

        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let field = NSApp.keyWindow?.firstResponder as? ShortcutRecorderField else { return event }
            field.keyDown(with: event)
            return nil
        }
        let alert = NSAlert()
        alert.messageText = "Keyboard shortcuts"
        alert.informativeText = "Click a field and press a modifier shortcut. Escape cancels recording."
        alert.accessoryView = view
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset Defaults")
        alert.addButton(withTitle: "Input Shortcuts")
        let response = alert.runPortSwitchModal()
        if let monitor { NSEvent.removeMonitor(monitor) }

        if response.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1 {
            installHotKeys()
            showInputShortcuts()
            return
        }
        if response == .alertThirdButtonReturn {
            installHotKeys(bindings: Self.factoryBindings)
            if hotKeyConflict {
                installHotKeys()
                status = "Default shortcut registration failed"
            } else {
                for entry in Self.shortcutEntries {
                    defaults.removeObject(forKey: "shortcut.\(entry.id).key")
                    defaults.removeObject(forKey: "shortcut.\(entry.id).mods")
                    defaults.removeObject(forKey: "shortcut.\(entry.id).label")
                }
            }
            onChange?()
            return
        }

        guard response == .alertFirstButtonReturn else { installHotKeys(); return }
        var seen = Set<String>()
        for (_, field) in fields {
            let binding = field.binding
            guard binding.modifiers != 0, seen.insert("\(binding.keyCode):\(binding.modifiers)").inserted else {
                installHotKeys()
                status = "Shortcut conflict or missing modifier"
                onChange?()
                return
            }
        }
        let candidate = Dictionary(uniqueKeysWithValues: fields.map { ($0.0, $0.1.binding) })
        installHotKeys(bindings: candidate)
        if hotKeyConflict {
            installHotKeys()
            status = "Shortcut registration failed; previous shortcuts restored"
        } else {
            for (id, field) in fields { save(field.binding, id: id) }
        }
        onChange?()
    }

}

private final class PopupAction: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func changed() { action() }
}
