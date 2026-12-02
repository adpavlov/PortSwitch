import AppKit

/// The slider works without keyboard permission. The checkbox enables
/// routing of the dedicated brightness keys when a monitor supports DDC.
final class PortSwitchBrightnessWindow: NSWindowController {
    private let targetLabel = NSTextField(labelWithString: "External monitor")
    private let valueLabel = NSTextField(labelWithString: "—")
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let keys = NSButton(checkboxWithTitle: "Use Mac brightness keys for external displays", target: nil, action: nil)
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let settings = NSButton(title: "Input Monitoring", target: nil, action: nil)
    private let accessibility = NSButton(title: "Accessibility", target: nil, action: nil)
    var onSet: ((Int) -> Void)?
    var onKeys: ((Bool) -> Void)?
    var onSettings: (() -> Void)?
    var onAccessibility: (() -> Void)?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 190),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "External Brightness"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        if let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2,
                                          y: visible.midY - window.frame.height / 2))
        }
        guard let content = window.contentView else { return }
        targetLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        targetLabel.frame = NSRect(x: 24, y: 146, width: 312, height: 23)
        valueLabel.alignment = .right
        valueLabel.monospacedDigit()
        valueLabel.frame = NSRect(x: 330, y: 146, width: 54, height: 23)

        slider.target = self
        slider.action = #selector(setLevel)
        slider.isContinuous = false
        slider.setAccessibilityLabel("External monitor brightness")
        slider.frame = NSRect(x: 23, y: 105, width: 362, height: 26)

        keys.target = self
        keys.action = #selector(toggleKeys)
        keys.frame = NSRect(x: 24, y: 70, width: 365, height: 22)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        detail.frame = NSRect(x: 24, y: 31, width: 360, height: 34)

        settings.target = self
        settings.action = #selector(openSettings)
        settings.frame = NSRect(x: 19, y: 5, width: 140, height: 25)
        settings.toolTip = "Allow PortSwitch to receive brightness-key events."
        accessibility.target = self
        accessibility.action = #selector(openAccessibility)
        accessibility.frame = NSRect(x: 165, y: 5, width: 125, height: 25)
        accessibility.toolTip = "Allow PortSwitch to redirect the brightness keys from macOS to an external monitor."
        for view in [targetLabel, valueLabel, slider, keys, detail, settings, accessibility] as [NSView] {
            content.addSubview(view)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func render(name: String?, percent: Int?, message: String) {
        targetLabel.stringValue = name ?? "No external display available"
        valueLabel.stringValue = percent.map { "\($0)%" } ?? "—"
        slider.isEnabled = percent != nil
        if let percent { slider.integerValue = percent }
        if !message.isEmpty { detail.stringValue = message }
    }

    func renderKeys(enabled: Bool, active: Bool, trusted: Bool, message: String) {
        keys.state = enabled ? .on : .off
        settings.isHidden = !enabled || active
        accessibility.isHidden = settings.isHidden
        if message.isEmpty {
            detail.stringValue = !enabled ? "Enable the checkbox to use the keyboard’s brightness buttons."
                : active ? "Brightness keys follow the pointer to a controllable external display."
                : trusted ? "The keyboard listener is unavailable in this session."
                : "Allow PortSwitch in macOS Input Monitoring to use the sun-icon brightness buttons."
        }
    }

    @objc private func setLevel() { onSet?(slider.integerValue) }
    @objc private func toggleKeys() { onKeys?(keys.state == .on) }
    @objc private func openSettings() { onSettings?() }
    @objc private func openAccessibility() { onAccessibility?() }
}

private extension NSTextField {
    func monospacedDigit() { font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
}
