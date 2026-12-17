<div align="center">
  <img src="docs/assets/clipo-icon.png" width="112" height="112" alt="Clipo 应用图标" />

  <h1>Clipo</h1>

  <p>
    <strong>极致轻量的纯原生 Swift macOS 历史剪贴板工具。</strong><br />
    零冗余功能、零第三方依赖、微秒级模糊搜索与 Raycast 级全键盘交互体验。
  </p>

  <p>
    <a href="README.md">English</a> &nbsp;|&nbsp;
    <strong>简体中文</strong> &nbsp;|&nbsp;
    <a href="README.zh-TW.md">繁體中文</a> &nbsp;|&nbsp;
    <a href="README.ja.md">日本語</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+" />
    <img src="https://img.shields.io/badge/应用体积-~4%20MB-2ea44f?style=flat-square" alt="应用体积 ~4 MB" />
    <img src="https://img.shields.io/badge/外部依赖-0-007ACC?style=flat-square" alt="零外部依赖" />
    <img src="https://img.shields.io/badge/多语言-EN%20%7C%20简%20%7C%20繁%20%7C%20日本語-6f42c1?style=flat-square" alt="四语言支持" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
</div>

---

## 界面预览

<p align="center">
  <img src="docs/assets/screenshot-light.png" width="760" alt="Clipo 浅色模式 — 左右分栏与色值快捷预览" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-dark-actions.png" width="760" alt="Clipo 深色模式 — ⌘K 快捷动作菜单与 JSON 格式化" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-settings.png" width="560" alt="Clipo 偏好设置 — 快捷键预设、粘贴行为与四语言切换" />
</p>

---

## 为什么做 Clipo？

如果你非常喜欢 Raycast 的剪贴板历史，但又不想为了这一个功能常驻一个几百 MB 的庞大启动器，**Clipo** 就是为你准备的极简平替。

Clipo 只专注做好**历史剪贴板**这一件事：常驻菜单栏、空闲 **0.0% CPU**、呼出浮窗时**原应用输入框绝不失焦**，搜索、预览、回车自动粘贴一气呵成。

---

## 实测性能指标

基于 Apple Silicon（`Release` 构建，1,000 条历史记录实测）：

| 性能维度 | 实测结果 | 技术方案 |
| :--- | :---: | :--- |
| **安装包体积** | **~4.0 MB** | 100% 原生 Swift + SwiftUI + AppKit + 系统 SQLite，**零第三方依赖** |
| **1,000 条模糊搜索** | **0.005 ms**（5 微秒） | 零拷贝 ARM64 SIMD `memchr` + 轻量排序键（**比热缓存 SQLite 快 48 倍**） |
| **渐进输入检索延迟** | **44.7 µs** | 渐进式结果集剪枝，按键仅扫描上次命中候选集 |
| **新复制增量入库** | **0.003 ms**（3 微秒） | 全后台硬件 `ImageIO` 转码（主线程 `< 0.3 ms`）+ O(1) 内存增量直推 |
| **后台空闲 CPU** | **0.0%** | 自适应剪贴板轮询（连续复制 `0.2s` 捕捉 → 空闲自动回落 `0.5s` 省电） |
| **截图预览与缩放** | **~0 ms / 120Hz** | `ImageIO` 960px 降采样 + 帧级合并刷新 LRU + 单次 GPU Path 棋盘格绘制 |

---

## 核心特性

- **Raycast 风格无焦点抢占浮窗（`740 × 470`）**
  - 支持在任意桌面与全屏 App 上方直接呼出，**原输入框完全不失焦**，回车即刻自动粘贴回光标处。
  - 清透浅色 / 深邃暗黑双主题毛玻璃质感，隐藏旧式粗滚动条，配合 `Equatable` 局部重绘实现 120Hz 丝滑滚动。
- **毫秒级全能搜索**
  - 支持模糊匹配与列表关键词高亮。
  - **`@应用名` 定向过滤**：输入 `@wechat`、`@chrome swift`、`@xcode` 精准按来源 App 筛选。
  - **免切输入法中文拼音 / 首字母直搜**：英文输入状态下直接敲 `lsjtb` 或 `jiantieban` 即可搜到「历史剪贴板」。
- **全格式剪贴板支持**
  - **文本与代码**：自动识别代码并卡片化等宽展示，实时统计字符数与行数。
  - **十六进制色值**：自动识别 `#38BDF8` / `#RRGGBBAA` 显示色块，支持一键复制 **RGB / HSL**。
  - **网页链接**：显示域名卡片、支持 `⌘O` 浏览器打开与 **一键清理跟踪参数**（`utm_*`、`fbclid`、`spm`、`vd_source` 等）。
  - **图片截图**：自动去重与缩略图缓存、透明棋盘格预览，写入 `public.png` + `public.file-url` + 懒加载 `public.tiff`（完美兼容微信 / Chrome / Electron / Slack / Notion），支持 `⌘S` 另存为 PNG。
  - **多文件**：支持多文件复制、`⌘O` 在访达中显示或一键复制纯路径。
- **桌面自由悬浮置顶卡片、精选配色、竖排吸附 & 悬浮收纳圆球（`⌘T`）**
  - 支持将剪贴板历史中的**单个或多个**条目（文本、链接、色值、截图、文件）弹出为**置顶悬浮便签**，自由漂浮在所有软件及全屏应用最上层。
  - **5 套精选标题栏配色组合**：偏好设置 →「悬浮卡片」内置 **莫兰迪柔调 / 职场高级商务 / 校园美学·鲜活 / 校园美学·柔光便签 / 极简原生** 5 套色卡组合实时热切换；每弹出一张卡片自动顺延不同颜色，点击标题栏调色盘图标还可随时单独换色。
  - **自由缩放 & 一键统一大小竖排吸附**：拖动右下角实体手柄自由拉伸尺寸，顶栏支持一键循环 **小 / 中 / 大** 尺寸，点击 **统一大小按钮** 即可将所有悬浮卡片统一为相同尺寸并沿一列上下紧密贴合对齐。
  - **一键收纳悬浮圆球（`−`）**：点击卡片顶栏 `−` 图标，可将所有悬浮卡片瞬间收起为一个带数量角标的**可自由拖动毛玻璃飞燕圆球**，点击圆球即可平滑还原全部卡片。
  - **全软件跨应用拖拽**：按住卡片内容区即可直接拖放进微信、Chrome、Antigravity / Electron / VS Code、Figma、终端、访达等任意输入框（内置 `AXDropVerifier` 吞噬拖放智能兜底，连自定义 Electron 聊天框也完美支持），双击卡片还可直接粘贴到光标处。
- **`⌘K` 快捷动作菜单 & `⌘Z` 误删恢复**
  - 按 `⌘K` 呼出当前条目快捷动作：**JSON 美化格式化**、**压缩为单行**、**转大写 / 转小写**、**清理 URL 跟踪参数**、**复制不关窗（`⇧⌘C`）**、**另存图片（`⌘S`）**。
  - 误删记录或截图时，按 **`⌘Z`** 立即无损恢复（连带恢复本地图片原图）。
- **隐私安全，100% 本地存储**
  - 自动跳过 1Password、Bitwarden、钥匙串、KeePassXC 等标记为 `Concealed` / `Transient` 的敏感内容。
  - 支持自定义忽略应用黑名单；零联网、零埋点，数据全部保存在 `~/Library/Application Support/Clipo`。
- **四语言实时热切换**
  - 原生支持 **English / 简体中文 / 繁體中文 / 日本語**，默认跟随系统，也可在偏好设置中一键即时切换（含菜单栏，无需重启）。
- **双模式构建（自用直装 & App Store 沙盒）**
  - **直装增强版（默认）**：支持回车直接自动粘贴，设置内可自由切换「直接粘贴 / 仅复制」及「鼠标单击直接粘贴」。
  - **App Store 沙盒版（`-DAPP_STORE`）**：开启 `com.apple.security.app-sandbox`，自动剥离辅助功能模拟按键逻辑，安全满足上架规范。

---

## 键盘快捷键一览

| 快捷键 | 功能说明 |
| :--- | :--- |
| `⌥ V` | 呼出 / 隐藏 Clipo 浮窗 *（偏好设置支持自由录制与一键预设）* |
| `↑` / `↓` 或 `⌃P` / `⌃N` | 上下选择历史条目 |
| `⌘↑` / `⌘↓` | 快速跳转至列表顶部 / 底部 |
| `PageUp` / `PageDown` | 快速翻页 |
| `Enter` | 粘贴选中项 *（可在设置中切换为仅复制）* |
| `⇧ Enter` | 纯文本粘贴 / 复制文件路径 |
| `⌘ 1` – `⌘ 9` | 一键速贴前 9 条记录 |
| `⌘ K` | 打开快捷动作菜单 *（JSON 格式化、去跟踪参数、大小写转换等）* |
| `⌘ C` | 仅复制到剪贴板并关闭 |
| `⇧ ⌘ C` | 复制到剪贴板 *（保持浮窗打开）* |
| `⌘ T` | 将选中条目悬浮到桌面置顶 *（支持多张卡片同时悬浮 + 跨应用拖拽投放）* |
| `⌘ P` | 置顶收藏 / 取消收藏 *（收藏项永不自动清理）* |
| `⌘ ⌫` | 删除当前条目 |
| `⌘ Z` | 撤销最近一次删除 *（支持恢复图片原图）* |
| `⌘ O` | 浏览器打开链接 / 预览打开图片 / 访达定位文件 |
| `⌘ S` | 将选中图片另存为 PNG |
| `Tab` / `⇧ Tab` | 切换分类标签 *（全部 / 文本 / 链接 / 图片 / 文件 / 收藏）* |
| `⌘ F` / `⌘ L` | 重新聚焦搜索框 |
| `⌘ ,` | 打开偏好设置 |
| `Esc` | 清空搜索词，或隐藏浮窗 |

---

## 下载与安装

### 直接下载安装包（推荐）

前往 [**GitHub Releases**](https://github.com/aluoapp/tiny-clipboard/releases/latest) 下载最新的 **`Clipo-v*-arm64.dmg`**（或 `.zip`），双击打开后将 **Clipo.app** 拖入 **Applications（应用程序）** 即可使用。

> **首次打开提示**：开源版本未购买 Apple Developer 公证签名，首次打开如 macOS 提示“无法验证开发者”，请右键点击 `Clipo.app → 打开`，或在终端执行一次：
> ```bash
> xattr -cr /Applications/Clipo.app
> ```

### 从源码本地构建

仅需 **macOS 13+** 与 Xcode Command Line Tools（Swift 5.9+，无需安装完整 Xcode）。

```bash
git clone https://github.com/aluoapp/tiny-clipboard.git
cd tiny-clipboard

# 运行全部 15 项单元测试与性能压测
make test

# 编译直装增强版并安装到 /Applications/Clipo.app 且自动启动
make install

# 仅本地编译运行（不拷贝到 /Applications）
make run

# 编译 Mac App Store 沙盒版（生成 dist/appstore/Clipo.app）
make build-appstore
```

---

## 权限说明

- **剪贴板监听与全局快捷键**：开箱即用，**无需任何特殊权限**。
- **回车自动粘贴（仅直装版）**：前往 **系统设置 → 隐私与安全性 → 辅助功能** 勾选 **Clipo** 即可；未授权时自动优雅降级为「仅复制到剪贴板」，不影响正常使用。
  - *本地重新编译提示*：由于本地默认使用临时签名（ad-hoc），每次重新覆盖安装后哈希会变化。如覆盖安装后自动粘贴失效，在辅助功能中点 `−` 删除旧的 `Clipo` 再重新勾选（或终端执行 `tccutil reset Accessibility com.clipo.app` 后重新勾选）即可恢复。

---

## 项目结构

```text
├── Config/                      # Info.plist 与 Direct / AppStore 双配置 entitlements
├── Resources/                   # 飞燕图标源文件
├── Sources/
│   ├── TinyClipboardCore/       # 纯逻辑核心库（全单元测试覆盖）
│   │   ├── Localization/        # 四语言热切换引擎
│   │   ├── Models/              # ClipboardItem、AppSettings、HotkeyConfig
│   │   ├── Services/            # FastSearchEngine（SIMD + 拼音）、PrivacyFilter、TextTransformer
│   │   └── Storage/             # SQLite WAL DatabaseManager、ImageStore
│   └── TinyClipboard/           # 原生 macOS AppKit + SwiftUI 应用层
│       ├── App/                 # AppDelegate（单实例保护、菜单栏、旧数据迁移）
│       ├── Services/            # ClipboardMonitor、PasteService、HotkeyManager、AppIconCache
│       └── UI/                  # FloatingPanel、ClipboardView、HistoryList、PreviewPane、Settings
├── Tests/TinyClipboardCoreTests/# 15 项白盒单测与千条压测套件
└── scripts/                     # Retina 图标集、菜单栏透明剪影与打包签名脚本
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
