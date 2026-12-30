# OfficePeek 整体 UI 美化实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 OfficePeek 全应用升级为极致原生 macOS 质感（方案 A：通透单窗画廊风），统一完善主题系统、欢迎主页、文档卡片、全窗拖拽浮层、阅读器与侧边栏、兼容性弹窗及毛玻璃 Toast。

**Architecture:** 保留既有 `Theme*` 公开 API 与 `RecentFilesStore` 数据模型向后兼容性，仅在 `OfficePeekKit` 增量补充纯逻辑辅助方法（相对时间格式化与置顶/非置顶分区视图属性）；在 `OfficePeek` 抽取共享拖拽浮层组件 `DropOverlayView` 并消除重复 `onDrop` 解析代码，然后自底向上升级 Theme、卡片、欢迎主页、侧边栏、阅读器与根容器。

**Tech Stack:** Swift 5.9, SwiftUI (macOS 14+), AppKit, Swift Testing (`Testing`), `JZOffice`

**Spec:** `docs/superpowers/specs/2026-11-22-ui-redesign-design.md`

## Global Constraints

- 最低运行平台：`macOS 14+`（`Package.swift` 中 `.macOS(.v14)`）
- 保持 `ThemeColor`、`ThemeTypography`、`ThemeSpacing`、`ThemeRadius`、`RecentFileCardView.init`、`FormatBadgeView.init` 既有公开签名向后兼容
- 所有界面遵循原生浅色/深色外观自适应（优先使用语义系统色、macOS 原生 Material 与 `Color.accentColor`）
- 禁止破坏既有 `swift test` 测试集（`ThemeTests` 与 `OfficePeekTests`）

---

### Task 1: OfficePeekKit 相对时间格式化与画廊分区属性

**Files:**
- Modify: `Sources/OfficePeekKit/RecentFilesStore.swift`
- Test: `Tests/OfficePeekTests/OfficePeekTests.swift`

**Interfaces:**
- Produces:
  - `RecentFileRecord.relativeLastOpenedText(relativeTo referenceDate: Date = Date()) -> String`
  - `RecentFilesStore.pinnedFilteredRecords: [RecentFileRecord]`
  - `RecentFilesStore.unpinnedFilteredRecords: [RecentFileRecord]`

- [ ] **Step 1: Write the failing test**

In `Tests/OfficePeekTests/OfficePeekTests.swift`, add test inside `OfficePeekTests`:

```swift
    @Test("RecentFileRecord 相对时间格式化与置顶分区属性正确区分记录")
    @MainActor
    func relativeLastOpenedTextAndPartitions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-partition-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let justNow = RecentFileRecord(
            path: tempDir.appendingPathComponent("a.docx").path,
            displayName: "a.docx",
            format: .docx,
            pageCount: 1,
            sheetNames: [],
            fileSizeBytes: 512,
            lastOpenedAt: now.addingTimeInterval(-20),
            isPinned: true
        )
        let twoHoursAgo = RecentFileRecord(
            path: tempDir.appendingPathComponent("b.pptx").path,
            displayName: "b.pptx",
            format: .pptx,
            pageCount: 4,
            sheetNames: [],
            fileSizeBytes: 1024,
            lastOpenedAt: now.addingTimeInterval(-2 * 3600),
            isPinned: false
        )
        let yesterday = RecentFileRecord(
            path: tempDir.appendingPathComponent("c.xlsx").path,
            displayName: "c.xlsx",
            format: .xlsx,
            pageCount: 2,
            sheetNames: ["Sheet1"],
            fileSizeBytes: 2048,
            lastOpenedAt: now.addingTimeInterval(-26 * 3600),
            isPinned: false
        )

        #expect(justNow.relativeLastOpenedText(relativeTo: now) == "刚刚")
        #expect(twoHoursAgo.relativeLastOpenedText(relativeTo: now) == "2 小时前")
        #expect(yesterday.relativeLastOpenedText(relativeTo: now) == "昨天")

        let store = RecentFilesStore(storageURL: tempDir.appendingPathComponent("recent.json"))
        store.register(record: justNow)
        store.register(record: twoHoursAgo)
        store.register(record: yesterday)

        #expect(store.pinnedFilteredRecords.map(\.id) == [justNow.id])
        #expect(store.unpinnedFilteredRecords.map(\.id) == [twoHoursAgo.id, yesterday.id])
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter relativeLastOpenedTextAndPartitions`
Expected: FAIL with missing `relativeLastOpenedText` / `pinnedFilteredRecords` / `unpinnedFilteredRecords`.

- [ ] **Step 3: Write minimal implementation**

In `Sources/OfficePeekKit/RecentFilesStore.swift`:
1. On `RecentFileRecord`:
```swift
    public func relativeLastOpenedText(relativeTo referenceDate: Date = Date()) -> String {
        let elapsed = max(0, referenceDate.timeIntervalSince(lastOpenedAt))
        if elapsed < 60 {
            return "刚刚"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes) 分钟前"
        }
        let hours = Int(elapsed / 3600)
        if hours < 24 {
            return "\(hours) 小时前"
        }
        let calendar = Calendar.current
        if calendar.isDateInYesterday(lastOpenedAt) || (hours >= 24 && hours < 48 && calendar.dateComponents([.day], from: calendar.startOfDay(for: lastOpenedAt), to: calendar.startOfDay(for: referenceDate)).day == 1) {
            return "昨天"
        }
        let days = Int(elapsed / 86_400)
        if days < 7 {
            return "\(days) 天前"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = calendar.isDate(lastOpenedAt, equalTo: referenceDate, toGranularity: .year)
            ? "M月d日"
            : "yyyy/M/d"
        return formatter.string(from: lastOpenedAt)
    }
```
2. On `RecentFilesStore`:
```swift
    public var pinnedFilteredRecords: [RecentFileRecord] {
        filteredRecords.filter(\.isPinned)
    }

    public var unpinnedFilteredRecords: [RecentFileRecord] {
        filteredRecords.filter { !$0.isPinned }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter relativeLastOpenedTextAndPartitions`
Expected: PASS

---

### Task 2: Theme 设计系统扩展

**Files:**
- Modify: `Sources/OfficePeek/Theme/ThemeColor.swift`
- Modify: `Sources/OfficePeek/Theme/ThemeTypography.swift`
- Modify: `Sources/OfficePeek/Theme/ThemeSpacing.swift`
- Test: `Tests/OfficePeekTests/ThemeTests.swift`

**Interfaces:**
- Produces:
  - `ThemeColor.thumbnailStageBackground`, `ThemeColor.segmentedTrackBackground`, `ThemeColor.segmentedPillBackground`, `ThemeColor.elevatedBorder`, `ThemeColor.hairlineSeparator`, `ThemeColor.skeletonFill`
  - `ThemeTypography.cardTitle`, `ThemeTypography.metaCaption`, `ThemeTypography.sidebarBadge`
  - `ThemeRadius.card` (`12`)

- [ ] **Step 1: Write failing test assertions in `ThemeTests.swift`**

Add references to the new tokens in `ThemeTests.swift` inside `formatColors()`, `typographyTokens()`, and `spacingAndRadiusTokens()`:

```swift
        _ = ThemeColor.thumbnailStageBackground
        _ = ThemeColor.segmentedTrackBackground
        _ = ThemeColor.segmentedPillBackground
        _ = ThemeColor.elevatedBorder
        _ = ThemeColor.hairlineSeparator
        _ = ThemeColor.skeletonFill
```
```swift
        _ = ThemeTypography.cardTitle
        _ = ThemeTypography.metaCaption
        _ = ThemeTypography.sidebarBadge
```
```swift
        #expect(ThemeRadius.card == 12)
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter ThemeTests`
Expected: FAIL with missing members.

- [ ] **Step 3: Implement Theme extensions**

Update `ThemeColor.swift`, `ThemeTypography.swift`, `ThemeSpacing.swift` keeping every existing token untouched and adding the new tokens with native macOS `NSColor`/semantic opacity semantics.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --package-path /Users/donglua/proj/opensource/OfficePeek --filter ThemeTests`
Expected: PASS

---

### Task 3: 共享拖拽浮层组件（DropOverlayView）与格式徽章微调（FormatBadgeView）

**Files:**
- Create: `Sources/OfficePeek/Views/DropOverlayView.swift`
- Modify: `Sources/OfficePeek/Views/FormatBadgeView.swift`

**Interfaces:**
- Produces:
  - `DropOverlayView(isTargeted: Bool)`
  - `DropOverlayView.extractFirstFileURL(from providers: [NSItemProvider], onResolved: @escaping @MainActor (URL) -> Void) -> Bool`

- [ ] **Step 1: Create `DropOverlayView.swift`**

Implement full-window `.ultraThinMaterial` overlay with centered native macOS card (`arrow.down.doc.fill`, `"松手以预览文档"`, `"支持 .docx / .pptx / .xlsx · 离线极速打开"`, three compact `FormatBadgeView` badges, accent stroke & soft shadow) plus shared `extractFirstFileURL` helper handling `URL`, `NSURL`, and `Data` representations cleanly.

- [ ] **Step 2: Refine `FormatBadgeView.swift`**

Enhance subtle highlight border and capsule/rounded-rect crispness while maintaining exact `init(kind:compact:)` API.

- [ ] **Step 3: Build to verify compilation**

Run: `swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
Expected: Build succeeds.

---

### Task 4: 欢迎主页与最近文档卡片升级（RecentFileCardView & WelcomeView）

**Files:**
- Modify: `Sources/OfficePeek/Views/RecentFileCardView.swift`
- Modify: `Sources/OfficePeek/Views/WelcomeView.swift`

**Interfaces:**
- Consumes: `ThemeColor.*`, `ThemeTypography.*`, `ThemeRadius.*`, `DropOverlayView`, `RecentFileRecord.relativeLastOpenedText`, `RecentFilesStore.pinnedFilteredRecords`, `RecentFilesStore.unpinnedFilteredRecords`

- [ ] **Step 1: Upgrade `RecentFileCardView.swift`**

Implement:
- `148pt` preview stage using `ThemeColor.thumbnailStageBackground`
- Independent paper thumbnail with crisp border, soft shadow, and subtle hover paper lift (`offset(y: isHovered ? -2 : 0)`) + diffused shadow
- Top-left `.ultraThinMaterial` hover quick actions (`pin` / `pin.slash` and `folder` Reveal in Finder)
- Top-right pinned badge + `FormatBadgeView(kind: item.format, compact: true)`
- Bottom metadata area with single-line bold title, `pageSummary · formattedFileSize` on left, and `item.relativeLastOpenedText()` on right
- Existing context menu & `init(...)` signature preserved

- [ ] **Step 2: Upgrade `WelcomeView.swift`**

Implement:
- Compact `.bar` header (`BrandLogoView(size: 28)` + `"OfficePeek"` + subtle `"v0.6.0"` pill on left; search bar with clear button + prominent `"打开文件…"` button on right) + `ThemeColor.hairlineSeparator`
- Segmented pill track filter (`全部` / `DOCX` / `PPTX` / `XLSX` with format color dots, monospaced counts, `matchedGeometryEffect` or smooth pill highlight) + subtle `"清理失效记录"` button
- Natural sections for `"已置顶"` (`pinnedFilteredRecords`) and `"最近打开"` (`unpinnedFilteredRecords`)
- Centered `emptyStateHero` when `recentStore.records.isEmpty` and `emptyFilterState` when filtered results are empty
- Window-wide `.onDrop` with `DropOverlayView`

- [ ] **Step 3: Build to verify compilation**

Run: `swift build --package-path /Users/donglua/proj/opensource/OfficePeek`
Expected: Build succeeds.

---

### Task 5: 阅读器、侧边栏与全局毛玻璃 Toast 升级

**Files:**
- Modify: `Sources/OfficePeek/Views/DocumentSidebarView.swift`
- Modify: `Sources/OfficePeek/Views/DocumentReaderView.swift`
- Modify: `Sources/OfficePeek/App/OfficePeekApp.swift`

**Interfaces:**
- Consumes: `DropOverlayView`, `ThemeColor.*`, `ThemeTypography.*`, `ThemeRadius.*`

- [ ] **Step 1: Upgrade `DocumentSidebarView.swift`**

- Refine `sidebarHeader` with compact count badge
- PPTX thumbnails: clean white slide paper, accent ring + shadow on selection, hover border highlight, rounded skeleton placeholder while loading
- XLSX sheet list: macOS sidebar selection & hover highlight with `ThemeColor.xlsxPrimary` icon and monospaced `#N`
- DOCX inspector: add formatted file size row (`ByteCountFormatter`) + `"在 Finder 中显示"` quick action button + refined warning cards

- [ ] **Step 2: Upgrade `DocumentReaderView.swift`**

- Refine `.principal` toolbar badge/title spacing and sidebar transition (`.transition(.move(edge: .leading).combined(with: .opacity))`)
- Attach full-window `DropOverlayView` via `DropOverlayView.extractFirstFileURL`
- Upgrade `warningsDialog` to native Sheet layout (icon header + subtitle + numbered rounded card entries + `.borderedProminent` `"完成"` button with `.defaultAction` shortcut)

- [ ] **Step 3: Upgrade `OfficePeekApp.swift` (`RootContainerView`)**

- Upgrade Toast to `.regularMaterial` frosted capsule with semantic SF Symbol icon, subtle border, soft shadow, and spring transition
- Add smooth `.easeInOut(duration: 0.2)` transition between `WelcomeView` and `DocumentReaderView`

- [ ] **Step 4: Run full build & test suite**

Run: `swift test --package-path /Users/donglua/proj/opensource/OfficePeek`
Expected: All tests PASS with 0 errors.
