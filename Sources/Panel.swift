import AppKit
import CoreGraphics
import Darwin
import OSLog

enum DisplayConfigurationGate {
    struct Busy: LocalizedError {
        var errorDescription: String? { "Another display change is in progress. Try again when it finishes." }
    }

    private static let lock = NSLock()

    static func begin() throws {
        guard lock.try() else { throw Busy() }
    }

    static func end() { lock.unlock() }
}

struct PanelInputStability {
    private var last: (displayID: CGDirectDisplayID, port: UInt16, firstSeen: TimeInterval)?

    mutating func confirm(displayID: CGDirectDisplayID, port: UInt16, at time: TimeInterval) -> Bool {
        if let last, last.displayID == displayID, last.port == port {
            return time - last.firstSeen >= 1.5
        }
        last = (displayID, port, time)
        return false
    }

    mutating func reset() { last = nil }
}

/// Private CoreGraphics operation documented by the aspace project (and used
/// as a reference here) to take a display out of the current login session.
/// Resolve it dynamically so a future macOS removing the symbol cannot make
/// PortSwitch fail at launch.
private typealias ConfigureDisplayEnabled = @convention(c) (
    CGDisplayConfigRef, CGDirectDisplayID, Bool
) -> CGError

public enum PanelControl {
    public enum Error: Swift.Error, LocalizedError {
        case unavailable
        case noBuiltInDisplay
        case noExternalDisplay
        case powerChanging
        case beginConfiguration(CGError)
        case configure(CGError)
        case complete(CGError)
        case stateDidNotChange

        public var errorDescription: String? {
            switch self {
            case .unavailable: return "Built-in display disconnect is unavailable on this macOS build"
            case .noBuiltInDisplay: return "The built-in display is not currently discoverable"
            case .noExternalDisplay: return "An external display is required to disconnect the built-in panel"
            case .powerChanging: return "Wait for the external display and Mac to finish waking before turning off the built-in screen"
            case .beginConfiguration(let error): return "Could not begin display configuration (CGError \(error.rawValue))"
            case .configure(let error): return "Could not configure built-in display (CGError \(error.rawValue))"
            case .complete(let error): return "Could not commit display configuration (CGError \(error.rawValue))"
            case .stateDidNotChange: return "macOS did not report the requested built-in display state"
            }
        }
    }

    // The built-in display disappears from CoreGraphics after a soft
    // disconnect. Persist its ID only for this boot so a relaunch can restore
    // it, while a reboot cannot accidentally reuse a stale display ID.
    private static var sessionCachedBuiltInID: CGDirectDisplayID?
    private static var cachedBuiltInID: CGDirectDisplayID? {
        get {
            guard let bootToken else { return cacheLock.withLock { sessionCachedBuiltInID } }
            guard UserDefaults.standard.string(forKey: bootKey) == bootToken else { return nil }
            return (UserDefaults.standard.object(forKey: idKey) as? NSNumber)?.uint32Value
        }
        set {
            guard let newValue else {
                cacheLock.withLock { sessionCachedBuiltInID = nil }
                UserDefaults.standard.removeObject(forKey: idKey)
                UserDefaults.standard.removeObject(forKey: bootKey)
                UserDefaults.standard.removeObject(forKey: ownershipKey)
                UserDefaults.standard.removeObject(forKey: externalIDKey)
                return
            }
            cacheLock.withLock { sessionCachedBuiltInID = newValue }
            guard let bootToken else { return }
            UserDefaults.standard.set(NSNumber(value: newValue), forKey: idKey)
            UserDefaults.standard.set(bootToken, forKey: bootKey)
            UserDefaults.standard.set(true, forKey: ownershipKey)
        }
    }

    private static let idKey = "panelControl.cachedBuiltInID"
    private static let bootKey = "panelControl.bootToken"
    private static let ownershipKey = "panelControl.didRequestDisconnect"
    private static let externalIDKey = "panelControl.externalDisplayID"
    private static let cacheLock = NSLock()
    private static let log = Logger(subsystem: "local.portswitch.app", category: "BuiltInDisplay")

    private static let bootToken: String? = {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return nil }
        return "\(bootTime.tv_sec).\(bootTime.tv_usec)"
    }()

    private static var configureDisplayEnabled: ConfigureDisplayEnabled? {
        guard let symbol = dlsym(defaultHandle, "CGSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(symbol, to: ConfigureDisplayEnabled.self)
    }

    private static var defaultHandle: UnsafeMutableRawPointer {
        // Darwin's RTLD_DEFAULT macro is not imported by Swift on current SDKs.
        UnsafeMutableRawPointer(bitPattern: -2)!
    }

    /// True when the private symbol is present and the process is running on
    /// the supported Apple Silicon/macOS path. dlsym avoids a hard dependency
    /// on a symbol that Apple could remove in a future OS release.
    public static var available: Bool { configureDisplayEnabled != nil }

    public static var isBuiltInActive: Bool {
        // Hardware-mirrored panels can be online but report inactive through
        // CGDisplayIsActive; online membership is the state the UI needs.
        onlineBuiltInDisplayID != nil
    }

    /// True when CoreGraphics currently reports an internal panel or this
    /// boot has a retained ID for one that was soft-disconnected. This lets
    /// callers avoid presenting a synthetic “built-in” row on desktop Macs.
    public static var hasBuiltInDisplay: Bool { onlineBuiltInDisplayID != nil || cachedBuiltInID != nil }
    public static var disconnectedBuiltInDisplayID: CGDirectDisplayID? {
        ownsDisconnectedPanel ? cachedBuiltInID : nil
    }

    /// Restoration is possible only when the dynamic private operation exists
    /// and a live or same-boot cached panel identity is available.
    public static var canRestore: Bool { available && hasBuiltInDisplay }
    public static var ownsDisconnectedPanel: Bool {
        hasOwnedDisconnect && !isBuiltInActive
    }

    static var hasOwnedDisconnect: Bool {
        // Older builds also cached IDs for displays they had only observed.
        cachedBuiltInID != nil && (bootToken == nil || UserDefaults.standard.bool(forKey: ownershipKey))
    }

    static var needsRecoveryAfterExternalLoss: Bool {
        guard hasOwnedDisconnect else { return false }
        let displays = onlineDisplayIDs
        if let external = UserDefaults.standard.object(forKey: externalIDKey) as? NSNumber {
            return !displays.contains(external.uint32Value)
        }
        return !displays.contains { CGDisplayIsBuiltin($0) == 0 }
    }

    public static var hasActiveExternal: Bool {
        onlineDisplayIDs.contains { CGDisplayIsBuiltin($0) == 0 }
    }

    static func isAwake(_ displayID: CGDirectDisplayID) -> Bool {
        CGDisplayIsOnline(displayID) != 0 && CGDisplayIsAsleep(displayID) == 0
    }

    public static func setBuiltInEnabled(_ enabled: Bool, requiringExternal expectedExternal: CGDirectDisplayID? = nil,
                                         disconnectAllowed: () -> Bool = { true }) throws {
        guard let configureDisplayEnabled else { throw Error.unavailable }
        try DisplayConfigurationGate.begin()
        defer { DisplayConfigurationGate.end() }

        // Avoid needless reconfiguration and preserve mirror topology when a
        // caller repeats an already-satisfied request.
        let displays = onlineDisplayIDs
        let builtIn = displays.first(where: { CGDisplayIsBuiltin($0) != 0 })
        if enabled, let builtIn, !hasOwnedDisconnect || isUsable(builtIn) {
            cachedBuiltInID = nil
            return
        }
        if !enabled, builtIn == nil, cachedBuiltInID != nil { return }
        guard let id = builtIn ?? (enabled ? cachedBuiltInID : nil) else { throw Error.noBuiltInDisplay }
        if !enabled {
            guard disconnectAllowed() else { throw Error.powerChanging }
            guard displays.contains(where: {
                CGDisplayIsBuiltin($0) == 0 && isAwake($0) && (expectedExternal == nil || $0 == expectedExternal)
            })
            else { throw Error.noExternalDisplay }
        }

        let operation = enabled ? "restore" : "disconnect"
        let start = ProcessInfo.processInfo.systemUptime
        log.notice("Beginning built-in display \(operation, privacy: .public)")
        defer {
            let duration = ProcessInfo.processInfo.systemUptime - start
            log.notice("Finished built-in display \(operation, privacy: .public) after \(duration, privacy: .public) s")
        }
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else { throw Error.beginConfiguration(begin) }

        if !enabled {
            // Keep unrelated mirror groups intact. Detach the built-in panel
            // when it mirrors another screen, and detach any displays that
            // directly mirror the built-in panel before it goes offline.
            var members = displays.filter { $0 != id && CGDisplayMirrorsDisplay($0) == id }
            if CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay { members.append(id) }
            for member in members {
                let detach = CGConfigureDisplayMirrorOfDisplay(config, member, kCGNullDirectDisplay)
                guard detach == .success else {
                    CGCancelDisplayConfiguration(config)
                    throw Error.configure(detach)
                }
            }
        }

        let configure = configureDisplayEnabled(config, id, enabled)
        guard configure == .success else {
            CGCancelDisplayConfiguration(config)
            throw Error.configure(configure)
        }

        if !enabled {
            guard disconnectAllowed() else {
                CGCancelDisplayConfiguration(config)
                throw Error.powerChanging
            }
            if let expectedExternal {
                UserDefaults.standard.set(NSNumber(value: expectedExternal), forKey: externalIDKey)
            }
            cachedBuiltInID = id
        }
        let complete = CGCompleteDisplayConfiguration(config, .forSession)
        guard complete == .success else { throw Error.complete(complete) }
        func reachedState() -> Bool {
            if !enabled { return !isBuiltInActive }
            return onlineBuiltInDisplayID.map(isUsable) == true
        }
        for _ in 0..<8 {
            if reachedState() { break }
            Thread.sleep(forTimeInterval: 0.125)
        }
        guard reachedState() else { throw Error.stateDidNotChange }
        if enabled { cachedBuiltInID = nil }
    }

    static var onlineBuiltInDisplayID: CGDirectDisplayID? {
        onlineDisplayIDs.first(where: { CGDisplayIsBuiltin($0) != 0 })
    }

    private static func isUsable(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(id) != 0 || CGDisplayIsInMirrorSet(id) != 0
    }

    private static var onlineDisplayIDs: [CGDirectDisplayID] {
        var count: UInt32 = 0
        let maxCount: UInt32 = 32
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(maxCount))
        guard CGGetOnlineDisplayList(maxCount, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
