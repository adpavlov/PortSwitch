import Foundation
import CoreGraphics

/// Public CoreGraphics mirroring controls. A request changes only the target
/// display (and its selected master); unrelated display origins and mirrors
/// are left untouched. Session changes revert at logout/reboot, while
/// `.permanently` asks macOS to retain the arrangement.
public enum DisplayMirroring {
    public enum Persistence: Sendable { case session, permanently }

    public enum Error: Swift.Error, LocalizedError {
        case displayOffline(CGDirectDisplayID)
        case invalidPair
        case masterHasMirrors(CGDirectDisplayID)
        case beginConfiguration(CGError)
        case configure(CGError)
        case complete(CGError)

        public var errorDescription: String? {
            switch self {
            case .displayOffline(let id): return "Display \(id) is not online"
            case .invalidPair: return "A display cannot mirror itself; choose two distinct online displays"
            case .masterHasMirrors(let id): return "Display \(id) is the master of other mirrors; unmirror those displays first"
            case .beginConfiguration(let e): return "Could not begin mirror configuration (CGError \(e.rawValue))"
            case .configure(let e): return "Could not configure mirroring (CGError \(e.rawValue))"
            case .complete(let e): return "Could not commit mirroring (CGError \(e.rawValue))"
            }
        }
    }

    public struct State: Identifiable, Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let isMirrored: Bool
        public let masterID: CGDirectDisplayID?
        public var id: CGDirectDisplayID { displayID }
    }

    public static func states() -> [State] {
        let ids = onlineIDs()
        return ids.map { id in
            let mirrored = CGDisplayIsInMirrorSet(id) != 0
            let master = mirrored ? CGDisplayMirrorsDisplay(id) : kCGNullDirectDisplay
            return State(displayID: id, isMirrored: mirrored, masterID: master == kCGNullDirectDisplay ? nil : master)
        }
    }

    /// Compares effective mirror roots, so opposite-direction membership and
    /// an existing third display in the same mirror set are handled correctly.
    public static func isMirrored(externalID: CGDirectDisplayID, builtInID: CGDirectDisplayID, states: [State]) -> Bool {
        externalID != builtInID && root(for: externalID, in: states) == root(for: builtInID, in: states)
    }

    /// Applies the user-facing built-in↔external mirror layout. It refuses to
    /// promote an external that owns unrelated mirror followers.
    public static func setLayout(mirrored: Bool, externalID: CGDirectDisplayID, builtInID: CGDirectDisplayID, persistence: Persistence = .session) throws {
        try DisplayConfigurationGate.begin()
        defer { DisplayConfigurationGate.end() }
        let snapshot = states()
        guard let external = snapshot.first(where: { $0.displayID == externalID }) else { throw Error.displayOffline(externalID) }
        guard snapshot.contains(where: { $0.displayID == builtInID }) else { throw Error.displayOffline(builtInID) }
        guard externalID != builtInID, CGDisplayIsBuiltin(builtInID) != 0,
              CGDisplayIsBuiltin(externalID) == 0 else { throw Error.invalidPair }
        let alreadyMirrored = isMirrored(externalID: externalID, builtInID: builtInID, states: snapshot)
        guard alreadyMirrored != mirrored else { return }
        if mirrored {
            if snapshot.contains(where: { $0.masterID == externalID }) { throw Error.masterHasMirrors(externalID) }
            try setMirrorSource(root(for: builtInID, in: snapshot), for: externalID, persistence: persistence)
        } else {
            let memberID = external.masterID == nil ? builtInID : externalID
            if snapshot.contains(where: { $0.masterID == memberID }) { throw Error.masterHasMirrors(memberID) }
            try setMirrorSource(kCGNullDirectDisplay, for: memberID, persistence: persistence)
        }
    }

    private static func root(for displayID: CGDirectDisplayID, in states: [State]) -> CGDirectDisplayID {
        var current = displayID
        var seen: Set<CGDirectDisplayID> = [displayID]
        while let master = states.first(where: { $0.displayID == current })?.masterID,
              seen.insert(master).inserted {
            current = master
        }
        return current
    }

    private static func setMirrorSource(_ sourceID: CGDirectDisplayID, for displayID: CGDirectDisplayID, persistence: Persistence) throws {
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else { throw Error.beginConfiguration(begin) }
        let result = CGConfigureDisplayMirrorOfDisplay(config, displayID, sourceID)
        guard result == .success else { CGCancelDisplayConfiguration(config); throw Error.configure(result) }
        let complete = CGCompleteDisplayConfiguration(config, persistence == .session ? .forSession : .permanently)
        guard complete == .success else { throw Error.complete(complete) }
    }

    private static func onlineIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0; let maxCount: UInt32 = 64
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(maxCount))
        guard CGGetOnlineDisplayList(maxCount, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
