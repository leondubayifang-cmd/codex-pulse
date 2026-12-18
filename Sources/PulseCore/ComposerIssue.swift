import Foundation

public enum ComposerIssue: String, Error, Sendable, Codable {
    case disabled, closed, sessionEnded, invalid, launchFailed, unavailable, noPage, missingScript, noToolbar, editing, noSpace

    public var message: String {
        switch self {
        case .disabled: pulseText("输入栏显示已关闭", "Composer display is off")
        case .sessionEnded: pulseText("原连接已结束，请在方便时通过 Pulse 重新打开 ChatGPT", "Link ended. Reopen ChatGPT via Pulse when convenient.")
        case .closed: pulseText("通过 Pulse 打开 ChatGPT 以连接输入栏", "Open ChatGPT from Pulse to connect")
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
