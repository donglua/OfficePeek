# OfficePeek 全应用排版、图标与样式重构实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 OfficePeek 彻底升级为符合 macOS 14+ HIG 标准的原生文档查看器，包含统一标题工具栏（Unified Toolbar）、SF Symbols 6 矢量语义图标体系、集中式 Design Tokens、专属 Squircle 拟物 App Icon 与全新欢迎页及侧边栏。

**Architecture:** 提取集中式 `Theme` 模块（色彩、字阶、间距），重构 `FormatBadgeView` 与 `RecentFileCardView` 基础组件；使用系统级 `.toolbar` 彻底替代内嵌 `HStack` 工具条；升级 `WelcomeView` 的动态投放与胶囊筛选；升级 `DocumentSidebarView` 为半透明磨砂卡片质感；完善快捷键与菜单命令。

**Tech Stack:** macOS 14+ (Sonoma/Sequoia), Swift 5.9, SwiftUI, AppKit, SF Symbols 6, JZOffice

**Spec:** `docs/superpowers/specs/2026-11-11-officepeek-redesign-design.md`

## Global Constraints
- Target platform: macOS 14.0+ (`.macOS(.v14)`)
- Zero external package dependencies (keep only `JZOffice` from `viewer-macos`)
- Maintain full compatibility with `RecentFilesStore` and `AppState`
- Preserve all existing shortcuts and add standard HIG shortcuts
- Do NOT commit documents/specs to git per user explicit request

---

### Task 1: 建立集中式 Design Tokens（ThemeColor, ThemeTypography, ThemeSpacing）

**Files:**
- Create: `Sources/OfficePeek/Theme/ThemeColor.swift`
- Create: `Sources/OfficePeek/Theme/ThemeTypography.swift`
- Create: `Sources/OfficePeek/Theme/ThemeSpacing.swift`
- Create: `Tests/OfficePeekTests/ThemeTests.swift`

**Interfaces:**
- Produces:
  - `ThemeColor.docxPrimary: Color`, `ThemeColor.pptxPrimary: Color`, `ThemeColor.xlsxPrimary: Color`
  - `ThemeColor.docxTint: Color`, `ThemeColor.pptxTint: Color`, `ThemeColor.xlsxTint: Color`
  - `ThemeColor.windowBackground: Color`, `ThemeColor.cardBackground: Color`, `ThemeColor.subtleBorder: Color`
  - `ThemeTypography.heroTitle: Font`, `ThemeTypography.windowTitle: Font`, `ThemeTypography.sectionHeader: Font`
  - `ThemeTypography.bodyPrimary: Font`, `ThemeTypography.bodySecondary: Font`, `ThemeTypography.captionBadge: Font`
  - `ThemeTypography.monospacedValue: Font`
  - `ThemeSpacing.xxs: CGFloat`, `xs: CGFloat`, `sm: CGFloat`, `md: CGFloat`, `lg: CGFloat`, `xl: CGFloat`
  - `ThemeRadius.small: CGFloat`, `medium: CGFloat`, `large: CGFloat`, `squircle: CGFloat`

- [ ] **Step 1: 编写 Design Tokens 单元测试**
在 `Tests/OfficePeekTests/ThemeTests.swift` 中编写测试：
```swift
import XCTest
import SwiftUI
@testable import OfficePeek
import JZOffice

final class ThemeTests: XCTestCase {
    func testFormatColors() {
        XCTAssertNotNil(ThemeColor.color(for: .docx))
        XCTAssertNotNil(ThemeColor.color(for: .pptx))
        XCTAssertNotNil(ThemeColor.color(for: .xlsx))
    }
}
```

- [ ] **Step 2: 运行测试以确认失败**
命令：`swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter ThemeTests`
预期：编译失败，提示 `ThemeColor` 未定义。

- [ ] **Step 3: 实现 ThemeColor, ThemeTypography 与 ThemeSpacing**
创建 `Sources/OfficePeek/Theme/` 并在其中实现：
- `ThemeColor.swift`:
```swift
import SwiftUI
import JZOffice

public enum ThemeColor {
    public static let docxPrimary = Color(red: 0.16, green: 0.44, blue: 0.96)
    public static let docxTint = Color.blue.opacity(0.12)

    public static let pptxPrimary = Color(red: 0.94, green: 0.38, blue: 0.12)
    public static let pptxTint = Color.orange.opacity(0.12)

    public static let xlsxPrimary = Color(red: 0.10, green: 0.65, blue: 0.34)
    public static let xlsxTint = Color.green.opacity(0.12)

    public static func color(for kind: OfficeKind) -> Color {
        switch kind {
        case .docx: return docxPrimary
        case .pptx: return pptxPrimary
        case .xlsx: return xlsxPrimary
        }
    }

    public static func tint(for kind: OfficeKind) -> Color {
        switch kind {
        case .docx: return docxTint
        case .pptx: return pptxTint
        case .xlsx: return xlsxTint
        }
    }

    public static let subtleBorder = Color.primary.opacity(0.08)
    public static let subtleBorderDark = Color.white.opacity(0.10)
}
```
- `ThemeTypography.swift`:
```swift
import SwiftUI

public enum ThemeTypography {
    public static let heroTitle = Font.system(size: 20, weight: .bold, design: .rounded)
    public static let windowTitle = Font.system(size: 13, weight: .semibold)
    public static let sectionHeader = Font.system(size: 12, weight: .bold)
    public static let bodyPrimary = Font.system(size: 13, weight: .regular)
    public static let bodySecondary = Font.system(size: 11, weight: .regular)
    public static let captionBadge = Font.system(size: 10, weight: .bold, design: .rounded)
    public static let monospacedValue = Font.system(size: 11, weight: .medium, design: .monospaced)
}
```
- `ThemeSpacing.swift`:
```swift
import SwiftUI

public enum ThemeSpacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
}

public enum ThemeRadius {
    public static let small: CGFloat = 6
    public static let medium: CGFloat = 10
    public static let large: CGFloat = 14
    public static let squircle: CGFloat = 18
}
```

- [ ] **Step 4: 运行测试验证通过**
命令：`swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter ThemeTests`
预期：PASS。

---

### Task 2: 构建 App Icon 拟物矢量组件（BrandLogoView）

**Files:**
- Create: `Sources/OfficePeek/Views/BrandLogoView.swift`

**Interfaces:**
- Produces: `BrandLogoView(size: CGFloat)`

- [ ] **Step 1: 实现 BrandLogoView**
在 `Sources/OfficePeek/Views/BrandLogoView.swift` 中实现遵循 HIG 的拟物概念 A「三格式折页透镜」Logo：
- 蓝/橙/绿微立体折角纸张层叠
- 中央微光放大透视透镜
- 连续曲率 Squircle 边框与微光反射
- 支持传参 `size` 动态无损缩放

- [ ] **Step 2: 编译验证**
命令：`swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：编译成功。

---

### Task 3: 重构 FormatBadgeView 与 RecentFileCardView 基础卡片

**Files:**
- Modify: `Sources/OfficePeek/Views/FormatBadgeView.swift`
- Create: `Sources/OfficePeek/Views/RecentFileCardView.swift`

**Interfaces:**
- Produces:
  - `FormatBadgeView(kind: OfficeKind, compact: Bool = false)`
  - `RecentFileCardView(item: RecentFileRecord, thumbnail: CGImage?, onOpen: () -> Void, onTogglePin: () -> Void, onExportPDF: () -> Void, onReveal: () -> Void, onRemove: () -> Void)`

- [ ] **Step 1: 升级 FormatBadgeView**
使用 `ThemeColor` 与 `ThemeTypography.captionBadge`，支持紧凑胶囊与微光描边。

- [ ] **Step 2: 将 RecentFileCardView 独立并升级质感**
- 悬停浮起微动效（Hover Elevation: `isHovered ? 6 : 1`）
- 缩略图 0.5pt 防消融边框与格式专用占位背景
- 常驻置顶金色图钉状态指示
- 右键上下文菜单（`contextMenu`）：打开、在 Finder 中定位、复制路径、导出 PDF、删除记录

- [ ] **Step 3: 编译并运行已有测试**
命令：`swift test --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：PASS。

---

### Task 4: 重构欢迎主页（WelcomeView）

**Files:**
- Modify: `Sources/OfficePeek/Views/WelcomeView.swift`

- [ ] **Step 1: 升级顶部 Brand Header**
引入 `BrandLogoView(size: 42)`，搭配版本徽章与 `ThemeTypography.heroTitle`。

- [ ] **Step 2: 升级智能拖拽区（Interactive Drop Zone）**
使用 SF Symbol `arrow.up.doc.fill` 替代 Emoji `📂`，添加 `onDrop(isTargeted:)` 悬停动态流光边框与轻弹簧缩放。

- [ ] **Step 3: 升级格式分段胶囊（Filter Capsule Bar）**
引入各格式数量动态统计（如 `全部 (4)`、`DOCX (2)`），搭配平滑弹簧切换动画。

- [ ] **Step 4: 编译验证**
命令：`swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：PASS。

---

### Task 5: 重构文档专属侧边栏（DocumentSidebarView）

**Files:**
- Modify: `Sources/OfficePeek/Views/DocumentSidebarView.swift`

- [ ] **Step 1: 升级背景材质与边框**
侧边栏背景采用系统半透明材质 `.regularMaterial`，右侧带精细分割线。

- [ ] **Step 2: 重构 PPTX 幻灯片导航栏**
微立体幻灯片卡片，角标显示两位数页码（如 `01`, `02`），激活页呈现 AccentColor 外发光高亮边框。

- [ ] **Step 3: 重构 XLSX 工作表目录与 DOCX 属性检查器**
- XLSX：`tablecells` 矢量小图标与系统级 List Selection 胶囊高亮。
- DOCX：结构化卡片排版，呈现尺寸、页数与排版提示。

- [ ] **Step 4: 侧边栏底部返回主页入口**
改用标准 SF Symbol `chevron.backward` 与 `ThemeTypography.bodySecondary`。

- [ ] **Step 5: 编译验证**
命令：`swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：PASS。

---

### Task 6: 重构阅读器主视图与统一系统级 Toolbar（DocumentReaderView & OfficePeekApp）

**Files:**
- Modify: `Sources/OfficePeek/Views/DocumentReaderView.swift`
- Modify: `Sources/OfficePeek/App/OfficePeekApp.swift`
- Modify: `Sources/OfficePeek/App/AppState.swift`

- [ ] **Step 1: 移除 DocumentReaderView 内容区自定义 HStack**
彻底删除 `readerToolbar`，改为系统原生 `.toolbar`。

- [ ] **Step 2: 编排 ToolbarItemGroup 原生项目**
- `placement: .navigation`: 侧栏显隐按钮（`sidebar.left`）+ 返回主页按钮（`chevron.backward`）
- `placement: .principal`: 居中文档代理（`FormatBadgeView` + 文件名）
- `placement: .primaryAction`:
  - 翻页控制组（`ControlGroup` + `chevron.left` / `chevron.right`）
  - 缩放控制组（`ControlGroup` + `minus` / `100%` / `plus`）
  - 搜索按钮（`magnifyingglass`）
  - 警告提示（`exclamationmark.triangle.fill`）
  - 导出菜单（`square.and.arrow.up`）

- [ ] **Step 3: 在 OfficePeekApp 中配置 Unified Window Toolbar 样式**
添加 `.windowToolbarStyle(.unified(showsTitle: false))`，确保系统交通灯和 ToolbarItem 完美融合。

- [ ] **Step 4: 编译验证**
命令：`swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：PASS。

---

### Task 7: 全量测试、构建与打包验证

**Files:**
- Modify: `scripts/build-app.sh`（如需配套资源）
- Run: `Tests/OfficePeekTests`
- Run: `scripts/build-app.sh`

- [ ] **Step 1: 运行全量单元测试**
命令：`swift test --package-path /Users/donglua/proj/opensource/OfficePeek`
预期：All tests pass (0 failures).

- [ ] **Step 2: 运行打包脚本验证构建**
命令：`cd /Users/donglua/proj/opensource/OfficePeek && ./scripts/build-app.sh`
预期：成功生成 `build/OfficePeek.app`，体积约 2.6 MB。
