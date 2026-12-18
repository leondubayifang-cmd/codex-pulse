import Foundation

public enum DesktopAppearance: String, Sendable {
    case dark, light, system

    public static func parse(_ config: String) -> Self {
        var desktop = false
        var multiline: String?
        for row in config.split(whereSeparator: \.isNewline) {
            let line = code(in: row, multiline: &multiline).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let name = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                desktop = line.hasSuffix("]") && ["desktop", "'desktop'", "\"desktop\""].contains(name)
            } else if desktop, let equals = line.firstIndex(of: "=") {
                let key = line[..<equals].trimmingCharacters(in: .whitespaces)
                guard ["appearanceTheme", "'appearanceTheme'", "\"appearanceTheme\""].contains(key) else { continue }
                let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                guard value.count >= 2, let quote = value.first, quote == "'" || quote == "\"",
                      value.last == quote else { return .system }
                return Self(rawValue: String(value.dropFirst().dropLast())) ?? .system
            }
        }
        return .system
    }

    /// Remove comments and multiline-string bodies. An unrelated prompt may
    /// contain text that looks exactly like a desktop configuration section.
    private static func code(in row: Substring, multiline: inout String?) -> String {
        var result = ""
        var quoted: Character?
        var cursor = row.startIndex
        while cursor < row.endIndex {
            let character = row[cursor]
            let rest = row[cursor...]
            row.formIndex(after: &cursor)
            if let delimiter = multiline {
                if rest.hasPrefix(delimiter) {
                    cursor = rest.index(rest.startIndex, offsetBy: 3)
                    multiline = nil
                } else if character == "\\" && delimiter == "\"\"\"" && cursor < row.endIndex {
                    row.formIndex(after: &cursor)
                }
            } else if let quote = quoted {
                result.append(character)
                if character == quote { quoted = nil }
                else if quote == "\"" && character == "\\" && cursor < row.endIndex {
                    result.append(row[cursor])
                    row.formIndex(after: &cursor)
                }
            } else if character == "#" {
                break
            } else if character == "'" || character == "\"" {
                let delimiter = String(repeating: String(character), count: 3)
                if rest.hasPrefix(delimiter) {
                    multiline = delimiter
                    result.append("~")
                    cursor = rest.index(rest.startIndex, offsetBy: 3)
                } else {
                    quoted = character
                    result.append(character)
                }
            } else { result.append(character) }
        }
        return result
    }
}

/// The menu can follow the desktop or override it without editing the desktop configuration.
public enum PulseAppearance: String, CaseIterable, Sendable {
    case desktop, light, dark

    public init(choice: String?) {
        self = choice.flatMap(Self.init(rawValue:)) ?? .desktop
    }

    public func resolved(desktop: DesktopAppearance) -> DesktopAppearance {
        switch self {
        case .desktop: desktop
        case .light: .light
        case .dark: .dark
        }
    }

    public var displayTitle: String {
        switch self {
        case .desktop: pulseText("跟随桌面端", "Follow Desktop")
        case .light: pulseText("浅色", "Light")
        case .dark: pulseText("深色", "Dark")
        }
    }
}

public actor DesktopAppearanceReader {
    private let config: URL
    private var lastCheck = Date.distantPast
    private var signature: Signature?
    private var cached: DesktopAppearance = .system

    private struct Signature: Equatable {
        let modified: Date?
        let size: UInt64?
        let inode: UInt64?
    }

    public init(home: URL) { config = home.appendingPathComponent("config.toml") }

    public func current(at now: Date) -> DesktopAppearance {
        guard now < lastCheck || now.timeIntervalSince(lastCheck) >= 2 else { return cached }
        lastCheck = now
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: config.path) else {
            signature = nil
            cached = .system
            return cached
        }
        let next = Signature(modified: attributes[.modificationDate] as? Date,
                             size: (attributes[.size] as? NSNumber)?.uint64Value,
                             inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        if signature != next {
            guard let text = try? String(contentsOf: config, encoding: .utf8) else {
                signature = nil
                cached = .system
                return cached
            }
            cached = DesktopAppearance.parse(text)
            signature = next
        }
        return cached
    }
}
