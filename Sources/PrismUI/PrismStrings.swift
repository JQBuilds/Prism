import SwiftUI
import PrismCore
import PrismMetrics

public enum PrismLanguage: Sendable, Equatable {
    case simplifiedChinese, english, system
}

struct PrismStrings: Sendable {
    struct Entry: Sendable {
        let zh: String
        let en: String

        static let appName = Entry(zh: "Prism", en: "Prism")
        static let appIdentity = Entry(zh: "Prism（棱镜）", en: "Prism")
        static let refresh = Entry(zh: "立即刷新", en: "Refresh now")
        static let pause = Entry(zh: "暂停监测", en: "Pause monitoring")
        static let resume = Entry(zh: "恢复监测", en: "Resume monitoring")
        static let settings = Entry(zh: "设置", en: "Settings")
        static let live = Entry(zh: "实时", en: "Live")
        static let sectionProxy = Entry(zh: "代理", en: "Proxy")
        static let sectionServices = Entry(zh: "服务", en: "Services")
        static let sectionHealth = Entry(zh: "网络健康", en: "Health")
        static let sectionTrend = Entry(zh: "延迟趋势", en: "Latency")
        static let sectionProviders = Entry(zh: "服务商", en: "Providers")
        static let metricJitter = Entry(zh: "抖动", en: "Jitter")
        static let metricLoss = Entry(zh: "失败率", en: "Loss")
        static let metricUptime = Entry(zh: "可用率", en: "Uptime")
        static let metricAlerts = Entry(zh: "异常服务", en: "Affected")
        static let lossShort = Entry(zh: "%@ 失败", en: "%@ loss")
        static let officialDegraded = Entry(zh: "官方降级", en: "Degraded")
        static let officialOutage = Entry(zh: "官方异常", en: "Outage")
        static let officialMaintenance = Entry(zh: "官方维护", en: "Maint.")
        static let officialJumpHint = Entry(zh: "跳转到官方服务状态", en: "Open official service status")
        static let officialStatus = Entry(zh: "官方状态", en: "Official status")
        static let appearanceLanguage = Entry(zh: "外观与语言", en: "Appearance & Language")
        static let language = Entry(zh: "语言", en: "Language")
        static let languageFollowSystem = Entry(zh: "跟随系统", en: "System")
        static let languageSimplifiedChinese = Entry(zh: "中文", en: "中文")
        static let languageEnglish = Entry(zh: "English", en: "English")
        static let paused = Entry(zh: "已暂停", en: "Paused")
        static let offline = Entry(zh: "离线", en: "Offline")
        static let diagnosing = Entry(zh: "诊断中", en: "Diagnosing")
        static let healthy = Entry(zh: "网络良好", en: "Network healthy")
        static let networkAttention = Entry(zh: "网络需关注", en: "Network needs attention")
        static let someAbnormal = Entry(zh: "部分服务异常", en: "Some services affected")
        static let allAbnormal = Entry(zh: "服务异常", en: "Service disruption")
        static let sampling = Entry(zh: "采样中", en: "Collecting samples")
        static let samplingProgress = Entry(zh: "采样中（%@/%@）", en: "Sampling (%@/%@)")
        static let proxyUnavailable = Entry(zh: "代理不可用", en: "Proxy unavailable")
        static let unknownNode = Entry(zh: "节点未知", en: "Unknown node")
        static let multiNode = Entry(zh: "多节点分流", en: "Multiple proxy nodes")
        static let controllerConnected = Entry(zh: "控制器已连接", en: "Controller connected")
        static let controllerDisconnected = Entry(zh: "控制器未连接", en: "Controller disconnected")
        static let systemProxyActive = Entry(zh: "使用系统代理", en: "Using system proxy")
        static let manualPortActive = Entry(zh: "使用手动代理端口", en: "Using manual proxy port")
        static let modeRule = Entry(zh: "Rule", en: "Rule")
        static let modeGlobal = Entry(zh: "Global", en: "Global")
        static let modeDirect = Entry(zh: "Direct", en: "Direct")
        static let unknown = Entry(zh: "未知", en: "Unknown")
        static let noData = Entry(zh: "—", en: "—")
        static let notAvailable = Entry(zh: "不可用", en: "Unavailable")
        static let noServices = Entry(zh: "监测已关闭", en: "Monitoring disabled")
        static let monitoringOff = Entry(zh: "已关闭", en: "Off")
        static let noSamples = Entry(zh: "尚无样本", en: "No samples yet")
        static let disabled = Entry(zh: "已停用", en: "Disabled")
        static let stale = Entry(zh: "样本过期", en: "Samples expired")
        static let serviceList = Entry(zh: "服务", en: "Services")
        static let node = Entry(zh: "代理节点", en: "Proxy node")
        static let group = Entry(zh: "策略组", en: "Proxy group")
        static let groupChain = Entry(zh: "策略组调用链", en: "Proxy group chain")
        static let requestFailure = Entry(zh: "请求失败率", en: "Request failure rate")
        static let nonTimeoutError = Entry(zh: "非超时错误率", en: "Non-timeout error rate")
        static let timeoutRate = Entry(zh: "超时率", en: "Timeout rate")
        static let availability = Entry(zh: "可用率", en: "Availability")
        static let jitter = Entry(zh: "延迟抖动", en: "Latency jitter")
        static let anomalyCount = Entry(zh: "当前异常数", en: "Current issues")
        static let icmpLoss = Entry(zh: "ICMP 探测丢包率", en: "ICMP probe packet loss")
        static let icmpValue = Entry(zh: "N/A", en: "N/A")
        static let icmpDisabled = Entry(zh: "ICMP 探测已关闭", en: "ICMP probing is off")
        static let icmpEntryUnknown = Entry(zh: "尚未识别入口", en: "Entry not identified")
        static let icmpNotAllowed = Entry(zh: "入口未获授权", en: "Entry not authorized")
        static let icmpPermission = Entry(zh: "无权限打开探测套接字", en: "Probe socket permission denied")
        static let icmpFiltered = Entry(zh: "ICMP 可能被限速或阻断", en: "ICMP may be filtered or rate limited")
        static let icmpMappingAmbiguous = Entry(zh: "入口映射不唯一", en: "Entry mapping ambiguous")
        static let icmpDirectRoute = Entry(zh: "直连路径无代理入口", en: "Direct route has no proxy entry")
        static let icmpManualInvalid = Entry(zh: "手动端点无效或未填写", en: "Manual endpoint missing or invalid")
        static let icmpTrustedConfigUnavailable = Entry(zh: "本机可信配置不可用", en: "Trusted local config unavailable")
        static let icmpTrustedConfigAmbiguous = Entry(zh: "本机配置映射不唯一", en: "Trusted local config mapping ambiguous")
        static let icmpScopeVerified = Entry(zh: "实际入口", en: "Verified entry")
        static let icmpScopeConfigured = Entry(zh: "配置端点（未核验路由）", en: "Configured endpoint (route not verified)")
        static let icmpSamples = Entry(zh: "%@ 个探测样本", en: "%@ probe samples")
        static let icmpSamplesWithScope = Entry(zh: "%@ 个探测样本 · %@", en: "%@ probe samples · %@")
        static let icmpSamplingWithScope = Entry(zh: "采样中（%@/%@）· %@", en: "Sampling (%@/%@) · %@")
        static let health = Entry(zh: "网络健康", en: "Network health")
        static let score = Entry(zh: "稳定性评分", en: "Stability score")
        static let scoreHelp = Entry(zh: "查看评分方法", en: "Show scoring method")
        static let scoreTracks = Entry(zh: "每项服务按当前端点与路径分别计分，面板显示已评分服务的平均分。N 是有效完成样本数，F 是非超时错误数，T 是超时数。", en: "Scores are calculated per service, endpoint and route. The panel averages the scores available. N is completed valid samples, F is non-timeout errors, and T is timeouts.")
        static let scoreWeights = Entry(zh: "加权分 = 35% × C1 + 25% × C2 + 20% × C3 + 10% × C4 + 10% × C5", en: "Weighted score = 35% × C1 + 25% × C2 + 20% × C3 + 10% × C4 + 10% × C5")
        static let scoreComponents = Entry(zh: "C1 = 100 − 300 × F/N，C5 = 100 − 300 × T/N。C2 根据 P95 与服务延迟基线的比值计分。C3 = 100 − 50 × 抖动/抖动基线。C4 从最长连续失败第 2 次起每次扣 20 分。各分项限制在 0–100。", en: "C1 = 100 − 300 × F/N and C5 = 100 − 300 × T/N. C2 uses the ratio of P95 to the service latency baseline. C3 = 100 − 50 × jitter/jitter baseline. C4 deducts 20 points per failure after the first in the longest streak. Components are bounded to 0–100.")
        static let scoreP95 = Entry(zh: "C2 在 P95 不超过服务延迟基线时为 100 分，达到基线 5 倍时为 10 分。其间每增加 1 倍扣 22.5 分，之后每增加 1 倍扣 2 分，最低 0 分。", en: "C2 is 100 through the service latency baseline and 10 at five times the baseline. It drops 22.5 points per baseline multiple in between, then 2 points per multiple to a floor of 0.")
        static let scoreCap = Entry(zh: "最终分取加权分与可靠性上限中的较小值，四舍五入。上限按请求失败率连续变化，0%、10%、25%、45%、100% 分别对应 100、85、59、39、0 分。", en: "The final score is the lower of the weighted score and reliability cap, rounded. The cap interpolates between 100, 85, 59, 39 and 0 at request failure rates of 0%, 10%, 25%, 45% and 100%.")
        static let scoreSamples = Entry(zh: "需至少 10 个有效完成样本。P95 有至少 2 个成功延迟样本时可用于评分，满 10 个才显示。抖动采用相邻成功延迟的平均绝对差，至少需要一对。", en: "Scoring requires at least 10 valid completions. P95 can enter scoring with 2 successful latency observations and is shown from 10. Jitter is the mean absolute difference of adjacent successful latencies and requires at least one pair.")
        static let scorePriority = Entry(zh: "本机离线或代理不可用时暂停评分。满足采样门槛后，若所有请求都失败，得 0 分。", en: "Scoring is unavailable during a local outage or proxy failure. If every request fails after reaching the sample threshold, the score is 0.")
        static let scoreLoss = Entry(zh: "请求失败率 = (F + T)/N。超时率 = T/N。ICMP 丢包率来自独立入口探测。", en: "Request failure rate = (F + T)/N. Timeout rate = T/N. ICMP loss comes from separate entry probes.")
        static let scoreUnavailable = Entry(zh: "无法评分", en: "Score unavailable")
        static let scoreC1 = Entry(zh: "C1 非超时错误", en: "C1 Non-timeout errors")
        static let scoreC2 = Entry(zh: "C2 P95 延迟", en: "C2 P95 latency")
        static let scoreC3 = Entry(zh: "C3 延迟抖动", en: "C3 Latency jitter")
        static let scoreC4 = Entry(zh: "C4 连续失败", en: "C4 Failure streak")
        static let scoreC5 = Entry(zh: "C5 超时", en: "C5 Timeouts")
        static let scoreRaw = Entry(zh: "加权原始分", en: "Raw weighted score")
        static let scoreCapped = Entry(zh: "已应用可靠性上限", en: "Reliability cap applied")
        static let scoreLowP95 = Entry(zh: "P95 低置信", en: "Low-confidence P95")
        static let scoreEnoughP95 = Entry(zh: "P95 样本充分", en: "Sufficient P95 samples")
        static let excellent = Entry(zh: "优秀", en: "Excellent")
        static let good = Entry(zh: "良好", en: "Good")
        static let fair = Entry(zh: "一般", en: "Fair")
        static let poor = Entry(zh: "较差", en: "Poor")
        static let critical = Entry(zh: "异常", en: "Critical")
        static let trend = Entry(zh: "延迟趋势", en: "Latency trend")
        static let range = Entry(zh: "时间窗", en: "Time range")
        static let filter = Entry(zh: "服务筛选", en: "Filter services")
        static let allServices = Entry(zh: "全部", en: "All")
        static let fiveMinutes = Entry(zh: "5 分钟", en: "5 min")
        static let fifteenMinutes = Entry(zh: "15 分钟", en: "15 min")
        static let oneHour = Entry(zh: "1 小时", en: "1 hr")
        static let twentyFourHours = Entry(zh: "24 小时", en: "24 hr")
        static let sevenDays = Entry(zh: "7 天", en: "7 days")
        static let thirtyDays = Entry(zh: "30 天", en: "30 days")
        static let chartTime = Entry(zh: "时间", en: "Time")
        static let chartLatency = Entry(zh: "延迟（毫秒）", en: "Latency (ms)")
        static let chartEmpty = Entry(zh: "这段时间没有探测记录", en: "No probes in this time range")
        static let chartPeak = Entry(zh: "峰值 %@", en: "Peak %@")
        static let chartShown = Entry(zh: "趋势图显示 %@。%@", en: "Latency chart for %@. %@")
        static let chartTimeOut = Entry(zh: "超时", en: "Timeout")
        static let chartFailure = Entry(zh: "失败 / 异常", en: "Failure / issue")
        static let chartNodeSwitch = Entry(zh: "路径切换", en: "Route change")
        static let chartGap = Entry(zh: "数据缺口", en: "Data gap")
        static let chartMarkers = Entry(zh: "底部符号表示探测事件", en: "Symbols along the bottom indicate probe events")
        static let chartMore = Entry(zh: "还有 %@ 项", en: "%@ more")
        static let latency = Entry(zh: "最新延迟", en: "Latest latency")
        static let detail = Entry(zh: "查看详情", en: "Open details")
        static let back = Entry(zh: "返回概览", en: "Back to overview")
        static let freshProbe = Entry(zh: "独立新连接测速（冷连接）", en: "Run cold-connection probe")
        static let auxProbe = Entry(zh: "辅助端点诊断", en: "Probe auxiliary endpoint")
        static let actionInProgress = Entry(zh: "正在探测…", en: "Probing…")
        static let onDemandResult = Entry(zh: "手动探测结果", en: "On-demand result")
        static let timings = Entry(zh: "阶段耗时", en: "Timing breakdown")
        static let totalHeader = Entry(zh: "总耗时（响应头到达）", en: "Total (to response headers)")
        static let ttfb = Entry(zh: "TTFB", en: "TTFB")
        static let dns = Entry(zh: "DNS", en: "DNS")
        static let tcp = Entry(zh: "TCP", en: "TCP")
        static let tls = Entry(zh: "TLS", en: "TLS")
        static let proxyHandled = Entry(zh: "由代理处理", en: "Handled by proxy")
        static let localProxyHop = Entry(zh: "本地代理跳", en: "Local proxy hop")
        static let connectionReuse = Entry(zh: "连接复用", en: "Connection reuse")
        static let reused = Entry(zh: "连接复用", en: "Reused connection")
        static let fresh = Entry(zh: "新建连接", en: "New connection")
        static let timedAt = Entry(zh: "探测时间", en: "Probe time")
        static let statistics = Entry(zh: "窗口统计", en: "Window statistics")
        static let min = Entry(zh: "最小值", en: "Minimum")
        static let max = Entry(zh: "最大值", en: "Maximum")
        static let sampleCount = Entry(zh: "有效样本量 N", en: "Valid samples N")
        static let insufficient = Entry(zh: "样本不足", en: "Insufficient samples")
        static let failureStreak = Entry(zh: "连续失败次数", en: "Consecutive failures")
        static let lastSuccess = Entry(zh: "最近一次成功时间", en: "Last success")
        static let lastFailure = Entry(zh: "最近一次异常原因", en: "Last issue")
        static let path = Entry(zh: "路径与端点", en: "Route and endpoint")
        static let evidence = Entry(zh: "证据等级", en: "Evidence")
        static let verified = Entry(zh: "实测连接路径 · Prism 探测", en: "Measured connection path · Prism probe")
        static let inferred = Entry(zh: "推断路径", en: "Inferred path")
        static let unknownPath = Entry(zh: "路径未知", en: "Unknown path")
        static let endpoint = Entry(zh: "探测地址", en: "Probe address")
        static let endpointRole = Entry(zh: "端点角色", en: "Endpoint role")
        static let website = Entry(zh: "官网探测", en: "Website probe")
        static let apiGateway = Entry(zh: "API 网关", en: "API gateway")
        static let authService = Entry(zh: "认证服务", en: "Authentication service")
        static let pathNote = Entry(zh: "监测结果代表 Prism 探测路径，其他客户端可能命中不同进程规则。", en: "Measurements describe Prism’s probe path. Other clients may match different process rules.")
        static let updated = Entry(zh: "更新于 %@", en: "Updated %@")
        static let noUpdate = Entry(zh: "尚无更新", en: "No updates yet")
        static let relativeNow = Entry(zh: "刚刚", en: "just now")
        static let highFrequency = Entry(zh: "高频诊断", en: "Fast diagnostics")
        static let highFrequencyTime = Entry(zh: "高频诊断 · %@ 秒", en: "Fast diagnostics · %@s")
        static let highFrequencyNote = Entry(zh: "临时提高采样频率", en: "Temporarily sample more often")
        static let diagnostic = Entry(zh: "诊断结论", en: "Diagnostic finding")
        static let diagnosticEvidence = Entry(zh: "诊断依据", en: "Evidence")
        static let menuBar = Entry(zh: "菜单栏", en: "Menu bar")
        static let general = Entry(zh: "通用", en: "General")
        static let monitoring = Entry(zh: "监测", en: "Monitoring")
        static let proxy = Entry(zh: "代理连接", en: "Proxy connection")
        static let notifications = Entry(zh: "通知", en: "Notifications")
        static let privacy = Entry(zh: "数据与隐私", en: "Data & Privacy")
        static let about = Entry(zh: "关于", en: "About")
        static let softwareUpdates = Entry(zh: "软件更新", en: "Software Updates")
        static let updateRepository = Entry(zh: "GitHub 仓库", en: "GitHub Repository")
        static let updateInvalidRepository = Entry(zh: "请输入有效的 owner/repo。", en: "Enter a valid owner/repo.")
        static let updateConfigure = Entry(zh: "填写 GitHub 仓库的 owner/repo 并点击应用，即可检查更新。", en: "Enter a GitHub owner/repo and click Apply to check for updates.")
        static let updateDaily = Entry(zh: "自动检查更新（每日）", en: "Check for updates daily")
        static let updateCheck = Entry(zh: "检查更新", en: "Check for Updates")
        static let updateChecking = Entry(zh: "正在检查更新…", en: "Checking for updates…")
        static let updateCurrent = Entry(zh: "已是最新版本", en: "You’re up to date")
        static let updateAvailable = Entry(zh: "有新版本可用", en: "Update available")
        static let updateInstall = Entry(zh: "下载并安装更新", en: "Download & Install")
        static let updateDownloadOnGitHub = Entry(zh: "前往 GitHub 下载", en: "Download on GitHub")
        static let updateViewOnGitHub = Entry(zh: "在 GitHub 查看", en: "View on GitHub")
        static let updateManualSigningNote = Entry(
            zh: "当前实例不是已安装的 Prism.app，无法在软件内自动替换。请前往 GitHub Releases 下载并核对 SHA256SUMS。",
            en: "This instance is not a packaged Prism.app, so automatic in-place replacement is unavailable. Download updates from GitHub Releases and verify SHA256SUMS."
        )
        static let updateInstallNote = Entry(
            zh: "更新包会先通过 SHA-256 与代码签名校验，再替换应用并自动重新启动；当前设置、历史数据与钥匙串均会保留。",
            en: "Updates are verified with SHA-256 and code-signature checks before the app is replaced and relaunched. Settings, history, and keychain items are preserved."
        )
        static let updateNotes = Entry(zh: "更新说明", en: "Release Notes")
        static let updateAvailablePrompt = Entry(zh: "新版本 %@ 可用", en: "Version %@ is available")
        static let updatePromptAction = Entry(zh: "查看更新", en: "View update")
        static let updateVersionTransition = Entry(zh: "当前版本 %@ → 新版本 %@", en: "Current %@ → New %@")
        static let updateDownloadingVersion = Entry(zh: "正在下载更新 %@…", en: "Downloading update %@…")
        static let updateVerifyingVersion = Entry(zh: "正在校验更新 %@…", en: "Verifying update %@…")
        static let updateInstallingVersion = Entry(zh: "正在安装 %@ 并重新启动…", en: "Installing %@ and restarting…")
        static let updateDownloading = Entry(zh: "正在下载更新…", en: "Downloading update…")
        static let updateVerifying = Entry(zh: "正在校验更新…", en: "Verifying update…")
        static let updateInstalling = Entry(zh: "正在安装并重新启动…", en: "Installing and restarting…")
        static let updateSavedInDownloads = Entry(zh: "已保存到下载目录", en: "Saved in Downloads")
        static let updateRetry = Entry(zh: "重试", en: "Retry")
        static let launchAtLogin = Entry(zh: "登录时启动", en: "Launch at login")
        static let appearance = Entry(zh: "外观", en: "Appearance")
        static let system = Entry(zh: "跟随系统", en: "System")
        static let light = Entry(zh: "浅色", en: "Light")
        static let dark = Entry(zh: "深色", en: "Dark")
        static let restoreDefaults = Entry(zh: "恢复默认设置…", en: "Restore defaults…")
        static let restoreQuestion = Entry(zh: "恢复 Prism 的默认设置？", en: "Restore Prism’s default settings?")
        static let restoreConfirm = Entry(zh: "恢复默认设置", en: "Restore defaults")
        static let quit = Entry(zh: "退出 Prism", en: "Quit Prism")
        static let displayMode = Entry(zh: "显示模式", en: "Display mode")
        static let preview = Entry(zh: "实时预览", en: "Live preview")
        static let onlyIcon = Entry(zh: "仅图标", en: "Icon only")
        static let aggregateIcon = Entry(zh: "图标 + 综合延迟", en: "Icon + combined latency")
        static let serviceIcon = Entry(zh: "图标 + %@ 延迟", en: "Icon + %@ latency")
        static let onlyLatency = Entry(zh: "仅延迟", en: "Latency only")
        static let menuHint = Entry(zh: "当前显示模式使用固定宽度。将指针移到菜单栏图标可查看完整状态。", en: "The current mode uses a fixed width. Hover over the menu bar item to see the full status.")
        static let noLatency = Entry(zh: "— ms", en: "— ms")
        static let compactWarning = Entry(zh: "异常", en: "Issue")
        static let enabledServices = Entry(zh: "启用服务", en: "Enabled services")
        static let schedule = Entry(zh: "采样频率", en: "Probe intervals")
        static let expandedInterval = Entry(zh: "展开间隔", en: "Popover open")
        static let collapsedInterval = Entry(zh: "收起间隔", en: "Popover closed")
        static let savingInterval = Entry(zh: "节能间隔", en: "Energy saving")
        static let timeout = Entry(zh: "单次超时阈值", en: "Probe timeout")
        static let seconds = Entry(zh: "%@ 秒", en: "%@ s")
        static let energySaving = Entry(zh: "启用节能模式", en: "Enable energy saving")
        static let channel = Entry(zh: "Antigravity 渠道", en: "Antigravity channel")
        static let production = Entry(zh: "生产 · cloudcode-pa", en: "Production · cloudcode-pa")
        static let daily = Entry(zh: "Daily · daily-cloudcode-pa", en: "Daily · daily-cloudcode-pa")
        static let proxySource = Entry(zh: "代理来源", en: "Proxy source")
        static let autoDiscover = Entry(zh: "自动发现 Mihomo", en: "Discover Mihomo automatically")
        static let manualController = Entry(zh: "手动本地控制器", en: "Manual local controller")
        static let systemProxy = Entry(zh: "系统代理", en: "System proxy")
        static let manualPort = Entry(zh: "手动代理端口", en: "Manual proxy port")
        static let observation = Entry(zh: "仅观察（降级）", en: "Observation only")
        static let controllerAddress = Entry(zh: "本地控制器地址", en: "Local controller address")
        static let controllerNote = Entry(zh: "输入 HTTP(S) 回环地址（localhost、127.0.0.1 或 [::1]）。", en: "Enter an HTTP(S) loopback address (localhost, 127.0.0.1 or [::1]).")
        static let badController = Entry(zh: "请输入不含凭据、查询或路径的 HTTP(S) 回环地址。", en: "Enter an HTTP(S) loopback address without credentials, query or path.")
        static let secret = Entry(zh: "控制器 Secret", en: "Controller secret")
        static let secretNote = Entry(zh: "Secret 单独保存在 macOS 钥匙串。", en: "The secret is stored separately in macOS Keychain.")
        static let secretConfigured = Entry(zh: "已配置 Secret", en: "Secret configured")
        static let secretMissing = Entry(zh: "未配置 Secret", en: "No secret configured")
        static let saveSecret = Entry(zh: "保存到钥匙串", en: "Save to Keychain")
        static let deleteSecret = Entry(zh: "清除 Secret…", en: "Remove secret…")
        static let deleteSecretConfirm = Entry(zh: "清除 Secret", en: "Remove secret")
        static let deleteSecretQuestion = Entry(zh: "清除已保存的控制器 Secret？", en: "Remove the saved controller secret?")
        static let proxyPort = Entry(zh: "代理端口", en: "Proxy port")
        static let proxyHost = Entry(zh: "代理主机", en: "Proxy host")
        static let badProxyPort = Entry(zh: "请输入 1 至 65535 之间的整数。", en: "Enter an integer from 1 to 65535.")
        static let badProxyHost = Entry(zh: "请输入主机名或 IP 地址。", en: "Enter a hostname or IP address.")
        static let icmp = Entry(zh: "入口 ICMP", en: "Entry ICMP")
        static let enableICMP = Entry(zh: "启用入口 ICMP 探测", en: "Enable entry ICMP probing")
        static let icmpProbeMode = Entry(zh: "探测模式", en: "Probe mode")
        static let icmpModeAutomatic = Entry(zh: "自动识别实际入口", en: "Automatic (verified entry)")
        static let icmpModeManual = Entry(zh: "手动授权入口（仅测配置端点）", en: "Manual authorized endpoint (configured endpoint only)")
        static let entryIPv4 = Entry(zh: "获准的入口 IPv4", en: "Authorized entry IPv4")
        static let icmpManualEndpointIPv4 = Entry(zh: "获准探测的端点 IPv4", en: "Authorized endpoint IPv4")
        static let icmpTrustLocalConfig = Entry(zh: "信任本机 Clash Verge 配置（只读）", en: "Trust local Clash Verge config (read-only)")
        static let icmpTrustLocalConfigNote = Entry(zh: "仅在你明确授权后，Prism 只读访问固定路径的 Clash Verge 配置，提取最少的节点名称/服务器/链字段，并与当前控制器选中的节点精确匹配以解析实际入口；不会修改配置、选择节点或展示配置内容。仅保存授权与范围，不保存公网 IP。", en: "Only after your explicit consent, Prism reads the fixed Clash Verge config read-only, extracts minimal node name/server/chain fields, and exact-matches the controller-selected node to resolve the active entry. It never modifies the config, selects nodes, or displays config contents. Consent and scope are persisted; raw public IPs are not.")
        static let icmpAuthorizationConfig = Entry(zh: "已授权来源：本机 Clash Verge 配置（只读）", en: "Authorization source: local Clash Verge config (read-only)")
        static let icmpNote = Entry(zh: "仅对明确获准且与实际入口匹配的 IPv4 生效。公网 IPv4 仅在当前会话中使用。", en: "Applies to an explicitly authorized IPv4 that matches the actual entry. Public IPv4 addresses are used for this session only.")
        static let icmpModeAutomaticNote = Entry(zh: "自动模式只使用直连的非回环上游 IPv4，或控制器只读元数据可靠映射出的实际入口。回环代理（如 127.0.0.1:7890）不会被当作远端入口；无法可靠识别时会显示 N/A。", en: "Automatic mode only uses a direct non-loopback upstream IPv4 or an actual entry reliably mapped from read-only controller metadata. A loopback proxy such as 127.0.0.1:7890 is never treated as a remote entry; Prism shows N/A when identification is unreliable.")
        static let icmpModeManualNote = Entry(zh: "手动模式只探测你明确授权填写的端点 IPv4，测量的是配置端点，不代表已核验实际代理路由，也不代表真实入口。", en: "Manual mode only probes the endpoint IPv4 you explicitly authorize. It measures the configured endpoint and does not verify the actual proxy route or claim to be the real entry.")
        static let icmpSessionNote = Entry(zh: "公网 IPv4 仅在当前会话中使用，不写入设置文件。回环、链路本地和组播地址不会被探测。", en: "Public IPv4 addresses are used for this session only and are not saved to settings. Loopback, link-local, and multicast addresses are never probed.")
        static let icmpStatus = Entry(zh: "当前状态", en: "Current status")
        static let icmpStatusAvailable = Entry(zh: "丢包率 %@ · %@ 个样本 · %@", en: "Loss %@ · %@ samples · %@")
        static let icmpStatusAuthorized = Entry(zh: "已授权：%@", en: "Authorized: %@")
        static let icmpStatusUnauthorized = Entry(zh: "未授权入口 IPv4", en: "No entry IPv4 authorized")
        static let icmpScopeVerifiedFull = Entry(zh: "测量范围：实际入口（直连上游或控制器元数据）", en: "Scope: verified entry (direct upstream or controller metadata)")
        static let icmpScopeConfiguredFull = Entry(zh: "测量范围：手动配置端点（未核验实际路由）", en: "Scope: configured endpoint (actual route not verified)")
        static let icmpDetailDisabled = Entry(zh: "开启后才会进行入口 ICMP 探测。", en: "Enable entry ICMP probing to collect samples.")
        static let icmpDetailEntryUnknown = Entry(zh: "未能从直连上游或控制器元数据可靠识别实际入口；回环代理地址不会被当作远端入口。可填写获准端点并改用“手动授权入口”模式。", en: "The actual entry could not be reliably identified from a direct upstream or controller metadata; a loopback proxy is never treated as a remote entry. Enter an authorized endpoint and switch to Manual authorized endpoint mode if appropriate.")
        static let icmpDetailAmbiguous = Entry(zh: "当前策略组、链式代理或负载均衡无法唯一确定上游入口；为避免误探测，Prism 不会发送 ICMP。", en: "The current selector, chain, or load-balancing rules do not identify one upstream entry. Prism sends no ICMP to avoid probing the wrong destination.")
        static let icmpDetailDirect = Entry(zh: "当前服务走直连路径，没有代理上游入口可供 ICMP 探测。", en: "The current route is direct and has no proxy upstream entry to probe.")
        static let icmpDetailNotPermitted = Entry(zh: "识别到的入口与已授权 IPv4 不一致，或尚未填写授权地址；Prism 不会探测未授权目标。", en: "The identified entry differs from the authorized IPv4, or no IPv4 is authorized. Prism never probes an unauthorized destination.")
        static let icmpDetailManualInvalid = Entry(zh: "手动模式需要填写明确授权的非回环单播 IPv4；回环、链路本地和组播地址不会被探测。", en: "Manual mode requires an explicitly authorized non-loopback unicast IPv4. Loopback, link-local, and multicast addresses are never probed.")
        static let icmpDetailTrustedConfigUnavailable = Entry(zh: "未找到或无法读取本机 Clash Verge 配置，或当前节点来自 provider、缺少可用的非回环 IPv4；Prism 不会猜测入口。", en: "The local Clash Verge config is missing/unreadable, or the active node is provider-backed or lacks a usable non-loopback IPv4. Prism does not guess an entry.")
        static let icmpDetailTrustedConfigAmbiguous = Entry(zh: "本机配置中存在重名节点、拨号链循环或无法唯一确定的映射；为避免误探测，Prism 不会发送 ICMP。", en: "The local config has duplicate names, a dialer cycle, or a mapping that is not unique. Prism sends no ICMP to avoid probing the wrong destination.")
        static let icmpDetailFiltered = Entry(zh: "连续未收到 ICMP 回复但 HTTPS 可达，可能是路径限速或阻断；应用层指标仍然有效。", en: "Repeated ICMP timeouts occurred while HTTPS remained reachable; the path may rate-limit or filter ICMP. Application metrics remain valid.")
        static let icmpDetailPermission = Entry(zh: "系统未允许创建非特权 ICMP 套接字；Prism 不会请求管理员权限。", en: "The system did not allow an unprivileged ICMP socket. Prism never requests administrator privileges.")
        static let icmpDetailOffline = Entry(zh: "本机网络离线，恢复联网后会重新采样。", en: "The local network is offline. Sampling resumes after connectivity returns.")
        static let icmpDetailAvailable = Entry(zh: "ICMP 探测按入口或配置端点独立测量，与应用层 HTTP 指标分开统计。", en: "ICMP probing is measured separately for the entry or configured endpoint and is independent of application HTTP metrics.")
        static let badIPv4 = Entry(zh: "请输入有效的点分十进制 IPv4 地址。", en: "Enter a valid dotted-decimal IPv4 address.")
        static let badICMPEntryIPv4 = Entry(zh: "请输入非回环、非链路本地、非组播的单播 IPv4 地址（不能是 127.0.0.1）。", en: "Enter a non-loopback, non-link-local, non-multicast unicast IPv4 address (127.0.0.1 is not allowed).")
        static let apply = Entry(zh: "应用", en: "Apply")
        static let cancel = Entry(zh: "取消", en: "Cancel")
        static let enableNotifications = Entry(zh: "启用通知", en: "Enable notifications")
        static let alerts = Entry(zh: "告警事件", en: "Alert events")
        static let serviceFailure = Entry(zh: "单服务连续异常", en: "Repeated failures for one service")
        static let allFailure = Entry(zh: "全部服务异常", en: "All services affected")
        static let highLatency = Entry(zh: "高延迟", en: "High latency")
        static let highFailure = Entry(zh: "高失败率", en: "High request failure rate")
        static let recovery = Entry(zh: "网络恢复", en: "Recovery")
        static let nodeChange = Entry(zh: "节点切换", en: "Node change")
        static let cooldown = Entry(zh: "通知冷却时间", en: "Notification cooldown")
        static let history = Entry(zh: "历史记录", en: "History")
        static let retention = Entry(zh: "数据保留", en: "Retention")
        static let noPersistence = Entry(zh: "关闭持久化", en: "Disable persistence")
        static let clearHistory = Entry(zh: "清空历史记录…", en: "Clear history…")
        static let clearConfirm = Entry(zh: "清空历史记录", en: "Clear history")
        static let clearQuestion = Entry(zh: "清空 Prism 的历史记录？", en: "Clear Prism’s probe history?")
        static let clearWarning = Entry(zh: "此操作无法撤销。", en: "This action cannot be undone.")
        static let exportDiagnostics = Entry(zh: "导出脱敏诊断报告…", en: "Export sanitized diagnostics…")
        static let privacyNote = Entry(zh: "Prism 只读观察代理状态并向服务端点发出探测请求。历史与诊断报告仅包含 Prism 的探测记录，凭据存放于 macOS 钥匙串。", en: "Prism reads proxy status and probes service endpoints. History and diagnostics contain Prism probe records only. Credentials are stored in macOS Keychain.")
        static let version = Entry(zh: "版本", en: "Version")
        static let bundleID = Entry(zh: "Bundle ID", en: "Bundle ID")
        static let demo = Entry(zh: "演示模式", en: "Demo mode")
        static let catSuccess = Entry(zh: "响应正常", en: "Response OK")
        static let catRedirect = Entry(zh: "重定向", en: "Redirect")
        static let catAuth = Entry(zh: "需要认证", en: "Authentication required")
        static let catBlocked = Entry(zh: "访问受限（403）", en: "Access blocked (403)")
        static let catNotFound = Entry(zh: "路径不存在", en: "Path not found")
        static let catMethod = Entry(zh: "方法不支持", en: "Method not allowed")
        static let catRateLimit = Entry(zh: "请求限流（429）", en: "Rate limited (429)")
        static let catServer = Entry(zh: "服务端错误", en: "Server error")
        static let catDNS = Entry(zh: "DNS 解析失败", en: "DNS resolution failed")
        static let catTLS = Entry(zh: "TLS 握手失败", en: "TLS handshake failed")
        static let catTCP = Entry(zh: "TCP 连接失败", en: "TCP connection failed")
        static let catProxy = Entry(zh: "代理连接失败", en: "Proxy connection failed")
        static let catSleep = Entry(zh: "系统休眠", en: "System sleeping")
        static let catUserCancel = Entry(zh: "用户取消", en: "Cancelled by user")
        static let catSwitchCancel = Entry(zh: "切换节点取消", en: "Cancelled due to route change")
        static let catChallenge = Entry(zh: "人机挑战", en: "Edge challenge")
        static let catIntercept = Entry(zh: "网络拦截 / 认证门户", en: "Interception / captive portal")
        static let catDrift = Entry(zh: "端点契约漂移", en: "Endpoint contract drift")
        static let catRedirectAnomaly = Entry(zh: "重定向异常", en: "Unexpected redirect")
        static let catNonstandard = Entry(zh: "非标准可达响应", en: "Nonstandard reachable response")
    }

    let language: PrismLanguage

    var isEnglish: Bool {
        switch language {
        case .simplifiedChinese: false
        case .english: true
        case .system: !(Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true)
        }
    }

    var locale: Locale { Locale(identifier: isEnglish ? "en" : "zh-Hans") }

    func callAsFunction(_ entry: Entry, _ arguments: String...) -> String {
        let template = isEnglish ? entry.en : entry.zh
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: locale, arguments: arguments.map { $0 as NSString })
    }

    func service(_ service: ServiceID) -> String {
        service == .antigravity ? "Antigravity" : service.displayName
    }

    func range(_ range: ChartTimeRange) -> String {
        switch range {
        case .fiveMinutes: self(.fiveMinutes)
        case .fifteenMinutes: self(.fifteenMinutes)
        case .oneHour: self(.oneHour)
        case .twentyFourHours: self(.twentyFourHours)
        }
    }

    func menuMode(_ mode: MenuBarDisplayMode) -> String {
        switch mode {
        case .iconOnly: self(.onlyIcon)
        case .iconAndAggregate: self(.aggregateIcon)
        case .latencyOnly: self(.onlyLatency)
        case .iconAndChatGPT: self(.serviceIcon, service(.chatgpt))
        case .iconAndClaude: self(.serviceIcon, service(.claude))
        case .iconAndGemini: self(.serviceIcon, service(.gemini))
        case .iconAndAntigravity: self(.serviceIcon, service(.antigravity))
        }
    }

    func category(_ category: ProbeOutcomeCategory) -> String {
        if !isEnglish { return category.displayNameZH }
        return switch category {
        case .success2xx: self(.catSuccess)
        case .redirect3xx: self(.catRedirect)
        case .authRequired401: self(.catAuth)
        case .policyBlocked403: self(.catBlocked)
        case .notFound404: self(.catNotFound)
        case .methodNotAllowed405: self(.catMethod)
        case .rateLimited429: self(.catRateLimit)
        case .serverError5xx: self(.catServer)
        case .dnsFailed: self(.catDNS)
        case .tlsFailed: self(.catTLS)
        case .tcpFailed: self(.catTCP)
        case .proxyConnectionFailed: self(.catProxy)
        case .timeout: self(.chartTimeOut)
        case .localOffline: self(.offline)
        case .systemSleeping: self(.catSleep)
        case .userCancelled: self(.catUserCancel)
        case .routeSwitchCancelled: self(.catSwitchCancel)
        case .edgeChallenge: self(.catChallenge)
        case .intercepted: self(.catIntercept)
        case .endpointDrift: self(.catDrift)
        case .redirectAnomaly: self(.catRedirectAnomaly)
        case .nonStandardReachable: self(.catNonstandard)
        }
    }

    func grade(_ grade: QualityGrade) -> String {
        if !isEnglish { return PrismFormat.gradeLabel(grade) }
        return switch grade {
        case .excellent: self(.excellent)
        case .good: self(.good)
        case .fair: self(.fair)
        case .poor: self(.poor)
        case .critical: self(.critical)
        }
    }

    func scoreState(_ state: StabilityScoreState) -> String {
        if !isEnglish { return PrismFormat.scoreDescription(state) }
        return switch state {
        case let .scored(score, grade, _, low): "\(score)/100 · \(self.grade(grade))" + (low ? " · \(self(.scoreLowP95))" : "")
        case let .sampling(count, required): self(.samplingProgress, String(count), String(required))
        case let .unavailable(reason): self(.scoreUnavailable) + " · " + self(reason == .localNetworkOffline ? .offline : .proxyUnavailable)
        }
    }

    func role(_ role: EndpointRole) -> String {
        switch role {
        case .website: self(.website)
        case .apiGateway: self(.apiGateway)
        case .authService: self(.authService)
        }
    }

    func evidence(_ level: RouteEvidenceLevel) -> String {
        switch level {
        case .verifiedConnection: self(.verified)
        case .inferredRule: self(.inferred)
        case .unknown: self(.unknownPath)
        }
    }

    func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale))
    }

    func relative(_ date: Date, to dateNow: Date) -> String {
        if abs(date.timeIntervalSince(dateNow)) < 10 { return self(.relativeNow) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: dateNow)
    }
}

private struct PrismStringsKey: EnvironmentKey {
    static let defaultValue = PrismStrings(language: .simplifiedChinese)
}

extension EnvironmentValues {
    var prismStrings: PrismStrings {
        get { self[PrismStringsKey.self] }
        set { self[PrismStringsKey.self] = newValue }
    }
}

public extension View {
    func prismLanguage(_ language: PrismLanguage) -> some View {
        environment(\.prismStrings, PrismStrings(language: language))
    }
}
