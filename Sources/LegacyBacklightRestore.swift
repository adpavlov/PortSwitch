import Foundation

/// Recover the brightness saved by PortSwitch 1.0.3 before disconnecting a
/// panel. An update after a crash must still leave a visible recovery screen.
enum LegacyBacklightRestore {
    private static let key = "builtInBacklightRestore"

    private struct SavedBrightness: Decodable {
        let level: Float
    }

    static var isPending: Bool { UserDefaults.standard.data(forKey: key) != nil }

    static func restore() throws {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: key) else { return }
        let saved = try PropertyListDecoder().decode(SavedBrightness.self, from: data)
        guard let builtIn = PanelControl.onlineBuiltInDisplayID else { throw BuiltInBrightness.Error.offline }
        if try BuiltInBrightness.level(for: builtIn) == 0 {
            try BuiltInBrightness.setLevel(saved.level, for: builtIn)
        }
        defaults.removeObject(forKey: key)
    }
}
