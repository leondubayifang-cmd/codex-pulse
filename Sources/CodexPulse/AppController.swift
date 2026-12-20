import AppKit
import PulseCore
import SwiftUI
import ServiceManagement

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let preferences = UserDefaults.standard
    private let appearanceReader: DesktopAppearanceReader
    private var desktopAppearance = DesktopAppearance.system
    private var appliedAppearance: DesktopAppearance?
    private var pulseAppearance: PulseAppearance {
        PulseAppearance(choice: preferences.string(forKey: "pulseAppearance"))
    }
    private let store: SessionStore
    private let composer = SessionClient()
    private let details = NSPopover()
    private let statistics = StatisticsController()
    private let updateDot = CALayer()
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
    private var launchTask: Task<Void, Never>?
    private var bridgeTask: Task<Void, Never>?
    private var disconnectTask: Task<Void, Never>?
    private var reusingLocal = false
    private var tickQueued = false
    private var hostPID: pid_t?
    private var windowTitle: String?
    private var recovery = LinkRecovery()
    private var restoredHost: NSRunningApplication?
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var connectionNote: String? {
        if launchTask != nil { return pulseText("正在验证并打开 ChatGPT", "Verifying and opening ChatGPT") }
        if hidden { return ComposerIssue.disabled.message }
        if recovery.failures > 0 {
            return pulseText("正在自动恢复输入栏连接", "Reconnecting the composer")
        }
        if recovery.toolbarMissing { return ComposerIssue.toolbarMissing.message }
        if hostPID == nil { return (connectionIssue ?? .closed).message }
        return connectionIssue?.message
    }

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        store = SessionStore(home: home)
        appearanceReader = DesktopAppearanceReader(home: home)
        super.init()
        // Follow the desktop on first use. An explicit opt-out always wins.
        preferences.register(defaults: ["barHidden": false])
    }

    private var lockedID: String? { preferences.string(forKey: "lockedSession") }
    private var totalMode: Bool { preferences.bool(forKey: "totalMode") }
    private var hidden: Bool { preferences.bool(forKey: "barHidden") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance(desktopAppearance)
        let events = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            events.addObserver(self, selector: #selector(didWake(_:)), name: event, object: nil)
        }
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification,
                      NSWorkspace.didTerminateApplicationNotification] {
            events.addObserver(self, selector: #selector(desktopChanged(_:)), name: event, object: nil)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status = item
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Codex Pulse")
            icon?.isTemplate = true
            button.image = icon
            button.wantsLayer = true
            updateDot.backgroundColor = NSColor.systemRed.cgColor
            updateDot.frame = CGRect(x: button.bounds.maxX - 7, y: button.isFlipped ? 2 : button.bounds.maxY - 7, width: 5, height: 5)
            updateDot.cornerRadius = 2.5
            updateDot.isHidden = true
            button.layer?.addSublayer(updateDot)
            button.toolTip = statusTip
            button.target = self
            button.action = #selector(openStatusItem)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statistics.onChange = { [weak self] in
            guard let self else { return }
            updateDot.isHidden = statistics.available == nil
            updateDetails()
        }
        statistics.canInstall = { [weak self] in
            guard let self else { return false }
            return launchTask == nil && (hostPID == nil || reusingLocal)
        }
        statistics.start()
        tick()
        let refresh = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        refresh.tolerance = 0.12
        RunLoop.main.add(refresh, forMode: .common)
        timer = refresh
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        statistics.stop()
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        historyTask?.cancel()
        launchTask?.cancel()
        bridgeTask?.cancel()
        Task {
            await launchTask?.value
            await poll?.value
            await bridgeTask?.value
            await disconnectTask?.value
            await composer.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var statusTip: String {
        let state = connectionNote ?? pulseText("输入栏已连接", "Composer connected")
        return "Codex Pulse · " + state
    }

    // Optional local startup diagnosis. No titles, port numbers or usage records.
    private var reportStartup = CommandLine.arguments.contains("--report-connection")
    private var reportedStatus: String?
    private func reportConnection(_ issue: ComposerIssue?) {
        guard reportStartup else { return }
        let link = reusingLocal ? "existing" : (hostPID == nil ? "waiting" : "private")
        let state = issue?.rawValue ?? "visible"
        let login = LoginItemCommand.label(SMAppService.mainApp.status)
        let result = "connection=\(link) composer=\(state) login=\(login)\n"
        guard reportedStatus != result else { return }
        reportedStatus = result
        try? FileHandle.standardOutput.write(contentsOf: Data(result.utf8))
        if issue == nil { reportStartup = false }
    }

    // Coalesce a wake, activation and any in-flight journal read into one prompt refresh.
    private func requestTick() {
        guard !isTerminating else { return }
        if poll != nil { tickQueued = true } else { tick() }
    }

    @objc private func tick() {
        guard poll == nil, !isTerminating else { return }
        if let restoredHost, restoredHost.isTerminated {
            endSession(restoredHost.processIdentifier)
        }
        poll = Task {
            defer {
                poll = nil
                if tickQueued {
                    tickQueued = false
                    tick()
                }
            }
            let title = hidden ? nil : windowTitle
            let chosen = lockedID
            let now = Date()
            applyAppearance(await appearanceReader.current(at: now))
            let result = await store.poll(lockedID: chosen, now: now, windowTitle: title)
            guard chosen == lockedID, !isTerminating else { return }
            if reading?.selected?.id != result.selected?.id { clearPerformance() }
            reading = result
            refreshPerformance(now: now)
            speedGrade = stabilizer.update(snapshot: result.snapshot, sessionID: result.selected?.id,
                                           thresholds: performance.daily.thresholds)
            updateDetails()
            refreshComposer(result, matching: title)
        }
    }

    @objc private func didWake(_ notification: Notification) {
        guard !hidden, !isTerminating else { return }
        recovery.expedite()
        requestTick()
    }

    @objc private func desktopChanged(_ notification: Notification) {
        guard !isTerminating, !hidden,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == DesktopIdentity.identifier else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            if app.processIdentifier == hostPID { endSession(app.processIdentifier) }
        } else if hostPID == nil || recovery.failures > 0 {
            recovery.expedite()
        }
        requestTick()
    }

    private func clearHost() {
        hostPID = nil
        restoredHost = nil
        reusingLocal = false
        windowTitle = nil
    }

    private func endSession(_ pid: pid_t) {
        guard hostPID == pid else { return }
        bridgeTask?.cancel()
        clearHost()
        connectionIssue = .closed
        recovery.reset()
        Task {
            await composer.hostExited(pid)
            requestTick()
        }
        updateDetails()
    }

    // URLSession operations can suspend. Finish any outstanding render before
    // clearing its label, and block new frames until cleanup completes.
    private func scheduleDisconnect() {
        guard disconnectTask == nil else { return }
        let pendingFrame = bridgeTask
        pendingFrame?.cancel()
        disconnectTask = Task {
            await pendingFrame?.value
            await composer.disconnect()
            if reusingLocal, let pid = hostPID {
                await composer.hostExited(pid)
                if hostPID == pid { clearHost() }
            }
            disconnectTask = nil
            requestTick()
        }
    }

    // App restarts and wake only search for an already authorized, live session.
    // No launch flags are set and no desktop is opened in this path.
    private func restore(pid: pid_t) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == DesktopIdentity.identifier, !app.isTerminated,
              await composer.resume(pid: pid) else { return false }
        let local = await composer.reusingLocal
        guard !app.isTerminated, !isTerminating, !hidden, !Task.isCancelled, hostPID == nil, launchTask == nil else {
            await composer.hostExited(pid)
            return false
        }
        hostPID = pid
        restoredHost = app
        reusingLocal = local
        connectionIssue = .noPage
        recovery.didAttach()
        windowTitle = nil
        updateDetails()
        return true
    }

    private func recordIssue(_ issue: ComposerIssue?, for pid: pid_t) async {
        guard hostPID == pid, !hidden, !isTerminating, !Task.isCancelled else { return }
        connectionIssue = issue
        reportConnection(issue)
        let action = recovery.record(issue, at: uptime, local: reusingLocal)
        guard action != .keep else { return }
        windowTitle = nil
        await composer.disconnect()
        guard hostPID == pid, action == .rediscover else { return }
        // A dead local socket must not pin discovery to a stale port. An expired
        // private channel can also be replaced by an authorized local endpoint.
        await composer.hostExited(pid)
        if hostPID == pid { clearHost() }
    }

    // The menu must not wait for the desktop while it loads or reloads.
    private func refreshComposer(_ result: SessionReading, matching title: String?) {
        guard !hidden, bridgeTask == nil, disconnectTask == nil, launchTask == nil,
              !isTerminating else { return }
        let lock = lockedID
        let pid: pid_t
        if let current = hostPID {
            guard recovery.ready(at: uptime) else { return }
            pid = current
        } else {
            let current = DesktopLaunch.existingPID
            guard recovery.shouldProbe(pid: current, enabled: true, at: uptime), let current else {
                if current == nil && connectionIssue != .closed {
                    connectionIssue = .closed
                    updateDetails()
                }
                return
            }
            pid = current
        }

        bridgeTask = Task {
            var readNewWindow = false
            defer {
                bridgeTask = nil
                updateDetails()
                if readNewWindow && !Task.isCancelled { requestTick() }
            }
            if hostPID == nil {
                guard !Task.isCancelled, !hidden, !isTerminating else { return }
                guard await restore(pid: pid) else {
                    if !Task.isCancelled && hostPID == nil && !hidden {
                        connectionIssue = .waitingForConnection
                        reportConnection(.waitingForConnection)
                        recovery.record(.waitingForConnection, at: uptime)
                    }
                    return
                }
            }
            guard hostPID == pid, !hidden, !Task.isCancelled else { return }
            let prepared = await composer.prepare()
            guard !hidden, !isTerminating, !Task.isCancelled, hostPID == pid, lock == lockedID else { return }
            switch prepared {
            case .failure(let reason):
                windowTitle = nil
                await recordIssue(reason, for: pid)
            case .success(let current):
                windowTitle = current
                // Match the new window before painting. Do not wait a full timer
                // period and do not display numbers from the previous conversation.
                if current != title && lock == nil {
                    if title != nil { await composer.render(nil) }
                    readNewWindow = true
                    return
                }
                let metrics = InlineMetrics(snapshot: result.snapshot, totalMode: totalMode,
                                            hasSession: result.selected != nil, failed: result.errorMessage != nil,
                                            locked: lock != nil, speedGrade: speedGrade, language: .current,
                                            source: result.selectionSource, thresholds: performance.daily.thresholds)
                let issue = await composer.render(metrics)
                await recordIssue(issue, for: pid)
            }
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

    private func applyAppearance(_ desktop: DesktopAppearance) {
        desktopAppearance = desktop
        let theme = pulseAppearance.resolved(desktop: desktop)
        guard theme != appliedAppearance else { statistics.apply(details.appearance); return }
        appliedAppearance = theme
        let appearance: NSAppearance? = switch theme {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
        details.appearance = appearance
        statistics.apply(appearance)
        detailsHost?.view.appearance = appearance
    }

    private func setAppearance(_ choice: PulseAppearance) {
        preferences.set(choice.rawValue, forKey: "pulseAppearance")
        applyAppearance(desktopAppearance)
    }

    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String,
              let choice = PulseAppearance(rawValue: value) else { return }
        setAppearance(choice)
    }

    private func updateDetails(resize: Bool = false) {
        if status?.button?.toolTip != statusTip { status?.button?.toolTip = statusTip }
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
                     onReconnect: launchTask == nil ? { [weak self] in self?.reconnect() } : nil,
                     onSetDarkMode: { [weak self] in self?.setAppearance($0 ? .dark : .light) },
                     summary: statistics.summary, unavailable: statistics.unavailable,
                     hasUpdate: statistics.available != nil, onStats: { [weak self] in self?.openStatistics() },
                     onResize: { [weak self] height in
                         guard let self, details.isShown else { return }
                         details.contentSize = NSSize(width: 360, height: height)
                     })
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
        content.view.appearance = details.appearance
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

    @objc private func openStatistics() {
        details.close()
        statistics.open()
    }

    @objc private func checkForUpdates() {
        details.close()
        statistics.open(settings: true, check: true)
    }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Codex Pulse"))
        add(pulseText("用量统计…", "Usage dashboard…"), action: #selector(openStatistics), to: menu)
        let updateTitle = statistics.available.map { pulseText("发现新版本 ", "Update available ") + $0 + "…" }
        add(updateTitle ?? pulseText("检查更新…", "Check for updates…"), action: #selector(checkForUpdates), to: menu)
        menu.addItem(.separator())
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
        } else if reusingLocal {
            menu.addItem(withTitle: pulseText("输入栏已连接 · 复用本地连接", "Composer connected · existing local link"),
                         action: nil, keyEquivalent: "").isEnabled = false
        }
        if launchTask == nil && !hidden && connectionNote != nil {
            let action = pulseText("重新检测输入栏", "Check composer again")
            add(action, action: #selector(reconnect), to: menu)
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
        let appearance = submenu(pulseText("外观", "Appearance"), of: menu)
        for theme in PulseAppearance.allCases {
            add(theme.displayTitle, action: #selector(chooseAppearance(_:)), to: appearance,
                checked: pulseAppearance == theme, value: theme.rawValue)
        }
        let language = submenu("语言 · Language", of: menu)
        let choice = preferences.string(forKey: "pulseLanguage")
        for (value, name) in [("auto", pulseText("跟随系统", "System default")), ("zh", "简体中文"), ("en", "English")] {
            add(name, action: #selector(changeLanguage(_:)), to: language, checked: (choice ?? "auto") == value, value: value)
        }
        addLoginControls(to: menu)
        // The legacy, explicitly requested private session is never a retry action.
        if hostPID == nil && launchTask == nil && !DesktopLaunch.alreadyRunning {
            let advanced = submenu(pulseText("高级选项", "Advanced"), of: menu)
            add(pulseText("通过 Pulse 打开 ChatGPT…", "Open ChatGPT via Pulse…"), action: #selector(confirmLaunch), to: advanced)
        }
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
        if hidden {
            preferences.set(false, forKey: "barHidden")
        } else {
            preferences.set(true, forKey: "barHidden")
            windowTitle = nil
            scheduleDisconnect()
        }
        connectionIssue = hidden || hostPID == nil ? nil : .noPage
        recovery.reset()
        updateDetails()
        requestTick()
    }

    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        preferences.set(PulseLanguage(rawValue: value)?.rawValue, forKey: "pulseLanguage")
        status?.button?.toolTip = statusTip
        statistics.apply(details.appearance)
        updateDetails(resize: true)
        tick()
    }

    @objc private func reconnect() {
        guard launchTask == nil, !isTerminating else { return }
        if hidden { toggleBar(); return }
        recovery.reset()
        windowTitle = nil
        connectionIssue = hostPID == nil ? .waitingForConnection : .noPage
        if hostPID != nil || bridgeTask != nil { scheduleDisconnect() }
        else { requestTick() }
        updateDetails()
    }

    @objc private func confirmLaunch() {
        guard !DesktopLaunch.alreadyRunning else { reconnect(); return }
        details.close()
        let alert = NSAlert()
        alert.messageText = pulseText("通过 Pulse 打开 ChatGPT", "Open ChatGPT via Pulse")
        alert.informativeText = pulseText("使用私有管道读取窗口标题并显示用量，不开放网络端口。连接会持续到你退出 ChatGPT。", "Pulse uses a private pipe to read the window title and show usage until you quit ChatGPT. No network port is opened.")
        alert.addButton(withTitle: pulseText("打开并连接", "Open and connect"))
        alert.addButton(withTitle: pulseText("取消", "Cancel")).keyEquivalent = "\u{1b}"
        let accepted = alert.runModal() == .alertFirstButtonReturn
        guard DesktopOpen.permitted(explicitRequest: accepted, running: DesktopLaunch.alreadyRunning) else { return }
        launchDesktop()
    }

    private func launchDesktop() {
        guard hostPID == nil, launchTask == nil, !isTerminating else { return }
        launchTask = Task { [self] in
            defer { launchTask = nil; updateDetails() }
            do {
                let session = try await DesktopLaunch.start()
                hostPID = session.pid
                preferences.set(false, forKey: "barHidden")
                connectionIssue = .noPage
                recovery.reset()
                await composer.connect(pid: session.pid, output: session.output, input: session.input)
                session.onExit { [weak self] in self?.endSession(session.pid) }
            } catch {
                let issue = error as? ComposerIssue ?? .launchFailed
                connectionIssue = issue
                if !isTerminating {
                    let alert = NSAlert()
                    alert.messageText = issue.message
                    alert.informativeText = pulseText("菜单栏仍可使用。请检查 ChatGPT 安装位置和版本后重试。", "The menu is still available. Check your ChatGPT installation and try again.")
                    alert.runModal()
                }
            }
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
