import Carbon
import Foundation

/// Receives the two ordinary function keys that the HID mapping produces.
final class BrightnessKeyShortcuts {
    private static let signature: OSType = 0x50534b54
    private static let slots: [(keyCode: Int, usage: UInt64)] = [
        (kVK_F17, 0x70000006c), (kVK_F18, 0x70000006d),
        (kVK_F16, 0x70000006b), (kVK_F19, 0x70000006e)
    ]

    private let mappings = BrightnessKeyMappings()
    private var handler: EventHandlerRef?
    private var downKey: EventHotKeyRef?
    private var upKey: EventHotKeyRef?
    private var repeatTimer: Timer?
    private var repeatingDirection: Int?
    private var remainingSteps = 0
    var onStep: ((Int) -> Void)?
    var isActive: Bool { downKey != nil && upKey != nil }

    deinit { stop() }

    func start() -> Bool {
        if isActive { return true }

        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyReleased))
        ]
        let callback: EventHandlerUPP = { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == BrightnessKeyShortcuts.signature, id.id == 1 || id.id == 2 else {
                return OSStatus(eventNotHandledErr)
            }
            let owner = Unmanaged<BrightnessKeyShortcuts>.fromOpaque(context).takeUnretainedValue()
            owner.handle(id: id.id, kind: GetEventKind(event))
            return noErr
        }
        let installStatus = specs.withUnsafeBufferPointer { buffer in
            InstallEventHandler(GetApplicationEventTarget(), callback, specs.count, buffer.baseAddress,
                                Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        guard installStatus == noErr else { return false }

        let available = Self.slots
        for down in available {
            guard let downRef = register(keyCode: down.keyCode, id: 1) else { continue }
            for up in available where up.keyCode != down.keyCode {
                guard let upRef = register(keyCode: up.keyCode, id: 2) else { continue }
                downKey = downRef
                upKey = upRef
                if mappings.start(downUsage: down.usage, upUsage: up.usage) {
                    return true
                }
                stop()
                return false
            }
            UnregisterEventHotKey(downRef)
        }
        stop()
        return false
    }

    func stop() {
        stopRepeating()
        mappings.stop()
        if let downKey { UnregisterEventHotKey(downKey) }
        if let upKey { UnregisterEventHotKey(upKey) }
        if let handler { RemoveEventHandler(handler) }
        downKey = nil
        upKey = nil
        handler = nil
    }

    private func handle(id: UInt32, kind: UInt32) {
        let direction = id == 1 ? -1 : 1
        if kind == UInt32(kEventHotKeyReleased) {
            if repeatingDirection == direction {
                stopRepeating()
            }
            return
        }
        guard kind == UInt32(kEventHotKeyPressed), repeatingDirection != direction else { return }
        stopRepeating()
        onStep?(direction)
        repeatingDirection = direction
        // A lost key-up must not leave a timer and repeated DDC writes running.
        remainingSteps = 31
        let timer = Timer(timeInterval: 0.075, repeats: true) { [weak self] _ in
            guard let self, self.repeatingDirection == direction, self.isActive else { return }
            self.remainingSteps -= 1
            self.onStep?(direction)
            if self.remainingSteps == 0 { self.stopRepeating() }
        }
        timer.fireDate = Date().addingTimeInterval(0.34)
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatingDirection = nil
        remainingSteps = 0
    }

    private func register(keyCode: Int, id: UInt32) -> EventHotKeyRef? {
        var reference: EventHotKeyRef?
        let event = EventHotKeyID(signature: Self.signature, id: id)
        guard RegisterEventHotKey(UInt32(keyCode), 0, event, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &reference) == noErr else { return nil }
        return reference
    }
}
