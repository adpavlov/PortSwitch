import AppKit

private final class ScalePreviewControl: NSControl {
    let mode: ResolutionControl.Mode
    private let density: Int
    var selected = false {
        didSet {
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }

    init(mode: ResolutionControl.Mode, density: Int, target: AnyObject, action: Selector) {
        self.mode = mode
        self.density = density
        super.init(frame: .zero)
        self.target = target
        self.action = action
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(mode.isAuthoritativeDefault ? "Default, \(mode.looksLikeLabel)" : mode.looksLikeLabel)
        setAccessibilityValue(0)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 92, height: 96) }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let window = NSRect(x: bounds.midX - 38, y: 20, width: 76, height: 73)
        let card = NSBezierPath(roundedRect: window, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        NSColor(calibratedRed: 0.15, green: 0.22, blue: 0.31, alpha: 1).setFill()
        window.fill()
        NSColor(calibratedRed: 0.21, green: 0.30, blue: 0.42, alpha: 1).setFill()
        NSRect(x: window.minX, y: window.maxY - 18, width: window.width, height: 18).fill()
        for (index, color) in [NSColor.systemOrange, .systemTeal, .systemBlue].enumerated() {
            color.setFill()
            let dot = NSRect(x: window.minX + 8 + CGFloat(index) * 8, y: window.maxY - 12, width: 5, height: 5)
            NSBezierPath(ovalIn: dot).fill()
        }

        let fontSize = CGFloat(17 - density * 2)
        let textStyle: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let lines = ["A little more", "room to work.", "Make it yours.", "PortSwitch"]
        for index in 0..<min(lines.count, density + 2) {
            let y = window.maxY - 25 - fontSize - CGFloat(index) * (fontSize + 3)
            (lines[index] as NSString).draw(at: NSPoint(x: window.minX + 7, y: y), withAttributes: textStyle)
        }
        NSGraphicsContext.restoreGraphicsState()

        let focused = self.window?.firstResponder === self
        if selected || focused {
            let ring = NSBezierPath(roundedRect: window.insetBy(dx: -2, dy: -2), xRadius: 12, yRadius: 12)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = selected ? 2.5 : 1
            ring.stroke()
        } else {
            NSColor.separatorColor.setStroke()
            card.stroke()
        }

        let caption = mode.isAuthoritativeDefault ? "Default" : "\(mode.pointWidth) × \(mode.pointHeight)"
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: selected ? .semibold : .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let width = (caption as NSString).size(withAttributes: style).width
        (caption as NSString).draw(at: NSPoint(x: bounds.midX - width / 2, y: 1), withAttributes: style)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        activate()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 { activate() }
        else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        activate()
        return true
    }

    private func activate() {
        guard isEnabled else { return }
        sendAction(action, to: target)
    }
}

/// Native, reversible display scaling UI. The app's Preferences/Display
/// Settings action should call `PortSwitchResolutionWindow.show()`.
public enum PortSwitchResolutionWindow {
    private static var controller: Controller?
    static var hasActivePreview: Bool { controller?.preview != nil }

    public static func show() {
        if Thread.isMainThread { present() } else { DispatchQueue.main.async { present() } }
    }

    /// Opens the native picker and previews an exact mode. Callers handling an
    /// NSMenu action may use this directly; the work is always deferred to the
    /// next main-queue turn so menu tracking has ended before CoreGraphics is
    /// reconfigured.
    public static func preview(_ mode: ResolutionControl.Mode) {
        DispatchQueue.main.async {
            present()
            controller?.preview(mode)
        }
    }

    private static func present() {
        if let controller {
            if !(controller.window?.isVisible ?? false) { controller.centerOnRelevantScreen() }
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let next = Controller()
        controller = next
        next.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func quickModes(_ all: [ResolutionControl.Mode]) -> [ResolutionControl.Mode] {
        let current = all.first(where: \.isCurrent)
        guard let anchor = all.first(where: \.isAuthoritativeDefault) ?? current else { return Array(all.prefix(5)) }
        let currentHz = current?.refreshRate ?? anchor.refreshRate
        let aspect = Double(anchor.pointWidth) / Double(max(anchor.pointHeight, 1))
        let sameFamily = all.filter {
            $0.isHiDPI == anchor.isHiDPI
                && abs(Double($0.pointWidth) / Double(max($0.pointHeight, 1)) - aspect) < 0.025
                && (currentHz <= 0 || abs($0.refreshRate - currentHz) < 1.0)
        }
        var chosen = [anchor]
        if let current, current.id != anchor.id { chosen.append(current) }
        func area(_ mode: ResolutionControl.Mode) -> Int { mode.pointWidth * mode.pointHeight }
        let ranked = sameFamily.sorted { abs(area($0) - area(anchor)) < abs(area($1) - area(anchor)) }
        for direction in [-1, 1] {
            for mode in ranked where (area(mode) - area(anchor)) * direction > 0 {
                guard chosen.filter({ (area($0) - area(anchor)) * direction > 0 }).count < 2,
                      chosen.count < 5 else { break }
                if !chosen.contains(where: { $0.pointWidth == mode.pointWidth && $0.pointHeight == mode.pointHeight }) {
                    chosen.append(mode)
                }
            }
        }
        for mode in ranked where chosen.count < 5 {
            if !chosen.contains(where: { $0.pointWidth == mode.pointWidth && $0.pointHeight == mode.pointHeight }) {
                chosen.append(mode)
            }
        }
        return chosen.sorted { area($0) < area($1) }
    }


    private final class Controller: NSWindowController, NSWindowDelegate {
        let displayPopup = NSPopUpButton()
        let modePopup = NSPopUpButton()
        let scaleStack = NSStackView()
        let status = NSTextField(labelWithString: "Choose a display mode to preview it.")
        let keepButton = NSButton(title: "Keep Permanent", target: nil, action: nil)
        let cancelButton = NSButton(title: "Cancel Preview", target: nil, action: nil)
        var displays: [ResolutionControl.Display] = []
        var modes: [ResolutionControl.Mode] = []
        var preview: ResolutionControl.Preview?
        var countdown: Timer?
        var observer: NSObjectProtocol?
        var scaleButtons: [ScalePreviewControl] = []
        var selectedByDisplay: [CGDirectDisplayID: ResolutionControl.Mode] = [:]

        init() {
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 570, height: 355))
            let window = NSWindow(contentRect: content.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Display Resolution"
            window.isReleasedWhenClosed = false
            super.init(window: window)
            window.contentView = content
            build(content)
            reloadDisplays()
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.reloadDisplays() }
            window.delegate = self
            centerOnRelevantScreen()
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func centerOnRelevantScreen() {
            guard let window, let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        }

        private func build(_ content: NSView) {
            let title = NSTextField(labelWithString: "Display scaling and resolution")
            title.font = .boldSystemFont(ofSize: 15)
            let displayLabel = NSTextField(labelWithString: "Display")
            let modeLabel = NSTextField(labelWithString: "Other Resolutions")
            displayPopup.target = self; displayPopup.action = #selector(displayChanged)
            modePopup.target = self; modePopup.action = #selector(modeChanged)
            keepButton.target = self; keepButton.action = #selector(keepPermanent); keepButton.isHidden = true
            cancelButton.target = self; cancelButton.action = #selector(cancelPreview); cancelButton.isHidden = true
            status.lineBreakMode = .byWordWrapping; status.maximumNumberOfLines = 2
            let displayGrid = NSGridView(views: [[displayLabel, displayPopup]])
            displayGrid.rowSpacing = 12; displayGrid.columnSpacing = 12; displayGrid.translatesAutoresizingMaskIntoConstraints = false
            let otherGrid = NSGridView(views: [[modeLabel, modePopup]])
            otherGrid.rowSpacing = 12; otherGrid.columnSpacing = 12; otherGrid.translatesAutoresizingMaskIntoConstraints = false
            let endpoint = NSStackView(views: [NSTextField(labelWithString: "Larger Text"), NSTextField(labelWithString: "More Space")]); endpoint.orientation = .horizontal; endpoint.distribution = .fillEqually; endpoint.spacing = 292; endpoint.translatesAutoresizingMaskIntoConstraints = false
            let buttons = NSStackView(views: [keepButton, cancelButton]); buttons.orientation = .horizontal; buttons.spacing = 8; buttons.alignment = .centerY
            let scaleLabel = NSTextField(labelWithString: "Scaled resolutions"); scaleLabel.font = .boldSystemFont(ofSize: 12)
            scaleStack.orientation = .horizontal; scaleStack.alignment = .centerY; scaleStack.spacing = 8
            let stack = NSStackView(views: [title, displayGrid, scaleLabel, scaleStack, endpoint, otherGrid, status, buttons]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22), stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -22),
                displayPopup.widthAnchor.constraint(equalToConstant: 360), modePopup.widthAnchor.constraint(equalToConstant: 360), scaleStack.widthAnchor.constraint(equalToConstant: 500), endpoint.widthAnchor.constraint(equalToConstant: 500), otherGrid.widthAnchor.constraint(equalToConstant: 500), status.widthAnchor.constraint(equalToConstant: 500)
            ])
        }

        func reloadDisplays() {
            if let preview {
                // CGCompleteDisplayConfiguration emits a screen-change
                // notification. Keep an active preview alive unless its
                // target genuinely disappeared or became mirrored.
                let live = ResolutionControl.displays().first { $0.id == preview.after.displayID }
                if live != nil && live?.isMirrored == false { return }
                cancelPreview()
            }
            let selectedID = displays.indices.contains(displayPopup.indexOfSelectedItem) ? displays[displayPopup.indexOfSelectedItem].id : nil
            displays = ResolutionControl.displays()
            displayPopup.removeAllItems()
            for display in displays { displayPopup.addItem(withTitle: "\(display.name) (\(display.isBuiltIn ? "Built-in" : "External"))") ; displayPopup.lastItem?.representedObject = display.id }
            if let selectedID, let index = displays.firstIndex(where: { $0.id == selectedID }) { displayPopup.selectItem(at: index) }
            else if !displays.isEmpty { displayPopup.selectItem(at: 0) }
            reloadModes()
        }

        @objc func displayChanged() { reloadModes() }

        func preview(_ requested: ResolutionControl.Mode) {
            if preview != nil { cancelPreview() }
            guard let displayIndex = displays.firstIndex(where: { $0.id == requested.displayID }) else {
                status.stringValue = "That display is no longer online."; return
            }
            displayPopup.selectItem(at: displayIndex); reloadModes()
            guard let modeIndex = modes.firstIndex(where: { $0.id == requested.id }) else {
                status.stringValue = "That resolution is no longer available."; return
            }
            modePopup.selectItem(at: modeIndex); modeChanged()
        }

        private func reloadModes() {
            modePopup.removeAllItems(); modes = []; scaleStack.arrangedSubviews.forEach { scaleStack.removeArrangedSubview($0); $0.removeFromSuperview() }; scaleButtons.removeAll()
            guard displays.indices.contains(displayPopup.indexOfSelectedItem) else { status.stringValue = "No online displays found."; return }
            let display = displays[displayPopup.indexOfSelectedItem]
            guard !display.isMirrored else { status.stringValue = "Mirrored displays cannot be scaled independently."; return }
            let allModes = ResolutionControl.modes(for: display)
            modes = allModes
            for mode in allModes { modePopup.addItem(withTitle: (mode.isCurrent ? "Current — " : "") + mode.looksLikeLabel + (mode.isHiDPI ? "  HiDPI" : "")) }
            if let saved = selectedByDisplay[display.id], let index = allModes.firstIndex(where: { $0.id == saved.id }) { modePopup.selectItem(at: index) } else if let current = allModes.firstIndex(where: \.isCurrent) { modePopup.selectItem(at: current) }
            scaleButtons = PortSwitchResolutionWindow.quickModes(allModes).enumerated().map { index, mode in
                let button = ScalePreviewControl(mode: mode, density: index, target: self, action: #selector(scaleChanged(_:)))
                button.selected = selectedByDisplay[display.id]?.id == mode.id
                    || (selectedByDisplay[display.id] == nil && mode.isCurrent)
                scaleStack.addArrangedSubview(button)
                return button
            }
            status.stringValue = modes.isEmpty ? "No desktop-usable modes reported." : "Select a preset or choose a resolution from the list."
        }

        @objc private func scaleChanged(_ sender: ScalePreviewControl) {
            let mode = sender.mode; selectedByDisplay[mode.displayID] = mode
            guard let index = modes.firstIndex(where: { $0.id == mode.id }) else { return }
            modePopup.selectItem(at: index)
            modeChanged()
        }

        @objc private func modeChanged() {
            guard modes.indices.contains(modePopup.indexOfSelectedItem) else { return }
            let selected = modes[modePopup.indexOfSelectedItem]
            selectedByDisplay[selected.displayID] = selected
            scaleButtons.forEach { $0.selected = $0.mode.id == selected.id }
            guard !selected.isCurrent else { return }
            do {
                if preview != nil { cancelPreview() }
                preview = try ResolutionControl.preview(selected)
                keepButton.isHidden = false; cancelButton.isHidden = false
                displayPopup.isEnabled = false; modePopup.isEnabled = false; scaleButtons.forEach { $0.isEnabled = false }
                startCountdown()
            } catch { status.stringValue = "Preview failed: \(error.localizedDescription)"; reloadModes() }
        }

        private func startCountdown() {
            countdown?.invalidate()
            var remaining = 12
            status.stringValue = "Preview active — reverting in \(remaining)s unless kept."
            countdown = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
                guard let self, self.preview != nil else { timer.invalidate(); return }
                remaining -= 1
                if remaining <= 0 { self.cancelPreview() } else { self.status.stringValue = "Preview active — reverting in \(remaining)s unless kept." }
            }
            if let countdown { RunLoop.main.add(countdown, forMode: .common) }
        }

        @objc private func keepPermanent() {
            guard let preview else { return }
            do { try ResolutionControl.commit(preview); self.preview = nil; finishPreview("Mode kept permanently for this display.") }
            catch { status.stringValue = "Could not keep mode: \(error.localizedDescription)" }
        }

        @objc private func cancelPreview() {
            guard let preview else { return }
            let displayID = preview.before.displayID
            do { try ResolutionControl.revert(preview); self.preview = nil; selectedByDisplay.removeValue(forKey: displayID); finishPreview("Preview cancelled; previous mode restored.") }
            catch { status.stringValue = "Could not restore previous mode: \(error.localizedDescription)" }
        }

        private func finishPreview(_ message: String) { countdown?.invalidate(); countdown = nil; keepButton.isHidden = true; cancelButton.isHidden = true; displayPopup.isEnabled = true; modePopup.isEnabled = true; scaleButtons.forEach { $0.isEnabled = true }; reloadModes(); status.stringValue = message }

    func windowWillClose(_ notification: Notification) {
        if preview != nil { cancelPreview() }
        countdown?.invalidate(); if let observer { NotificationCenter.default.removeObserver(observer) }
        PortSwitchResolutionWindow.controller = nil
    }
}
}
