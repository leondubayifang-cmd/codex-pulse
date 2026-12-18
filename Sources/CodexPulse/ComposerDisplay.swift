import Foundation
import PulseCore

/// The private pipe and the existing loopback connection have the same narrow
/// set of display operations. Every operation checks the *current* document.
enum ComposerDisplay {
    static let probe = "({title:document.title, focused:document.hasFocus(), hidden:document.hidden})"
    static let remove = "(()=>{document[Symbol.for('codex-pulse.composer.v2')]?.disposePulse?.();for(const node of document.querySelectorAll('[data-codex-pulse]')){node.disposePulse?.();node.remove()}return true})()"

    static func paint(_ metrics: InlineMetrics, script: String) throws -> String {
        let bytes = try JSONEncoder().encode(metrics)
        return "(\(script)\n)(\(String(decoding: bytes, as: UTF8.self)))"
    }

    static func parameters(_ expression: String) -> [String: Any] {
        let checked = "((document)=>{if(document){return \(expression)}})(\(ComposerPage.documentExpression))"
        return ["expression": checked, "returnByValue": true, "silent": true]
    }

    static func issue(_ value: Any?) -> ComposerIssue? {
        switch value as? String {
        case "visible": nil
        case "noSpace": .noSpace
        case "editing": .editing
        case "noToolbar": .noToolbar
        default: .unavailable
        }
    }
}
