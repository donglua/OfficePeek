# OfficePeek 全应用排版、图标与样式重构设计规范（Design Spec）

## 1. 目标与背景
OfficePeek 作为轻量、极速、离线的 macOS 原生 Office 文档查看器（支持 `.docx`、`.pptx`、`.xlsx`），为彻底摆脱初期原型的简陋感与内嵌工具条的双层割裂感，全面升级为纯正 Apple macOS Human Interface Guidelines（HIG）规范的原生视觉与排版体系。

### 核心重构目标
1. **视觉语言升级**：采用 macOS 14+ 纯正原生风格（统一标题栏 Unified Toolbar、半透明磨砂材质 Material、深浅色模式自适应）。
2. **图标体系规范化**：废弃所有 Unicode 文本符号与 Emoji，全面引入 SF Symbols 6 语义矢量图标库。
3. **排版阶梯标准化**：建立集中式 Design Tokens（`Theme/` 模块），定义严格字阶、间距与三格式专用色彩体系。
4. **App Icon 与品牌 Logo**：构建概念 A「三格式折页透镜」macOS 原生 Squircle 拟物应用图标与高保真矢量组件。
5. **交互与组件打磨**：升级欢迎主页动态拖拽区、格式胶囊过滤、微动效卡片网格；重构阅读器分段控制组（ControlGroup）、居中文档代理与原生右侧工具组。

---

## 2. 设计规范体系（Design Tokens）

### 2.1 格式色彩规范
在 `Sources/OfficePeek/Theme/ThemeColor.swift` 中定义：
- **DOCX 格式色**：
  - Primary: `#286FEF` (`Color(red: 0.16, green: 0.44, blue: 0.96)`)
  - Subtle Tint: `Color.blue.opacity(0.12)`
- **PPTX 格式色**：
  - Primary: `#F05E1A` (`Color(red: 0.94, green: 0.38, blue: 0.12)`)
  - Subtle Tint: `Color.orange.opacity(0.12)`
- **XLSX 格式色**：
  - Primary: `#18A654` (`Color(red: 0.10, green: 0.65, blue: 0.34)`)
  - Subtle Tint: `Color.green.opacity(0.12)`

### 2.2 材质与界面底色
- 侧边栏与卡片底衬：`.regularMaterial`（自动适配系统半透明毛玻璃）
- 窗口工作台底色：`Color(nsColor: .underPageBackgroundColor)`
- 分割线与微描边：
  - Light 模式：`Color(nsColor: .separatorColor)`
  - Dark 模式：`Color.white.opacity(0.08)`

### 2.3 排版字阶（ThemeTypography）
在 `Sources/OfficePeek/Theme/ThemeTypography.swift` 中定义：
- `heroTitle`: 20pt / `.bold` / `.rounded`
- `windowTitle`: 13pt / `.semibold` / `.default`
- `sectionHeader`: 12pt / `.bold` / `.secondary`
- `bodyPrimary`: 13pt / `.regular`
- `bodySecondary`: 11pt / `.regular` / `.secondary`
- `captionBadge`: 10pt / `.bold` / `.rounded`
- `monospacedValue`: 11pt / `.medium` / `.monospaced`

### 2.4 SF Symbols 6 语义图标库
- 导航/返回：`chevron.backward`, `sidebar.left`
- 翻页：`chevron.left`, `chevron.right`
- 缩放：`minus`, `plus`, `arrow.counterclockwise`
- 检索：`magnifyingglass`
- 提示：`exclamationmark.triangle.fill`（`.multicolor`）
- 导出与操作：`square.and.arrow.up`
- 拖拽投放：`arrow.up.doc.fill`
- 图钉置顶：`pin.fill`, `pin`
- 清理/移除：`trash`

---

## 3. 架构与布局设计

### 3.1 统一标题栏（Unified Toolbar）
在 `DocumentReaderView` 与 `WelcomeView` 中彻底废除内容区自定义 `HStack` 工具栏，使用 macOS 原生 `.toolbar`:
- `placement: .navigation`:
  - 侧栏显隐按钮（`sidebar.left`）
  - 返回主页按钮（`chevron.backward`）
- `placement: .principal`:
  - 原生文档代理（File Proxy）：格式徽章 + 文档名，支持文件拖拽与右键路径展开
- `placement: .primaryAction`:
  - 分段翻页控制组（`ControlGroup`）
  - 分段缩放控制组（`ControlGroup`）
  - 检索按钮（`magnifyingglass`）
  - 导出菜单（`square.and.arrow.up`）

### 3.2 欢迎页（WelcomeView）
- 品牌区：高保真矢量「三格式折页透镜」Logo + 标题 + 版本标签
- 拖拽区：带 `isTargeted` 弹性悬停高光动画与 `arrow.up.doc.fill` 动效图标
- 胶囊栏：带计数统计的分段胶囊按钮（全部/DOCX/PPTX/XLSX）
- 最近文件卡片：悬浮浮起（Hover Elevation）、防消融亚像素微描边、置顶图钉与右键上下文菜单

### 3.3 侧边栏（DocumentSidebarView）
- 原生磨砂半透明材质衬底
- PPTX：16:9 / 4:3 比例自适应微立体幻灯片缩略图，两位数编号，活动页高亮发光
- XLSX：`tablecells` 矢量列表项，List Selection 高亮
- DOCX：紧凑卡片化画幅与属性检查器

---

## 4. 全键盘快捷键体系
- `⌘O`: 打开文档
- `⌘W`: 关闭文档返回主页
- `⌘\`: 折叠/展开侧边栏
- `⌘F`: 全文检索
- `⌘+` / `⌘-` / `⌘0`: 缩放
- `[` / `]`: 翻页
- `⌘E`: 导出 PDF
- `⇧⌘E`: 导出当前页 PNG
