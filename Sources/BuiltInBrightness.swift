import Foundation
import CoreGraphics
import Darwin

/// Native brightness access for an online built-in panel. This deliberately
/// has no gamma/color fallback: an unavailable slider is safer than changing
/// the appearance of a display through a software dimming overlay.
public enum BuiltInBrightness {
    public enum Error: Swift.Error, LocalizedError {
        case unavailable
        case notBuiltIn
        case offline
        case readFailed(Int32)
        case writeFailed(Int32)
        case invalidValue

        public var errorDescription: String? {
            switch self {
            case .unavailable: return "Native built-in brightness is unavailable"
            case .notBuiltIn: return "Brightness control is available only for the built-in display"
            case .offline: return "The built-in display is offline"
            case .readFailed(let code): return "Could not read built-in brightness (status \(code))"
            case .writeFailed(let code): return "Could not set built-in brightness (status \(code))"
            case .invalidValue: return "Brightness must be a finite value from 0 to 100 percent"
            }
        }
    }

    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let frameworkPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    private static var handle: UnsafeMutableRawPointer? = {
        dlopen(frameworkPath, RTLD_LAZY | RTLD_LOCAL)
    }()

    private static var getBrightness: GetBrightness? {
        guard let handle, let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: GetBrightness.self)
    }

    private static var setBrightness: SetBrightness? {
        guard let handle, let symbol = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: SetBrightness.self)
    }

    public static var available: Bool { getBrightness != nil && setBrightness != nil }

    public static func percent(for displayID: CGDirectDisplayID) throws -> Int {
        Int((Double(try level(for: displayID)) * 100).rounded())
    }

    static func level(for displayID: CGDirectDisplayID) throws -> Float {
        try validate(displayID)
        guard let getBrightness else { throw Error.unavailable }
        var value: Float = 0
        let status = getBrightness(displayID, &value)
        guard status == 0 else { throw Error.readFailed(status) }
        guard value.isFinite, (0...1).contains(value) else { throw Error.readFailed(-1) }
        return value
    }

    public static func optionalPercent(for displayID: CGDirectDisplayID) -> Int? {
        try? percent(for: displayID)
    }

    public static func setPercent(_ percent: Int, for displayID: CGDirectDisplayID) throws {
        try setLevel(Float(percent) / 100, for: displayID)
    }

    static func setLevel(_ level: Float, for displayID: CGDirectDisplayID) throws {
        guard level.isFinite, (0...1).contains(level) else { throw Error.invalidValue }
        try validate(displayID)
        guard let setBrightness else { throw Error.unavailable }
        let status = setBrightness(displayID, level)
        guard status == 0 else { throw Error.writeFailed(status) }
    }

    private static func validate(_ displayID: CGDirectDisplayID) throws {
        guard available else { throw Error.unavailable }
        guard CGDisplayIsBuiltin(displayID) != 0 else { throw Error.notBuiltIn }
        guard CGDisplayIsOnline(displayID) != 0 else { throw Error.offline }
    }
}
