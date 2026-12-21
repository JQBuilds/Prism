# Prism（棱镜）

Prism 是一款原生 macOS 菜单栏应用，专注于两件相互独立、互相印证的事：

1. **本地网络质量观测**：只读观察当前代理路径访问 **ChatGPT、Claude、Gemini、Google Antigravity** 四个 AI 服务时的延迟、稳定性评分、抖动、失败率与阶段耗时。
2. **官方服务状态中心**：读取公开官方状态源，展示组件状态、活动事故、7/30/90 天历史状态条，并与本地探测结果进行**本地 × 官方交叉诊断**。

Prism 不是代理客户端，也不修改任何代理配置、系统代理、TUN、DNS、IPv6 或系统路由。所有测量、统计与历史存储均在本地完成，无云端遥测或追踪。

> 当前发布候选版本：**Prism 1.2.0 (build 5)** · 目标仓库：`JQBuilds/Prism` · 架构：`arm64`

---

## 1.2.0 核心更新

- **极简黑白几何 Prism 标志**：重构为统一轮廓的 3D 三棱镜几何标志（亮面实心 + 暗面负空间切面），在 16–18 pt 菜单栏尺寸下依然清晰可辨。App `.icns`、弹窗左上角图标与菜单栏模板图标共用同一套确定性矢量几何；菜单栏使用 `isTemplate = true` 自动适配系统明暗外观与选中反白。
- **贴齐菜单栏底线的浮动面板**：StatusItem 面板模拟 macOS 系统声音菜单样式，无锚点箭头，顶部贴齐菜单栏底线（消除约 6 pt / 12 px@2x 空隙），自图标向右下展开并向屏幕边缘夹紧；详页切换、加载态、实时刷新、窄屏、非主屏、自动隐藏菜单栏及转屏/分辨率变化时保持几何稳定不漂移。
- **系统声音菜单比例排版**：保持既有分区与无卡片连续 Liquid Glass 表面，统一字体层级（主标题 15 pt semibold、正文与核心读数 13 pt、分组标题与辅助信息 11–12 pt）、14 pt 外边距对齐、基线及右列数字宽度。
- **软件更新自动检查与安全签名策略**：默认对 `JQBuilds/Prism` 每日自动检查更新（可在设置中关闭，也支持手动检查），具备严格的语义化版本比较、HTTPS 来源白名单、SHA-256 校验与代码签名校验；检查失败不会影响当前运行的监测程序。鉴于当前构建未持有 Apple Developer ID 签名与公证，已禁用下载后自动替换，发现新版本时引导前往 GitHub Releases 手动下载并核对 `SHA256SUMS.txt`。

---

## 核心特性

- **原生 macOS 菜单栏体验**：Swift 6 / SwiftUI / AppKit `LSUIElement` 应用，采用 Liquid Glass 材质，支持浅色、深色与跟随系统，适配“降低透明度”“减弱动态效果”“增强对比度”与 VoiceOver。
- **可定制菜单栏**：极简三棱镜模板 Logo（紧凑 16 pt / 标准 17 pt）+ 实时延迟 + 独立官方状态灯（单灯 / 横排多灯 / 2×2 矩阵），带宽度迟滞防抖；本地异常仅通过延迟文字警示呈现，不污染官方状态灯。
- **AI 官方服务状态中心**：覆盖 OpenAI、Claude、Google Gemini 与 Google Antigravity（企业版及依赖项；个人版如实标注无独立官方源）；支持三级展开、7/30/90 天 Canvas 历史条、三口径可用率隔离与事故详情。
- **真实代理路径识别与节点隔离**：只读读取本机 Mihomo 控制器（Unix Socket 或回环 HTTP）及系统代理状态，区分“实测连接路径 / 推断路径 / 路径未知”；路由变化时轮换 `RouteEpochID` 隔离新旧连接与统计。
- **透明稳定性评分**：0–100 分，至少 10 个有效完成样本才计分；五分项加权与可靠性上限可解释，不把采样中或本机离线伪装成 0 分或 100 分。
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
- `dist/Prism-1.2.0-macOS-arm64.dmg`
- `dist/Prism-1.2.0-macOS-arm64.zip`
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

### 签名与自动替换限制

安全的“下载后自动替换应用”要求同时满足以下前提：

1. 当前运行的应用与新版本安装包均使用同一有效的 **Apple Developer ID Application** 证书签名（非 ad-hoc，且 `TeamIdentifier` 一致）；
2. 新版本安装包通过 **Apple 公证（Notarization）** 及只读 Gatekeeper 校验（`spctl --assess --type execute`），全程**不清除 `com.apple.quarantine`**、**不绕过 Gatekeeper**。

**当前状态**：本机发布候选构建使用本地 **ad-hoc 签名（`-`）**，未持有 Apple Developer ID 证书，也未经 Apple 公证。因此：

- Prism 已在代码层强制禁用自动下载替换，不存在任何未验证签名的下载执行链；
- 检测到新版本后，界面提供 **“前往 GitHub 下载”**，由用户在 GitHub Releases 手动下载 DMG/ZIP 并核对 `SHA256SUMS.txt`；
- 待后续具备正式 Developer ID 证书与公证流程后，再启用经完整签名与公证验证的安全自动安装。
- 在其他 Mac 上首次打开 ad-hoc 构建时，macOS Gatekeeper 可能提示“无法验证开发者”，这是预期安全行为。

---

## 目录结构

```text
Prism-Public-Release/
├── Package.swift                  # SwiftPM 清单（Swift 6.2，macOS 26+）
├── README.md                      # 项目说明、更新与签名策略、构建与发布流程
├── Resources/
│   ├── Info.plist                 # Bundle 配置（v1.2.0, build 5, JQBuilds/Prism）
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
