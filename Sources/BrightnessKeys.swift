import AppKit
import ApplicationServices
import IOKit.hid
import OSLog

/// Listens for macOS media-key events and handles only display brightness.
final class BrightnessKeyMonitor {
    private enum Mode {
        case intercept
        case observe

        var options: CGEventTapOptions { self == .intercept ? .defaultTap : .listenOnly }
    }

    private static let eventType = CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue))
    private static let preferenceKey = "brightnessKeys.enabled"
    private static let log = Logger(subsystem: "local.portswitch.app", category: "BrightnessKeys")
    private let shortcuts = BrightnessKeyShortcuts()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var mode: Mode?
    private var consumedKeys = Set<Int>()
    private var triedIntercept = false
    private var nextMappingAttempt: TimeInterval = 0

    var onStep: ((Int) -> Bool)?
    var onMappedStep: ((Int) -> Bool)?
    var externalBrightnessAvailable = false
    private(set) var status = "" {
        didSet {
            if status != oldValue { Self.log.notice("\(self.status, privacy: .public)") }
        }
    }
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.preferenceKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.preferenceKey) }
    }
    private var isTapActive: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    var isActive: Bool { shortcuts.isActive || isTapActive }
    var isTrusted: Bool { AXIsProcessTrusted() || Self.canMonitorInput }
    var needsPermissionSetup: Bool { enabled && externalBrightnessAvailable && !isActive }

    private static var canMonitorInput: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted || CGPreflightListenEventAccess()
    }

    init() {
        shortcuts.onStep = { [weak self] direction in
            if self?.onMappedStep?(direction) == true {
                Self.log.debug("Handled mapped sun key: \(direction > 0 ? "up" : "down", privacy: .public)")
            }
        }
    }

    deinit { stop() }

    func requestPermission() -> Bool {
        let granted = Self.canMonitorInput || IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        Self.log.notice("Requested Input Monitoring for the brightness keys. Granted: \(granted, privacy: .public)")
        return granted
    }

    func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestAccessibilityPermission() -> Bool {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        Self.log.notice("Requested Accessibility for the brightness keys. Granted: \(trusted, privacy: .public)")
        return trusted
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func refresh() {
        guard enabled else {
            stop()
            status = "Mac brightness keys are off."
            return
        }
        guard externalBrightnessAvailable else {
            stop()
            status = "Connect an external monitor with hardware brightness control."
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if shortcuts.isActive || (now >= nextMappingAttempt && tryMapping(now: now)) {
            stopTap()
            status = "Mac sun keys active through keyboard mapping."
            return
        }

        let canIntercept = AXIsProcessTrusted()
        let canObserve = Self.canMonitorInput
        if !canIntercept { triedIntercept = false }
        if canIntercept, mode == .intercept || !triedIntercept || !isTapActive {
            triedIntercept = true
            if start(.intercept) {
                status = "Mac brightness keys active."
                return
            }
        }

        if canObserve, start(.observe) {
            status = "Mac brightness keys active through Input Monitoring."
        } else {
            stopTap()
            status = canIntercept || canObserve
                ? "macOS hasn’t activated the brightness listener. Quit and reopen PortSwitch after enabling Input Monitoring."
                : "Allow PortSwitch in Input Monitoring or Accessibility to use the sun-icon buttons."
        }
    }

    private func tryMapping(now: TimeInterval) -> Bool {
        nextMappingAttempt = now + 15
        return shortcuts.start()
    }

    private func start(_ requestedMode: Mode) -> Bool {
        if requestedMode == mode, let tap {
            if !isTapActive { CGEvent.tapEnable(tap: tap, enable: true) }
            if isTapActive { return true }
        }
        stopTap()

        guard let eventType = Self.eventType else { return false }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<BrightnessKeyMonitor>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout {
                owner.consumedKeys.removeAll()
                if let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if type == .tapDisabledByUserInput {
                owner.consumedKeys.removeAll()
            } else if type == BrightnessKeyMonitor.eventType, let mediaEvent = NSEvent(cgEvent: event),
                      owner.handle(mediaEvent), owner.mode == .intercept {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        let mask = CGEventMask(1) << eventType.rawValue
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: requestedMode.options, eventsOfInterest: mask,
                                          callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return false }

        tap = port
        source = runLoopSource
        mode = requestedMode
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        if isTapActive { return true }
        stopTap()
        return false
    }

    func stop() {
        triedIntercept = false
        nextMappingAttempt = 0
        shortcuts.stop()
        stopTap()
    }

    private func stopTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        mode = nil
        consumedKeys.removeAll()
    }

    func handle(_ event: NSEvent) -> Bool {
        // NX_SUBTYPE_AUX_CONTROL_BUTTONS carries the media-button events.
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
        let key = (event.data1 >> 16) & 0xffff
        let state = (event.data1 >> 8) & 0xff
        let direction: Int
        switch key {
        case 2: direction = 1 // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: direction = -1 // NX_KEYTYPE_BRIGHTNESS_DOWN
        default: return false
        }
        if state == 0x0b { return consumedKeys.remove(key) != nil }
        guard state == 0x0a else { return false }
        if onStep?(direction) == true {
            if consumedKeys.insert(key).inserted {
                Self.log.info("Handled display brightness key: \(direction > 0 ? "up" : "down", privacy: .public)")
            }
            return true
        }
        return consumedKeys.contains(key)
    }
}
