import Foundation

public struct ComposerHost: Sendable {
    public let pid: Int32
    public let version: String?

    public init(pid: Int32, version: String?) {
        self.pid = pid
        self.version = version
    }
}

public enum ComposerIssue: String, Error, Sendable {
    case disabled, closed, missing, inactive, invalid, updated, restarted
    case unavailable, noPage, missingScript, noToolbar, editing, noSpace

    public var needsSkin: Bool {
        switch self {
        case .closed, .missing, .inactive, .invalid, .updated, .restarted, .unavailable, .noPage: true
        default: false
        }
    }

    public var message: String {
        switch self {
        case .disabled: pulseText("输入栏显示已关闭", "Composer display is off")
        case .closed: pulseText("等待桌面端启动", "Waiting for the desktop app")
        case .missing: pulseText("未检测到 Dream Skin 连接", "Dream Skin connection not found")
        case .inactive: pulseText("Dream Skin 连接未启用", "Dream Skin is inactive")
        case .invalid: pulseText("无法验证 Dream Skin 连接", "Cannot verify Dream Skin")
        case .updated: pulseText("桌面端已更新，原连接已失效", "Desktop updated · reconnect Dream Skin")
        case .restarted: pulseText("桌面端已重启，原连接已失效", "Desktop restarted · reconnect Dream Skin")
        case .unavailable: pulseText("暂时无法连接，正在重试", "Connection lost · retrying")
        case .noPage: pulseText("等待桌面端主窗口", "Waiting for a desktop window")
        case .missingScript: pulseText("输入栏组件缺失，请重新安装 Pulse", "Component missing · reinstall Pulse")
        case .noToolbar: pulseText("等待可用的输入栏", "Waiting for an available composer")
        case .editing: pulseText("已避让正在编辑的草稿", "Hidden to keep the draft clear")
        case .noSpace: pulseText("输入栏空间不足，已暂时隐藏", "Composer too narrow · readings hidden")
        }
    }
}
