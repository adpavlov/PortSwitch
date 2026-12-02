import Foundation
import IOKit
import IOKit.pwr_mgt
import OSLog

/// Delivers power transitions even when AppKit has no screen or focus.
final class DisplayPowerMonitor {
    private static let log = Logger(subsystem: "local.portswitch.app", category: "BuiltInDisplay")
    private let notifications = DispatchQueue(label: "PortSwitch.power")
    private let stateLock = NSLock()
    private var powerPort: io_connect_t = 0
    private var notificationPort: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var state = State()

    private struct State {
        var registered = false
        var sleeping = false
        var screensAsleep = false
        var generation = 0
        var disconnectAfter: TimeInterval = 0
    }

    var onSleep: ((@escaping () -> Void) -> Void)?
    var onWake: ((Int) -> Void)?
    var isRegistered: Bool { stateLock.withLock { state.registered } }

    var allowsDisconnect: Bool {
        stateLock.withLock {
            state.registered && !state.sleeping && !state.screensAsleep
                && ProcessInfo.processInfo.systemUptime >= state.disconnectAfter
        }
    }

    func shouldRecoverWake(_ generation: Int) -> Bool {
        stateLock.withLock { state.registered && !state.sleeping && generation == state.generation }
    }

    func updateScreenSleep(_ asleep: Bool) {
        stateLock.withLock {
            state.screensAsleep = asleep
            if !asleep {
                state.disconnectAfter = max(state.disconnectAfter, ProcessInfo.processInfo.systemUptime + 3)
            }
        }
    }

    @discardableResult
    func start() -> Bool {
        notifications.sync {
            if powerPort != 0 { return true }
            let callback: IOServiceInterestCallback = { context, _, message, argument in
                guard let context else { return }
                let owner = Unmanaged<DisplayPowerMonitor>.fromOpaque(context).takeUnretainedValue()
                owner.receive(message, cookie: Int(bitPattern: argument))
            }
            powerPort = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(),
                                                 &notificationPort, callback, &notifier)
            guard powerPort != 0, let notificationPort else {
                if notifier != 0 { IODeregisterForSystemPower(&notifier) }
                if let notificationPort { IONotificationPortDestroy(notificationPort) }
                if powerPort != 0 { IOServiceClose(powerPort) }
                notificationPort = nil
                powerPort = 0
                Self.log.error("Could not register for system sleep and wake")
                return false
            }
            stateLock.withLock { state.registered = true }
            IONotificationPortSetDispatchQueue(notificationPort, notifications)
            Self.log.notice("Registered built-in display sleep and wake recovery")
            return true
        }
    }

    func stop() {
        notifications.sync {
            stateLock.withLock {
                state.registered = false
                state.generation += 1
            }
            if notifier != 0 { IODeregisterForSystemPower(&notifier) }
            if let notificationPort { IONotificationPortDestroy(notificationPort) }
            if powerPort != 0 { IOServiceClose(powerPort) }
            notificationPort = nil
            powerPort = 0
        }
    }

    private func receive(_ message: natural_t, cookie: Int) {
        switch message {
        case natural_t(PortSwitchCanSystemSleep):
            IOAllowPowerChange(powerPort, cookie)
        case natural_t(PortSwitchSystemWillSleep):
            stateLock.withLock {
                state.sleeping = true
                state.generation += 1
            }
            let ack = SleepAcknowledgement { [weak self] in
                guard let self else { return }
                self.notifications.async {
                    if self.powerPort != 0 { IOAllowPowerChange(self.powerPort, cookie) }
                }
            }
            // Bound the delay even if WindowServer stalls during restoration.
            notifications.asyncAfter(deadline: .now() + 2.5) { ack.run() }
            if let onSleep { onSleep { ack.run() } } else { ack.run() }
        case natural_t(PortSwitchSystemHasPoweredOn):
            let generation = stateLock.withLock {
                state.sleeping = false
                state.screensAsleep = false
                state.generation += 1
                state.disconnectAfter = ProcessInfo.processInfo.systemUptime + 5
                return state.generation
            }
            onWake?(generation)
        default:
            break
        }
    }

    private final class SleepAcknowledgement {
        private let lock = NSLock()
        private var acknowledge: (() -> Void)?

        init(_ acknowledge: @escaping () -> Void) { self.acknowledge = acknowledge }

        func run() {
            let action = lock.withLock {
                let action = acknowledge
                acknowledge = nil
                return action
            }
            action?()
        }
    }
}
