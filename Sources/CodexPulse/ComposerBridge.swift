import Foundation
import PulseCore

/// A single serialized exchange at a time. Local menu readings run separately.
actor ComposerBridge {
    private var pipe: ComposerPipe?
    private let script: String?
    private var sessions: [String: String] = [:]
    private var selected: String?
    private static let remove = "(document.querySelector('[data-codex-pulse]')?.disposePulse?.(), true)"

    init(scriptURL: URL? = Bundle.main.url(forResource: "Composer", withExtension: "js"),
         pipe: sending ComposerPipe? = nil) {
        self.pipe = pipe
        script = scriptURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    func connect(output: Int32, input: Int32) {
        disconnect()
        pipe = ComposerPipe(output: output, input: input)
    }

    func prepare(enabled: Bool) -> Result<String, ComposerIssue> {
        guard enabled else {
            if !sessions.isEmpty { disconnect() }
            return .failure(.disabled)
        }
        guard script != nil else { return .failure(.missingScript) }
        guard let pipe else { return .failure(.closed) }
        guard !pipe.ended else { return .failure(.unavailable) }
        pipe.begin()
        do {
            guard let targets = try pipe.call(.pages)["targetInfos"] as? [[String: Any]] else {
                return .failure(.noPage)
            }
            let ids = targets.compactMap { target -> String? in
                guard let type = target["type"] as? String, let url = target["url"] as? String,
                      let id = target["targetId"] as? String else { return nil }
                return ComposerPage.validID(type: type, url: url, id: id)
            }
            for id in Array(sessions.keys) where !ids.contains(id) { detach(id) }
            var choice: (id: String, title: String)?
            for id in ids {
                if sessions[id] == nil {
                    sessions[id] = try pipe.call(.attach, ["targetId": id, "flatten": true])["sessionId"] as? String
                }
                guard let page = evaluate("({title:document.title, focused:document.hasFocus(), hidden:document.hidden})",
                                          at: id) as? [String: Any],
                      let title = page["title"] as? String else { detach(id); continue }
                if page["hidden"] as? Bool == true { continue }
                let focused = page["focused"] as? Bool == true
                if focused || selected == id || choice == nil { choice = (id, title) }
                if focused { break }
            }
            if let selected, selected != choice?.id { clear(selected) }
            selected = choice?.id
            guard let choice else { return .failure(.noPage) }
            return .success(choice.title)
        } catch {
            return .failure(.unavailable)
        }
    }

    @discardableResult
    func render(_ metrics: InlineMetrics?) -> ComposerIssue? {
        guard let selected, let script, let pipe else { return .unavailable }
        pipe.begin()
        guard let metrics, let bytes = try? JSONEncoder().encode(metrics) else {
            clear(selected)
            return nil
        }
        let call = "(\(script)\n)(\(String(decoding: bytes, as: UTF8.self)))"
        switch evaluate(call, at: selected) as? String {
        case "visible": return nil
        case "noSpace": return .noSpace
        case "editing": return .editing
        case "noToolbar": return .noToolbar
        default: return .unavailable
        }
    }

    private func clear(_ id: String) { _ = evaluate(Self.remove, at: id) }

    private func detach(_ id: String) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        _ = try? pipe?.call(.detach, ["sessionId": session])
    }

    func disconnect() {
        pipe?.begin()
        if let selected { clear(selected) }
        for id in Array(sessions.keys) { detach(id) }
        selected = nil
    }

    func hostExited() {
        sessions.removeAll()
        selected = nil
        pipe = nil
    }

    private func evaluate(_ expression: String, at id: String) -> Any? {
        guard let session = sessions[id], let pipe else { return nil }
        // The target may have navigated between discovery and the paint.
        let allowed = """
        location.origin==='app://-' && location.pathname==='/index.html' &&
        !new URLSearchParams(location.search).getAll('initialRoute').some(r=>r.split(/[/#?]/).filter(Boolean)[0]==='avatar-overlay')
        """
        let params: [String: Any] = ["expression": "(()=>{if(\(allowed)){return \(expression)}})()",
                                     "returnByValue": true, "silent": true]
        let reply = try? pipe.call(.display, params, session: session)
        return (reply?["result"] as? [String: Any])?["value"]
    }
}
