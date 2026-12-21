import Foundation
import PrismCore

public enum PrismFormat {
    /// Half-up integer milliseconds. `nil` is always rendered as an em dash,
    /// never as a fabricated zero.
    public static func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = value.rounded(.toNearestOrAwayFromZero)
        guard rounded >= Double(Int.min), rounded < Double(Int.max) else { return "—" }
        return "\(Int(rounded)) ms"
    }

    public static func millisecondsValue(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(value.rounded(.toNearestOrAwayFromZero))
    }

    public static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f%%", value * 100)
    }

    public static func scoreDescription(_ state: StabilityScoreState) -> String {
        switch state {
        case let .scored(score, grade, _, lowP95Confidence):
            return "\(score) 分 · \(gradeLabel(grade))" + (lowP95Confidence ? "（P95 低置信）" : "")
        case let .sampling(collected, required):
            return "采样中（\(collected)/\(required)）"
        case let .unavailable(reason):
            return reason == .localNetworkOffline ? "无法评分（本地网络离线）" : "无法评分（代理不可用）"
        }
    }

    public static func gradeLabel(_ grade: QualityGrade) -> String {
        switch grade {
        case .excellent: "优秀"
        case .good: "良好"
        case .fair: "一般"
        case .poor: "较差"
        case .critical: "异常"
        }
    }
}

public extension ProbeOutcomeCategory {
    var displayNameEN: String {
        switch self {
        case .success2xx: "Response OK"
        case .redirect3xx: "Redirect"
        case .authRequired401: "Authentication required"
        case .policyBlocked403: "Access blocked (403)"
        case .notFound404: "Path not found"
        case .methodNotAllowed405: "Method not allowed"
        case .rateLimited429: "Rate limited (429)"
        case .serverError5xx: "Server error"
        case .dnsFailed: "DNS resolution failed"
        case .tlsFailed: "TLS handshake failed"
        case .tcpFailed: "TCP connection failed"
        case .proxyConnectionFailed: "Proxy connection failed"
        case .timeout: "Request timed out"
        case .localOffline: "Local network offline"
        case .systemSleeping: "System sleeping"
        case .userCancelled: "Cancelled by user"
        case .routeSwitchCancelled: "Cancelled due to route change"
        case .edgeChallenge: "Edge challenge"
        case .intercepted: "Interception / captive portal"
        case .endpointDrift: "Endpoint contract drift"
        case .redirectAnomaly: "Unexpected redirect"
        case .nonStandardReachable: "Nonstandard reachable response"
        }
    }

    var displayNameZH: String {
        switch self {
        case .success2xx: "响应正常"
        case .redirect3xx: "重定向"
        case .authRequired401: "需要认证"
        case .policyBlocked403: "访问受限（403）"
        case .notFound404: "路径不存在"
        case .methodNotAllowed405: "方法不支持"
        case .rateLimited429: "请求限流（429）"
        case .serverError5xx: "服务端错误"
        case .dnsFailed: "DNS 解析失败"
        case .tlsFailed: "TLS 握手失败"
        case .tcpFailed: "TCP 连接失败"
        case .proxyConnectionFailed: "代理连接失败"
        case .timeout: "请求超时"
        case .localOffline: "本地网络离线"
        case .systemSleeping: "系统休眠"
        case .userCancelled: "用户取消"
        case .routeSwitchCancelled: "切换节点取消"
        case .edgeChallenge: "人机挑战"
        case .intercepted: "网络拦截 / 认证门户"
        case .endpointDrift: "端点契约漂移"
        case .redirectAnomaly: "重定向异常"
        case .nonStandardReachable: "非标准可达响应"
        }
    }

    /// C-5 abnormal trigger set. It intentionally includes blocking and
    /// interception states, not only transport failures.
    var isMenuBarAbnormal: Bool {
        triggersMenuBarAlert || self == .localOffline
    }

    var isChartInterruption: Bool {
        switch self {
        case .localOffline, .systemSleeping, .userCancelled, .routeSwitchCancelled:
            true
        default:
            false
        }
    }
}
