import PulseCore

extension SessionSelectionSource {
    var displayTitle: String {
        switch self {
        case .window: "当前窗口"
        case .recent: "最近活跃"
        case .locked: "已锁定"
        case .none: "等待会话"
        }
    }
}

extension TurnReadingState {
    func statusText(recovering: Bool) -> String {
        if recovering && self != .available { return "正在读取本轮起点" }
        switch self {
        case .waiting: return "等待首条用量"
        case .missingBaseline: return "缺少本轮起点"
        case .available: return "已更新"
        case .finishedWithoutUsage: return "本轮没有用量记录"
        }
    }
}
