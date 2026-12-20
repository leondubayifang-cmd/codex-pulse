import AppKit
import PulseCore
import WebKit

// An accessory app has no standard Edit menu to handle key equivalents.
private final class DashboardWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers
            if key == "w" { performClose(nil); return true }
            let actions = ["a": "selectAll:", "c": "copy:", "x": "cut:", "v": "paste:", "z": "undo:"]
            if let key, let action = actions[key], NSApp.sendAction(NSSelectorFromString(action), to: nil, from: self) {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct StatsMessage: Decodable {
    let type: String
    let status, version: String?
}

@MainActor
final class StatisticsController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private var process: Process?
    private var input: FileHandle?
    private let writer = DispatchQueue(label: "local.codexpulse.statistics")
    private var window: NSWindow?
    private var web: WKWebView?
    private var ready = false
    private var page = "overview"
    private var appearance: NSAppearance?
    private var lastDark: Bool?
    private var lastLanguage: PulseLanguage?
    private var confirmed = false
    private(set) var summary: PulseSummary?
    private(set) var available: String?
    private(set) var unavailable = false
    var onChange: () -> Void = {}
    var canInstall: () -> Bool = { false }

    func start() {
        guard process == nil else { return }
        let helper = Process(), pipe = Pipe(), output = Pipe()
        helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PulseStats")
        helper.standardInput = pipe
        helper.standardOutput = output
        helper.standardError = FileHandle.nullDevice
        let handle = pipe.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try helper.run() } catch {
            unavailable = true
            onChange()
            return
        }
        process = helper
        input = handle
        unavailable = false
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                var offset = chunk.startIndex
                for end in chunk.indices where chunk[end] == 10 {
                    buffer.append(chunk[offset..<end])
                    let line = buffer
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.process === helper else { return }
                        self.receive(line)
                    }
                    buffer = Data()
                    offset = end + 1
                }
                buffer.append(chunk[offset...])
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === helper else { return }
                self.stop()
                self.unavailable = true
                self.available = nil
                self.summary = nil
                self.reportError()
                self.onChange()
            }
        }
    }

    func stop() {
        process = nil
        confirmed = false
        if let input {
            self.input = nil
            writer.async { try? input.close() }
        }
    }

    private func send(_ data: Data) {
        guard let input else { reportError(); return }
        writer.async { try? input.write(contentsOf: data + Data([10])) }
    }

    private func send(_ fields: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: fields) { send(data) }
    }

    private func reportError() {
        forward(Data(#"{"type":"statsError","message":"index"}"#.utf8))
    }

    private func receive(_ data: Data) {
        guard let message = try? JSONDecoder().decode(StatsMessage.self, from: data) else { return }
        switch message.type {
        case "summary":
            guard let value = try? JSONDecoder().decode(PulseSummary.self, from: data) else { return }
            summary = value
            onChange()
        case "update":
            available = message.status == "available" ? message.version : nil
            if message.status != "installing" && message.status != "downloading" { confirmed = false }
            onChange()
            forward(data)
        case "data", "statsError":
            forward(data)
        case "quitForUpdate":
            guard confirmed, canInstall() else { return }
            NSApp.terminate(nil)
        default: break
        }
    }

    private func forward(_ data: Data) {
        guard ready, let web else { return }
        // Transfer untrusted labels as arguments, never as JavaScript source.
        web.callAsyncJavaScript("window.pulseReceive(JSON.parse(payload))",
            arguments: ["payload": String(decoding: data, as: UTF8.self)],
            in: nil, in: .page, completionHandler: nil)
    }

    func apply(_ value: NSAppearance?) {
        appearance = value
        if window?.appearance != value { window?.appearance = value }
        configure()
    }

    private func configure(navigate: Bool = false) {
        guard ready, let window else { return }
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let language = PulseLanguage.current
        guard navigate || lastDark != dark || lastLanguage != language else { return }
        lastDark = dark
        lastLanguage = language
        window.title = pulseText("Codex Pulse · 用量统计", "Codex Pulse · Usage")
        var msg: [String: Any] = ["type":"host", "dark":dark, "language":language.rawValue,
            "version":Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""]
        if navigate { msg["page"] = page }
        if let data = try? JSONSerialization.data(withJSONObject: msg) { forward(data) }
    }

    func open(settings: Bool = false, check: Bool = false) {
        page = settings ? "settings" : "overview"
        if process == nil { start() }
        if window == nil { createWindow() }
        guard let window else {
            let alert = NSAlert()
            alert.messageText = pulseText("无法打开统计窗口，请重新安装完整应用。", "Missing dashboard. Reinstall the full application.")
            alert.runModal()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if ready {
            configure(navigate: true)
            send(["type":"show"])
        }
        if check { send(["type":"check"]) }
    }

    private func createWindow() {
        guard let url = Bundle.main.url(forResource: "Dashboard", withExtension: "html"),
              let document = try? String(contentsOf: url, encoding: .utf8) else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "pulse")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        let panel = DashboardWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        panel.appearance = appearance
        panel.title = "Codex Pulse"
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 800, height: 560)
        panel.contentView = view
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("PulseUsageWindow")
        window = panel
        web = view
        view.loadHTMLString(document, baseURL: nil)
    }

    func windowWillClose(_ notification: Notification) {
        if ready { send(["type":"hide"]) }
        ready = false
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "pulse")
        web?.navigationDelegate = nil
        web = nil
        window = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let local = webView === web && navigationAction.targetFrame?.isMainFrame == true
            && navigationAction.request.url?.absoluteString == "about:blank"
        decisionHandler(local ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === web else { return }
        let settings = page == "settings"
        window?.close()
        open(settings: settings)
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, message.frameInfo.isMainFrame, message.name == "pulse",
              let body = message.body as? [String: Any], let type = body["type"] as? String,
              let command = StatsBridge.command(body) else { return }
        if !ready {
            guard type == "ready" else { return }
            ready = true
            configure(navigate: true)
            send(["type":"show"])
            return
        }
        switch type {
        case "ready": break
        case "manual": manualDownload()
        case "install": confirmInstallation()
        default: send(command)
        }
    }

    private func manualDownload() {
        if let url = URL(string: "https://github.com/leondubayifang-cmd/codex-pulse/releases/latest") {
            NSWorkspace.shared.open(url)
        }
    }

    private func confirmInstallation() {
        guard !confirmed, let available, let window else { return }
        let alert = NSAlert()
        if !canInstall() {
            alert.messageText = pulseText("请稍后更新", "Update later")
            alert.informativeText = pulseText("请等专用连接结束后再更新，以免打断当前会话。",
                "Wait until the private session ends to avoid interrupting it.")
            alert.beginSheetModal(for: window)
            return
        }
        alert.messageText = pulseText("安装 Codex Pulse \(available)？", "Install Codex Pulse \(available)?")
        alert.informativeText = pulseText("将从 GitHub 下载并校验更新，完成后仅重启 Codex Pulse。",
            "The update will be downloaded from GitHub and verified. Only Codex Pulse will restart.")
        alert.addButton(withTitle: pulseText("下载并安装", "Download and install"))
        alert.addButton(withTitle: pulseText("取消", "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, self.available == available, self.canInstall() else { return }
            self.confirmed = true
            self.send(["type":"install", "pid":ProcessInfo.processInfo.processIdentifier, "path":Bundle.main.bundlePath])
        }
    }
}
