import Foundation
import IOKit
import CoreGraphics

/// Each operation addresses the chosen monitor. Call on the app's DDC queue.
enum MonitorInputControl {
    struct Target: Equatable, Sendable {
        let id: String
        let name: String
        let vendor: UInt32
        let model: UInt32
        let displayID: UInt32?
    }

    struct Port: Equatable, Sendable {
        let value: UInt16
        let name: String
    }
    struct Brightness: Equatable, Sendable {
        let current: UInt16
        let maximum: UInt16
    }
    struct Contrast: Equatable, Sendable {
        let current: UInt16
        let maximum: UInt16
    }

    enum Error: Swift.Error, LocalizedError {
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case .unavailable(let message): return message
            }
        }
    }

    static func displays() throws -> [Target] {
        var output = [CChar](repeating: 0, count: 8192)
        let count = output.withUnsafeMutableBufferPointer {
            port_switch_ddc_list_targets($0.baseAddress, UInt32($0.count))
        }
        guard count >= 0 else { throw Error.unavailable("Could not discover monitor input controls.") }

        return String(cString: output).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: ":", maxSplits: 4)
            guard fields.count == 5, let vendor = UInt32(fields[0]), let model = UInt32(fields[1]),
                  let displayID = UInt32(fields[3]) else { return nil }
            return Target(id: fields.prefix(3).joined(separator: ":"), name: String(fields[4]),
                          vendor: vendor, model: model, displayID: displayID == 0 ? nil : displayID)
        }
    }

    static func current(for target: Target) throws -> UInt16 {
        var value: UInt16 = 0
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_get_input_for($0, &value, message, count) }
        }
        return value
    }

    static func set(_ value: UInt16, for target: Target) throws {
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_set_input_for($0, value, message, count) }
        }
    }

    static func brightness(for target: Target) throws -> Brightness {
        var current: UInt16 = 0, maximum: UInt16 = 0
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_get_vcp_for($0, 0x10, &current, &maximum, message, count) }
        }
        return Brightness(current: current, maximum: maximum)
    }

    static func setBrightness(_ value: UInt16, for target: Target, maximum: UInt16? = nil) throws {
        let limit = try maximum ?? brightness(for: target).maximum
        guard value <= limit else { throw Error.unavailable("Brightness exceeds monitor maximum (\(limit)).") }
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_set_vcp_for($0, 0x10, value, message, count) }
        }
    }

    static func contrast(for target: Target) throws -> Contrast {
        var current: UInt16 = 0, maximum: UInt16 = 0
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_get_vcp_for($0, 0x12, &current, &maximum, message, count) }
        }
        return Contrast(current: current, maximum: maximum)
    }

    static func setContrast(_ value: UInt16, for target: Target) throws {
        let reading = try contrast(for: target)
        guard value <= reading.maximum else { throw Error.unavailable("Contrast exceeds monitor maximum (\(reading.maximum)).") }
        try withResponse { message, count in
            target.id.withCString { port_switch_ddc_set_vcp_for($0, 0x12, value, message, count) }
        }
    }

    static func availablePorts(for target: Target, attempts: Int = 3) -> [Port] {
        // Capability reads are substantially less reliable than VCP reads on
        // some monitors. Never turn one transient failure into an empty,
        // permanently cached input list.
        for attempt in 0..<max(1, attempts) {
            var buffer = [CChar](repeating: 0, count: 4096)
            let count = target.id.withCString { targetID in
                buffer.withUnsafeMutableBufferPointer {
                    port_switch_ddc_capabilities_for(targetID, $0.baseAddress, UInt32($0.count))
                }
            }
            if count > 0 {
                let ports = parsePorts(String(cString: buffer))
                if !ports.isEmpty { return ports }
            }
            if attempt + 1 < max(1, attempts) { usleep(100_000) }
        }
        return []
    }

    static func port(_ value: UInt16) -> Port {
        Port(value: value, name: standardPortNames[value] ?? String(format: "Input 0x%02X", value))
    }

    static func connectionLabel(for target: Target, input: UInt16) -> String? {
        guard standardPortNames[input] == nil, let display = target.displayID,
              CGDisplaySerialNumber(display) != 0,
              let matching = IOServiceMatching("IOPortTransportStateDisplayPort") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var labels = Set<String>()
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            let edidKey = "EDID" as CFString
            guard let edid = IORegistryEntryCreateCFProperty(service, edidKey, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data, edid.count >= 16 else { continue }
            let bytes = Array(edid.prefix(16))
            let vendor = UInt32(bytes[8]) << 8 | UInt32(bytes[9])
            let model = UInt32(bytes[11]) << 8 | UInt32(bytes[10])
            let serial = bytes[12..<16].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
            guard vendor == target.vendor, model == target.model, serial == CGDisplaySerialNumber(display),
                  let label = IORegistryEntryCreateCFProperty(service, "ParentBuiltInPortTypeDescription" as CFString,
                                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                  label == "USB-C" else { continue }
            labels.insert(label)
        }
        return labels.count == 1 ? labels.first : nil
    }

    // Retained for older smoke probes. In the app all operations use a Target.
    static func current() throws -> UInt16 { try current(for: soleTarget()) }
    static func set(_ value: UInt16) throws { try set(value, for: soleTarget()) }

    private static func soleTarget() throws -> Target {
        let targets = try displays()
        guard targets.count == 1, let target = targets.first else {
            throw Error.unavailable("Select a monitor before changing its input.")
        }
        return target
    }

    private static func withResponse(
        _ operation: (UnsafeMutablePointer<CChar>?, UInt32) -> Int32
    ) throws {
        var message = [CChar](repeating: 0, count: 256)
        let status = message.withUnsafeMutableBufferPointer {
            operation($0.baseAddress, UInt32($0.count))
        }
        guard status == 0 else {
            let detail = String(cString: message)
            throw Error.unavailable(detail.isEmpty ? "The monitor did not accept the DDC request." : detail)
        }
    }

    static func parsePorts(_ capabilities: String) -> [Port] {
        guard let start = capabilities.range(of: "vcp(", options: .caseInsensitive) else { return [] }
        var depth = 1
        var end = start.upperBound
        while end < capabilities.endIndex {
            let character = capabilities[end]
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth == 0 { break }
            end = capabilities.index(after: end)
        }

        guard depth == 0 else { return [] }
        let section = String(capabilities[start.upperBound..<end])
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:^|[\\s)])60\\s*\\(([^()]*)\\)"),
              let match = regex.firstMatch(in: section, range: NSRange(section.startIndex..., in: section)),
              let valueRange = Range(match.range(at: 1), in: section) else { return [] }

        var seen = Set<UInt16>()
        return section[valueRange].split(whereSeparator: \.isWhitespace).compactMap { field in
            guard let value = UInt16(field, radix: 16),
                  seen.insert(value).inserted else { return nil }
            return port(value)
        }
    }

    private static let standardPortNames: [UInt16: String] = [
        0x01: "VGA 1", 0x02: "VGA 2", 0x03: "DVI 1", 0x04: "DVI 2",
        0x05: "Composite 1", 0x06: "Composite 2", 0x07: "S-Video 1", 0x08: "S-Video 2",
        0x09: "Tuner 1", 0x0a: "Tuner 2", 0x0b: "Tuner 3",
        0x0c: "Component 1", 0x0d: "Component 2", 0x0e: "Component 3",
        0x0f: "DisplayPort 1", 0x10: "DisplayPort 2",
        0x11: "HDMI 1", 0x12: "HDMI 2"
    ]
}
