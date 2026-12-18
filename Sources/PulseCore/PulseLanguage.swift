import Foundation

public enum PulseLanguage: String, Codable, Sendable {
    case chinese = "zh"
    case english = "en"

    public static func resolve(choice: String?, preferred: [String]) -> Self {
        if let choice, let language = Self(rawValue: choice) { return language }
        return preferred.first?.lowercased().hasPrefix("zh") == true ? .chinese : .english
    }

    public static var current: Self {
        resolve(choice: UserDefaults.standard.string(forKey: "pulseLanguage"), preferred: Locale.preferredLanguages)
    }

    public func text(_ chinese: String, _ english: String) -> String {
        self == .chinese ? chinese : english
    }
}

public func pulseText(_ chinese: String, _ english: String) -> String {
    PulseLanguage.current.text(chinese, english)
}
