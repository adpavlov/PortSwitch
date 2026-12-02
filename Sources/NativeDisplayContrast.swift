import CoreGraphics
import Foundation

/// Applies software contrast to one built-in screen's transfer tables.
enum NativeDisplayContrast {
    private struct Tables: Equatable {
        let red: [CGGammaValue]
        let green: [CGGammaValue]
        let blue: [CGGammaValue]

        func changingContrast(to percent: Int) -> Tables {
            let factor = pow(2, Float(percent - 50) / 50)

            func remap(_ channel: [CGGammaValue]) -> [CGGammaValue] {
                let last = channel.count - 1
                return channel.indices.map { index in
                    let level = Float(index) / Float(last)
                    let position = max(0, min(1, 0.5 + (level - 0.5) * factor)) * Float(last)
                    let lower = Int(position)
                    let upper = min(last, lower + 1)
                    let fraction = position - Float(lower)
                    return channel[lower] + (channel[upper] - channel[lower]) * fraction
                }
            }

            return Tables(red: remap(red), green: remap(green), blue: remap(blue))
        }
    }

    private struct Adjustment {
        let original: Tables
        let applied: Tables
        let percent: Int
    }

    private static var adjustments: [CGDirectDisplayID: Adjustment] = [:]

    static func percent(for displayID: CGDirectDisplayID) -> Int? {
        guard let current = read(displayID) else { return nil }
        if let adjustment = adjustments[displayID], adjustment.applied == current {
            return adjustment.percent
        }
        adjustments.removeValue(forKey: displayID)
        return 50
    }

    @discardableResult
    static func setPercent(_ percent: Int, for displayID: CGDirectDisplayID) -> Bool {
        guard (0...100).contains(percent), let current = read(displayID) else { return false }
        if adjustments[displayID]?.applied != current {
            adjustments.removeValue(forKey: displayID)
        }
        let previous = adjustments[displayID]
        if percent == 50 {
            guard let previous else { return true }
            guard write(previous.original, to: displayID) else { return false }
            adjustments.removeValue(forKey: displayID)
            return true
        }
        if previous?.percent == percent { return true }
        let original = previous?.original ?? current
        let requested = original.changingContrast(to: percent)
        guard write(requested, to: displayID) else { return false }
        guard let applied = read(displayID) else {
            _ = write(current, to: displayID)
            return false
        }
        guard applied != current else { return false }
        adjustments[displayID] = Adjustment(original: original, applied: applied, percent: percent)
        return true
    }

    static func restoreAll() {
        for displayID in Array(adjustments.keys) {
            setPercent(50, for: displayID)
        }
    }

    private static func read(_ displayID: CGDirectDisplayID) -> Tables? {
        guard CGDisplayIsBuiltin(displayID) != 0, CGDisplayIsOnline(displayID) != 0 else { return nil }
        let capacity = CGDisplayGammaTableCapacity(displayID)
        guard (2...65_536).contains(capacity) else { return nil }

        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(displayID, capacity, &red, &green, &blue, &count) == .success,
              (2...capacity).contains(count) else { return nil }

        let sampleCount = Int(count)
        guard red.prefix(sampleCount).allSatisfy(\.isFinite),
              green.prefix(sampleCount).allSatisfy(\.isFinite),
              blue.prefix(sampleCount).allSatisfy(\.isFinite) else { return nil }
        return Tables(red: Array(red.prefix(sampleCount)), green: Array(green.prefix(sampleCount)),
                      blue: Array(blue.prefix(sampleCount)))
    }

    private static func write(_ tables: Tables, to displayID: CGDirectDisplayID) -> Bool {
        CGSetDisplayTransferByTable(displayID, UInt32(tables.red.count), tables.red, tables.green, tables.blue) == .success
    }
}
