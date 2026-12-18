import PulseCore

extension SessionSelectionSource {
    var displayTitle: String {
        switch self {
        case .window: pulseText("当前窗口", "Current window")
        case .recent: pulseText("最近活跃", "Recent activity")
        case .locked: pulseText("已锁定", "Pinned")
        case .none: pulseText("等待会话", "Waiting for a session")
        }
    }
}

extension TurnReadingState {
    func statusText(recovering: Bool) -> String {
        if recovering && self != .available {
            return pulseText("正在读取本轮起点", "Finding the start of this turn")
        }
        switch self {
        case .waiting: return pulseText("等待首条用量", "Waiting for the first usage report")
        case .missingBaseline: return pulseText("缺少本轮起点", "Start of turn unavailable")
        case .available: return pulseText("已更新", "Updated")
        case .finishedWithoutUsage: return pulseText("本轮没有用量记录", "No usage recorded for this turn")
        }
    }
}
