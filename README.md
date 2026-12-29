# Prism（棱镜）

Prism 是一款原生 macOS 菜单栏应用，专注于两件相互独立、互相印证的事：

1. **本地网络质量观测**：只读观察当前代理路径访问 **ChatGPT、Claude、Gemini、Google Antigravity** 四个 AI 服务时的延迟、稳定性评分、抖动、失败率与阶段耗时。
2. **官方服务状态中心**：读取公开官方状态源，展示组件状态、活动事故、7/30/90 天历史状态条，并与本地探测结果进行**本地 × 官方交叉诊断**。

Prism 不是代理客户端，也不修改任何代理配置、系统代理、TUN、DNS、IPv6 或系统路由。所有测量、统计与历史存储均在本地完成，无云端遥测或追踪。

> 当前发布候选版本：**Prism 1.2.6 (build 11)** · 目标仓库：`JQBuilds/Prism` · 架构：`arm64`

---

## 1.2.6 核心更新

- **顶部状态栏堆叠布局重心优化**：调整“标志 + 延迟下方三灯”模式的垂直排版，根据状态栏高度（22/24 pt）动态平衡顶部留白、数字与状态灯间距及底部边距，改善 `1157 ms` 等四位毫秒读数偏高紧贴顶边的问题，并保持既有宽度档位与右对齐契约。
- **液态玻璃对比度增强**：为弹窗增加克制的自适应语义半透明衬底（降低透明度关闭时为 `.windowBackgroundColor` 的 76% 不透明度），解决浅色外观在深色终端上方或深色外观在亮色页面上方时文字、坐标轴、分割线与最新点描边对比度过低的问题。
- **消除交叉诊断文案矛盾与指标清晰度提升**：当本地连接仍可达但存在延迟升高或评分下降时，“本地 × 官方诊断”不再误报“本地网络与官方状态均正常”，改为准确显示“本地可达但延迟偏高，官方状态正常” / “本地可达但需关注，官方状态正常”（英文同步精简为单行不截断文案）；健康区“异常”标签明确为“异常服务”，低稳定性评分（<75 橙、<50 红）与偏高 ICMP 丢包率（≥10% 橙、≥20% 红）增加克制的语义着色。
- **延迟趋势图排版优化**：3 个服务默认使用等宽 3 列双行紧凑图例卡片，消除原本 2 列布局下的孤儿半行并节省约 21 pt 垂直高度；增大底部超时/失败事件标记泳道间距并略微增强网格与刻度对比度。

---

## 1.2.5 核心更新

- **加宽服务概览迷你趋势线**：将 ChatGPT、Claude、Gemini 等服务概览行中的彩色延迟迷你趋势线宽度由 `50 pt` 调整为 `82 pt`（绘图宽度约 `1.76×`、组件宽度约 `1.64×`），充分利用服务名与右侧延迟指标之间的留白，让短时波动、缺口断点与最新点更易辨认。
- **保持原有视觉契约**：迷你趋势线高度（`16 pt`）、描边粗细、柔和渐变、最新点光晕、数据语义、面板宽度（`392 pt`）、字号层级及右侧延迟/状态对齐保持不变，并为所有同类服务行与无样本/停用槽位统一使用相同宽度。
- **窄宽度与官方徽章兼容**：当同时存在官方状态徽章或超长本地化节点名称且单行无法完整容纳服务名时，自动将官方徽章与副标题分行排版，避免文字裁切、省略号堆叠或与迷你趋势线重叠；新增浅色/深色、中英文与边界样本回归测试。

---

## 1.2.4 核心更新

- **节点切换更快、更稳**：控制器只读轮询缩短至 1.5 秒（节能模式 2 秒），选择器/路由变化可在 1–2 秒内被检测；切换时立即分离并取消旧探测代际，迟到结果在调度器与应用层均被拒绝，不再污染图表、历史或统计；新节点立即开始冷启动采样。单次控制器瞬时读取失败保留上次选择，不产生误重置；真实变化只重置受影响服务一次。
- **全新图表与迷你趋势线**：主延迟趋势图采用圆角描边、克制的半透明渐变面积、细虚线网格、清晰坐标轴、自适应两列图例（含最新延迟）、最新点标记与更精细的路径切换/事件标识；服务行迷你趋势线改为圆角折线、柔和渐变、最新点光晕，保持真实样本与断点，不跨缺口连线。支持浅色/深色、紧凑布局与中英文，无文字裁切。
- **ICMP 入口授权与本地可信配置（显式选择加入）**：新增“信任本机 Clash Verge 配置（只读）”开关。仅在用户明确授权后，只读访问固定路径 `~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml`，提取最少的节点名称/服务器/链字段，与当前控制器选中的实际第一跳精确匹配（含 `dialer-proxy` 链）；对 provider、重名节点、循环、直连、缺失配置、非 IPv4/回环地址保守返回明确 N/A。仅持久化模式与授权范围，不持久化公网 IP；真实目标变化时重置样本，手动授权模式继续作为回退。不修改任何 VPN/节点选择、路由、防火墙、DNS、控制器权限或凭据，也不在公开代码、日志或诊断中输出真实节点/配置。
- **修复软件内更新安装卡住**：更新安装改用与 SIGTERM 相同的顶层 RunLoop 终止调度（`CFRunLoopPerformBlock` + `CFRunLoopWakeUp`），避免 `NSApplication.terminate` 在 `.terminateLater` 模式下与主 actor 回复互相等待的死锁；安装助手采用有界等待与启动校验标记文件，只有确认新版本进程实际启动后才删除回滚备份，失败自动恢复旧包并重新打开。新增隔离的真实打包 A→B 更新/回滚测试（独立 fixture Bundle ID、临时数据目录与模拟版本资源）。

> 说明：本地可信配置为只读选择加入功能，不会自动选择节点或修改 Clash 配置；如果当前节点来自 provider、配置缺失或映射不唯一，Prism 会保持诚实的 N/A 状态并提示手动授权模式。

---

## 1.2.3 核心更新

- **修复入口 ICMP 在回环代理（Clash/Mihomo 系统代理 `127.0.0.1:7890`）下始终显示 N/A / 尚未识别入口的问题**：不再要求所有探测传输都必须是单一非回环 IPv4，也不再静默把回环地址当作远端入口。
- **自动识别实际入口**：优先使用直连的非回环上游 IPv4；对于回环代理，仅当只读控制器元数据可靠映射出当前实际上游入口（含 selector / fallback / url-test / relay / `dialer-proxy` 链）时才探测。无法可靠识别、映射不唯一、直连路径或入口与授权地址不一致时，保守返回明确的 N/A 原因，不探测未授权目标。
- **显式手动授权入口模式**：自动识别不可用时，可切换到“手动授权入口（仅测配置端点）”并填写获准的非回环单播 IPv4；界面明确标注其测量范围是配置端点、不验证实际代理路由。
- **更清晰的界面与状态**：设置页展示探测模式、授权入口、当前状态、样本数与测量范围；面板与详情页在丢包率/采样中旁标注“实际入口”或“配置端点（未核验路由）”，并为入口未识别、映射不唯一、直连路径、未授权、手动端点无效、ICMP 限速/阻断等提供中英文说明。
- **状态与隐私**：入口、模式、授权地址、路径或网络变化时重置 ICMP 样本；保留非特权、限速的 ICMP 探测；诊断导出仅包含模式与“是否已授权”布尔值，不包含真实节点、服务器地址或私有配置。
- **保留 1.2.2 的软件内更新、签名校验、回滚与设置保留能力，以及 1.2.1 的界面修复。**

> 说明：真实 Mihomo `/proxies` 元数据通常不暴露节点服务器地址，因此自动模式在这些环境下会诚实显示“尚未识别入口”，此时请使用明确授权的手动模式测量你配置的入口端点。

---

## 1.2.0 核心更新

- **极简黑白几何 Prism 标志**：重构为统一轮廓的 3D 三棱镜几何标志（亮面实心 + 暗面负空间切面），在 16–18 pt 菜单栏尺寸下依然清晰可辨。App `.icns`、弹窗左上角图标与菜单栏模板图标共用同一套确定性矢量几何；菜单栏使用 `isTemplate = true` 自动适配系统明暗外观与选中反白。
- **贴齐菜单栏底线的浮动面板**：StatusItem 面板模拟 macOS 系统声音菜单样式，无锚点箭头，顶部贴齐菜单栏底线（消除约 6 pt / 12 px@2x 空隙），自图标向右下展开并向屏幕边缘夹紧；详页切换、加载态、实时刷新、窄屏、非主屏、自动隐藏菜单栏及转屏/分辨率变化时保持几何稳定不漂移。
- **系统声音菜单比例排版**：保持既有分区与无卡片连续 Liquid Glass 表面，统一字体层级（主标题 15 pt semibold、正文与核心读数 13 pt、分组标题与辅助信息 11–12 pt）、14 pt 外边距对齐、基线及右列数字宽度。
- **软件内更新**：默认对 `JQBuilds/Prism` 每日自动检查更新（可在设置中关闭，也支持右键菜单或设置页手动检查），具备严格的语义化版本比较与 HTTPS 来源白名单；发现新版本后在面板与“设置 → 关于 → 软件更新”中展示版本号与更新说明，可一键下载并安装。安装包先经 SHA-256、受限解压与代码签名策略校验，再由独立助手替换 `.app` 并自动重新启动；检查失败或网络异常不会影响监测主流程，当前设置、历史数据与钥匙串保持不变。

---

## 核心特性

- **原生 macOS 菜单栏体验**：Swift 6 / SwiftUI / AppKit `LSUIElement` 应用，采用 Liquid Glass 材质，支持浅色、深色与跟随系统，适配“降低透明度”“减弱动态效果”“增强对比度”与 VoiceOver。
- **可定制菜单栏**：极简三棱镜模板 Logo（紧凑 16 pt / 标准 17 pt）+ 实时延迟 + 独立官方状态灯（单灯 / 横排多灯 / 2×2 矩阵），带宽度迟滞防抖；本地异常仅通过延迟文字警示呈现，不污染官方状态灯。
- **AI 官方服务状态中心**：覆盖 OpenAI、Claude、Google Gemini 与 Google Antigravity（企业版及依赖项；个人版如实标注无独立官方源）；支持三级展开、7/30/90 天 Canvas 历史条、三口径可用率隔离与事故详情。
- **真实代理路径识别与节点隔离**：只读读取本机 Mihomo 控制器（Unix Socket 或回环 HTTP）及系统代理状态，区分“实测连接路径 / 推断路径 / 路径未知”；路由变化时轮换 `RouteEpochID` 隔离新旧连接与统计。
- **透明稳定性评分**：0–100 分，至少 10 个有效完成样本才计分；五分项加权与可靠性上限可解释，不把采样中或本机离线伪装成 0 分或 100 分。
- **入口 ICMP 探测（非特权、限速）**：仅测量已授权且可可靠识别的实际入口，或用户显式授权的手动配置端点；不会探测未授权目标，不会将回环代理当作远端入口，也不会请求管理员权限。
- **本地隐私**：本地延迟历史与官方状态观测分别保存在 `~/Library/Application Support/Prism/`，控制器 Secret 仅存 macOS 钥匙串；支持一键导出脱敏诊断报告。

---

## 环境要求

| 项目 | 要求 |
| --- | --- |
| 系统 | macOS 26 及以上 |
| 架构 | Apple Silicon（`arm64`） |
| 工具链 | Apple Swift 6.2+、macOS SDK 26+（Command Line Tools 或 Xcode） |
| 外部依赖 | 无第三方运行时依赖，仅使用系统框架与系统 `libsqlite3` |

---

## 构建、测试与离线演示

在仓库根目录执行：

```sh
# 1. 调试构建 / Release 构建
./Scripts/build.sh
./Scripts/build.sh release

# 2. 运行全部 Swift Testing 单元测试与回归测试
./Scripts/test.sh

# 3. 确定性重建黑白几何 AppIcon.icns
swift Scripts/GenerateAppIcon.swift /tmp/Prism.iconset
iconutil -c icns /tmp/Prism.iconset -o Resources/AppIcon.icns
rm -rf /tmp/Prism.iconset

# 4. 启动纯离线合成演示模式（不读取真实代理、节点或凭据）
./.build/debug/Prism --ui-demo-capture anomaly --appearance dark
./.build/debug/Prism --ui-demo-capture detail --appearance light
./.build/debug/Prism --ui-demo-capture serviceStatusDegraded --appearance dark
```

---

## Release 打包流程（arm64）

```sh
./Scripts/package.sh
```

可选参数：
- `./Scripts/package.sh --regenerate-icon`：打包前先由 `Scripts/GenerateAppIcon.swift` 重建 `Resources/AppIcon.icns`。
- `PRISM_SIGN_IDENTITY="Developer ID Application: ..." ./Scripts/package.sh`：在具备有效 Developer ID 证书时，自动启用 `--timestamp --options runtime` 的自底向上签名（不使用已弃用的 `codesign --deep`）。

打包完成后会在 `dist/` 生成并校验以下交付物：

- `dist/Prism.app`
- `dist/Prism-1.2.6-macOS-arm64.dmg`
- `dist/Prism-1.2.6-macOS-arm64.zip`
- `dist/SHA256SUMS.txt`

验证校验和：

```sh
(cd dist && shasum -a 256 -c SHA256SUMS.txt)
```

---

## 自动更新、签名与公证说明（诚实声明）

### 更新检查机制

- 默认检查仓库为 `JQBuilds/Prism`（可在“设置 → 关于 → 软件更新”中查看或修改）。
- 默认开启每日自动检查更新，用户可随时关闭开关，也可通过右键菜单或“关于”页手动触发“检查更新”。
- 仅允许访问白名单 HTTPS 域名（`api.github.com`、`github.com`、`objects.githubusercontent.com`、`release-assets.githubusercontent.com`），跳过 draft / prerelease，使用严格语义化版本比较；网络或接口异常不影响监测主流程。

### 下载、校验与安装策略

1. **来源与完整性**：仅从白名单 HTTPS 域名下载发布包与 `SHA256SUMS.txt`，先核对压缩包的 SHA-256，再在私有临时目录中受限解压并逐项检查条目（拒绝越界符号链接与异常文件类型）。
2. **签名与身份**：
   - 当前应用为 **Apple Developer ID Application** 签名时，候选安装包必须同为 Developer ID 签名、`TeamIdentifier` 一致、Bundle ID 一致、版本严格更新，并通过只读 Gatekeeper 校验（`spctl --assess --type execute`）；
   - 当前应用为 **ad-hoc 签名（`-`）** 的已打包 `.app` 时，候选安装包必须严格通过 `codesign` 校验，且为同 Bundle ID 的 ad-hoc 构建，或已公证的 Developer ID 构建，版本严格更新；
   - 未打包运行（如 `swift run`）或签名无法验证时，不执行自动替换，界面回退为 **“前往 GitHub 下载”**。
3. **安装与数据保留**：安装仅替换已安装的 `Prism.app` 包体，不修改 `~/Library/Application Support/Prism/` 中的历史数据、`UserDefaults` 设置与钥匙串凭据；替换前将旧版本移动到备份目录，替换失败自动回滚，成功后自动重新启动新版本并清理备份。
4. 全程**不清除 `com.apple.quarantine`**、**不绕过 Gatekeeper**；临时下载与暂存文件位于 `Application Support/Prism/Updates/`，不会触碰用户数据。

**当前状态**：本机发布候选构建使用本地 **ad-hoc 签名（`-`）**，未持有 Apple Developer ID 证书，也未经 Apple 公证。因此自动安装仅接受通过 SHA-256 与 `codesign` 严格校验的同类别安装包（或已公证的 Developer ID 构建）；在其他 Mac 上首次打开 ad-hoc 构建时，macOS Gatekeeper 可能提示“无法验证开发者”，这是预期安全行为。

---

## 目录结构

```text
Prism-Public-Release/
├── Package.swift                  # SwiftPM 清单（Swift 6.2，macOS 26+）
├── README.md                      # 项目说明、更新与签名策略、构建与发布流程
├── Resources/
│   ├── Info.plist                 # Bundle 配置（v1.2.6, build 11, JQBuilds/Prism）
│   └── AppIcon.icns               # 极简黑白几何三棱镜应用图标
├── Scripts/
│   ├── GenerateAppIcon.swift      # 确定性矢量图标构建脚本（与 PrismBrandMark 同源几何）
│   ├── build.sh                   # Debug / Release 构建
│   ├── test.sh                    # Swift Testing 全量测试
│   └── package.sh                 # arm64 .app / DMG / ZIP / SHA256SUMS 打包脚本
├── Sources/
│   ├── PrismApp/                  # 应用生命周期、StatusItem 面板、协调器、更新与签名校验
│   ├── PrismCore/                 # 核心模型、设置、更新策略、官方状态契约、脱敏工具
│   ├── PrismMetrics/              # 延迟统计、稳定性评分、诊断与趋势序列
│   ├── PrismNetworking/           # 探测引擎、调度器、网络路径观察、非特权 ICMP
│   ├── PrismProxy/                # Mihomo 只读客户端与路由解析
│   ├── PrismServiceStatus/        # 官方状态源适配、聚合、历史与交叉诊断
│   ├── PrismStorage/              # 本地 SQLite 历史库、官方状态库、Keychain、脱敏导出
│   └── PrismUI/                   # Liquid Glass 面板、品牌标志、菜单栏视图、图表、设置
├── Tests/                         # 覆盖 8 个模块的 Swift Testing 单元与回归测试
└── dist/                          # 本地打包输出（已被 .gitignore 忽略）
```
