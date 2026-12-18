import AppKit
import PulseCore
import SwiftUI
import ServiceManagement

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let preferences = UserDefaults.standard
    private let appearanceReader: DesktopAppearanceReader
    private var appliedAppearance: DesktopAppearance?
    private let store: SessionStore
    private let composer = ComposerBridge()
    private let details = NSPopover()
    private var detailsHost: NSHostingController<UsageDetails>?
    private var status: NSStatusItem?
    private var timer: Timer?
    private var reading: SessionReading?
    private var performance = PerformanceReport.pending
    private var historyTask: Task<Void, Never>?
    private var lastHistoryRefresh = Date.distantPast
    private var stabilizer = SpeedStabilizer()
    private var speedGrade = PulseGrade.neutral
    private var poll: Task<Void, Never>?
    private var isTerminating = false
    private var connectionIssue: ComposerIssue?
    private var retryRequested = false
    private var recovery: Process?

    private var connectionNote: String? {
        guard !hidden else { return nil }
        if recovery != nil { return pulseText("等待 Dream Skin 确认", "Waiting for Dream Skin") }
        return connectionIssue?.message
    }

    private var canRecover: Bool {
        !hidden && recovery == nil && connectionIssue?.needsSkin == true
    }

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        store = SessionStore(home: home)
        appearanceReader = DesktopAppearanceReader(home: home)
        super.init()
        // Preserve explicit previous settings. A clean installation starts in menu-only mode.
        preferences.register(defaults: ["barHidden": true])
    }

    private var lockedID: String? { preferences.string(forKey: "lockedSession") }
    private var totalMode: Bool { preferences.bool(forKey: "totalMode") }
    private var hidden: Bool { preferences.bool(forKey: "barHidden") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status = item
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Codex Pulse")
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = statusTip
            button.target = self
            button.action = #selector(openStatusItem)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        tick()
        let refresh = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        refresh.tolerance = 0.12
        RunLoop.main.add(refresh, forMode: .common)
        timer = refresh
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        timer?.invalidate()
        historyTask?.cancel()
        Task {
            await poll?.value
            await composer.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var statusTip: String {
        pulseText("Codex Pulse · 点击查看用量，右键打开选项", "Codex Pulse · Click for usage, right-click for options")
    }

    @objc private func tick() {
        guard poll == nil, !isTerminating else { return }
        poll = Task {
            defer { poll = nil }
            let enabled = !hidden
            let hosts = enabled ? NSWorkspace.shared.runningApplications.compactMap { app -> ComposerHost? in
                guard app.bundleIdentifier == "com.openai.codex" || app.bundleIdentifier == "com.openai.codex.beta"
                else { return nil }
                let version = app.bundleURL.flatMap { Bundle(url: $0) }?.object(forInfoDictionaryKey:
                    "CFBundleShortVersionString") as? String
                return ComposerHost(pid: app.processIdentifier, version: version)
            } : []
            let retry = retryRequested
            retryRequested = false
            let prepared = await composer.prepare(hosts: hosts, enabled: enabled, retry: retry)
            guard enabled == !hidden, !isTerminating else { return }
            let title = try? prepared.get()
            let chosen = lockedID
            let now = Date()
            applyAppearance(await appearanceReader.current(at: now))
            let result = await store.poll(lockedID: chosen, now: now, windowTitle: title)
            guard chosen == lockedID, !isTerminating else { return }
            let resize = reading?.quotas.count != result.quotas.count ||
                (reading?.snapshot.turnTotal == nil) != (result.snapshot.turnTotal == nil) ||
                reading?.selectionSource != result.selectionSource
            if reading?.selected?.id != result.selected?.id { clearPerformance() }
            reading = result
            refreshPerformance(now: now)
            speedGrade = stabilizer.update(snapshot: result.snapshot, sessionID: result.selected?.id,
                                           thresholds: performance.daily.thresholds)
            let hadNotice = connectionNote != nil
            switch prepared {
            case .failure(let reason):
                connectionIssue = enabled ? reason : nil
            case .success:
                let metrics = InlineMetrics(snapshot: result.snapshot, totalMode: totalMode,
                                            hasSession: result.selected != nil, failed: result.errorMessage != nil,
                                            locked: chosen != nil, speedGrade: speedGrade, language: .current)
                connectionIssue = await composer.render(hidden ? nil : metrics)
            }
            updateDetails(resize: resize || hadNotice != (connectionNote != nil))
        }
    }

    private func clearPerformance() {
        performance = .pending
        historyTask?.cancel()
        historyTask = nil
        lastHistoryRefresh = .distantPast
        stabilizer = SpeedStabilizer()
        speedGrade = .neutral
    }

    private func refreshPerformance(now: Date) {
        guard let id = reading?.selected?.id, historyTask == nil,
              !performance.ready || now < lastHistoryRefresh || now.timeIntervalSince(lastHistoryRefresh) >= 4
        else { return }
        lastHistoryRefresh = now
        historyTask = Task(priority: .utility) { [weak self, store] in
            let report = await store.performanceReport(for: id, now: now)
            guard let self, !Task.isCancelled, reading?.selected?.id == id else { return }
            historyTask = nil
            if report.model != performance.model || report.effort != performance.effort ||
                report.daily.thresholds != performance.daily.thresholds {
                stabilizer = SpeedStabilizer()
            }
            performance = report
        }
    }

    private func applyAppearance(_ theme: DesktopAppearance) {
        guard theme != appliedAppearance else { return }
        appliedAppearance = theme
        let appearance: NSAppearance? = switch theme {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
        details.appearance = appearance
    }

    private func updateDetails(resize: Bool = false) {
        guard details.isShown, let detailsHost else { return }
        detailsHost.rootView = detailView()
        if resize {
            detailsHost.view.layoutSubtreeIfNeeded()
            details.contentSize = detailsHost.view.fittingSize
        }
    }

    private func detailView() -> UsageDetails {
        let selectedID = reading?.selected?.id
        let isLocked = lockedID != nil
        return UsageDetails(snapshot: reading?.snapshot ?? MeterSnapshot(),
                     sessionTitle: reading?.selected?.title ?? reading?.errorMessage ?? pulseText("等待本地 Codex 会话", "Waiting for a local Codex session"),
                     source: reading?.selectionSource ?? .none, locked: isLocked,
                     canPin: isLocked || selectedID != nil, isRecoveringTurn: reading?.isRecoveringTurn ?? false,
                     quotas: reading?.quotas ?? [], totalMode: totalMode,
                     performance: performance, speedGrade: speedGrade,
                     onSpeedChange: { [weak self] in self?.setSpeed(total: $0) },
                     onTogglePin: { [weak self] in self?.follow(isLocked ? nil : selectedID) },
                     onOptions: { [weak self] in self?.showOptions() },
                     connectionNotice: connectionNote,
                     onReconnect: canRecover ? { [weak self] in self?.reconnect() } : nil)
    }

    @objc private func openStatusItem() {
        guard let button = status?.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            details.close()
            let menu = NSMenu(title: "Codex Pulse")
            populate(menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }
        if details.isShown { details.performClose(nil); return }
        let content = NSHostingController(rootView: detailView())
        detailsHost = content
        details.contentViewController = content
        details.contentSize = content.view.fittingSize
        details.behavior = .transient
        details.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        details.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func showOptions() {
        guard let view = detailsHost?.view else { return }
        let menu = NSMenu(title: pulseText("会话与显示选项", "Session and display"))
        populate(menu)
        let y = view.isFlipped ? CGFloat(43) : view.bounds.maxY - 43
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - 43, y: y), in: view)
        tick()
    }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Codex Pulse"))
        let name = reading?.selected?.title ?? (lockedID != nil ? pulseText("等待已锁定的会话", "Waiting for pinned session") : pulseText("等待本地 Codex 会话", "Waiting for a local Codex session"))
        let sessionLabel = menu.addItem(withTitle: String(name.prefix(42)), action: nil, keyEquivalent: "")
        sessionLabel.isEnabled = false
        sessionLabel.toolTip = name
        if let reading, reading.selected != nil {
            let method = reading.selectionSource.displayTitle
            sessionLabel.toolTip = method + " · " + name
            let info = menu.addItem(withTitle: method, action: nil, keyEquivalent: "")
            info.isEnabled = false
        }

        if let connectionNote {
            menu.addItem(withTitle: connectionNote, action: nil, keyEquivalent: "").isEnabled = false
        }
        if canRecover {
            add(pulseText("恢复连接…", "Reconnect…"), action: #selector(reconnect), to: menu)
        }
        add(pulseText("在输入栏显示用量", "Show usage in composer"), action: #selector(toggleBar), to: menu, checked: !hidden)
        let speeds = submenu(pulseText("速度指标", "Rate metric"), of: menu)
        add(pulseText("输出速度", "Output speed"), action: #selector(chooseSpeed(_:)), to: speeds, checked: !totalMode, value: "output")
        add(pulseText("总消耗速度（输入＋输出）", "Total rate (input + output)"), action: #selector(chooseSpeed(_:)), to: speeds, checked: totalMode, value: "total")

        let sessions = submenu(pulseText("跟踪会话", "Follow session"), of: menu)
        add(pulseText("自动跟随", "Automatic"), action: #selector(chooseSession(_:)), to: sessions, checked: lockedID == nil)
            .toolTip = pulseText("优先匹配当前窗口标题，无法识别时跟随最近活跃的本地会话", "Match the window title or follow the latest active local session")
        if let selected = reading?.selected {
            add(pulseText("锁定当前会话", "Pin current session"), action: #selector(chooseSession(_:)), to: sessions, value: selected.id)
        }
        let recent = reading?.sessions ?? []
        if !recent.isEmpty {
            sessions.addItem(.separator())
            sessions.addItem(.sectionHeader(title: pulseText("最近会话", "Recent sessions")))
            for candidate in recent.prefix(20) {
                let item = add(String(candidate.title.prefix(40)), action: #selector(chooseSession(_:)), to: sessions,
                               checked: lockedID == candidate.id, value: candidate.id)
                item.toolTip = candidate.title
            }
        }
        let language = submenu("语言 · Language", of: menu)
        let choice = preferences.string(forKey: "pulseLanguage")
        for (value, name) in [("auto", pulseText("跟随系统", "System default")), ("zh", "简体中文"), ("en", "English")] {
            add(name, action: #selector(changeLanguage(_:)), to: language, checked: (choice ?? "auto") == value, value: value)
        }
        addLoginControls(to: menu)
        if let message = reading?.errorMessage {
            let warning = menu.addItem(withTitle: message, action: nil, keyEquivalent: "")
            warning.isEnabled = false
        }
        menu.addItem(.separator())
        add(pulseText("退出 Codex Pulse", "Quit Codex Pulse"), action: #selector(quit), to: menu)
    }

    private func submenu(_ title: String, of parent: NSMenu) -> NSMenu {
        let entry = parent.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let result = NSMenu(title: title)
        result.autoenablesItems = false
        entry.submenu = result
        return result
    }

    @discardableResult
    private func add(_ title: String, action: Selector, to menu: NSMenu, checked: Bool = false, value: String? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        item.representedObject = value
        return item
    }

    private func addLoginControls(to menu: NSMenu) {
        let status = SMAppService.mainApp.status
        let item = add(pulseText("登录时自动启动", "Open at login"), action: #selector(toggleLogin), to: menu, checked: status == .enabled)
        if status == .requiresApproval {
            item.state = .mixed
            item.toolTip = pulseText("等待系统批准；点击可取消注册", "Awaiting system approval. Click to unregister.")
            add(pulseText("在系统设置中批准登录项…", "Approve in System Settings…"), action: #selector(openLoginSettings), to: menu)
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval: try service.unregister()
            default: try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = pulseText("登录项设置需要处理", "Check login item settings")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: pulseText("好", "OK"))
            alert.addButton(withTitle: pulseText("查看系统登录项", "View login items"))
            if alert.runModal() == .alertSecondButtonReturn { openLoginSettings() }
        }
    }

    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc private func toggleBar() {
        preferences.set(!hidden, forKey: "barHidden")
        connectionIssue = nil
        updateDetails(resize: true)
        tick()
    }

    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        preferences.set(PulseLanguage(rawValue: value)?.rawValue, forKey: "pulseLanguage")
        status?.button?.toolTip = statusTip
        updateDetails(resize: true)
        tick()
    }

    @objc private func reconnect() {
        guard canRecover else { return }
        details.close()
        let alert = NSAlert()
        let integrated = SkinRecovery.installedEntry() != nil
        alert.messageText = connectionIssue?.message ?? pulseText("恢复连接", "Reconnect")
        alert.informativeText = integrated
            ? pulseText("Dream Skin 将请求重新应用当前皮肤，可能需要重启 ChatGPT。请先保存草稿并等待任务结束。只有在 Dream Skin 中确认才会重启。也可以只重试现有连接。",
                        "Dream Skin will ask to reapply the current skin. Save drafts and finish active tasks first. A restart requires your confirmation in Dream Skin. You can also retry the existing connection.")
            : pulseText("请在 Dream Skin 菜单栏中选择「重新应用皮肤」。如果提示重启，请先保存草稿并等待任务结束。连接恢复后，Pulse 会自动接入。没有 Dream Skin 时仍可使用菜单栏。",
                        "Choose Reapply Skin from the Dream Skin menu. Save drafts and finish active tasks before confirming a restart. Pulse reconnects automatically. The menu works without Dream Skin.")
        alert.addButton(withTitle: pulseText("仅重试", "Retry only"))
        if integrated { alert.addButton(withTitle: pulseText("通过 Dream Skin 恢复…", "Use Dream Skin…")) }
        alert.addButton(withTitle: pulseText("取消", "Cancel")).keyEquivalent = "\u{1b}"
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            retryRequested = true
            tick()
        } else if integrated && response == .alertSecondButtonReturn && canRecover {
            requestSkinRepair()
        }
    }

    /// The user explicitly requested Dream Skin's interactive menu action.
    /// Never run a command from state.json or pass an unattended restart flag.
    private func requestSkinRepair() {
        guard let entry = SkinRecovery.installedEntry() else { return }
        let process = Process()
        process.executableURL = entry
        process.currentDirectoryURL = entry.deletingLastPathComponent()
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.recovery = nil
                self.retryRequested = true
                self.updateDetails(resize: true)
                self.tick()
            }
        }
        do {
            try process.run()
            recovery = process
        } catch {
            NSAlert(error: error).runModal()
        }
    }
    @objc private func chooseSpeed(_ sender: NSMenuItem) {
        setSpeed(total: sender.representedObject as? String == "total")
    }
    private func setSpeed(total: Bool) {
        preferences.set(total, forKey: "totalMode")
        updateDetails()
        tick()
    }
    @objc private func chooseSession(_ sender: NSMenuItem) {
        follow(sender.representedObject as? String)
    }

    private func follow(_ id: String?) {
        guard id != lockedID else { return }
        preferences.set(id, forKey: "lockedSession")
        if let id, id != reading?.selected?.id { reading = nil; clearPerformance() }
        updateDetails()
        tick()
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
