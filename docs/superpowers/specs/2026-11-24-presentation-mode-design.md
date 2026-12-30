# OfficePeek PPTX 演示模式设计文档

- **日期**：2026-11-24
- **目标项目**：`OfficePeek`（macOS 14+ SwiftUI 原生桌面应用，依赖 `../JZOfficeKit/viewer-macos` 的 `JZOffice`）
- **范围**：仅 `.pptx`；独立无边框窗口覆盖目标显示器逐张全屏播放
- **不在范围（YAGNI）**：DOCX/XLSX 演示、演讲者视图、演讲者备注（core 未解析 `notesSlide`）、PPTX 原生切换/动画（core 当前对 `transition` 仅告警）、幻灯片间过渡动画、自动播放计时

---

## 1. 功能需求

| # | 能力 | 说明 |
|---|------|------|
| F1 | 进入演示 | 工具栏「播放」按钮（仅 PPTX 可见）：单击 = 从当前页播放；下拉 = 从头播放 / 从当前页播放 / 多显示器时选择播放屏幕。菜单栏新增「播放」菜单：从头开始 `⌘⇧↩`、从当前幻灯片 `⌘↩` |
| F2 | 全屏播放 | 独立无边框 `NSWindow` 覆盖目标 `NSScreen.frame`，黑底等比居中（letterbox）；播放期间隐藏 Dock 与菜单栏；阅读窗口保持不动 |
| F3 | 翻页 | 下一页：`→` `↓` `Space` `Return` `PageDown` `N`、鼠标左键单击、触控板/滚轮向下或向左滑动；上一页：`←` `↑` `Delete` `PageUp` `P`、鼠标右键、向上或向右滑动；`Home`/`End` 首末页。首页再后退、末页再前进均原地不动（不自动退出，防误触） |
| F4 | 跳页 | 输入数字（最多 4 位）后按 `Return`/小键盘 `Enter` 跳到该页（越界钳制到 1…N，输入 0 视为无效并清空）；输入期间屏幕中央显示「跳转到第 12 页」；缓冲区为空时 `Return` 等同下一页 |
| F5 | 黑/白屏 | `B` 或 `.` 切换黑屏，`W` 或 `,` 切换白屏；黑/白屏期间任意翻页键只恢复画面、不翻页 |
| F6 | 激光笔 | `L` 或 HUD 按钮切换激光笔：隐藏系统光标，红色发光圆点跟随鼠标 |
| F7 | 页码 HUD | 底部居中毛玻璃胶囊：`上一页 / 3 / 12 / 下一页 / 激光笔 / 退出`；鼠标移动或翻页时显示，2.5s 无操作淡出；黑/白屏时隐藏；非激光模式下光标同步 2.5s 自动隐藏 |
| F8 | 退出 | `Esc` 优先级：清空跳页缓冲 → 退出黑/白屏 → 退出演示。退出后阅读视图同步跳到演示最后停留的页 |

## 2. 架构

```mermaid
flowchart LR
    subgraph OfficePeekKit["OfficePeekKit（纯逻辑，可单测）"]
        S["PresentationSession\n状态机"]
        K["PresentationKeyMap\n键码→命令"]
        A["PresentationScrollAccumulator\n滑动手势→命令"]
        R["PresentationSlideRenderer\n按屏幕像素渲染+邻页预取"]
        T["PresentationStart\n起始页计算"]
    end
    subgraph OfficePeek["OfficePeek（UI）"]
        AS["AppState\nstart/endPresentation"]
        WC["PresentationWindowController\n无边框窗口+事件监听"]
        VM["PresentationViewModel\nHUD/光标/激光笔"]
        V["PresentationView\nSwiftUI 绘制"]
    end
    AS --> WC --> VM --> V
    WC -- "keyDown/scroll/rightMouse" --> K & A --> VM
    VM --> S
    VM --> R
    AS --> T
```

### 2.1 OfficePeekKit（新目录 `Sources/OfficePeekKit/Presentation/`）

- **`PresentationSession`**（`struct`，`Equatable`）：唯一状态源。
  - 字段：`slideCount`、`currentSlide`（1 起）、`blankMode: PresentationBlankMode`（`.none/.black/.white`）、`jumpBuffer: String`、`isLaserEnabled`。
  - `mutating func apply(_ command: PresentationCommand) -> PresentationEffect`，`PresentationEffect` 为 `.none` / `.exit`。
  - `PresentationCommand`：`next, previous, first, last, digit(Int), commitJump, cancel, toggleBlack, toggleWhite, toggleLaser, goTo(Int)`（`goTo` 供 HUD/外部使用）。
  - 规则即第 1 节 F3–F8，全部在此实现，UI 层不再判断。
- **`PresentationKeyMap`**：`static func command(keyCode: UInt16, charactersIgnoringModifiers: String?, modifierFlags: NSEvent.ModifierFlags) -> PresentationCommand?`。带 `⌘`/`⌃`/`⌥` 修饰时返回 `nil` 透传（保证 `⌘Q`、`⌘Tab` 等系统行为）。方向/功能键用虚拟键码匹配（布局无关），字母/数字/标点用字符匹配。
- **`PresentationScrollAccumulator`**（`struct`）：`mutating func consume(deltaX:deltaY:hasPreciseDeltas:phase:momentumPhase:) -> PresentationCommand?`。
  - 触控板（precise）：同一手势累计位移超过 40pt 触发一次，手势结束（`phase == .ended/.cancelled`）前不再触发；惯性阶段（`momentumPhase != []`）全部忽略。
  - 鼠标滚轮（非 precise）：每次非零滚动触发一次，间隔小于 0.25s 的连续滚动合并（防止一格滚轮连跳）。
  - 以 `|deltaY| ≥ |deltaX|` 决定主轴；向下/向左 → `next`，向上/向右 → `previous`（遵循 `NSEvent` 已应用的「自然滚动」方向）。
- **`PresentationStart`**（`enum { beginning, currentSlide }`）：`func startSlide(currentPage: Int, slideCount: Int) -> Int`（钳制到 1…N；`currentPage == 0` 视为 1）。
- **`PresentationSlideRenderer`**（`@MainActor final class`，`ObservableObject`）：
  - `init(fileURL: URL, targetPixelSize: CGSize, retainRadius: Int = 2)`。
  - `@Published private(set) var images: [Int: CGImage]`、`failedSlides: Set<Int>`、`loadError: String?`。
  - `func show(slide: Int)`：确保 `slide` 优先、`slide±1` 随后渲染；淘汰距离当前页超过 `retainRadius` 的图片，内存上限约 5 张屏幕级位图。
  - 内部单次 `NativeCore.parseDocument`（`Task.detached`），渲染复用 `OfficePageRenderer.renderPageCGImage(document:filePath:pageNumber:maxSize:)`，`maxSize = screen.frame.size × backingScaleFactor`。
  - `func cancelAll()`：退出演示时取消全部任务。

### 2.2 OfficePeek（新目录 `Sources/OfficePeek/Presentation/`）

- **`PresentationWindowController`**（`NSWindowController` + `NSWindowDelegate`）：
  - 创建 `PresentationWindow`（`NSWindow` 子类，`styleMask: .borderless`，覆写 `canBecomeKey/canBecomeMain = true`，`backgroundColor = .black`，`isReleasedWhenClosed = false`，`collectionBehavior = [.fullScreenNone]`），`setFrame(screen.frame)` 后 `makeKeyAndOrderFront`。
  - 播放期间 `NSApp.presentationOptions = [.hideDock, .hideMenuBar]`，退出时恢复进入前的值。
  - 用 `NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .rightMouseDown])`，**仅处理 `event.window === presentationWindow` 的事件**，命中命令返回 `nil` 吞掉，未命中原样返回。本地监听早于菜单快捷键分发，因此 `Esc` 不会触发「关闭查找栏」菜单项。
  - 监听 `NSApplication.didChangeScreenParametersNotification`：目标屏幕断开则自动退出。
  - 对外回调 `onExit: (_ lastSlide: Int) -> Void`。
- **`PresentationViewModel`**（`@MainActor ObservableObject`）：持有 `session`、`renderer`、`isHUDVisible`、`laserPoint: CGPoint?`；`handle(_:)` 调用 `session.apply`，页变化时调用 `renderer.show`；管理 HUD 2.5s 隐藏计时与 `NSCursor.setHiddenUntilMouseMoves(true)`；激光笔开启时 `NSCursor.hide()`，关闭/退出时成对 `unhide()`。
- **`PresentationView`**（SwiftUI）：`ZStack` = 黑底 → 当前页 `Image(decorative:scale:)` 等比居中（未渲染完成时先放大显示 `PageThumbnailCache` 中已有的缩略图，否则 `ProgressView`；渲染失败显示「第 N 页渲染失败」）→ 激光笔红点 → 跳页提示 → 黑/白屏遮罩 → HUD。幻灯片区域 `.onTapGesture` = 下一页，`.onContinuousHover` 驱动 HUD 显示与激光点坐标。
- **`AppState` 扩展**：
  - `@Published public private(set) var isPresenting = false`。
  - `func startPresentation(_ start: PresentationStart, on screen: NSScreen? = nil)`：仅当活动文档为 PPTX 且 `pageCount > 0`、未在播放时生效；先 `previewController.dismissSearch()`；默认屏幕为阅读窗口所在屏幕（`NSScreen.main`，即当前 key window 所在屏幕）。
  - `@Published public private(set) var canStartPresentation`：订阅 `previewController.objectWillChange` 后刷新（PPTX 且已加载且未在播放），供菜单禁用态使用。
  - `func endPresentation(lastSlide: Int? = nil)`：关闭窗口；`lastSlide` 非空时 `previewController.jumpToPage(lastSlide)`；`isPresenting = false`。窗口内 `Esc` 退出走 `onExit(lastSlide)` → `endPresentation(lastSlide:)`；文档切换/关闭时以 `nil` 调用。
  - `openDocument` / `closeDocument` 开头若在播放则先 `endPresentation()`。
  - 通过 `PresentationPresenting` 协议注入窗口控制器工厂（默认真实实现），单测注入假实现，避免测试中创建真实全屏窗口。
- **入口 UI**：`DocumentReaderView` 工具栏在 `controller.metadata?.format == .pptx` 时新增 `Menu(primaryAction:)` 播放按钮（`play.fill`）；`OfficePeekApp` 新增 `CommandMenu("播放")`，播放期间与非 PPTX 时禁用。

## 3. 数据流

1. 用户点击播放 → `AppState.startPresentation(.currentSlide)` → `PresentationStart.startSlide` 计算起始页 → 工厂创建 `PresentationWindowController(fileURL, startSlide, slideCount, screen, thumbnails)`。
2. 窗口控制器构造 `PresentationViewModel` → `renderer.show(startSlide)` 后台解析与渲染 → `images` 发布 → `PresentationView` 刷新。
3. 键盘/滚动 → 本地监听 → `PresentationKeyMap` / `PresentationScrollAccumulator` → `viewModel.handle(command)` → `session.apply` → 若页变化 `renderer.show(new)`（邻页通常已预取，切换无闪烁）；若返回 `.exit` → `onExit(currentSlide)`。
4. `onExit` → `AppState.endPresentation(lastSlide:)` → 恢复 presentationOptions、光标、阅读视图跳页。

## 4. 错误与边界处理

- 文档解析失败：窗口显示错误文案「无法播放：<原因>」，`Esc` 退出。
- 单页渲染失败：记入 `failedSlides`，该页显示失败文案，不影响翻页。
- 目标屏幕断开 / 文档被关闭或切换：自动退出并恢复系统状态。
- 应用失焦（`⌘Tab`）：窗口保留；返回后继续播放。
- 重复调用 `startPresentation`：`isPresenting` 为真时忽略。
- 光标 `hide/unhide` 严格成对（以 `isCursorHiddenByLaser` 标志位守护），退出时兜底恢复。

## 5. 测试策略

- **单元测试（Swift Testing，`Tests/OfficePeekTests/PresentationKitTests.swift + PresentationAppTests.swift`）**：
  - `PresentationSession`：翻页钳制、首末页、黑/白屏切换与「翻页键仅恢复画面」、`Esc` 三级优先级、数字缓冲上限与越界钳制、空缓冲 `Return` 等同下一页、激光笔切换。
  - `PresentationKeyMap`：各键码/字符映射、带 `⌘` 修饰透传返回 `nil`。
  - `PresentationScrollAccumulator`：触控板阈值与一次手势仅触发一次、惯性忽略、滚轮防连跳、主轴判定。
  - `PresentationStart`：从头 / 当前页 / 越界钳制。
  - `PresentationSlideRenderer`：用 `TestFixtures.writeMinimalPPTX` 生成 3 页 PPTX，`show(2)` 后第 1–3 页均渲染且像素尺寸符合 `targetPixelSize` 比例、第 2 页背景色正确；`show` 远端页后旧页被淘汰。
  - `AppState`：注入假 `PresentationPresenting`，验证 PPTX 才能启动、重复启动忽略、`endPresentation(lastSlide:)` 同步 `currentPage`、`closeDocument` 自动结束演示。
- **手动验证**：单屏/外接屏播放、⌘Tab 切出切回、触控板双指滑动、黑白屏、激光笔、跳页、Esc 优先级、退出后阅读视图停在最后页、Dock/菜单栏恢复。
