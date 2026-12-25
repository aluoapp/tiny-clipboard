# Clipo 开发对照：常见问题、坑点与注意事项

本文档记录项目开发过程中实际踩过的坑、关键约束与排查结论。在开发新功能、修改窗口/截图/热键/权限/存储逻辑或排查异常前，先按模块对照本清单，避免重复犯错。

---

## 1. AppKit / SwiftUI 窗口与崩溃防护

### 1.1 严禁在无边框 `NSPanel` + `NSHostingView` 上开启 `isMovableByWindowBackground`
- **现象**：在 macOS 15+ 上，边框样式含 `.borderless` 且承载 SwiftUI `NSHostingView` 的 `NSPanel` 若设置 `isMovableByWindowBackground = true`，会触发 `_resetDragMargins -> _regionForOpaqueViewsBlockingDraggableFrame`，在 `NSDisplayCycleFlush` 内引发可重入的 SwiftUI AttributeGraph 更新并直接 `SIGTRAP` 崩溃。
- **规范**：所有悬浮面板/HUD 一律保持 `isMovableByWindowBackground = false`，拖拽统一改用 `WindowDragHeaderView`（位于 `Sources/TinyClipboard/UI/FloatingCard/DraggablePayloadView.swift`）。
- **已落地位置**：`FloatingPanel.swift`、`FloatingCardPanel.swift`、`FloatingOrbView.swift`、`ScrollingCaptureController.swift`。

### 1.2 编程式关闭 `NSPanel` / `NSWindow` 必须关闭自动释放
- **现象**：`NSWindow`/`NSPanel` 默认 `isReleasedWhenClosed = true`，当 Swift ARC 同时持有强引用时，调用 `close()` 容易出现野指针或重复释放崩溃。
- **规范**：所有自建 `NSWindow`/`NSPanel` 统一设置 `isReleasedWhenClosed = false`；关闭时按 `orderOut(nil)` → `close()` → 置 `nil` 的顺序清理。

### 1.3 `NSPanel` 子类必须调用 Designated Initializer
- **编译错误**：`must call a designated initializer of the superclass 'NSPanel'`。
- **原因**：`init(contentRect:styleMask:backing:defer:screen:)` 是 convenience initializer，不能在子类 `init` 中用 `super.init(...)` 调用。
- **规范**：调用 `super.init(contentRect:styleMask:backing:defer:)`，然后再执行 `self.setFrame(contentRect, display: false)`（见 `ScreenshotOverlayController.swift`）。

### 1.4 悬浮工具栏 `NSHostingView` 不要硬编码宽度
- **现象**：四语言文案长度差异大（如 `Copy` / `完成` / `コピー`），硬编码宽度会导致按钮或文案被裁切。
- **规范**：挂载 SwiftUI 工具栏时，使用 `host.fittingSize` 动态计算容器宽高并留适当余量（见 `ScreenshotOverlayController.swift`、`AnnotationEditorWindowController.swift`）。

### 1.5 CommandLineTools 构建环境严禁使用 SwiftUI `@State` 宏与 `XCTest`
- **现象**：本机仅安装 `/Library/Developer/CommandLineTools`（无完整 `Xcode.app`），缺少 `libSwiftUIMacros.dylib` 与 `XCTest.framework`，在 macOS 27 SDK 下使用 `@State` 或 `import XCTest` 会直接编译失败。
- **规范**：所有 SwiftUI 视图内部状态统一使用 `@ObservedObject` + `@MainActor final class ...ViewModel: ObservableObject`（`@Environment` 属于普通 propertyWrapper 可正常使用）；单元测试统一写入零依赖可执行目标 `Tests/TinyClipboardCoreTests/main.swift`（`make test`）。

### 1.6 无焦点抢占浮窗切勿调用 `NSApp.activate`
- **现象**：主剪贴板浮窗、桌面悬浮卡片及悬浮圆球若调用 `NSApp.activate(ignoringOtherApps: true)`，会导致原应用的输入框失去焦点，进而无法自动粘贴。
- **规范**：采用 `[.nonactivatingPanel, .borderless]` + `orderFrontRegardless()`（需要键盘输入的主面板再调 `makeKey()`）；悬浮卡片与圆球设为 `canBecomeKey = false`，并通过 `acceptsFirstMouse(for:) -> true` 保证后台状态下首次点击即响应。

---

## 2. Swift 并发与线程安全

### 2.1 `@MainActor` 类型的静态工具方法不能在非隔离上下文同步调用
- **编译错误**：`call to main actor-isolated static method '...' in a synchronous nonisolated context`。
- **规范**：如果内部辅助类（如 `ScreenCaptureService.ScrollingCaptureSession`）需要访问 `NSScreen` 或主线程隔离方法，应直接标为 `@MainActor`；纯数学/坐标转换若确需跨线程，再抽离为 `nonisolated`。

### 2.2 跨队列共享可变对象必须防竞争且防重入死锁
- **问题**：`ScrollingCaptureController` 在后台 `stitchingQueue` 调用 `ImageStitcher` 时，编译器会报 `capture of 'stitcherRef' with non-Sendable type 'ImageStitcher' in a '@Sendable' closure`。
- **规范**：为 `ImageStitcher` 增加 `NSLock` + `@unchecked Sendable`，同时将内部逻辑拆分为 `resetUnlocked()` / `appendUnlocked()` / `renderStitchedImageUnlocked()`。
- **红线**：**禁止在已加锁的方法里再调用另一个会加 `lock` 的 `public` 方法**（例如 `renderPreviewThumbnail()` 内部必须调用 `renderStitchedImageUnlocked()` 而不是 `renderStitchedImage()`，否则必死锁）。

---

## 3. 截图、坐标转换与滚动拼接

### 3.1 AppKit 与 Quartz 坐标系容易混淆
- **区别**：
  - AppKit 全局坐标（`NSScreen.frame`、`NSEvent.mouseLocation`）：以主屏**左下角**为原点，+Y 向上。
  - Quartz 显示坐标（`CGWindowList*`、`SCStreamConfiguration.sourceRect`、`CGEvent`）：以主屏**左上角**为原点，+Y 向下。
- **规范**：统一通过 `ScreenCaptureService.quartzRect(fromAppKit:)` 和 `ScreenCaptureService.appKitRect(fromQuartz:)` 换算，基准高度必须取包含 `(0, 0)` 的主屏高度（`primaryScreenHeight`），避免副屏高度不同造成偏移。

### 3.2 Flipped `NSView` 中绘制 `CGImage` 与 CoreImage 滤镜易上下颠倒
- **现象**：在 `isFlipped == true` 的画布中直接 `ctx.draw(cgImage, in:)` 会导致底图或马赛克遮罩上下翻转、错位。
- **规范**：绘制底图和 `CIPixellate` / `CIGaussianBlur` 滤镜结果前，先局部 `translateBy(0, height)` + `scaleBy(1, -1)`；导出合成图时把 `CGContext` 切换到逻辑画布的 flipped 坐标系，保证所见即所得（见 `AnnotationRenderer.swift`、`AnnotationCanvasView.swift`）。

### 3.3 滚动截图防虚线框入镜的「三重隔离」
- **现象**：普通截图按 `S` 切入滚动截图时，第 0 帧容易把橙色虚线框或刚关闭的选区遮罩截进图里。
- **根因**：`SCContentFilter(excludingWindows:)` 只排除创建瞬间窗口列表中的窗口，新建的虚线框可能尚未刷进 `SCShareableContent`；且 `overlay.cancel()` 后同帧立刻抓图时，WindowServer 尚未完成下一 VSync 合成。
- **规范**：
  1. `ScreenCaptureKit` 优先使用 `SCContentFilter(display:excludingApplications: ownApps, exceptingWindows: [])` 按**整进程**排除 Clipo 所有窗口（见 `ScreenCaptureService.swift`）。
  2. 退出选区遮罩后延迟 `~75ms` 再抓第 0 帧，让合成器彻底刷清旧遮罩。
  3. 橙色虚线框必须严格绘制在截屏选区 `appKitRect` **外侧**（`pad = 7`，内边留 `3pt+` 净空），避免回退路径渗入画面边缘（见 `ScrollingCaptureController.swift`）。

### 3.4 滚动拼接核心防坑：白留白误判、纹理加权、防死锁与直出预览
- **先预排除静止首尾行，再严格校验真吸顶/吸底**：
  - `hasLockedStickyBounds == false` 时，先用 `detectStaticTopPrefix` / `detectStaticBottomSuffix` 排除静止区再做位移匹配。
  - **红线**：`detectStickyHeaderHeight` / `detectStickyFooterHeight` **严禁**把低方差纯白页边距（`rowVariance < 10`）无条件算作吸顶/吸底栏；底部对比偏移必须用 `y - bestShift`（写成 `y + bestShift` 会越界恒判 255 导致所有白底页被误锁假吸底栏并拦腰截断标题！）；必须要求至少 6 行具备真实视觉对比/纹理才锁定。
- **大白底落地页必须用「全局 MAD + 纹理行 MAD」双校验**：
  - 75% 以上为空白的网页中，单纯全局 MAD 会被空白行稀释而产生“白对白”错位。`verifyOffset` 必须同时校验 `overallMAD` 与高方差纹理行 `texturedMAD`（见 `ImageStitcher.swift`）。
- **`.noMatch` 必须自动重新锚定恢复，严禁永久死锁**：
  - 用户快速滑动超过一屏（无重叠）或遇到动效时，若只返回 `.noMatch` 而不更新 `previousFrame`，后续所有帧都会因 0 重叠永久失效。连续 4 帧未匹配且新帧间稳定或顺向位移时，必须自动重新锚定并续接拼接。
- **预览图严禁先合成全分辨率大图再缩放**：
  - 全分辨率长图可达 100+ MB，每帧在预览时重建会引发严重卡顿与内存飙升。`renderPreviewThumbnail` 必须直接按目标缩略图比例把各切片绘制到小画布（实测 4320px 长图仅 `< 0.5 ms`）；灰度特征提取必须直接用 `CGColorSpaceCreateDeviceGray` 采样 `96 × H` 避免每帧分配 17 MB 全尺寸 RGBA 缓冲。
- **自动滚动必须避开内嵌 `<iframe>`（YouTube / 地图等）**：
  - 自动滚轮事件发在选区正中容易被页面中部的 YouTube `<iframe>` 吞掉而提前停住。默认打在选区左侧安全留白区，连续多帧无变化时自动轮询左 / 右 / 中 3 个锚点再判定触底。
- **回归要求**：改动拼接算法后必须跑 `make test` 中全部滚动拼接用例（含吸顶/吸底、纯白落地页防误判、跨屏跳滚恢复与 Retina 性能压测）。

### 3.5 键盘修饰键掩码与中文输入法兼容
- **现象**：用 `event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty` 判断无修饰键时，方向键（自带 `.numericPad`/`.function`）或开启 Caps Lock（自带 `.capsLock`）会全部失效；中文输入法开启时，单字母快捷键（如普通截图按 `S` 切换滚动截图）可能被字符映射干扰。
- **规范**：统一只取 `event.modifierFlags.intersection([.command, .shift, .option, .control])`；单键快捷键同时匹配物理 `keyCode`（如 `S` 为 `1`、`C` 为 `8`），并在文字编辑态（`inlineTextView != nil` 或 `editor.hasMarkedText()`）下放行。

---

## 4. 权限、沙盒与双渠道（Direct / App Store）

### 4.1 屏幕录制权限与多版本兼容
- `Config/Info.plist` 必须包含 `NSScreenCaptureUsageDescription`。
- 截图优先走 macOS 14+ 的 `ScreenCaptureKit`（`SCScreenshotManager`），并排除当前进程 `ownPID`，避免把自己弹出的虚线框/HUD 截进图里；macOS 13 保留 `CGWindowListCreateImage` 回退。
- 触发前先检查 `CGPreflightScreenCaptureAccess()`，未授权时引导跳转系统设置。

### 4.2 `CGEvent` 辅助功能能力必须在 App Store 沙盒版禁用
- 自动粘贴、滚动截图的**自动滚动**均依赖 `CGEvent` 注入和辅助功能权限，必须用 `!BuildChannel.isAppStore` 门控。
- 滚动截图在 App Store 版下依然通过 `ScreenCaptureKit` + 手动滚动正常拼接。

### 4.3 用户目录持久化要区分直装版与沙盒书签
- Direct 版可直接持久化路径字符串。
- App Store 沙盒版必须通过 `#if APP_STORE` 保存并解析 `.withSecurityScope` 书签；每次读写目录时必须成对调用 `startAccessingSecurityScopedResource()` 与 `stopAccessingSecurityScopedResource()`（用 `defer` 保证成对释放）。
- 涉及 `#if APP_STORE` 的改动，除 `make install` 外还必须跑一次 `./scripts/bundle.sh appstore release` 验证沙盒分支可编译、可签名。

---

## 5. 剪贴板、热键、自动保存与多语言

### 5.1 录制全局热键时必须先全部注销再恢复
- **现象**：如果录制新热键时只注销了主面板热键，当用户按下当前已绑定的截图/滚动截图热键重录时，会被 Carbon 热键事件直接截走，导致无法录入或误触发截图。
- **规范**：录制任意快捷键槽位前调用 `hotkeyManager.unregisterAll()`；录制完成、取消、窗口失焦（`windowDidResignKey`）或关闭（`windowWillClose`）时统一恢复（调用 `setupHotkey()`）。

### 5.2 自写剪贴板、微信图片复制与大图缓存性能
- 每次写入 `NSPasteboard.general` 后，务必立即调用 `monitor.markSelfWrite(changeCount: pb.changeCount)`，防止监听轮询把自己写入的内容重复入库。
- 写入 PNG 图片到剪贴板时，避免在主线程预先生成大体积未压缩 TIFF；沿用 `PasteService.swift` 中的 `ImagePasteboardDataProvider` 延迟按需提供机制；大图 `TIFF → PNG` 转码与 `RTF` 解析统一放在后台 `processingQueue`（使用硬件 `ImageIO`）。
- **微信等非 Finder 应用右键复制图片**：macOS 微信复制图片常把私有沙盒内 `.jpg` 的 `file-url` 写入剪贴板。`ClipboardMonitor` 对非 Finder 的单图文件在后台转码保存为原生 `.image`；`PasteService` 对单图 `.file` 附带懒加载 `public.png` + `public.tiff`，确保双击粘贴进聊天框/浏览器/Electron 均生效。
- **禁止用 `NSCache` 缓存缩略图/预览大图**：`NSCache` 在大图超限时可能静默逐出刚写入条目，引发列表闪烁与预览死循环转圈；统一使用 `AppIconCache` 的有界确定性 LRU 字典 + 12ms 帧级合并刷新 + 缺失 BundleID 负缓存。

### 5.3 跨应用拖拽与 Electron / Antigravity 吞噬拖放兼容
- **拖拽操作掩码**：Chromium / Electron 将 HTML5 `DRAG_MOVE` 映射为 `NSDragOperationGeneric`；`sourceOperationMaskFor` 若只返回 `.copy` 会被 Electron 拒收。文本/链接/临时克隆图片需返回 `[.copy, .generic, .link, .move]`，文件返回 `[.copy, .generic, .link]`（防 Finder 移动原文件）。
- **图片拖拽安全隔离**：拖拽缓存 PNG 时先在 `NSTemporaryDirectory()/ClipoDrag/` 做 APFS CoW 克隆，避免 Finder 拖放时移走 `Application Support/Clipo` 里的缓存原图。
- **Electron 静默吞噬 `text/plain` 兜底**：部分自定义聊天输入框（如 Antigravity）在 `dragOver` 返回 `op=1` 却在 `onDrop` 只处理 `Files` 而吞掉纯文本。通过 `AXDropVerifier` 预热 `AXManualAccessibility` 并校验松手后文本是否变化，若被吞噬则在精确光标点（务必使用 `NSEvent.mouseLocation`，切勿用 `draggingSession` 回调里的 ghost 左下角 `screenPoint`）触发点击聚焦 + `⌘V`。

### 5.4 自动保存目录不要与 `⌘S` 手动保存重复写入
- 手动通过 `NSSavePanel` 保存图片后再存入历史记录时，调用 `saveAndCopy(..., allowAutoSave: false)`，避免同一个截图既写入用户刚选的位置，又再次自动写入配置目录。
- 文件名统一经 `LanSyncFileSanitizer.uniqueDestinationURL` 防重名覆盖；目标目录不存在时自动创建。

### 5.5 修改视图/服务初始化器时别漏改辅助入口
- 例如修改 `SettingsView` 初始化参数时，除了 `SettingsWindowController.swift`，还需同步更新 `Sources/TinyClipboard/App/DemoScreenshotRenderer.swift`。

### 5.6 Swift 参数顺序与四语言同步
- 构造复杂 struct（如 `AnnotationItem`）时注意参数声明顺序（例如 `text` 必须在 `fontSize` 之前）。
- 所有新增/修改的界面文案、提示、错误信息必须同步补齐 `Sources/TinyClipboardCore/Localization/Localization.swift` 中的 `en`、`zh-Hans`、`zh-Hant`、`ja` 四个分支。

---

## 6. 变更收尾检查清单

- [ ] 修改 `Sources/TinyClipboardCore` 或算法/持久化逻辑 → 运行 `make test`
- [ ] 修改 `#if APP_STORE`、Entitlements、书签或公共签名 → 运行 `./scripts/bundle.sh appstore release`
- [ ] 新增界面文案 → 核对 `en` / `zh-Hans` / `zh-Hant` / `ja` 四份字典
- [ ] 新建 `NSPanel` / `NSWindow` → 检查 `isMovableByWindowBackground = false` 与 `isReleasedWhenClosed = false`
- [ ] 新增 SwiftUI 视图 → 确认未使用 `@State` 宏（使用 `@ObservedObject` ViewModel）
- [ ] 新增热键/按键监听 → 仅掩码 `[.command, .shift, .option, .control]`，并在中文 IME / Caps Lock 下可用
- [ ] 功能/修复完成 → 运行 `make install` 替换 `/Applications/Clipo.app` 并重启验证（除非用户明确要求跳过）
