import Foundation
import CoreGraphics

/// The panel queue serializes changes. Persist the original brightness before
/// blanking so the next launch can recover after a crash.
enum PanelBacklight {
    private static let key = "builtInBacklightRestore"

    private struct SavedBrightness: Codable {
        let level: Float
        let externalID: CGDirectDisplayID
    }

    private static var saved: SavedBrightness? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(SavedBrightness.self, from: data)
    }

    static var ownsBlank: Bool { saved != nil }

    static var needsRecoveryAfterExternalLoss: Bool {
        guard let saved else { return false }
        return CGDisplayIsOnline(saved.externalID) == 0
    }

    static func blank(requiringExternal externalID: CGDirectDisplayID?) throws {
        guard let externalID, PanelControl.isAwake(externalID) else { throw PanelControl.Error.noExternalDisplay }
        guard !ownsBlank else { return }
        guard let builtIn = PanelControl.onlineBuiltInDisplayID else { throw BuiltInBrightness.Error.offline }
        let level = try BuiltInBrightness.level(for: builtIn)
        guard level > 0 else { return }
        let recovery = try PropertyListEncoder().encode(SavedBrightness(level: level, externalID: externalID))
        UserDefaults.standard.set(recovery, forKey: key)
        do {
            try BuiltInBrightness.setLevel(0, for: builtIn)
        } catch {
            if (try? BuiltInBrightness.level(for: builtIn)) == level {
                UserDefaults.standard.removeObject(forKey: key)
            }
            throw error
        }
    }

    static func restore() throws {
        guard let saved else { return }
        guard let builtIn = PanelControl.onlineBuiltInDisplayID else { throw BuiltInBrightness.Error.offline }
        if try BuiltInBrightness.level(for: builtIn) == 0 {
            try BuiltInBrightness.setLevel(saved.level, for: builtIn)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }
}
