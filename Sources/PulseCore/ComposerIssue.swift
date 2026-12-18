import Foundation

public enum ComposerIssue: String, Error, Sendable, Codable {
    case disabled, closed, sessionEnded, invalid, launchFailed, unavailable, noPage, missingScript, noToolbar, editing, noSpace
    case waitingForConnection, toolbarMissing

    public var message: String {
        switch self {
        case .disabled: pulseText("输入栏显示已关闭", "Composer display is off")
        case .sessionEnded: pulseText("原连接已结束，正在重新检测", "Previous connection ended · checking again")
        case .closed: pulseText("等待识别 Codex 桌面端", "Waiting for the Codex desktop app")
        case .waitingForConnection: pulseText("已找到 Codex，等待可用连接", "Codex detected · waiting for a connection")
        case .toolbarMissing: pulseText("未识别输入栏，继续检测", "Composer not recognized · checking")
        case .invalid: pulseText("找不到签名有效的 ChatGPT 应用", "A verified ChatGPT installation is required")
        case .launchFailed: pulseText("未能启动独立连接", "Could not start the private connection")
        case .unavailable: pulseText("输入栏暂未响应，菜单栏可用", "Composer unavailable · menu still active")
        case .noPage: pulseText("等待桌面端主窗口", "Waiting for the main window")
        case .missingScript: pulseText("输入栏组件缺失，请重新安装 Pulse", "Component missing · reinstall Pulse")
        case .noToolbar: pulseText("等待可用的输入栏", "Waiting for a composer")
        case .editing: pulseText("已避让正在编辑的草稿", "Hidden to keep the draft clear")
        case .noSpace: pulseText("输入栏空间不足，已暂时隐藏", "Composer too narrow · readings hidden")
        }
    }
}
