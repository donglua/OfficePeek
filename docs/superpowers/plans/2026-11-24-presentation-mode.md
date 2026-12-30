# OfficePeek PPTX 演示模式实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 OfficePeek 增加 PPTX 全屏演示模式：独立无边框窗口覆盖目标显示器逐张播放，支持键盘/鼠标/触控板翻页、数字跳页、黑/白屏、激光笔、自动隐藏页码 HUD，`Esc` 退出并把阅读视图同步到最后停留页。

**Architecture:** 纯逻辑全部放在 `OfficePeekKit/Presentation/`（状态机 `PresentationSession`、键码映射 `PresentationKeyMap`、滑动手势累加器 `PresentationScrollAccumulator`、起始页 `PresentationStart`、按屏幕像素渲染并预取邻页的 `PresentationSlideRenderer`），可单测；`OfficePeek/Presentation/` 只做 AppKit/SwiftUI 胶水（`PresentationViewModel` 管 HUD/光标/激光笔，`PresentationWindowController` 管无边框窗口、本地事件监听与系统 presentationOptions，`PresentationView` 负责绘制）；`AppState` 通过可注入的 presenter 工厂启动/结束演示，便于测试。

**Tech Stack:** Swift 5.9, SwiftUI + AppKit (macOS 14+), Combine, Swift Testing (`Testing`), `JZOffice`（`../JZOfficeKit/viewer-macos`）

**Spec:** `docs/superpowers/specs/2026-11-24-presentation-mode-design.md`

## Global Constraints

- 最低平台 `macOS 14+`（`Package.swift` 中 `.macOS(.v14)`），不新增任何第三方依赖，不修改 `../JZOfficeKit/viewer-macos`。
- 仅 PPTX 支持演示；DOCX/XLSX 不出现播放入口。
- 界面文案统一中文；SF Symbols 仅用 macOS 14 可用符号。
- 测试使用 Swift Testing（`import Testing`、`@Test`、`#expect`），`#expect` 内只放简单比较（CI 类型检查器限制，见提交 `a94e7db`），带 `mutating` 的调用先赋值给局部常量再断言。
- 不得破坏既有 `OfficePeekTests` / `ThemeTests`。
- 测试命令：`swift test --enable-swift-testing --disable-xctest --filter <SuiteName>`；全量：`swift test --enable-swift-testing --disable-xctest`。
- 注意：`docs/` 被 `.gitignore` 忽略，规划文档不入库；代码按任务提交。

## File Structure

| 文件 | 职责 |
|------|------|
| Create `Sources/OfficePeekKit/Presentation/PresentationSession.swift` | `PresentationBlankMode`、`PresentationCommand`、`PresentationEffect`、`PresentationSession` 状态机、`PresentationStart` |
| Create `Sources/OfficePeekKit/Presentation/PresentationInput.swift` | `PresentationKeyMap`（键码→命令）、`PresentationScrollAccumulator`（滚动/滑动→命令） |
| Create `Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift` | 解析一次文档，按目标像素渲染当前页并预取 ±1，淘汰窗口外位图 |
| Create `Sources/OfficePeek/Presentation/PresentationViewModel.swift` | 会话 + 渲染器 + HUD 计时 + 光标/激光笔；`PresentationCursorControlling` 抽象光标 |
| Create `Sources/OfficePeek/Presentation/PresentationView.swift` | SwiftUI 绘制：幻灯片、占位、激光点、跳页提示、黑白遮罩、HUD |
| Create `Sources/OfficePeek/Presentation/PresentationWindowController.swift` | `PresentationPresenting` 协议、`PresentationLaunchRequest`、无边框窗口、事件监听、屏幕变化、系统 UI 隐藏/恢复 |
| Modify `Sources/OfficePeek/App/AppState.swift` | `isPresenting`、`canStartPresentation`、`startPresentation`、`endPresentation`、presenter 工厂注入 |
| Modify `Sources/OfficePeek/Views/DocumentReaderView.swift` | 工具栏播放按钮（PPTX） |
| Modify `Sources/OfficePeek/App/OfficePeekApp.swift` | 「播放」菜单与快捷键 |
| Modify `README.md` | 核心特性新增演示模式 |
| Create `Tests/OfficePeekTests/PresentationKitTests.swift` | Task 1–3 单测 |
| Create `Tests/OfficePeekTests/PresentationAppTests.swift` | Task 4、6 单测 |

---

### Task 1: 演示状态机与起始页

**Files:**
- Create: `Sources/OfficePeekKit/Presentation/PresentationSession.swift`
- Test: `Tests/OfficePeekTests/PresentationKitTests.swift`

**Interfaces:**
- Produces:
  - `public enum PresentationBlankMode: Equatable, Sendable { case none, black, white }`
  - `public enum PresentationCommand: Equatable, Sendable { case next, previous, first, last, goTo(Int), digit(Int), commitJump, cancel, toggleBlack, toggleWhite, toggleLaser }`
  - `public enum PresentationEffect: Equatable, Sendable { case none, exit }`
  - `public struct PresentationSession` — `init(slideCount: Int, startSlide: Int)`；只读属性 `slideCount`、`currentSlide`、`blankMode`、`jumpBuffer: String`、`isLaserEnabled`；`@discardableResult mutating func apply(_ command: PresentationCommand) -> PresentationEffect`；`static let maxJumpDigits = 4`
  - `public enum PresentationStart: Equatable, Sendable { case beginning, currentSlide }` + `func startSlide(currentPage: Int, slideCount: Int) -> Int`

- [ ] **Step 1: Write the failing test**

Create `Tests/OfficePeekTests/PresentationKitTests.swift`:

```swift
import Testing
import Foundation
import AppKit
import CoreGraphics
@testable import OfficePeekKit

@Suite("PresentationSession 演示状态机")
struct PresentationSessionTests {

    @Test("起始页钳制与首末页边界翻页")
    func clampsStartAndNavigatesWithinBounds() {
        var session = PresentationSession(slideCount: 3, startSlide: 9)
        #expect(session.currentSlide == 3)

        session.apply(.next)
        #expect(session.currentSlide == 3)
        session.apply(.previous)
        #expect(session.currentSlide == 2)
        session.apply(.first)
        #expect(session.currentSlide == 1)
        session.apply(.previous)
        #expect(session.currentSlide == 1)
        session.apply(.last)
        #expect(session.currentSlide == 3)
        session.apply(.goTo(2))
        #expect(session.currentSlide == 2)
        session.apply(.goTo(99))
        #expect(session.currentSlide == 3)
        session.apply(.goTo(0))
        #expect(session.currentSlide == 1)

        let empty = PresentationSession(slideCount: 0, startSlide: 0)
        #expect(empty.slideCount == 1)
        #expect(empty.currentSlide == 1)
    }

    @Test("黑/白屏切换且翻页键只恢复画面不翻页")
    func blankModeTogglesAndNavigationOnlyRestores() {
        var session = PresentationSession(slideCount: 5, startSlide: 2)
        session.apply(.toggleBlack)
        #expect(session.blankMode == .black)
        session.apply(.toggleWhite)
        #expect(session.blankMode == .white)
        session.apply(.toggleWhite)
        #expect(session.blankMode == .none)

        session.apply(.toggleBlack)
        session.apply(.next)
        #expect(session.blankMode == .none)
        #expect(session.currentSlide == 2)

        session.apply(.toggleWhite)
        session.apply(.previous)
        #expect(session.blankMode == .none)
        #expect(session.currentSlide == 2)
    }

    @Test("Esc 优先级：清空跳页缓冲 → 退出黑白屏 → 退出演示")
    func cancelPriority() {
        var session = PresentationSession(slideCount: 5, startSlide: 1)
        session.apply(.toggleBlack)
        session.apply(.digit(3))

        let first = session.apply(.cancel)
        #expect(first == .none)
        #expect(session.jumpBuffer.isEmpty)
        #expect(session.blankMode == .black)

        let second = session.apply(.cancel)
        #expect(second == .none)
        #expect(session.blankMode == .none)

        let third = session.apply(.cancel)
        #expect(third == .exit)
    }

    @Test("数字跳页：缓冲上限、越界钳制、0 无效、空缓冲回车等同下一页")
    func digitJump() {
        var session = PresentationSession(slideCount: 20, startSlide: 1)
        session.apply(.digit(1))
        session.apply(.digit(2))
        #expect(session.jumpBuffer == "12")
        session.apply(.commitJump)
        #expect(session.currentSlide == 12)
        #expect(session.jumpBuffer.isEmpty)

        for digit in [9, 9, 9, 9, 9] {
            session.apply(.digit(digit))
        }
        #expect(session.jumpBuffer == "9999")
        session.apply(.commitJump)
        #expect(session.currentSlide == 20)

        session.apply(.digit(0))
        session.apply(.commitJump)
        #expect(session.currentSlide == 20)
        #expect(session.jumpBuffer.isEmpty)

        session.apply(.first)
        session.apply(.commitJump)
        #expect(session.currentSlide == 2)

        session.apply(.digit(5))
        session.apply(.next)
        #expect(session.jumpBuffer.isEmpty)
        #expect(session.currentSlide == 3)

        session.apply(.toggleBlack)
        session.apply(.digit(7))
        session.apply(.commitJump)
        #expect(session.currentSlide == 7)
        #expect(session.blankMode == .none)

        session.apply(.digit(12))
        #expect(session.jumpBuffer.isEmpty)
    }

    @Test("激光笔开关")
    func laserToggle() {
        var session = PresentationSession(slideCount: 2, startSlide: 1)
        #expect(!session.isLaserEnabled)
        session.apply(.toggleLaser)
        #expect(session.isLaserEnabled)
        session.apply(.toggleLaser)
        #expect(!session.isLaserEnabled)
    }

    @Test("PresentationStart 起始页计算")
    func startSlideResolution() {
        #expect(PresentationStart.beginning.startSlide(currentPage: 7, slideCount: 10) == 1)
        #expect(PresentationStart.currentSlide.startSlide(currentPage: 7, slideCount: 10) == 7)
        #expect(PresentationStart.currentSlide.startSlide(currentPage: 0, slideCount: 10) == 1)
        #expect(PresentationStart.currentSlide.startSlide(currentPage: 42, slideCount: 10) == 10)
        #expect(PresentationStart.currentSlide.startSlide(currentPage: 3, slideCount: 0) == 1)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationSessionTests`
Expected: 编译失败，`cannot find 'PresentationSession' in scope`。

- [ ] **Step 3: Write minimal implementation**

Create `Sources/OfficePeekKit/Presentation/PresentationSession.swift`:

```swift
import Foundation

/// 演示黑/白屏状态
public enum PresentationBlankMode: Equatable, Sendable {
    case none
    case black
    case white
}

/// 演示模式输入命令（键盘、鼠标、触控板与 HUD 统一转换为命令）
public enum PresentationCommand: Equatable, Sendable {
    case next
    case previous
    case first
    case last
    case goTo(Int)
    case digit(Int)
    case commitJump
    case cancel
    case toggleBlack
    case toggleWhite
    case toggleLaser
}

/// 命令执行后的副作用
public enum PresentationEffect: Equatable, Sendable {
    case none
    case exit
}

/// 演示会话状态机（唯一状态源，UI 层不再自行判断翻页/黑屏/跳页规则）
public struct PresentationSession: Equatable, Sendable {
    public static let maxJumpDigits = 4

    public let slideCount: Int
    public private(set) var currentSlide: Int
    public private(set) var blankMode: PresentationBlankMode = .none
    public private(set) var jumpBuffer: String = ""
    public private(set) var isLaserEnabled: Bool = false

    public init(slideCount: Int, startSlide: Int) {
        let count = max(1, slideCount)
        self.slideCount = count
        self.currentSlide = min(max(1, startSlide), count)
    }

    @discardableResult
    public mutating func apply(_ command: PresentationCommand) -> PresentationEffect {
        switch command {
        case .cancel:
            if !jumpBuffer.isEmpty {
                jumpBuffer = ""
                return .none
            }
            if blankMode != .none {
                blankMode = .none
                return .none
            }
            return .exit

        case .digit(let value):
            guard (0...9).contains(value), jumpBuffer.count < Self.maxJumpDigits else {
                return .none
            }
            jumpBuffer.append(String(value))
            return .none

        case .commitJump:
            if jumpBuffer.isEmpty {
                return apply(.next)
            }
            let target = Int(jumpBuffer) ?? 0
            jumpBuffer = ""
            if target >= 1 {
                blankMode = .none
                currentSlide = min(target, slideCount)
            }
            return .none

        case .toggleBlack:
            blankMode = blankMode == .black ? .none : .black
            return .none

        case .toggleWhite:
            blankMode = blankMode == .white ? .none : .white
            return .none

        case .toggleLaser:
            isLaserEnabled.toggle()
            return .none

        case .next, .previous, .first, .last, .goTo:
            jumpBuffer = ""
            if blankMode != .none {
                blankMode = .none
                return .none
            }
            navigate(command)
            return .none
        }
    }

    private mutating func navigate(_ command: PresentationCommand) {
        switch command {
        case .next:
            currentSlide = min(slideCount, currentSlide + 1)
        case .previous:
            currentSlide = max(1, currentSlide - 1)
        case .first:
            currentSlide = 1
        case .last:
            currentSlide = slideCount
        case .goTo(let target):
            currentSlide = min(max(1, target), slideCount)
        default:
            break
        }
    }
}

/// 演示起始位置
public enum PresentationStart: Equatable, Sendable {
    case beginning
    case currentSlide

    /// 计算起始页（1 起），`currentPage` 为 0（尚未加载）时视为第 1 页
    public func startSlide(currentPage: Int, slideCount: Int) -> Int {
        let count = max(1, slideCount)
        switch self {
        case .beginning:
            return 1
        case .currentSlide:
            return min(max(1, currentPage), count)
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationSessionTests`
Expected: 6 个测试全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/OfficePeekKit/Presentation/PresentationSession.swift Tests/OfficePeekTests/PresentationKitTests.swift
git commit -m "feat(presentation): add presentation session state machine and start slide resolution"
```

---

### Task 2: 键盘映射与滚动/滑动手势转换

**Files:**
- Create: `Sources/OfficePeekKit/Presentation/PresentationInput.swift`
- Test: `Tests/OfficePeekTests/PresentationKitTests.swift`（追加 Suite）

**Interfaces:**
- Consumes: `PresentationCommand`（Task 1）
- Produces:
  - `public enum PresentationKeyMap` — `static func command(keyCode: UInt16, charactersIgnoringModifiers: String?, modifierFlags: NSEvent.ModifierFlags) -> PresentationCommand?`；嵌套 `enum KeyCode` 常量（`returnKey`、`space`、`delete`、`escape`、`keypadEnter`、`home`、`pageUp`、`end`、`pageDown`、`leftArrow`、`rightArrow`、`downArrow`、`upArrow`）
  - `public struct PresentationScrollAccumulator` — `init()`；`mutating func consume(deltaX: CGFloat, deltaY: CGFloat, hasPreciseDeltas: Bool, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, timestamp: TimeInterval) -> PresentationCommand?`；`static let preciseThreshold: CGFloat = 40`；`static let wheelCooldown: TimeInterval = 0.25`

- [ ] **Step 1: Write the failing test**

在 `Tests/OfficePeekTests/PresentationKitTests.swift` 末尾追加：

```swift
@Suite("PresentationKeyMap 键盘映射")
struct PresentationKeyMapTests {

    private func map(
        _ keyCode: UInt16,
        _ characters: String? = nil,
        _ flags: NSEvent.ModifierFlags = []
    ) -> PresentationCommand? {
        PresentationKeyMap.command(
            keyCode: keyCode,
            charactersIgnoringModifiers: characters,
            modifierFlags: flags
        )
    }

    @Test("方向键/空格/翻页键/回车/Home/End/Esc 按虚拟键码映射")
    func mapsSpecialKeys() {
        #expect(map(124) == .next)
        #expect(map(125) == .next)
        #expect(map(49, " ") == .next)
        #expect(map(121) == .next)
        #expect(map(123) == .previous)
        #expect(map(126) == .previous)
        #expect(map(51) == .previous)
        #expect(map(116) == .previous)
        #expect(map(36, "\r") == .commitJump)
        #expect(map(76) == .commitJump)
        #expect(map(115) == .first)
        #expect(map(119) == .last)
        #expect(map(53) == .cancel)
        #expect(map(124, nil, [.numericPad, .function]) == .next)
    }

    @Test("字母、标点与数字按字符映射且忽略大小写")
    func mapsCharacters() {
        #expect(map(45, "n") == .next)
        #expect(map(35, "p") == .previous)
        #expect(map(11, "b") == .toggleBlack)
        #expect(map(11, "B", [.shift]) == .toggleBlack)
        #expect(map(47, ".") == .toggleBlack)
        #expect(map(13, "w") == .toggleWhite)
        #expect(map(43, ",") == .toggleWhite)
        #expect(map(37, "l") == .toggleLaser)
        #expect(map(18, "1") == .digit(1))
        #expect(map(29, "0") == .digit(0))
        #expect(map(7, "x") == nil)
        #expect(map(7, nil) == nil)
    }

    @Test("带 ⌘/⌃/⌥ 修饰时透传给系统")
    func passesThroughModifiedKeys() {
        #expect(map(124, nil, [.command]) == nil)
        #expect(map(12, "q", [.command]) == nil)
        #expect(map(11, "b", [.control]) == nil)
        #expect(map(53, nil, [.option]) == nil)
    }
}

@Suite("PresentationScrollAccumulator 滚动与滑动")
struct PresentationScrollAccumulatorTests {

    @Test("触控板同一手势累计超过阈值仅触发一次，结束后可再次触发")
    func trackpadFiresOncePerGesture() {
        var acc = PresentationScrollAccumulator()
        let r1 = acc.consume(deltaX: 0, deltaY: -15, hasPreciseDeltas: true, phase: .began, momentumPhase: [], timestamp: 0)
        #expect(r1 == nil)
        let r2 = acc.consume(deltaX: 0, deltaY: -30, hasPreciseDeltas: true, phase: .changed, momentumPhase: [], timestamp: 0.02)
        #expect(r2 == .next)
        let r3 = acc.consume(deltaX: 0, deltaY: -80, hasPreciseDeltas: true, phase: .changed, momentumPhase: [], timestamp: 0.04)
        #expect(r3 == nil)
        let r4 = acc.consume(deltaX: 0, deltaY: 0, hasPreciseDeltas: true, phase: .ended, momentumPhase: [], timestamp: 0.06)
        #expect(r4 == nil)
        let r5 = acc.consume(deltaX: 0, deltaY: 50, hasPreciseDeltas: true, phase: .began, momentumPhase: [], timestamp: 0.5)
        #expect(r5 == .previous)
    }

    @Test("惯性阶段全部忽略")
    func ignoresMomentum() {
        var acc = PresentationScrollAccumulator()
        let r1 = acc.consume(deltaX: 0, deltaY: -120, hasPreciseDeltas: true, phase: [], momentumPhase: .changed, timestamp: 0)
        #expect(r1 == nil)
        let r2 = acc.consume(deltaX: 0, deltaY: -5, hasPreciseDeltas: false, phase: [], momentumPhase: .began, timestamp: 1)
        #expect(r2 == nil)
    }

    @Test("横向位移占主导时按横轴判定方向")
    func horizontalAxis() {
        var acc = PresentationScrollAccumulator()
        let r1 = acc.consume(deltaX: -50, deltaY: 10, hasPreciseDeltas: true, phase: .began, momentumPhase: [], timestamp: 0)
        #expect(r1 == .next)
        _ = acc.consume(deltaX: 0, deltaY: 0, hasPreciseDeltas: true, phase: .ended, momentumPhase: [], timestamp: 0.1)
        let r2 = acc.consume(deltaX: 50, deltaY: -10, hasPreciseDeltas: true, phase: .began, momentumPhase: [], timestamp: 0.5)
        #expect(r2 == .previous)
    }

    @Test("鼠标滚轮每格触发一次且 0.25s 内连续滚动合并")
    func wheelCooldown() {
        var acc = PresentationScrollAccumulator()
        let r1 = acc.consume(deltaX: 0, deltaY: -1, hasPreciseDeltas: false, phase: [], momentumPhase: [], timestamp: 10.0)
        #expect(r1 == .next)
        let r2 = acc.consume(deltaX: 0, deltaY: -1, hasPreciseDeltas: false, phase: [], momentumPhase: [], timestamp: 10.1)
        #expect(r2 == nil)
        let r3 = acc.consume(deltaX: 0, deltaY: -1, hasPreciseDeltas: false, phase: [], momentumPhase: [], timestamp: 10.4)
        #expect(r3 == .next)
        let r4 = acc.consume(deltaX: 0, deltaY: 1, hasPreciseDeltas: false, phase: [], momentumPhase: [], timestamp: 11.0)
        #expect(r4 == .previous)
        let r5 = acc.consume(deltaX: 0, deltaY: 0, hasPreciseDeltas: false, phase: [], momentumPhase: [], timestamp: 12.0)
        #expect(r5 == nil)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --enable-swift-testing --disable-xctest --filter "PresentationKeyMapTests|PresentationScrollAccumulatorTests"`
Expected: 编译失败，`cannot find 'PresentationKeyMap' in scope`。

- [ ] **Step 3: Write minimal implementation**

Create `Sources/OfficePeekKit/Presentation/PresentationInput.swift`:

```swift
import AppKit

/// 演示模式键盘映射（方向/功能键按虚拟键码匹配，字母/数字/标点按字符匹配）
public enum PresentationKeyMap {
    public enum KeyCode {
        public static let returnKey: UInt16 = 36
        public static let space: UInt16 = 49
        public static let delete: UInt16 = 51
        public static let escape: UInt16 = 53
        public static let keypadEnter: UInt16 = 76
        public static let home: UInt16 = 115
        public static let pageUp: UInt16 = 116
        public static let end: UInt16 = 119
        public static let pageDown: UInt16 = 121
        public static let leftArrow: UInt16 = 123
        public static let rightArrow: UInt16 = 124
        public static let downArrow: UInt16 = 125
        public static let upArrow: UInt16 = 126
    }

    /// 返回 `nil` 表示该按键不由演示模式处理，应原样交给系统（如 ⌘Q、⌘W）
    public static func command(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> PresentationCommand? {
        let passThrough: NSEvent.ModifierFlags = [.command, .control, .option]
        guard modifierFlags.intersection(passThrough).isEmpty else { return nil }

        switch keyCode {
        case KeyCode.rightArrow, KeyCode.downArrow, KeyCode.space, KeyCode.pageDown:
            return .next
        case KeyCode.leftArrow, KeyCode.upArrow, KeyCode.delete, KeyCode.pageUp:
            return .previous
        case KeyCode.returnKey, KeyCode.keypadEnter:
            return .commitJump
        case KeyCode.home:
            return .first
        case KeyCode.end:
            return .last
        case KeyCode.escape:
            return .cancel
        default:
            break
        }

        guard let text = charactersIgnoringModifiers?.lowercased(),
              text.count == 1,
              let character = text.first else {
            return nil
        }
        if character.isASCII, let digit = character.wholeNumberValue {
            return .digit(digit)
        }
        switch character {
        case "n":
            return .next
        case "p":
            return .previous
        case "b", ".":
            return .toggleBlack
        case "w", ",":
            return .toggleWhite
        case "l":
            return .toggleLaser
        default:
            return nil
        }
    }
}

/// 将滚轮与触控板滑动转换为翻页命令：
/// - 触控板（precise）：同一手势累计位移超过阈值触发一次，手势结束前不再触发；惯性阶段忽略
/// - 鼠标滚轮：每次非零滚动触发一次，冷却时间内的连续滚动合并
/// - 主轴取 |deltaY| 与 |deltaX| 较大者；delta < 0（内容向上/向左移动）→ 下一页
public struct PresentationScrollAccumulator: Sendable {
    public static let preciseThreshold: CGFloat = 40
    public static let wheelCooldown: TimeInterval = 0.25

    private var accumulated: CGFloat = 0
    private var hasFiredInGesture = false
    private var lastWheelFire: TimeInterval = -.greatestFiniteMagnitude

    public init() {}

    public mutating func consume(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        timestamp: TimeInterval
    ) -> PresentationCommand? {
        guard momentumPhase.isEmpty else { return nil }
        let primary = abs(deltaY) >= abs(deltaX) ? deltaY : deltaX

        if hasPreciseDeltas {
            if phase.contains(.began) || phase.contains(.mayBegin) {
                accumulated = 0
                hasFiredInGesture = false
            }
            defer {
                if phase.contains(.ended) || phase.contains(.cancelled) {
                    accumulated = 0
                    hasFiredInGesture = false
                }
            }
            guard !hasFiredInGesture else { return nil }
            accumulated += primary
            guard abs(accumulated) >= Self.preciseThreshold else { return nil }
            hasFiredInGesture = true
            return Self.command(for: accumulated)
        }

        guard primary != 0, timestamp - lastWheelFire >= Self.wheelCooldown else { return nil }
        lastWheelFire = timestamp
        return Self.command(for: primary)
    }

    private static func command(for delta: CGFloat) -> PresentationCommand {
        delta < 0 ? .next : .previous
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --enable-swift-testing --disable-xctest --filter "PresentationKeyMapTests|PresentationScrollAccumulatorTests"`
Expected: 7 个测试全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/OfficePeekKit/Presentation/PresentationInput.swift Tests/OfficePeekTests/PresentationKitTests.swift
git commit -m "feat(presentation): map keyboard and scroll gestures to presentation commands"
```

---

### Task 3: 屏幕级幻灯片渲染与邻页预取

**Files:**
- Create: `Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift`
- Test: `Tests/OfficePeekTests/PresentationKitTests.swift`（追加 Suite）

**Interfaces:**
- Consumes: `OfficePageRenderer.renderPageCGImage(document:filePath:pageNumber:maxSize:)`、`NativeCore.parseDocument(at:)`（既有）
- Produces:
  - `@MainActor public final class PresentationSlideRenderer: ObservableObject`
  - `init(fileURL: URL, targetPixelSize: CGSize, retainRadius: Int = 2)`
  - `@Published public private(set) var images: [Int: CGImage]`、`failedSlides: Set<Int>`、`loadError: String?`
  - `public private(set) var focusSlide: Int`
  - `func show(slide: Int)`、`func waitUntilIdle() async`、`func cancelAll()`

- [ ] **Step 1: Write the failing test**

在 `Tests/OfficePeekTests/PresentationKitTests.swift` 末尾追加：

```swift
@Suite("PresentationSlideRenderer 屏幕级渲染与预取")
struct PresentationSlideRendererTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-present-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cornerRGB(of image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "PresentationTests", code: 1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let offset = (2 * image.width + 2) * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
    }

    @Test("show 渲染当前页并预取前后页，尺寸匹配目标像素")
    @MainActor
    func rendersFocusAndNeighbors() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "One"),
            (backgroundHex: "00FF00", title: "Two"),
            (backgroundHex: "0000FF", title: "Three")
        ])

        let renderer = PresentationSlideRenderer(fileURL: url, targetPixelSize: CGSize(width: 320, height: 180))
        renderer.show(slide: 2)
        await renderer.waitUntilIdle()

        let keys = renderer.images.keys.sorted()
        #expect(keys == [1, 2, 3])
        #expect(renderer.focusSlide == 2)
        #expect(renderer.loadError == nil)

        let second = try #require(renderer.images[2])
        #expect(second.width == 320)
        #expect(second.height == 180)
        let pixel = try cornerRGB(of: second)
        #expect(pixel.g > 200)
        #expect(pixel.r < 50)
    }

    @Test("跳到远端页时淘汰窗口外位图且不渲染越界页")
    @MainActor
    func evictsOutsideRetainWindow() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("five.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2"),
            (backgroundHex: "0000FF", title: "3"),
            (backgroundHex: "FFFF00", title: "4"),
            (backgroundHex: "00FFFF", title: "5")
        ])

        let renderer = PresentationSlideRenderer(
            fileURL: url,
            targetPixelSize: CGSize(width: 160, height: 90),
            retainRadius: 1
        )
        renderer.show(slide: 1)
        await renderer.waitUntilIdle()
        let firstKeys = renderer.images.keys.sorted()
        #expect(firstKeys == [1, 2])

        renderer.show(slide: 5)
        await renderer.waitUntilIdle()
        let secondKeys = renderer.images.keys.sorted()
        #expect(secondKeys == [4, 5])
    }

    @Test("文档无法解析时给出 loadError")
    @MainActor
    func reportsLoadError() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).pptx")
        let renderer = PresentationSlideRenderer(fileURL: missing, targetPixelSize: CGSize(width: 100, height: 100))
        renderer.show(slide: 1)
        await renderer.waitUntilIdle()
        #expect(renderer.loadError != nil)
        #expect(renderer.images.isEmpty)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationSlideRendererTests`
Expected: 编译失败，`cannot find 'PresentationSlideRenderer' in scope`。

- [ ] **Step 3: Write minimal implementation**

Create `Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift`:

```swift
import Foundation
import CoreGraphics
import JZOffice

/// 演示模式幻灯片渲染器：单次解析文档，按屏幕像素尺寸渲染当前页并预取 ±1 页，
/// 淘汰距当前页超过 `retainRadius` 的位图，控制屏幕级位图常驻数量。
@MainActor
public final class PresentationSlideRenderer: ObservableObject {
    @Published public private(set) var images: [Int: CGImage] = [:]
    @Published public private(set) var failedSlides: Set<Int> = []
    @Published public private(set) var loadError: String?

    public let fileURL: URL
    public let targetPixelSize: CGSize
    public let retainRadius: Int
    public private(set) var focusSlide: Int = 1

    private var documentTask: Task<OfficeDocument, Error>?
    private var renderTasks: [Int: (id: UUID, task: Task<Void, Never>)] = [:]

    public init(fileURL: URL, targetPixelSize: CGSize, retainRadius: Int = 2) {
        self.fileURL = fileURL.standardizedFileURL
        self.targetPixelSize = targetPixelSize
        self.retainRadius = max(1, retainRadius)
    }

    /// 切换焦点页：优先渲染该页，随后预取下一页与上一页
    public func show(slide: Int) {
        guard slide >= 1 else { return }
        focusSlide = slide
        evictOutsideWindow()
        for target in [slide, slide + 1, slide - 1] where target >= 1 {
            render(target)
        }
    }

    /// 等待当前所有渲染任务结束（测试与退出前收尾使用）
    public func waitUntilIdle() async {
        while let entry = renderTasks.values.first {
            await entry.task.value
        }
    }

    /// 取消全部渲染任务（退出演示时调用）
    public func cancelAll() {
        for entry in renderTasks.values {
            entry.task.cancel()
        }
        renderTasks.removeAll()
        documentTask = nil
    }

    private func isInWindow(_ slide: Int) -> Bool {
        abs(slide - focusSlide) <= retainRadius
    }

    private func evictOutsideWindow() {
        for key in Array(images.keys) where !isInWindow(key) {
            images.removeValue(forKey: key)
        }
        for key in Array(renderTasks.keys) where !isInWindow(key) {
            renderTasks[key]?.task.cancel()
            renderTasks.removeValue(forKey: key)
        }
    }

    private func render(_ slide: Int) {
        guard images[slide] == nil,
              renderTasks[slide] == nil,
              !failedSlides.contains(slide),
              loadError == nil else {
            return
        }
        let path = fileURL.path
        let maxSize = targetPixelSize
        let parseTask = sharedDocumentTask(path: path)
        let id = UUID()

        let task = Task { [weak self] in
            defer {
                if let self, self.renderTasks[slide]?.id == id {
                    self.renderTasks.removeValue(forKey: slide)
                }
            }
            let document: OfficeDocument
            do {
                document = try await parseTask.value
            } catch {
                self?.loadError = error.localizedDescription
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard slide <= document.pages.count else { return }
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try OfficePageRenderer.renderPageCGImage(
                        document: document,
                        filePath: path,
                        pageNumber: slide,
                        maxSize: maxSize
                    )
                }.value
                guard !Task.isCancelled, self.isInWindow(slide) else { return }
                self.images[slide] = image
            } catch {
                guard !Task.isCancelled else { return }
                self.failedSlides.insert(slide)
            }
        }
        renderTasks[slide] = (id: id, task: task)
    }

    private func sharedDocumentTask(path: String) -> Task<OfficeDocument, Error> {
        if let existing = documentTask {
            return existing
        }
        let task = Task.detached(priority: .userInitiated) {
            try NativeCore.parseDocument(at: path)
        }
        documentTask = task
        return task
    }
}
```

> 说明：`OfficePageRenderer.renderPptxPage` 会把越界页钳制到最后一页，因此这里必须先用 `slide <= document.pages.count` 拦截越界预取。

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationSlideRendererTests`
Expected: 3 个测试全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift Tests/OfficePeekTests/PresentationKitTests.swift
git commit -m "feat(presentation): render screen-sized slides with neighbor prefetch and eviction"
```

---

### Task 4: 演示视图模型（HUD、光标、激光笔）

**Files:**
- Create: `Sources/OfficePeek/Presentation/PresentationViewModel.swift`
- Test: `Tests/OfficePeekTests/PresentationAppTests.swift`

**Interfaces:**
- Consumes: `PresentationSession`、`PresentationCommand`（Task 1），`PresentationSlideRenderer`（Task 3）
- Produces:
  - `@MainActor protocol PresentationCursorControlling { func hide(); func unhide(); func hideUntilMouseMoves() }`
  - `struct SystemPresentationCursor: PresentationCursorControlling`
  - `@MainActor final class PresentationViewModel: ObservableObject`
    - `init(renderer: PresentationSlideRenderer, slideCount: Int, startSlide: Int, placeholders: [Int: NSImage] = [:], cursor: any PresentationCursorControlling = SystemPresentationCursor(), hudAutoHideDelay: Duration = .milliseconds(2500))`
    - `@Published private(set) var session: PresentationSession`、`isHUDVisible: Bool`、`laserPoint: CGPoint?`
    - `let renderer`、`let placeholders`、`var onExit: ((Int) -> Void)?`、`private(set) var isCursorHiddenByLaser: Bool`
    - `func start()`、`func handle(_ command: PresentationCommand)`、`func pointerMoved(to point: CGPoint?)`、`func requestExit()`、`func finish()`

- [ ] **Step 1: Write the failing test**

Create `Tests/OfficePeekTests/PresentationAppTests.swift`:

```swift
import Testing
import Foundation
import AppKit
@testable import OfficePeek
@testable import OfficePeekKit

@MainActor
final class FakePresentationCursor: PresentationCursorControlling {
    var hideCount = 0
    var unhideCount = 0
    var hideUntilMovesCount = 0

    func hide() { hideCount += 1 }
    func unhide() { unhideCount += 1 }
    func hideUntilMouseMoves() { hideUntilMovesCount += 1 }
}

@Suite("PresentationViewModel HUD、光标与激光笔")
struct PresentationViewModelTests {

    @MainActor
    private func makeViewModel(
        cursor: FakePresentationCursor,
        delay: Duration = .seconds(60)
    ) -> PresentationViewModel {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-\(UUID().uuidString).pptx")
        let renderer = PresentationSlideRenderer(fileURL: missing, targetPixelSize: CGSize(width: 100, height: 100))
        return PresentationViewModel(
            renderer: renderer,
            slideCount: 5,
            startSlide: 2,
            cursor: cursor,
            hudAutoHideDelay: delay
        )
    }

    @Test("翻页更新会话、驱动渲染器焦点并显示 HUD")
    @MainActor
    func navigationDrivesRendererAndHUD() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()
        #expect(vm.renderer.focusSlide == 2)
        #expect(vm.isHUDVisible)

        vm.handle(.next)
        #expect(vm.session.currentSlide == 3)
        #expect(vm.renderer.focusSlide == 3)
        vm.finish()
    }

    @Test("Esc 触发 onExit 并回传当前页")
    @MainActor
    func cancelRequestsExit() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        var exitedAt: Int?
        vm.onExit = { exitedAt = $0 }
        vm.start()
        vm.handle(.cancel)
        #expect(exitedAt == 2)
        vm.finish()
    }

    @Test("激光笔隐藏/恢复光标成对调用，finish 兜底恢复且幂等")
    @MainActor
    func laserCursorPairing() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()

        vm.handle(.toggleLaser)
        #expect(cursor.hideCount == 1)
        #expect(vm.isCursorHiddenByLaser)
        vm.pointerMoved(to: CGPoint(x: 10, y: 20))
        #expect(vm.laserPoint == CGPoint(x: 10, y: 20))

        vm.handle(.toggleLaser)
        #expect(cursor.unhideCount == 1)
        #expect(vm.laserPoint == nil)

        vm.handle(.toggleLaser)
        #expect(cursor.hideCount == 2)
        vm.finish()
        #expect(cursor.unhideCount == 2)
        vm.finish()
        #expect(cursor.unhideCount == 2)
    }

    @Test("黑屏隐藏 HUD 且鼠标移动不再唤出")
    @MainActor
    func blankHidesHUD() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()
        vm.handle(.toggleBlack)
        #expect(!vm.isHUDVisible)
        vm.pointerMoved(to: CGPoint(x: 1, y: 1))
        #expect(!vm.isHUDVisible)
        vm.finish()
    }

    @Test("HUD 超时自动隐藏并让系统光标在静止时隐藏")
    @MainActor
    func hudAutoHides() async throws {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor, delay: .milliseconds(30))
        vm.start()
        #expect(vm.isHUDVisible)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!vm.isHUDVisible)
        #expect(cursor.hideUntilMovesCount == 1)
        vm.finish()
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationViewModelTests`
Expected: 编译失败，`cannot find type 'PresentationCursorControlling' in scope`。

- [ ] **Step 3: Write minimal implementation**

Create `Sources/OfficePeek/Presentation/PresentationViewModel.swift`:

```swift
import AppKit
import OfficePeekKit

/// 光标控制抽象（便于单测替换）
@MainActor
protocol PresentationCursorControlling {
    func hide()
    func unhide()
    func hideUntilMouseMoves()
}

struct SystemPresentationCursor: PresentationCursorControlling {
    func hide() { NSCursor.hide() }
    func unhide() { NSCursor.unhide() }
    func hideUntilMouseMoves() { NSCursor.setHiddenUntilMouseMoves(true) }
}

/// 演示视图模型：持有会话状态机与渲染器，管理 HUD 自动隐藏、光标与激光笔
@MainActor
final class PresentationViewModel: ObservableObject {
    @Published private(set) var session: PresentationSession
    @Published private(set) var isHUDVisible = false
    @Published private(set) var laserPoint: CGPoint?

    let renderer: PresentationSlideRenderer
    let placeholders: [Int: NSImage]
    var onExit: ((Int) -> Void)?

    private(set) var isCursorHiddenByLaser = false
    private let cursor: any PresentationCursorControlling
    private let hudAutoHideDelay: Duration
    private var hudHideTask: Task<Void, Never>?
    private var isFinished = false

    init(
        renderer: PresentationSlideRenderer,
        slideCount: Int,
        startSlide: Int,
        placeholders: [Int: NSImage] = [:],
        cursor: any PresentationCursorControlling = SystemPresentationCursor(),
        hudAutoHideDelay: Duration = .milliseconds(2500)
    ) {
        self.renderer = renderer
        self.session = PresentationSession(slideCount: slideCount, startSlide: startSlide)
        self.placeholders = placeholders
        self.cursor = cursor
        self.hudAutoHideDelay = hudAutoHideDelay
    }

    func start() {
        renderer.show(slide: session.currentSlide)
        revealHUD()
    }

    func handle(_ command: PresentationCommand) {
        guard !isFinished else { return }
        let previousSlide = session.currentSlide
        if session.apply(command) == .exit {
            requestExit()
            return
        }
        if command == .toggleLaser {
            syncLaserCursor()
        }
        let slideChanged = session.currentSlide != previousSlide
        if slideChanged {
            renderer.show(slide: session.currentSlide)
        }
        if session.blankMode != .none {
            hideHUD()
        } else if slideChanged {
            revealHUD()
        }
    }

    func pointerMoved(to point: CGPoint?) {
        guard !isFinished else { return }
        laserPoint = session.isLaserEnabled ? point : nil
        if point != nil, session.blankMode == .none {
            revealHUD()
        }
    }

    func requestExit() {
        guard !isFinished else { return }
        onExit?(session.currentSlide)
    }

    /// 退出收尾：取消计时与渲染，兜底恢复被激光笔隐藏的光标（幂等）
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        hudHideTask?.cancel()
        hudHideTask = nil
        renderer.cancelAll()
        if isCursorHiddenByLaser {
            cursor.unhide()
            isCursorHiddenByLaser = false
        }
        laserPoint = nil
    }

    private func syncLaserCursor() {
        if session.isLaserEnabled, !isCursorHiddenByLaser {
            cursor.hide()
            isCursorHiddenByLaser = true
        } else if !session.isLaserEnabled, isCursorHiddenByLaser {
            cursor.unhide()
            isCursorHiddenByLaser = false
        }
        if !session.isLaserEnabled {
            laserPoint = nil
        }
    }

    private func revealHUD() {
        isHUDVisible = true
        hudHideTask?.cancel()
        let delay = hudAutoHideDelay
        hudHideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.isHUDVisible = false
            if !self.session.isLaserEnabled {
                self.cursor.hideUntilMouseMoves()
            }
        }
    }

    private func hideHUD() {
        hudHideTask?.cancel()
        hudHideTask = nil
        isHUDVisible = false
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --enable-swift-testing --disable-xctest --filter PresentationViewModelTests`
Expected: 5 个测试全部 PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/OfficePeek/Presentation/PresentationViewModel.swift Tests/OfficePeekTests/PresentationAppTests.swift
git commit -m "feat(presentation): add presentation view model managing HUD, cursor and laser pointer"
```

---

### Task 5: 全屏演示窗口与播放画面

**Files:**
- Create: `Sources/OfficePeek/Presentation/PresentationView.swift`
- Create: `Sources/OfficePeek/Presentation/PresentationWindowController.swift`

**Interfaces:**
- Consumes: `PresentationViewModel`（Task 4），`PresentationSlideRenderer`（Task 3），`PresentationKeyMap`、`PresentationScrollAccumulator`（Task 2）
- Produces:
  - `@MainActor protocol PresentationPresenting: AnyObject { func dismiss() }`
  - `struct PresentationLaunchRequest { let fileURL: URL; let slideCount: Int; let startSlide: Int; let screen: NSScreen?; let placeholders: [Int: NSImage] }`
  - `typealias PresentationPresenterFactory = @MainActor (PresentationLaunchRequest, @escaping @MainActor (Int) -> Void) -> any PresentationPresenting`
  - `PresentationWindowController.present(_ request: PresentationLaunchRequest, onExit: @escaping @MainActor (Int) -> Void) -> any PresentationPresenting`
  - `struct PresentationView: View`（`init(viewModel:renderer:)`）

本任务为纯 AppKit/SwiftUI 胶水，逻辑已在 Task 1–4 覆盖单测；验证方式为编译 + 全量回归，交互在 Task 7 手动验证。

- [ ] **Step 1: 创建播放画面**

Create `Sources/OfficePeek/Presentation/PresentationView.swift`:

```swift
import SwiftUI
import AppKit
import OfficePeekKit

/// 演示播放画面：黑底等比居中幻灯片 + 激光点 + 跳页提示 + 黑白遮罩 + 底部 HUD
struct PresentationView: View {
    @ObservedObject var viewModel: PresentationViewModel
    @ObservedObject var renderer: PresentationSlideRenderer

    var body: some View {
        ZStack {
            stage
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.handle(.next)
                }

            if viewModel.isHUDVisible && viewModel.session.blankMode == .none {
                VStack {
                    Spacer()
                    PresentationHUDView(viewModel: viewModel)
                        .padding(.bottom, 36)
                }
                .transition(.opacity)
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                viewModel.pointerMoved(to: location)
            case .ended:
                viewModel.pointerMoved(to: nil)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isHUDVisible)
    }

    private var stage: some View {
        ZStack {
            Color.black
            slideLayer

            if viewModel.session.isLaserEnabled, let point = viewModel.laserPoint {
                LaserDotView()
                    .position(point)
                    .allowsHitTesting(false)
            }

            if !viewModel.session.jumpBuffer.isEmpty {
                Text("跳转到第 \(viewModel.session.jumpBuffer) 页")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
                    .environment(\.colorScheme, .dark)
            }

            switch viewModel.session.blankMode {
            case .black:
                Color.black
            case .white:
                Color.white
            case .none:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var slideLayer: some View {
        let slide = viewModel.session.currentSlide
        if let image = renderer.images[slide] {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else if renderer.failedSlides.contains(slide) {
            statusText("第 \(slide) 页渲染失败")
        } else if let error = renderer.loadError {
            statusText("无法播放：\(error)")
        } else if let placeholder = viewModel.placeholders[slide] {
            Image(nsImage: placeholder)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fit)
        } else {
            ProgressView()
                .controlSize(.large)
                .environment(\.colorScheme, .dark)
        }
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 18, weight: .medium))
            .foregroundColor(.white.opacity(0.85))
    }
}

/// 激光笔红点
private struct LaserDotView: View {
    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 14, height: 14)
            .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.5))
            .shadow(color: Color.red.opacity(0.9), radius: 10)
            .shadow(color: Color.red.opacity(0.6), radius: 4)
    }
}

/// 底部页码 HUD
private struct PresentationHUDView: View {
    @ObservedObject var viewModel: PresentationViewModel

    var body: some View {
        let session = viewModel.session
        HStack(spacing: 14) {
            hudButton("chevron.left", help: "上一页") {
                viewModel.handle(.previous)
            }
            .disabled(session.currentSlide <= 1)

            Text("\(session.currentSlide) / \(session.slideCount)")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(minWidth: 64)

            hudButton("chevron.right", help: "下一页") {
                viewModel.handle(.next)
            }
            .disabled(session.currentSlide >= session.slideCount)

            Divider().frame(height: 18)

            hudButton("cursorarrow.rays", help: "激光笔 (L)", isActive: session.isLaserEnabled) {
                viewModel.handle(.toggleLaser)
            }

            hudButton("xmark", help: "退出演示 (Esc)") {
                viewModel.requestExit()
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.75))
        .environment(\.colorScheme, .dark)
    }

    private func hudButton(
        _ systemImage: String,
        help: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(isActive ? .red : .white)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
```

- [ ] **Step 2: 创建窗口控制器与 presenter 协议**

Create `Sources/OfficePeek/Presentation/PresentationWindowController.swift`:

```swift
import AppKit
import SwiftUI
import OfficePeekKit

/// 演示 presenter 抽象（`AppState` 依赖它，测试注入假实现）
@MainActor
protocol PresentationPresenting: AnyObject {
    /// 由外部（文档关闭/切换）主动结束演示；不回调 onExit
    func dismiss()
}

struct PresentationLaunchRequest {
    let fileURL: URL
    let slideCount: Int
    let startSlide: Int
    let screen: NSScreen?
    let placeholders: [Int: NSImage]
}

typealias PresentationPresenterFactory = @MainActor (
    PresentationLaunchRequest,
    @escaping @MainActor (Int) -> Void
) -> any PresentationPresenting

/// 可成为 key 的无边框窗口
final class PresentationWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 无边框全屏演示窗口控制器：覆盖目标屏幕、隐藏 Dock/菜单栏、本地监听键盘/滚动/右键
@MainActor
final class PresentationWindowController: NSWindowController, NSWindowDelegate, PresentationPresenting {
    private let viewModel: PresentationViewModel
    private let targetScreen: NSScreen
    private let onExit: @MainActor (Int) -> Void
    private var scrollAccumulator = PresentationScrollAccumulator()
    private var eventMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var previousPresentationOptions: NSApplication.PresentationOptions = []
    private var isTornDown = false

    static func present(
        _ request: PresentationLaunchRequest,
        onExit: @escaping @MainActor (Int) -> Void
    ) -> any PresentationPresenting {
        let controller = PresentationWindowController(request: request, onExit: onExit)
        controller.show()
        return controller
    }

    init(request: PresentationLaunchRequest, onExit: @escaping @MainActor (Int) -> Void) {
        let screen = request.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let scale = screen.backingScaleFactor
        let pixelSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        let renderer = PresentationSlideRenderer(fileURL: request.fileURL, targetPixelSize: pixelSize)
        let viewModel = PresentationViewModel(
            renderer: renderer,
            slideCount: request.slideCount,
            startSlide: request.startSlide,
            placeholders: request.placeholders
        )

        let window = PresentationWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenNone]
        window.acceptsMouseMovedEvents = true
        window.contentView = NSHostingView(
            rootView: PresentationView(viewModel: viewModel, renderer: renderer)
        )
        window.setFrame(screen.frame, display: true)

        self.viewModel = viewModel
        self.targetScreen = screen
        self.onExit = onExit
        super.init(window: window)
        window.delegate = self
        viewModel.onExit = { [weak self] lastSlide in
            self?.finish(lastSlide: lastSlide)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        previousPresentationOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        installEventMonitor()
        observeScreenChanges()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        viewModel.start()
    }

    func dismiss() {
        tearDown()
    }

    func windowWillClose(_ notification: Notification) {
        finish(lastSlide: viewModel.session.currentSlide)
    }

    // MARK: - 事件

    private func installEventMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .scrollWheel, .rightMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.consume(event) ? nil : event
            }
        }
    }

    /// 返回 true 表示事件已被演示模式消费
    private func consume(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        switch event.type {
        case .keyDown:
            guard let command = PresentationKeyMap.command(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags
            ) else {
                return false
            }
            viewModel.handle(command)
            return true
        case .scrollWheel:
            if let command = scrollAccumulator.consume(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                timestamp: event.timestamp
            ) {
                viewModel.handle(command)
            }
            return true
        case .rightMouseDown:
            viewModel.handle(.previous)
            return true
        default:
            return false
        }
    }

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenChange()
            }
        }
    }

    private func handleScreenChange() {
        guard !isTornDown else { return }
        let targetID = Self.screenNumber(targetScreen)
        if let screen = NSScreen.screens.first(where: { Self.screenNumber($0) == targetID }) {
            window?.setFrame(screen.frame, display: true)
        } else {
            finish(lastSlide: viewModel.session.currentSlide)
        }
    }

    private static func screenNumber(_ screen: NSScreen) -> NSNumber? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    // MARK: - 收尾

    private func finish(lastSlide: Int) {
        guard !isTornDown else { return }
        tearDown()
        onExit(lastSlide)
    }

    private func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        viewModel.finish()
        NSApp.presentationOptions = previousPresentationOptions
        window?.delegate = nil
        window?.orderOut(nil)
        window?.close()
    }
}
```

> 说明：本地事件监听在 `NSApplication.sendEvent` 分发前执行，早于菜单快捷键匹配，因此 `Esc` 不会触发「关闭查找栏」菜单项；带 `⌘` 的按键由 `PresentationKeyMap` 返回 `nil` 透传，`⌘W` 会走 `AppState.closeDocument()` 并自动结束演示（Task 6）。

- [ ] **Step 3: 编译并全量回归**

Run: `swift build && swift test --enable-swift-testing --disable-xctest`
Expected: 编译成功、无新增警告；全部测试 PASS。

- [ ] **Step 4: Commit**

```bash
git add Sources/OfficePeek/Presentation/PresentationView.swift Sources/OfficePeek/Presentation/PresentationWindowController.swift
git commit -m "feat(presentation): add borderless fullscreen presentation window and slide stage"
```

---

### Task 6: AppState 启动/结束演示

**Files:**
- Modify: `Sources/OfficePeek/App/AppState.swift`
- Test: `Tests/OfficePeekTests/PresentationAppTests.swift`（追加 Suite）

**Interfaces:**
- Consumes: `PresentationPresenting`、`PresentationLaunchRequest`、`PresentationPresenterFactory`、`PresentationWindowController.present`（Task 5），`PresentationStart`（Task 1）
- Produces:
  - `@Published public private(set) var isPresenting: Bool`
  - `@Published public private(set) var canStartPresentation: Bool`
  - `public func startPresentation(_ start: PresentationStart, on screen: NSScreen? = nil)`
  - `public func endPresentation(lastSlide: Int? = nil)`
  - `internal var presenterFactory: PresentationPresenterFactory`
  - `internal func resolvePresentationSlideCount() -> Int?`

- [ ] **Step 1: Write the failing test**

在 `Tests/OfficePeekTests/PresentationAppTests.swift` 末尾追加：

```swift
@MainActor
final class FakePresenter: PresentationPresenting {
    var dismissCount = 0
    func dismiss() { dismissCount += 1 }
}

@Suite("AppState 演示启动与结束")
struct AppStatePresentationTests {

    @MainActor
    private final class FactoryRecorder {
        var requests: [PresentationLaunchRequest] = []
        var exitHandlers: [@MainActor (Int) -> Void] = []
        var presenters: [FakePresenter] = []
    }

    @MainActor
    private func makeAppState(recorder: FactoryRecorder, dir: URL) -> AppState {
        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.presenterFactory = { request, onExit in
            let presenter = FakePresenter()
            recorder.requests.append(request)
            recorder.exitHandlers.append(onExit)
            recorder.presenters.append(presenter)
            return presenter
        }
        return appState
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-appstate-present-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("非 PPTX 文档不能启动演示")
    @MainActor
    func rejectsNonPptx() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let docxURL = dir.appendingPathComponent("doc.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: docxURL)

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: docxURL)
        appState.startPresentation(.beginning)

        #expect(!appState.isPresenting)
        #expect(recorder.requests.isEmpty)
    }

    @Test("PPTX 启动演示、忽略重复启动、Esc 回调结束并 dismiss 不重复")
    @MainActor
    func startsAndEndsPresentation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pptxURL = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: pptxURL, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2"),
            (backgroundHex: "0000FF", title: "3")
        ])

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: pptxURL)
        appState.presentSearch()
        #expect(appState.resolvePresentationSlideCount() == 3)

        appState.startPresentation(.currentSlide)
        #expect(appState.isPresenting)
        #expect(!appState.previewController.isSearchPresented)
        #expect(recorder.requests.count == 1)
        let request = try #require(recorder.requests.first)
        #expect(request.slideCount == 3)
        #expect(request.startSlide == 1)
        #expect(request.fileURL == pptxURL.standardizedFileURL)

        appState.startPresentation(.beginning)
        #expect(recorder.requests.count == 1)

        let onExit = try #require(recorder.exitHandlers.first)
        onExit(2)
        #expect(!appState.isPresenting)
        let presenter = try #require(recorder.presenters.first)
        #expect(presenter.dismissCount == 1)

        appState.endPresentation(lastSlide: 3)
        #expect(presenter.dismissCount == 1)
    }

    @Test("关闭或切换文档时自动结束演示")
    @MainActor
    func closingDocumentEndsPresentation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pptxURL = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: pptxURL, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2")
        ])

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: pptxURL)
        appState.startPresentation(.beginning)
        #expect(appState.isPresenting)

        appState.closeDocument()
        #expect(!appState.isPresenting)
        let firstPresenter = try #require(recorder.presenters.first)
        #expect(firstPresenter.dismissCount == 1)

        appState.openDocument(at: pptxURL)
        appState.startPresentation(.beginning)
        #expect(appState.isPresenting)
        appState.openDocument(at: pptxURL)
        #expect(!appState.isPresenting)
        let secondPresenter = try #require(recorder.presenters.last)
        #expect(secondPresenter.dismissCount == 1)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --enable-swift-testing --disable-xctest --filter AppStatePresentationTests`
Expected: 编译失败，`value of type 'AppState' has no member 'presenterFactory'`。

- [ ] **Step 3: Write minimal implementation**

修改 `Sources/OfficePeek/App/AppState.swift`：

3a. 文件顶部 import 增加 `Combine`：

```swift
import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers
import JZOffice
import OfficePeekKit
```

3b. 在 `@Published public var toastMessage: String?` 之后新增：

```swift
    @Published public private(set) var isPresenting: Bool = false
    @Published public private(set) var canStartPresentation: Bool = false
```

3c. 在 `private var prewarmingSearchPath: String?` 之后新增：

```swift
    internal var presenterFactory: PresentationPresenterFactory = { request, onExit in
        PresentationWindowController.present(request, onExit: onExit)
    }
    private var activePresenter: (any PresentationPresenting)?
    private var cancellables: Set<AnyCancellable> = []
```

3d. 将 `init` 替换为：

```swift
    public init(recentStore: RecentFilesStore? = nil) {
        self.recentStore = recentStore ?? RecentFilesStore()
        previewController.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshPresentationAvailability()
                }
            }
            .store(in: &cancellables)
    }
```

3e. `openDocument(at:)` 中 `guard FileManager...` 之后、`cancelSearchPrewarm()` 之前插入一行；`closeDocument()` 第一行插入同一行：

```swift
        endPresentation()
```

3f. 在 `cancelSearchPrewarm()` 方法之后新增：

```swift
    // MARK: - 演示模式

    /// 从当前页或首页开始全屏演示（仅 PPTX）
    public func startPresentation(_ start: PresentationStart, on screen: NSScreen? = nil) {
        guard !isPresenting,
              let url = activeFileURL,
              let slideCount = resolvePresentationSlideCount() else {
            return
        }
        previewController.dismissSearch()
        let request = PresentationLaunchRequest(
            fileURL: url.standardizedFileURL,
            slideCount: slideCount,
            startSlide: start.startSlide(currentPage: previewController.currentPage, slideCount: slideCount),
            screen: screen ?? NSScreen.main,
            placeholders: pageThumbnailCache.pageImages
        )
        isPresenting = true
        refreshPresentationAvailability()
        activePresenter = presenterFactory(request) { [weak self] lastSlide in
            self?.endPresentation(lastSlide: lastSlide)
        }
    }

    /// 结束演示；`lastSlide` 非空时把阅读视图同步到该页
    public func endPresentation(lastSlide: Int? = nil) {
        guard isPresenting else { return }
        let presenter = activePresenter
        activePresenter = nil
        isPresenting = false
        presenter?.dismiss()
        if let lastSlide {
            previewController.jumpToPage(lastSlide)
        }
        refreshPresentationAvailability()
    }

    /// 解析当前文档可演示的幻灯片数：优先使用预览控制器已加载的元数据，未加载时轻量读取
    internal func resolvePresentationSlideCount() -> Int? {
        guard let url = activeFileURL else { return nil }
        if let meta = previewController.metadata {
            return meta.format == .pptx && meta.pageCount > 0 ? meta.pageCount : nil
        }
        guard url.pathExtension.lowercased() == "pptx",
              let meta = try? OfficeMetadata.read(from: url),
              meta.format == .pptx,
              meta.pageCount > 0 else {
            return nil
        }
        return meta.pageCount
    }

    private func refreshPresentationAvailability() {
        let meta = previewController.metadata
        let available = !isPresenting
            && activeFileURL != nil
            && meta?.format == .pptx
            && (meta?.pageCount ?? 0) > 0
        if available != canStartPresentation {
            canStartPresentation = available
        }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --enable-swift-testing --disable-xctest --filter AppStatePresentationTests`
Expected: 3 个测试全部 PASS。随后全量回归：`swift test --enable-swift-testing --disable-xctest`，Expected 全部 PASS（重点确认既有 `presentSearchPrewarmsIndexAndCoversFloatingDocxText` 未受影响）。

- [ ] **Step 5: Commit**

```bash
git add Sources/OfficePeek/App/AppState.swift Tests/OfficePeekTests/PresentationAppTests.swift
git commit -m "feat(presentation): start and end PPTX presentations from AppState"
```

---

### Task 7: 播放入口、文档与手动验收

**Files:**
- Modify: `Sources/OfficePeek/Views/DocumentReaderView.swift:82`（`ToolbarItemGroup(placement: .primaryAction)` 开头）
- Modify: `Sources/OfficePeek/App/OfficePeekApp.swift:122`（`CommandMenu("查找与导航")` 之后）
- Modify: `README.md`（「核心特性」列表）

**Interfaces:**
- Consumes: `AppState.startPresentation(_:on:)`、`AppState.isPresenting`、`AppState.canStartPresentation`（Task 6）

- [ ] **Step 1: 工具栏播放按钮**

在 `DocumentReaderView.swift` 的 `ToolbarItemGroup(placement: .primaryAction) {` 下一行、`if controller.pageCount > 1 {` 之前插入：

```swift
                if controller.metadata?.format == .pptx && controller.pageCount > 0 {
                    Menu {
                        Button("从头开始播放") {
                            appState.startPresentation(.beginning)
                        }
                        Button("从当前幻灯片播放") {
                            appState.startPresentation(.currentSlide)
                        }
                        if NSScreen.screens.count > 1 {
                            Divider()
                            Section("在指定显示器上播放") {
                                ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                                    Button(screen.localizedName) {
                                        appState.startPresentation(.currentSlide, on: screen)
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    } primaryAction: {
                        appState.startPresentation(.currentSlide)
                    }
                    .disabled(appState.isPresenting)
                    .help("播放幻灯片（⌘↩ 从当前页，⌘⇧↩ 从头）")
                }
```

- [ ] **Step 2: 「播放」菜单与快捷键**

在 `OfficePeekApp.swift` 中 `CommandMenu("查找与导航") { ... }` 结束的 `}` 之后、`CommandMenu("视图")` 之前插入：

```swift
            CommandMenu("播放") {
                Button("从头开始播放") {
                    appState.startPresentation(.beginning)
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!appState.canStartPresentation)

                Button("从当前幻灯片播放") {
                    appState.startPresentation(.currentSlide)
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!appState.canStartPresentation)
            }
```

- [ ] **Step 3: README 核心特性**

在 `README.md`「核心特性」中「三格式专属导航侧边栏」条目之前插入：

```markdown
- **PPTX 全屏演示模式**：
  - 工具栏「播放」或 `⌘↩`（从当前页）/ `⌘⇧↩`（从头）进入独立无边框全屏放映窗口，多显示器时可选择播放屏幕；
  - 方向键 / 空格 / 回车 / `PageUp` `PageDown`、鼠标单击（右键上一页）、触控板滑动与滚轮翻页，数字 + 回车跳页；
  - `B` / `W` 黑屏与白屏、`L` 激光笔、自动隐藏的页码 HUD 与光标，`Esc` 退出并同步阅读位置。
```

- [ ] **Step 4: 编译、全量测试与打包**

Run: `swift build && swift test --enable-swift-testing --disable-xctest && ./scripts/build-app.sh`
Expected: 全部 PASS，生成 `build/OfficePeek.app`。

- [ ] **Step 5: 手动验收（`open build/OfficePeek.app`，打开一个多页 PPTX）**

逐项确认并记录结果：

- [ ] 工具栏仅在 PPTX 时出现「播放」；DOCX/XLSX/CSV 不出现，「播放」菜单项置灰。
- [ ] 单击「播放」从当前页开始；下拉「从头开始播放」从第 1 页开始；`⌘↩` / `⌘⇧↩` 行为一致。
- [ ] 播放窗口铺满屏幕，Dock 与菜单栏隐藏，幻灯片黑边等比居中、文字清晰（Retina 不糊）。
- [ ] `→` `↓` 空格 回车 `PageDown` `N` 下一页；`←` `↑` `Delete` `PageUp` `P` 上一页；`Home`/`End` 首末页；末页继续前进不退出。
- [ ] 鼠标左键下一页、右键上一页；触控板双指一次滑动只翻一页；鼠标滚轮一格翻一页。
- [ ] 输入 `1` `2` 回车跳第 12 页（越界跳末页），输入时中央显示提示；`Esc` 先清空输入。
- [ ] `B` 黑屏、`W` 白屏，再按或按翻页键恢复且不翻页；`Esc` 先退出黑白屏。
- [ ] `L` 开启激光笔：光标隐藏、红点跟随；再按 `L` 光标恢复。
- [ ] HUD 鼠标移动出现、2.5s 后淡出且光标同步隐藏；HUD 按钮可用。
- [ ] `Esc` 退出后 Dock/菜单栏恢复、光标可见，阅读视图停在退出时的页。
- [ ] 外接显示器：下拉选择外接屏播放；播放中拔掉外接屏自动退出并恢复。
- [ ] 播放中 `⌘Tab` 切走再切回仍可继续；播放中 `⌘W` 回到主页且演示结束；`⌘Q` 正常退出。
- [ ] 打开查找栏后开始播放，查找栏自动关闭；播放中 `Esc` 不触发其他菜单项。

- [ ] **Step 6: Commit**

```bash
git add Sources/OfficePeek/Views/DocumentReaderView.swift Sources/OfficePeek/App/OfficePeekApp.swift README.md
git commit -m "feat(presentation): add play toolbar button, menu shortcuts and README docs"
```
