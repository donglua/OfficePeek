# OfficePeek 整体 UI 美化设计文档（方案 A：通透单窗画廊风）

- **日期**：2026-11-22
- **目标项目**：`OfficePeek`（macOS 14+ SwiftUI 原生桌面应用）
- **风格定位**：极致原生 macOS 质感（参考 Apple Preview / Craft / Things：通透毛玻璃材质、实体纸张投影层次、克制留白、深浅色外观自然自适应）
- **改造范围**：全应用统一升级（主题系统、欢迎主页、最近文档卡片、全窗拖拽浮层、阅读器与工具栏、侧边栏、兼容性弹窗、全局 Toast 与切换动效）

---

## 1. 视觉设计系统与全局材质

### 1.1 色彩与表面层次（`ThemeColor.swift`）

保留现有全部公开静态属性与方法签名（向后兼容 `ThemeTests`），增量扩展原生层次语义色：

- **主交互强调**：以系统 `Color.accentColor` 为主，尊重用户在 macOS 系统设置中选择的强调色；保留 `brandPrimary` / `brandSecondary` 符号兼容。
- **三格式语义色**：保留 `docxPrimary`（蓝）、`pptxPrimary`（暖橙）、`xlsxPrimary`（翡翠绿）及其柔和 `tint`，作为低干扰格式识别色（徽章、筛选色点、空缩略图纸张占位、侧栏图标）。
- **表面与描边层次**：
  - 窗口底板：`windowBackground` / `canvasBackground`
  - 卡片与舞台底色：`cardBackground`、新增 `thumbnailStageBackground`（微柔和对比舞台，衬托白色文档纸张）、`segmentedTrackBackground`（分段筛选器底槽）
  - 精致描边：保留 `subtleBorder` / `subtleBorderDark`，新增 `elevatedBorder`（悬浮或高亮时的微强调描边）、`hairlineSeparator`（柔和分割线，替代生硬全宽黑线）
  - 材质层：顶栏使用 `.bar`，侧边栏与 Toast 使用 `.regularMaterial`，全窗拖拽浮层与卡片悬浮快捷按钮使用 `.ultraThinMaterial`。

### 1.2 排版与间距（`ThemeTypography.swift` / `ThemeSpacing.swift`）

保留现有全部公开静态属性，并调整/补充层级：

- 顶栏标题改为紧凑克制的 `brandTitle`（`16–17pt semibold rounded`），不再在顶栏放置 `32pt` 的 `heroTitle`（`heroTitle` 保留用于无文档时的空态居中 Hero）。
- 新增 `cardTitle`、`metaCaption`、`sidebarTitle` 等语义字体，统一页码、缩放比、文件大小等数字使用等宽体（`monospacedValue` / `.monospacedDigit()`）。
- 延续连续圆角（`style: .continuous`）体系，统一卡片（`12pt`）、内嵌纸张（`6pt`）、胶囊与分段滑块圆角比例。

### 1.3 窗口融合（`OfficePeekApp.swift`）

- 维持 `.windowToolbarStyle(.unified(showsTitle: false))` 并合理控制内容区与标题栏呼吸感。
- 欢迎主页 ↔ 阅读器切换加入克制的平滑过渡动画（`.opacity`），避免硬切闪烁。

---

## 2. 欢迎主页与最近文档卡片

### 2.1 顶部一体化控制栏（`WelcomeView.swift`）

- 采用紧凑 `.bar` 材质顶栏 + 底部极细 `hairlineSeparator`：
  - **左侧**：`BrandLogoView(size: 28)` + `OfficePeek` 标题 + 低调版本标签（柔和次要文字与极淡胶囊，不抢主视觉）。
  - **右侧**：圆角搜索框（带放大镜图标、聚焦态微强调描边、输入后显示一键清除按钮）+ 「打开文件…」主操作按钮（`.borderedProminent` + `⌘O`）。

### 2.2 筛选控制条与自然分区

- **分段胶囊筛选器**：在柔和圆角底槽（`segmentedTrackBackground`）内展示 `全部` / `DOCX` / `PPTX` / `XLSX` 选项，每项附带等宽计数；选中态呈现悬浮滑块质感（浅/深色自适应背景 + 轻阴影 + 对应格式微色点），带弹簧切换动画。
- **右侧辅助操作**：存在历史记录时低调展示「清理失效记录」柔和按钮（鼠标悬浮时呈现微底色反馈）。
- **已置顶 / 最近打开自然分区**：
  - 将 `filteredRecords` 拆分为 `pinnedRecords`（`isPinned == true`）与 `unpinnedRecords`（`isPinned == false`）。
  - 当同时存在置顶与非置顶记录时，分别显示「已置顶」与「最近打开」两个简洁分区标题；若无置顶记录则直接展示网格，减少多余视觉噪音。

### 2.3 双场景拖拽与空态体验

- **取消常驻全宽虚线拖拽框**：有最近文档时，首屏 100% 留给文档画廊。
- **全窗拖拽浮层（`DropOverlayView.swift`，新增复用组件）**：
  - 绑定到欢迎主页和阅读器根视图的 `.onDrop(of: [.fileURL], isTargeted: ...)`。
  - 当外部文件拖入窗口任意位置时，平滑浮现全窗 `.ultraThinMaterial` 遮罩 + 居中圆角提示卡片（文档图标 + 主标题「松手以预览文档」+ 副标题「支持 .docx / .pptx / .xlsx」+ 柔和强调描边），松手或拖出后立即消失。
- **两种空态视图**：
  - **首次空态（`records.isEmpty`）**：居中精致 Hero——`BrandLogoView(size: 64)` + 标题与简洁副标题 + 三格式徽章行 + 精致可点击圆角投放卡片（「点击选择文件或拖拽至此」）。
  - **筛选/搜索无结果态（`!records.isEmpty && filteredRecords.isEmpty`）**：简洁空结果图标与提示文案 + 一键「重置筛选与搜索」按钮。

### 2.4 最近文档卡片（`RecentFileCardView.swift`）

- **实体纸张舞台**：
  - 顶部预览区（高度 `148pt`）采用 `thumbnailStageBackground`。
  - 真实缩略图以白底独立纸张形态居中呈现，带极细描边与双层轻投影；无缩略图时展示精致纸张占位卡（对应格式柔和底色与符号）。
  - **悬浮微动效**：悬停时卡片不再整体粗暴放大，而是内部实体纸张轻盈上浮（`offset(y: -2)`）+ 投影柔和扩散 + 卡片外框浮现细腻强调描边。
- **角标与悬浮快捷操作**：
  - 右上角保持紧凑 `FormatBadgeView`；固定状态时在角标旁低调展示橙色固定图钉标识。
  - 鼠标悬停卡片时，左上角平滑显现一组 `.ultraThinMaterial` 圆形快捷按钮（置顶/取消置顶、在 Finder 中显示），常用操作一步直达，同时完整保留右键菜单。
- **底部信息区**：
  - 第一行：单行文件名（加粗、中间省略）。
  - 第二行：左侧 `页数/工作表摘要 · 文件大小`（等宽数字），右侧柔和展示**相对打开时间**（如「刚刚」「10 分钟前」「昨天」，基于 `RecentFileRecord.lastOpenedAt` 格式化）。

---

## 3. 阅读器、侧边栏与全局微交互

### 3.1 阅读器主视图与工具栏（`DocumentReaderView.swift`）

- **工具栏**：保持 macOS 原生 `ToolbarItemGroup` / `ControlGroup` 手感；优化 `.principal` 标题栏的格式徽章与文件名间距；统一页码（`1 / 12`）与缩放比例（`100%`）的等宽可读性。
- **全窗拖拽切换**：复用 `DropOverlayView`，在阅读器内拖入新文件时展示统一拖拽浮层，松手直接无缝切换预览文档。
- **兼容性提示弹窗（Warnings Sheet）**：
  - 升级为原生 macOS Sheet 结构：顶部柔和橙色图标 + 标题与副标题说明 → 中间滚动卡片化条目列表（每条独立柔和圆角底衬 + 警告图标 + 清晰换行）→ 底部标准「完成」主按钮（`.borderedProminent` + `.keyboardShortcut(.defaultAction)`）。

### 3.2 左侧导航栏（`DocumentSidebarView.swift`）

- 通透 `.regularMaterial` 背景 + 右侧极细分隔线；侧栏显隐采用平滑过渡动画（`.transition(.move(edge: .leading).combined(with: .opacity))`）。
- **顶部栏**：紧凑格式图标 + 标题 + 数量小胶囊。
- **PPTX 幻灯片导航**：实体幻灯片卡片（选中态柔和强调框 + 层次投影、悬浮态微高亮、加载中显示柔和圆角骨架占位替代生硬转圈）、底部清晰等宽页码标签。
- **XLSX 工作表目录**：原生侧栏列表质感（圆角选中态高亮 + 悬浮微底色 + 翡翠绿表格图标 + 等宽 `#N` 序号）。
- **DOCX 文档概览**：优化版面属性与兼容提示分组卡片的视觉层次；补充文件大小展示与快捷「在 Finder 中显示」按钮，提升实用性。

### 3.3 全局毛玻璃 Toast（`OfficePeekApp.swift`）

- 升级为原生 `.regularMaterial` 毛玻璃胶囊（带细描边、轻投影、根据消息语义自动匹配柔和 SF Symbol 图标，如失败用警告图标、成功用勾选图标），并配合弹性滑入与淡出过渡动画。

---

## 4. 模块划分与测试策略

### 4.1 涉及文件

- **Theme**：`ThemeColor.swift`、`ThemeTypography.swift`、`ThemeSpacing.swift`
- **Kit 辅助逻辑**：`RecentFilesStore.swift`（新增 `RecentFileRecord.relativeLastOpenedText(relativeTo:)` 与分组/辅助属性，纯逻辑易于单元测试）
- **新增共享组件**：`Sources/OfficePeek/Views/DropOverlayView.swift`（欢迎页与阅读器共用的全窗毛玻璃拖拽浮层）
- **既有视图升级**：`WelcomeView.swift`、`RecentFileCardView.swift`、`FormatBadgeView.swift`、`DocumentReaderView.swift`、`DocumentSidebarView.swift`、`OfficePeekApp.swift`
- **测试**：`Tests/OfficePeekTests/ThemeTests.swift`、`Tests/OfficePeekTests/OfficePeekTests.swift`

### 4.2 验证方式

1. 保持 `ThemeTests` 及所有既有单元测试 100% 通过。
2. 为新增的相对时间格式化与置顶/非置顶分区逻辑编写单元测试。
3. 执行 `swift build` 与 `swift test`，确认零编译错误、测试全部通过。
