import Foundation
import CoreFoundation

public struct PulseTotal: Decodable, Sendable {
    public let total, cached, unpriced: Int
    public let inputUSD, cachedUSD, outputUSD: Double

    public func tokens(net: Bool) -> Int {
        total - (net ? cached : 0)
    }

    public static func compact(_ tokens: Int) -> String {
        var n = Double(tokens)
        var unit = 0
        let units = ["", "K", "M", "B", "T"]
        while n >= 1000 && unit < units.count - 1 { n /= 1000; unit += 1 }
        let digits = n < 10 ? 2 : n < 100 ? 1 : 0
        let style = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...digits))
        return n.formatted(style) + units[unit]
    }

    public func cost(net: Bool) -> String {
        let value = inputUSD + outputUSD + (net ? 0 : cachedUSD)
        guard total > 0, unpriced == 0 || (unpriced < total && value > 0) else { return "—" }
        let price = value > 0 && value < 0.01 ? "<$0.01" : String(format: "$%.2f", value)
        return price + (unpriced > 0 ? "+" : "")
    }
}

public struct PulseSummary: Decodable, Sendable {
    public let today, month: PulseTotal
    public let net, partial: Bool
}

public enum StatsBridge {
    // Never forward a process ID, path, URL or lifecycle command from the web view.
    public static func command(_ message: [String: Any]) -> Data? {
        guard let type = message["type"] as? String else { return nil }
        switch type {
        case "ready", "manual", "install", "check":
            guard message.count == 1 else { return nil }
        case "mode", "auto":
            guard message.count == 2, let flag = message[type == "auto" ? "enabled" : "net"] as? NSNumber,
                  CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
        case "assign":
            guard message.count == 3, let ids = message["ids"] as? [String], (1...500).contains(ids.count),
                  let project = message["project"] as? String, project.unicodeScalars.count <= 80,
                  project.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let bad = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            guard ids.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 256 && $0.rangeOfCharacter(from: bad) == nil }) else { return nil }
        default: return nil
        }
        guard let data = try? JSONSerialization.data(withJSONObject: message), data.count <= 256 * 1024 else { return nil }
        return data
    }
}
