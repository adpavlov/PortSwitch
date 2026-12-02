import AppKit
import CoreGraphics

/// Public/session-only display scaling and resolution support. No setting is
/// written to persistent display preferences; macOS owns the arrangement.
public enum ResolutionControl {
    public enum Error: Swift.Error, LocalizedError {
        case displayOffline(CGDirectDisplayID)
        case mirrored(CGDirectDisplayID)
        case modeUnavailable(CGDirectDisplayID, String)
        case beginConfiguration(CGError)
        case configure(CGError)
        case complete(CGError)

        public var errorDescription: String? {
            switch self {
            case .displayOffline(let id): return "Display \(id) is not online"
            case .mirrored: return "Resolution changes are unavailable for a mirrored display"
            case .modeUnavailable(_, let label): return "Unsupported display mode: \(label)"
            case .beginConfiguration(let e): return "Could not begin display configuration (CGError \(e.rawValue))"
            case .configure(let e): return "Could not apply display mode (CGError \(e.rawValue))"
            case .complete(let e): return "Could not commit display mode (CGError \(e.rawValue))"
            }
        }
    }

    public enum Preset: String, CaseIterable, Sendable {
        case biggerText = "Bigger Text"
        case `default` = "Default"
        case moreSpace = "More Space"
    }

    public enum Persistence: Sendable { case session, permanently }

    public struct Preview: Sendable {
        public let before: Mode
        public let after: Mode
        public init(before: Mode, after: Mode) { self.before = before; self.after = after }
    }

    public struct Display: Identifiable, Equatable, Sendable {
        public let id: CGDirectDisplayID
        public let name: String
        public let isBuiltIn: Bool
        public let isMirrored: Bool
        public let isMain: Bool

        public init(id: CGDirectDisplayID, name: String, isBuiltIn: Bool, isMirrored: Bool, isMain: Bool) {
            self.id = id; self.name = name; self.isBuiltIn = isBuiltIn; self.isMirrored = isMirrored; self.isMain = isMain
        }
    }

    public struct Mode: Identifiable, Equatable, Sendable {
        public let displayID: CGDirectDisplayID
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let pointWidth: Int
        public let pointHeight: Int
        public let refreshRate: Double
        public let isHiDPI: Bool
        public let isCurrent: Bool
        public let isAuthoritativeDefault: Bool
        public let preset: Preset?

        public var id: String { "\(pixelWidth)x\(pixelHeight)-\(pointWidth)x\(pointHeight)-\(refreshRate)" }
        public var looksLikeLabel: String {
            "Looks like \(pointWidth)x\(pointHeight) @ \(Self.hz(refreshRate))"
        }
        public var displayLabel: String { looksLikeLabel }

        public init(displayID: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int, pointWidth: Int, pointHeight: Int, refreshRate: Double, isHiDPI: Bool, isCurrent: Bool, isAuthoritativeDefault: Bool, preset: Preset?) {
            self.displayID = displayID; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.pointWidth = pointWidth; self.pointHeight = pointHeight; self.refreshRate = refreshRate; self.isHiDPI = isHiDPI; self.isCurrent = isCurrent; self.isAuthoritativeDefault = isAuthoritativeDefault; self.preset = preset
        }

        private static func hz(_ value: Double) -> String {
            if value <= 0 { return "unspecified" }
            let rounded = (value * 100).rounded() / 100
            return rounded.rounded() == rounded ? "\(Int(rounded)) Hz" : "\(String(format: "%.2f", rounded)) Hz"
        }
    }

    /// Returns every online display, including the built-in panel and all
    /// external displays. IDs come directly from CoreGraphics.
    public static func displays() -> [Display] {
        onlineIDs().compactMap { id in
            let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            let name = screen?.localizedName ?? "Display \(id)"
            return Display(id: id, name: name, isBuiltIn: CGDisplayIsBuiltin(id) != 0, isMirrored: CGDisplayIsInMirrorSet(id) != 0, isMain: CGDisplayIsMain(id) != 0)
        }
    }

    /// Returns desktop-usable modes, including duplicate low-resolution modes
    /// needed to expose macOS scaling choices. Unsupported/private modes are
    /// filtered by CoreGraphics' public desktop-GUI predicate.
    public static func modes(for display: Display) -> [Mode] {
        modes(for: display.id, mirrored: display.isMirrored)
    }

    public static func modes(for displayID: CGDirectDisplayID) -> [Mode] {
        modes(for: displayID, mirrored: CGDisplayIsInMirrorSet(displayID) != 0)
    }

    private static func modes(for id: CGDirectDisplayID, mirrored: Bool) -> [Mode] {
        guard onlineIDs().contains(id), !mirrored else { return [] }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode], !raw.isEmpty else { return [] }
        let current = CGDisplayCopyDisplayMode(id)
        let currentKey = current.map(key)
        let candidates = raw.filter { $0.isUsableForDesktopGUI() }
        let grouped = Dictionary(grouping: candidates) { mode in
            "\(mode.width)x\(mode.height)-\(Int(mode.refreshRate.rounded()))-\(hidpi(mode))"
        }
        let unique = grouped.values.compactMap { modes in
            modes.sorted { modeScore($0) > modeScore($1) }.first
        }
        let currentPoints = current.map { ($0.width, $0.height) }
        let defaultPoints = chooseDefaultPoints(unique, currentPoints: currentPoints)
        return unique.map { mode in
            let points = (mode.width, mode.height)
            let refresh = mode.refreshRate
            let isCurrent = currentKey == key(mode)
            // Only the live mode is authoritative for “Default”. Other
            // refresh variants at the same Looks-like size remain selectable
            // secondary modes, never additional defaults.
            let authoritativeDefault = (mode.ioFlags & 0x4) != 0
            let preset: Preset? = if authoritativeDefault { .default } else if points.0 < defaultPoints.0 || points.1 < defaultPoints.1 { .biggerText } else { .moreSpace }
            return Mode(displayID: id, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, pointWidth: points.0, pointHeight: points.1, refreshRate: refresh, isHiDPI: hidpi(mode), isCurrent: isCurrent, isAuthoritativeDefault: authoritativeDefault, preset: preset)
        }.sorted { lhs, rhs in
            if lhs.pointWidth != rhs.pointWidth { return lhs.pointWidth < rhs.pointWidth }
            if lhs.pointHeight != rhs.pointHeight { return lhs.pointHeight < rhs.pointHeight }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return lhs.refreshRate > rhs.refreshRate
        }
    }

    /// Applies a mode for this login session only. The exact mode is resolved
    /// again from the live display, preventing stale handles after hotplug.
    public static func apply(_ requested: Mode, to displayID: CGDirectDisplayID? = nil, persistence: Persistence = .session) throws {
        try DisplayConfigurationGate.begin()
        defer { DisplayConfigurationGate.end() }
        let id = displayID ?? requested.displayID
        guard onlineIDs().contains(id) else { throw Error.displayOffline(id) }
        guard CGDisplayIsInMirrorSet(id) == 0 else { throw Error.mirrored(id) }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode],
              let mode = raw.first(where: { matches(requested, $0) && $0.isUsableForDesktopGUI() })
        else { throw Error.modeUnavailable(id, requested.looksLikeLabel) }
        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else { throw Error.beginConfiguration(begin) }
        let result = CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        guard result == .success else { CGCancelDisplayConfiguration(config); throw Error.configure(result) }
        let complete = CGCompleteDisplayConfiguration(config, persistence == .session ? .forSession : .permanently)
        guard complete == .success else { throw Error.complete(complete) }
    }

    /// Applies a session-only candidate and retains the authoritative prior
    /// mode so a confirmation UI can revert safely if the user cancels.
    public static func preview(_ requested: Mode, to displayID: CGDirectDisplayID? = nil) throws -> Preview {
        let id = displayID ?? requested.displayID
        guard let current = CGDisplayCopyDisplayMode(id) else { throw Error.displayOffline(id) }
        let before = describe(current, displayID: id, isCurrent: true)
        try apply(requested, to: id, persistence: .session)
        return Preview(before: before, after: requested)
    }

    public static func revert(_ preview: Preview) throws { try apply(preview.before, to: preview.before.displayID, persistence: .session) }
    public static func commit(_ preview: Preview) throws { try apply(preview.after, to: preview.after.displayID, persistence: .permanently) }

    private static func onlineIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0; let maxCount: UInt32 = 64
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(maxCount))
        guard CGGetOnlineDisplayList(maxCount, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func hidpi(_ mode: CGDisplayMode) -> Bool {
        let width = mode.width, height = mode.height
        return width > 0 && height > 0 && mode.pixelWidth >= width * 2 && mode.pixelHeight >= height * 2
    }

    private static func describe(_ mode: CGDisplayMode, displayID: CGDirectDisplayID, isCurrent: Bool) -> Mode {
        let points = (mode.width, mode.height); let authoritativeDefault = (mode.ioFlags & 0x4) != 0
        return Mode(displayID: displayID, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, pointWidth: points.0, pointHeight: points.1, refreshRate: mode.refreshRate, isHiDPI: hidpi(mode), isCurrent: isCurrent, isAuthoritativeDefault: authoritativeDefault, preset: authoritativeDefault ? .default : nil)
    }

    private static func key(_ mode: CGDisplayMode) -> String {
        "\(mode.pixelWidth)x\(mode.pixelHeight)-\(mode.width)x\(mode.height)-\(Int((mode.refreshRate * 100).rounded()))-\(hidpi(mode))"
    }

    private static func matches(_ requested: Mode, _ mode: CGDisplayMode) -> Bool {
        requested.pixelWidth == mode.pixelWidth && requested.pixelHeight == mode.pixelHeight && requested.pointWidth == mode.width && requested.pointHeight == mode.height && abs(requested.refreshRate - mode.refreshRate) < 0.1 && requested.isHiDPI == hidpi(mode)
    }

    private static func modeScore(_ mode: CGDisplayMode) -> Int {
        let refresh = Int(mode.refreshRate.rounded())
        return (hidpi(mode) ? 1_000_000 : 0) + refresh * 1000 + mode.pixelWidth / 100
    }

    private static func chooseDefaultPoints(_ modes: [CGDisplayMode], currentPoints: (Int, Int)?) -> (Int, Int) {
        if let authoritative = modes.first(where: { ($0.ioFlags & 0x4) != 0 }) { return (authoritative.width, authoritative.height) }
        if let currentPoints, modes.contains(where: { $0.width == currentPoints.0 && $0.height == currentPoints.1 }) { return currentPoints }
        let sorted = modes.sorted { modeScore($0) > modeScore($1) }
        guard let first = sorted.first else { return (0, 0) }
        return (first.width, first.height)
    }
}
