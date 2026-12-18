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
    private var connectionNote: String?

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        store = SessionStore(home: home)
        appearanceReader = DesktopAppearanceReader(home: home)
        super.init()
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
            button.toolTip = "Codex Pulse · 点击查看用量，右键打开选项"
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

    @objc private func tick() {
        guard poll == nil, !isTerminating else { return }
        poll = Task {
            defer { poll = nil }
            let hosts = NSWorkspace.shared.runningApplications.filter {
                $0.bundleIdentifier == "com.openai.codex" || $0.bundleIdentifier == "com.openai.codex.beta"
            }
            let title = await composer.prepare(processIDs: hidden ? [] : hosts.map(\.processIdentifier))
            connectionNote = !hidden && title == nil ? "等待 Dream Skin 连接 Codex" : nil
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
            updateDetails(resize: resize)
            guard title != nil else { return }
            let metrics = InlineMetrics(snapshot: result.snapshot, totalMode: totalMode,
                                        hasSession: result.selected != nil, failed: result.errorMessage != nil,
                                        locked: chosen != nil, speedGrade: speedGrade)
            if !(await composer.render(hidden ? nil : metrics)), !hidden {
                connectionNote = "等待可用的 Codex 输入栏"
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
                     sessionTitle: reading?.selected?.title ?? reading?.errorMessage ?? "等待本地 Codex 会话",
                     source: reading?.selectionSource ?? .none, locked: isLocked,
                     canPin: isLocked || selectedID != nil, isRecoveringTurn: reading?.isRecoveringTurn ?? false,
                     quotas: reading?.quotas ?? [], totalMode: totalMode,
                     performance: performance, speedGrade: speedGrade,
                     onSpeedChange: { [weak self] in self?.setSpeed(total: $0) },
                     onTogglePin: { [weak self] in self?.follow(isLocked ? nil : selectedID) },
                     onOptions: { [weak self] in self?.showOptions() })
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
        let menu = NSMenu(title: "会话与显示选项")
        populate(menu)
        let y = view.isFlipped ? CGFloat(43) : view.bounds.maxY - 43
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - 43, y: y), in: view)
        tick()
    }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: "Codex Pulse"))
        let name = reading?.selected?.title ?? (lockedID != nil ? "等待已锁定的会话" : "等待本地 Codex 会话")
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
        add("在输入栏显示用量", action: #selector(toggleBar), to: menu, checked: !hidden)
        let speeds = submenu("速度指标", of: menu)
        add("输出速度", action: #selector(chooseSpeed(_:)), to: speeds, checked: !totalMode, value: "output")
        add("总消耗速度（输入＋输出）", action: #selector(chooseSpeed(_:)), to: speeds, checked: totalMode, value: "total")

        let sessions = submenu("跟踪会话", of: menu)
        add("自动跟随", action: #selector(chooseSession(_:)), to: sessions, checked: lockedID == nil)
            .toolTip = "优先匹配当前窗口标题，无法识别时跟随最近活跃的本地会话"
        if let selected = reading?.selected {
            add("锁定当前会话", action: #selector(chooseSession(_:)), to: sessions, value: selected.id)
        }
        let recent = reading?.sessions ?? []
        if !recent.isEmpty {
            sessions.addItem(.separator())
            sessions.addItem(.sectionHeader(title: "最近会话"))
            for candidate in recent.prefix(20) {
                let item = add(String(candidate.title.prefix(40)), action: #selector(chooseSession(_:)), to: sessions,
                               checked: lockedID == candidate.id, value: candidate.id)
                item.toolTip = candidate.title
            }
        }
        addLoginControls(to: menu)
        if let message = reading?.errorMessage {
            let warning = menu.addItem(withTitle: message, action: nil, keyEquivalent: "")
            warning.isEnabled = false
        }
        menu.addItem(.separator())
        add("退出 Codex Pulse", action: #selector(quit), to: menu)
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
        let item = add("登录时自动启动", action: #selector(toggleLogin), to: menu, checked: status == .enabled)
        if status == .requiresApproval {
            item.state = .mixed
            item.toolTip = "等待系统批准；点击可取消注册"
            add("在系统设置中批准登录项…", action: #selector(openLoginSettings), to: menu)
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
            alert.messageText = "登录项设置需要处理"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好")
            alert.addButton(withTitle: "查看系统登录项")
            if alert.runModal() == .alertSecondButtonReturn { openLoginSettings() }
        }
    }

    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc private func toggleBar() { preferences.set(!hidden, forKey: "barHidden"); tick() }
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
