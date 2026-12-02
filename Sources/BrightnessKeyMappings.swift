import Foundation

/// Uses the same per-keyboard UserKeyMapping property as Apple's hidutil.
final class BrightnessKeyMappings {
    private static let selector = #"{"PrimaryUsagePage":1,"PrimaryUsage":6,"Built-In":true}"#
    private static let sourceKey = "HIDKeyboardModifierMappingSrc"
    private static let destinationKey = "HIDKeyboardModifierMappingDst"
    private static let recoveryKey = "brightnessKeys.ownedMappings"

    private struct Mapping: Codable, Hashable {
        let source: UInt64
        let destination: UInt64
    }

    private struct Ownership: Codable {
        let keyboard: String
        let mappings: Set<Mapping>
    }

    private var owned: Ownership? {
        didSet {
            let data = owned.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: Self.recoveryKey)
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.recoveryKey) {
            owned = try? JSONDecoder().decode(Ownership.self, from: data)
            stop()
        }
    }

    func start(downUsage: UInt64, upUsage: UInt64) -> Bool {
        stop()
        guard owned == nil, let current = read() else { return false }

        // Apple top-case brightness usages and their USB Consumer equivalents.
        let sources: [(UInt64, UInt64)] = [
            (0xFF00000005, downUsage), (0xFF00000004, upUsage),
            (0xC00000070, downUsage), (0xC0000006F, upUsage)
        ]
        let desired = Set(sources.map { Mapping(source: $0.0, destination: $0.1) })
        let additions = desired.subtracting(current.mappings)
        guard current.mappings.allSatisfy({ existing in
            !additions.contains { $0.source == existing.source }
        }) else { return false }
        if additions.isEmpty { return true }
        owned = Ownership(keyboard: current.keyboard, mappings: additions)
        let merged = current.mappings.union(additions)
        if write(merged), let verified = read(), verified.keyboard == current.keyboard,
           verified.mappings == merged { return true }
        stop()
        return false
    }

    func stop() {
        guard let owned, let current = read() else { return }
        if current.keyboard != owned.keyboard {
            self.owned = nil
            return
        }
        let remaining = current.mappings.subtracting(owned.mappings)
        if remaining == current.mappings || (write(remaining) && read()?.mappings == remaining) {
            self.owned = nil
        }
    }

    private func read() -> Ownership? {
        guard let output = run(["--get", "UserKeyMapping"]) else { return nil }
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.count >= 2 else { return nil }
        let rows = lines.dropFirst().joined(separator: "\n")
        let parts = rows.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, UInt64(parts[0], radix: 16) != nil,
              let range = parts[1].range(of: "UserKeyMapping"),
              parts[1][..<range.lowerBound].allSatisfy(\.isWhitespace) else { return nil }
        let value = parts[1][range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let keyboard = String(parts[0])
        if value == "(null)" { return Ownership(keyboard: keyboard, mappings: []) }
        guard let decoded = try? PropertyListSerialization.propertyList(from: Data(value.utf8),
                                                                        options: [], format: nil),
              let entries = decoded as? [[String: String]] else { return nil }
        var mappings = Set<Mapping>()
        for entry in entries {
            guard entry.count == 2, let source = entry[Self.sourceKey].flatMap({ UInt64($0) }),
                  let destination = entry[Self.destinationKey].flatMap({ UInt64($0) }) else { return nil }
            mappings.insert(Mapping(source: source, destination: destination))
        }
        guard mappings.count == entries.count else { return nil }
        return Ownership(keyboard: keyboard, mappings: mappings)
    }

    private func write(_ mappings: Set<Mapping>) -> Bool {
        let entries = mappings.sorted { $0.source < $1.source }.map {
            [Self.sourceKey: $0.source, Self.destinationKey: $0.destination]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": entries]),
              let property = String(data: data, encoding: .utf8) else { return false }
        return run(["--set", property]) != nil
    }

    private func run(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--matching", Self.selector] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
