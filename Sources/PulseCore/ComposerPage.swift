import Foundation

/// Only the first-party desktop main page is eligible for inline readings.
public enum ComposerPage {
    public static func validID(type: String, url: String, id: String) -> String? {
        guard type == "page", (1...200).contains(id.utf8.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              url.prefix(while: { $0 != "?" && $0 != "#" }) == "app://-/index.html",
              let components = URLComponents(string: url, encodingInvalidCharacters: false) else { return nil }
        for item in components.queryItems ?? [] where item.name == "initialRoute" {
            let route = item.value ?? ""
            if route.split(whereSeparator: { "/?#".contains($0) }).first == "avatar-overlay" { return nil }
        }
        return id
    }
}
