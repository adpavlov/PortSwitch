import AppKit

enum PortSwitchWindowPresentation {
    static weak var controls: NSWindow?

    static func place(_ window: NSWindow) {
        let parent = controls.flatMap { $0.isVisible ? $0 : nil }
        let screen = parent?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let anchor = parent?.frame ?? visible
        let frame = window.frame
        let x = max(visible.minX, min(anchor.midX - frame.width / 2, visible.maxX - frame.width))
        let y = max(visible.minY, min(anchor.midY - frame.height / 2, visible.maxY - frame.height))
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    static func show(_ window: NSWindow) {
        place(window)
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }
}

extension NSAlert {
    @discardableResult
    func runPortSwitchModal() -> NSApplication.ModalResponse {
        layout()
        PortSwitchWindowPresentation.show(window)
        return runModal()
    }
}
