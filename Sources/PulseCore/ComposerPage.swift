import Foundation

/// Only the first-party desktop main page is eligible for inline readings.
public enum ComposerPage {
    private static let direct = "app://-/index.html"
    private static let shell = #"^codex-frame://prod/desktop-frame/public/installed/[a-f0-9]{64}/shell\.html$"#

    public static func validID(type: String, url: String, id: String) -> String? {
        guard type == "page", (1...200).contains(id.utf8.count),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let components = URLComponents(string: url, encodingInvalidCharacters: false) else { return nil }

        let base = String(url.prefix(while: { $0 != "?" && $0 != "#" }))
        let query = components.queryItems ?? []
        if base != direct {
            let flags = query.filter { $0.name == "desktopFrame" }
            guard base.range(of: shell, options: .regularExpression) != nil,
                  flags.count == 1, flags.first?.value == "1" else { return nil }
        }
        // The desktop shell puts the route in the fragment rather than the query.
        let fragment = components.percentEncodedFragment ?? ""
        let hash = URLComponents(string: "?" + fragment, encodingInvalidCharacters: false)?.queryItems ?? []
        if isOverlay(components.fragment) { return nil }
        for item in query + hash {
            if item.name == "detached" || (item.name == "initialRoute" && isOverlay(item.value)) { return nil }
        }
        return id
    }

    /// macOS may report an occluded desktop as hidden. Keep a sole main
    /// window ready, but never guess which of several hidden windows to use.
    public static func window(_ value: Any?, pageCount: Int) -> (title: String, focused: Bool)? {
        guard pageCount > 0, let page = value as? [String: Any],
              let hidden = page["hidden"] as? Bool, !hidden || pageCount == 1,
              let focused = page["focused"] as? Bool, let title = page["title"] as? String else { return nil }
        return (title.utf8.count <= 4096 ? title : "", focused && !hidden)
    }

    private static func isOverlay(_ route: String?) -> Bool {
        route?.split(whereSeparator: { "/?#".contains($0) }).first == "avatar-overlay"
    }

    /// Recheck the live location before each read or paint. When the production
    /// shell is active, its direct, same-revision iframe owns the composer.
    /// contentDocument naturally fails closed for inaccessible documents.
    public static let documentExpression = #"""
    (()=>{
      if (window.top !== window) return;
      const base = loc => loc.href.split(/[?#]/, 1)[0];
      const main = loc => {
        const hash = loc.hash.slice(1);
        const overlay = value => value.split(/[/#?]/).filter(Boolean)[0] === 'avatar-overlay';
        return !overlay(decodeURIComponent(hash)) && [loc.search, hash].every(q => {
          const params = new URLSearchParams(q);
          return !params.has('detached') && !params.getAll('initialRoute').some(overlay);
        });
      };
      if (!main(location)) return;
      if (base(location) === '\#(direct)' && location.origin === 'app://-') return document;
      const flags = new URLSearchParams(location.search).getAll('desktopFrame');
      if (location.origin !== 'codex-frame://prod' || !new RegExp(String.raw`\#(shell)`).test(base(location)) ||
          flags.length !== 1 || flags[0] !== '1') return;
      const child = document.querySelector('iframe')?.contentDocument;
      if (child?.location?.origin === location.origin &&
          base(child.location) === new URL('index.html', location.href).href &&
          main(child.location)) return child;
    })()
    """#
}
