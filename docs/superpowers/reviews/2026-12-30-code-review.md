# OfficePeek 整体代码审查（v0.11.1 / 8fd8ae2）

- 审查对象：`main` @ `8fd8ae2`（OfficePeek v0.11.1），依赖 JZOfficeKit `v0.23.1`
- 审查日期：2026-12-30
- 审查方式：只读静态审查 + 本地构建与测试 + 定向探针；3 名 reviewer 分工，原始报告见 [附录目录](2026-12-30-appendices/)
- 验证结果：`swift test --enable-swift-testing --disable-xctest` 通过，**54 个测试 / 9 个 suite，EXIT 0**；Swift 编译无警告，仅 7 条 linker search-path 警告
- 结论：架构分层和测试基础在同类项目中偏上，**未发现 P0 级问题**；风险集中在 PDFKit 主线程同步工作、Office 文档「视图驱动加载」留下的生命周期缺口、缓存与异步任务缺少收口，以及发布流程的单源与校验不足。

严重度口径：P0 崩溃 / 数据丢失 / 越权；P1 常见路径上的高影响功能或性能缺陷；P2 中等影响缺陷或发布流程风险；P3 低风险、健壮性或一致性改进。

## 总览

| 级别 | 数量 | 关键词 |
|---|---|---|
| P1 | 2 | PDF 逐键同步搜索；依赖侧异步加载竞态 |
| P2 | 15 | 完整解析失败不降级；关闭后内存不释放；导出图片无总量预算；缩略图缓存无回收；`Task.detached` 不继承取消；分页缩略图无上限；同路径重开不刷新；长按按键连跳；最近卡片隐形热区；重复快捷键；版本号硬编码；发布版本单源；单架构产物；签名失败被吞 |
| P3 | 28 | 详见「低风险与改进项」 |

**建议先处理**：R1（PDF 搜索异步化）、R2（依赖侧取消检查）、R4（接通 `onError` 降级）、R5（关闭文档时重置 `previewController`）、R6（导出图片总预算）、R13（`isARepeat` 过滤）、R14/R15/R16（版本号与发布流程）。这八项改动都不大，收益直接。

---

## 一、P1 发现

### R1 [P1] PDF 全文搜索在主 actor 上逐键同步执行

- 位置：[PDFKitReaderView.swift:200-223](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L200-L223)、[PDFKitReaderView.swift:345-348](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L345-L348)
- 触发：打开文字较多的多百页 PDF，按 ⌘F 输入第一个字符。`TextField` 的 Binding setter 每次按键调用 `performSearch(_:)`，后者在 `@MainActor` 上同步执行 `doc.findString(trimmed, withOptions: [.caseInsensitive])`，无防抖、无异步、无取消，并把全部命中交给 `pdfView.highlightedSelections`。
- 证据：reviewer-ui 用 600 页、897 KB 的合成文本 PDF 实测：`findString("p")` 耗时 **517 ms**，命中 27,600 条；`"pa"` 19 ms，`"pay"` 6 ms。主线程在扫描期间不响应；3000 页文档首个字符会按秒计。RELEASE_NOTES 已把「大型 PDF 全文搜索为同步执行」列为已知限制，但当前实现是每个按键都同步执行，而不只是「命中很多」时。
- 建议：输入防抖 200–250 ms；把扫描移到后台（`beginFindString` 异步接口，或在后台队列用独立 `PDFDocument` 做不含 `PDFSelection` 的文本扫描）；引入 generation token，丢弃过期结果；限制并只高亮前 N 条命中；搜索期间给出 `isSearching` 状态。

### R2 [P1，依赖侧] JZOfficeKit 的文档加载不检查取消，旧文档可覆盖新文档状态

- 位置：JZOfficeKit v0.23.1 `viewer-macos/Sources/JZOffice/Render/OfficePreviewView.swift:517-519`（`.task(id: fileURL)`）、`:576-627`（`loadDocument(from:)`）；OfficePeek 调用点 [DocumentReaderView.swift:47-50](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L47-L50)
- 触发：打开较大的 PPTX/DOCX A，在解析完成前立即打开较小的文档 B。`fileURL` 变化时 SwiftUI 取消 A 的任务并启动 B，但 `loadDocument` 中 `await Task.detached { parseDocument }.value` 的 detached 解析不会随父任务取消；await 返回后没有任何 `Task.isCancelled` 或 generation 校验，A 的结果仍会依次写入 `controller.document`、`metadata`、`outline`、`currentFilePath` 等。
- 影响：若 B 先完成，A 的迟到结果会覆盖 B 的状态——画布显示 A 的内容而标题是 B，`canStartPresentation` 与搜索用到的 metadata 也随之为 A。另一种表现是切到 PDF/QuickLook 或关闭后，A 加载完成时新建的 `OfficeImageLoader` 在 `onDisappear` 之后才赋值，线程/文件句柄未释放。
- 证据：pinned v0.23.1 tag 与本地 `../JZOfficeAndroid` 的 `loadDocument` 一致，均无取消检查（本地为 `v0.23.1-2-g3f50db5`，两个后续提交只改文档）。OfficePeek 自己的 `PageThumbnailCache`、`PresentationSlideRenderer` 反而在 await 之后写了外层取消守卫，说明此处遗漏。
- 建议：在 JZOfficeKit 内于 await 之后校验 `Task.isCancelled` 或加载 generation，并在取消分支关闭新建的 `OfficeImageLoader`；OfficePeek 侧可临时用 `.id(fileURL)` 强制重建视图缓解，但共享 controller 仍可能被旧任务写入。另：`loadDocument` 的 `catch` 分支同样会污染新文档的错误状态，应一并加守卫。

---

## 二、P2 发现

### R3 [P2] PDF 加载与解锁在主 actor 同步执行

- 位置：[PDFKitReaderView.swift:57-84](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L57-L84)、[PDFKitReaderView.swift:102-124](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L102-L124)，调用点 [AppState.swift:169-177](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L169-L177)
- 触发：打开大 PDF、网络卷上的 PDF，或输入密码解锁。`PDFDocument(url:)`、`isLocked`、`pageCount`、`unlock(withPassword:)` 全在 MainActor 同步执行；实测 600 页文本 PDF 的 `PDFDocument(url:)` 为 **197 ms**，真实扫描件会更大。
- 建议：将 `PDFDocument` 的创建/解锁移到后台任务，回到 MainActor 再发布结果，并加入 loading 状态与 generation 校验；按 PDFKit 的线程要求，worker 上创建、MainActor 上使用。

### R4 [P2] 完整解析失败不会触发 QuickLook 降级

- 位置：[AppState.swift:153-168](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L153-L168)、[AppState.swift:190-199](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L190-L199)、[DocumentReaderView.swift:47-50](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L47-L50)
- 触发：文件的轻量元数据可读（`OfficeMetadata.readAsync` 成功），但完整 `parseDocument` 失败。`recordOpened` 成功返回记录，`fallbackToQuickLook` 不会执行；`OfficePreviewView` 的 `onError` 从未被传入，错误落入 `controller.errorMessage`，界面显示红色错误文案且没有可操作按钮；[DocumentSidebarView.swift:54-63](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentSidebarView.swift#L54-L63) 因 `metadata == nil` 一直停在 `ProgressView`。
- 证据：用临时探针构造 PPTX 并把 `ppt/slides/slide1.xml` 改成无效 XML：`OfficeMetadata.read` 返回 `pptx / 2 页` 成功，`NativeCore.parseDocument` 抛出 `Invalid Office XML: an unknown namespace prefix 'p' at 1:2`。该场景下 OfficePeek 走不到任何降级分支。这与 `DocumentFallbackReason.parseFailed` 及 QuickLook 降级横幅的设计意图不符。
- 建议：给 `OfficePreviewView` 传 `onError: { appState.fallbackToQuickLook(for: fileURL, message: $0.localizedDescription) }`，或让 AppState 观察 `controller.errorMessage` 并统一降级；错误态补「用默认应用打开 / 切换系统预览」操作；加载失败后侧栏应显示错误或空态而不是转圈。

### R5 [P2] 关闭文档或切到 PDF/QuickLook 后，解析结果与图像缓存仍被常驻持有

- 位置：[AppState.swift:201-212](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L201-L212)、[DocumentReaderView.swift:47-51](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L47-L51)；依赖 `OfficePreviewView.onDisappear`（`OfficePreviewView.swift:523-526`）只关闭 `imageLoader`
- 证据：`AppState.closeDocument()` 只调用 `dismissSearch()`、`clearSelection()`，从未清空 `previewController.document`、`imageCache`、`metadata`、`outline`、`currentFilePath`；`onDisappear` 也不清。AppState 与 `previewController` 是应用级长寿对象，关闭 50 MB 的演示文稿后，整份解析模型和已解码 `CGImage` 会一直驻留到下次打开 Office 文档。
- 建议：在 JZOfficeKit 暴露 `reset()` / `teardown()`，并在 `closeDocument()` 和离开 `.jzOffice` 模式时调用；或按文档创建新的 controller。同时按 R2 处理加载中的关闭。

### R6 [P2] 导出时的图片解码只有单图预算，没有总量预算；DOCX 一页会解码全文图片

- 位置：[OfficePageRenderer.swift:141-165](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/OfficePageRenderer.swift#L141-L165)、[OfficePageRenderer.swift:182-184](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/OfficePageRenderer.swift#L182-L184)、[OfficePageRenderer.swift:209-232](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/OfficePageRenderer.swift#L209-L232)、[OfficePageRenderer.swift:282-289](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/OfficePageRenderer.swift#L282-L289)
- 证据：`pixelBudget` 只给**每张图**一个上限（导出 2400×2400 时典型 2,000,000 px ≈ 8 MB）；`loadImages` 把该页所有 part 解码后整批持有到绘制结束，没有总像素/字节预算。PPTX 一页 30 张照片约 240 MB；DOCX 的收集循环遍历 `headerBlocks + blocks + footerBlocks` 的**全文**图片，不按 `targetPage` 过滤，导出第 1 页也会解码 100 张图文档的全部图片。JZOffice 自身的 `ImageStore` 有 8M/32M px 总预算，此处绕开了它；XLSX 的 `max(200_000, 4_000_000 / count)` 在图片很多时也会线性增长。
- 建议：DOCX 只收集目标页引用到的图片 part；`loadImages` 先统计 part 数，按总预算均摊并封顶（建议 ≤32M px），或复用 `ImageStore.preload` 的预算逻辑。

### R7 [P2] 缩略图磁盘缓存与内存 `thumbnails` 没有回收路径

- 位置：[RecentFilesStore.swift:188-189](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L188-L189)、[RecentFilesStore.swift:431-435](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L431-L435)、[RecentFilesStore.swift:514-552](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L514-L552)
- 证据：缓存文件 key 为 `path|size|mtimeNanos`，每次修改都会产生新文件；`cacheURLByRecordID` 只在内存中、只在本次会话成功加载后填充，`loadFromDisk` 不重建。结果是：跨启动修改文件后，旧版本 PNG 永不删除；`upsert` 超过 `maxRecords = 40` 时只截断 `records`，不清理 `thumbnails[id]`、任务与磁盘 PNG；`remove`/`pruneMissingFiles` 在冷启动后只能删当前会话加载过的那一个文件。`thumbnails` 字典本身没有上限。
- 影响：`~/Library/Caches/OfficePeek/Thumbnails` 无上限增长，内存缩略图随会话累积；被挤出列表的记录成为无入口可删的孤儿。
- 建议：缓存文件按 record 稳定的 id 命名（或 path 哈希，把 mtime 放进元数据），冷启动由 `records` 重建映射；抽出统一的 `evictRecord(id:)` 处理 records / thumbnails / tasks / 磁盘文件；启动或退出时扫描并清理不属于任何 record 的 PNG；`thumbnails` 用 `NSCache` 或按 `records` 白名单清理。

### R8 [P2] `Task.detached` 不继承取消，多处取消与守卫实际失效

- 位置：[RecentFilesStore.swift:394-437](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L394-L437)、[PageThumbnailCache.swift:66-73](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/PageThumbnailCache.swift#L66-L73)、[PresentationSlideRenderer.swift:99-106](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift#L99-L106)
- 证据：`Task.detached` 既不继承 actor，也不继承取消；外层 task 被 cancel 不会取消 detached 子任务，而代码没有保存其句柄。detached 闭包里的 `Task.isCancelled` 检查（如 `RecentFilesStore.swift:402/421/427`）恒为 false。reviewer-kit 用 Swift 6.4 小脚本验证了这一点。
- 影响：缩略图渲染、分页缩略图渲染、演示页渲染在取消/切文档/退出演示后仍继续占用 CPU 与整屏位图内存；`remove(id:)` 删除文件后，detached 渲染完成仍会 `writeCachedCGImage` 把 PNG 写回，产生永久孤儿。外层守卫能阻止过期状态写回 `@Published`，所以正确性主要风险在缓存复活与资源浪费。
- 建议：保存 detached 任务句柄并在外层取消时 `cancel()`；或改用结构化子任务 / 直接 `nonisolated async` 函数，让取消生效。写缓存前再做一次取消或 generation 校验。

### R9 [P2] `PageThumbnailCache` 没有并发上限与淘汰

- 位置：[PageThumbnailCache.swift:8-11](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/PageThumbnailCache.swift#L8-L11)、[PageThumbnailCache.swift:38-84](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/PageThumbnailCache.swift#L38-L84)；调用点 [DocumentSidebarView.swift:156-175](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentSidebarView.swift#L156-L175)
- 证据：侧栏 `LazyVStack` 每项 `.onAppear` 调 `loadPageThumbnail`，而每次调用都直接起 `Task` + `Task.detached` 渲染整页，没有 `RecentFilesStore` 那样的 `ThumbnailRenderGate`（limit 3），也没有取消 / 窗口淘汰。快速滚动 200 页的 PPTX 会同时启动大量全页 CGContext 渲染；`pageImages` 全量常驻（约 109 KB/张）且 `documentTask` 会保留整本 `OfficeDocument` 直到切文档。
- 建议：加并发 gate（2–3）或串行渲染；按当前页 ± N 的窗口淘汰 `pageImages`（或 `NSCache` 设 `totalCostLimit`）；`.onDisappear` 取消该页任务；缩略图按屏幕 scale 以 2× 渲染。

### R10 [P2] 同路径再次打开不刷新主预览与页码缩略图

- 位置：[AppState.swift:146-152](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L146-L152)、[PageThumbnailCache.swift:15-20](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/PageThumbnailCache.swift#L15-L20)；依赖 `OfficePreviewView.swift:517-519`
- 触发：文档在外部被修改保存后，保持阅读器打开，再次把同一文件拖入窗口（或在 Finder 再次打开）。`activeFileURL` 赋的是相等值，`DocumentReaderView` 的 `.task(id: fileURL)` 不会重新执行；`PageThumbnailCache.reset(for:)` 只比较 path，同样 no-op。与此同时 `RecentFilesStore.recordOpened(forceRefresh: true)` 会刷新最近封面，于是封面是新的、主预览是旧的。
- 说明：从欢迎页重开已关闭的同一文件不受影响（`closeDocument` 已调用 `clear()`，视图也会重建）。本项只针对阅读器仍打开时的同 URL 重开。
- 建议：给打开动作加 reload generation / nonce，并在 AppState 层显式触发 controller reload；`reset(for:)` 比较路径之外的 mtime/size，或每次打开都强制 `clear()`；同路径重开时也清空 `previewController` 的旧 metadata。

### R11 [P2] 最近卡片快捷按钮是外层 Button 内的隐藏 `onTapGesture` 热区

- 位置：[RecentFileCardView.swift:68-99](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/RecentFileCardView.swift#L68-L99)、[RecentFileCardView.swift:160-177](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/RecentFileCardView.swift#L160-L177)、[RecentFileCardView.swift:244-267](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/RecentFileCardView.swift#L244-L267)
- 证据：pin 与 folder 两个快捷按钮位于外层 `Button(action: onOpen)` 的 label 内，用 `.opacity(isHovered ? 1 : 0)` 隐藏。`.opacity(0)` 不关闭命中测试，未悬停时左上角约 48×24 pt 仍是可点击区域；命中后触发的是子级 `onTapGesture` 还是外层 Button 取决于 SwiftUI 手势解析（未做指针实测），两者都有问题。按钮也没有 Button 角色 / accessibilityLabel，键盘和 VoiceOver 不可达。
- 建议：把快捷按钮移出外层 Button label，放到 `.overlay(alignment: .topLeading)` 的独立层，用真正的 `Button`；以 `if isHovered` 或 `.allowsHitTesting(isHovered)` 控制显隐；补 `accessibilityLabel`。也可只保留右键菜单里的同样功能。

### R12 [P2，中等置信] 视图与主菜单重复定义快捷键，⌘F 的 toggle 语义可能被菜单覆盖

- 位置：[DocumentReaderView.swift:291-337](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L291-L337)、[DocumentReaderView.swift:358-362](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L358-L362)、[OfficePeekApp.swift:63-72](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L63-L72)、[OfficePeekApp.swift:86-90](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L86-L90)、[OfficePeekApp.swift:139-157](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L139-L157)、[WelcomeView.swift:85](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/WelcomeView.swift#L85)
- 证据：⌘F、⌘E、⌘−、⌘0、⌘=、⌘O 在工具栏/视图按钮与主菜单命令里各定义一次。工具栏「查找」按钮做的是 toggle（已在搜索时再按会 `dismissSearch`），主菜单命令则固定调用 `appState.presentSearch()`。若 AppKit 优先匹配主菜单（通常如此），⌘F 在搜索已打开时只会重复 `presentSearch()`，不会关闭。是否两个 handler 都触发未做真机确认。
- 建议：每个快捷键只保留一个 owner（推荐主菜单），把 toggle 语义统一到一个 `appState.toggleSearch()`；工具栏按钮去掉 `.keyboardShortcut`，只在 `.help` 中展示提示。顺手检查 `CommandMenu("视图")` 与 SwiftUI 自带 View 菜单、`TextEditingCommands()` 的 Find 快捷键是否叠加。

### R13 [P2] 长按方向键 / 空格 / Return 没有过滤 `isARepeat`，会连跳多页

- 位置：[PresentationWindowController.swift:165-171](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Presentation/PresentationWindowController.swift#L165-L171)、[PresentationWindowController.swift:198-207](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Presentation/PresentationWindowController.swift#L198-L207)
- 证据：本地事件 monitor 监听 `.keyDown`，把每个事件都映射为命令并 `viewModel.handle(command)`，事件载荷没有带上 `event.isARepeat`。按住 `→`/空格/`PageDown` 约 1 秒，AppKit 会以 10–30 Hz 发 repeat；`PresentationSession.apply(.next)` 每次都前进一页。按住 Return 时：第一次提交跳页，之后空 buffer 的每次 repeat 都变成 `.next`。
- 建议：事件载荷增加 `isARepeat`；repeat 时消费事件但不执行导航（数字 repeat 也可忽略）；补事件路由层测试。

### R14 [P2] 欢迎页版本号硬编码为 `v0.9.0`

- 位置：[WelcomeView.swift:60](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/WelcomeView.swift#L60)；对照 [Info.plist:21-24](/Users/donglua/proj/opensource/OfficePeek/Resources/Info.plist#L21-L24)（0.11.1 / 12）
- 证据：字面量 `Text("v0.9.0")`，上次更新是 0.9.0 发布提交，之后 0.10.0、0.11.0、0.11.1 均未同步。每次启动都会显示错误版本。
- 建议：从 `Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")` 读取（带开发态回退），或用单一版本源生成；README 中的 JZOfficeKit v0.23.1 与两个 workflow 的 pin 一致。

### R15 [P2] 发布流程的版本号只有一个用途，`Info.plist` 未与 tag 校验

- 位置：[release.yml:12-14](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/release.yml#L12-L14)、[release.yml:32-53](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/release.yml#L32-L53)、[release.yml:83-103](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/release.yml#L83-L103)、[build-app.sh:50](/Users/donglua/proj/opensource/OfficePeek/scripts/build-app.sh#L50)
- 证据：tag 推导出的 `VERSION` 只用于资产名；`Info.plist` 由 build script 原样拷贝，没有 `plutil` 注入或相等校验。打 `v0.12.0` 而漏改 plist 时，产物仍报 `0.11.1`；反向也可能发生。`workflow_dispatch` 的默认值还是 `0.9.0`，配合 `gh release upload --clobber`，误触会覆盖历史 0.9.0 release 的资产。
- 建议：build 时用 tag 版本写入拷贝后的 plist（并在发布前校验相等）；`CFBundleVersion` 单调递增；去掉 workflow_dispatch 默认值或加确认；`--clobber` 只在明确的重新发布场景使用。

### R16 [P2] 发布产物只构建宿主架构

- 位置：[build-app.sh:44](/Users/donglua/proj/opensource/OfficePeek/scripts/build-app.sh#L44)、[build-app.sh:49](/Users/donglua/proj/opensource/OfficePeek/scripts/build-app.sh#L49)、[ci.yml:41](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/ci.yml#L41)、[README.md:40](/Users/donglua/proj/opensource/OfficePeek/README.md#L40)
- 证据：`swift build -c release` 只构建宿主架构；本机 `.build/release/OfficePeek` 经 `file`/`lipo -archs` 检查为 **arm64-only**。CI 却安装了 `x86_64-apple-darwin` 与 `aarch64-apple-darwin` 两个 Rust target 并构建 universal xcframework，说明原本预期是通用二进制。README 宣称支持 macOS 14+，未说明仅 Apple Silicon。
- 建议：`swift build -c release --arch arm64 --arch x86_64` 后 `lipo` 合并并断言两种架构，或明确声明 arm64-only 并去掉无用的 x86_64 步骤。

### R17 [P2] `codesign` 失败被 `|| true` 吞掉，上传前无签名校验

- 位置：[build-app.sh:60-62](/Users/donglua/proj/opensource/OfficePeek/scripts/build-app.sh#L60-L62)、[RELEASE_NOTES.md:10](/Users/donglua/proj/opensource/OfficePeek/RELEASE_NOTES.md#L10)
- 证据：`codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true` 丢弃诊断；之后没有 `codesign --verify` / `spctl` 检查，失败也会被压缩上传。发布说明却承诺「本包为 ad-hoc 签名」。`--deep` 也是 Apple 不推荐的签名方式。
- 建议：去掉 `--deep`，让 codesign 失败直接中止并保留输出；打包前运行 `codesign --verify --deep --strict --verbose=2`；可打印 `codesign -dv` 结果留档。

---

## 三、低风险与改进项（P3）

| 编号 | 位置 | 发现 | 建议 |
|---|---|---|---|
| R18 | [RecentFilesStore.swift:554-567](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L554-L567) | 最近记录全量 `JSONDecoder` 失败即静默清空（任一条坏 / 未来枚举值未知），下次保存覆盖原文件；无 schema 版本与备份 | 顶层 schemaVersion；逐条容错；失败备份并提示 |
| R19 | [RecentFilesStore.swift:544-552](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L544-L552) | 置顶记录占满 40 条后，新打开记录被挤出列表，且仍为它生成缩略图（孤儿） | 置顶不占普通上限；丢弃时走统一清理 |
| R20 | [PresentationInput.swift:97-113](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/Presentation/PresentationInput.swift#L97-L113) | 某些不发送 `NSEvent.phase` 的 precise 滚动设备，第一次触发后 `hasFiredInGesture` 永不复位 | phase 为空时按时间冷却复位；补测试 |
| R21 | [PresentationSlideRenderer.swift:93-97](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift#L93-L97) | 元数据页数大于实际解析页数时，越界 slide 的 `render` 静默返回，PresentationView 永久显示 `ProgressView` | 越界记入 `failedSlides` 或 publish clamp |
| R22 | [PageThumbnailCache.swift:51-55](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/PageThumbnailCache.swift#L51-L55) | defer 按 page 清理 `pageTasks`，无任务身份校验；clear 后重开同路径可能误删新任务登记 | 复用 SlideRenderer 的 UUID token 做法 |
| R23 | [OfficePageRenderer.swift:81-92](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/OfficePageRenderer.swift#L81-L92) | PNG 导出直接写目标 URL（非原子）；public API 的 `maxSize` 只校验 > 0，不校验有限性与上限 | 临时文件 + 原子替换；校验 `isFinite` 与像素上限 |
| R24 | [RecentFilesStore.swift:331-337](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L331-L337) | 死代码：`refreshThumbnails`、`recordOpenedSync`、`isSupportedExtension`、`PresentationCommand.goTo`；前者还有删后重生竞态 | 删除或接线；`isSupportedExtension` 与 `route` 语义要一致 |
| R25 | [RecentFilesStore.swift:11](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeekKit/RecentFilesStore.swift#L11) | 路径只做 `standardizedFileURL`，不解析 symlink/大小写；`/tmp` 与 `/private/tmp` 同一文件会成两条记录 | 统一 `resolvingSymlinksInPath()` 或 fileResourceIdentifier |
| R26 | [RecentFileCardView.swift:197-202](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/RecentFileCardView.swift#L197-L202) | `.txt`/`.rtf` 等 QuickLook 记录的最近卡片显示 DOCX 徽章（fallback format 被 leak） | 保留真实扩展名，或 quickLook 用 quickLook 文案与颜色 |
| R27 | [OfficePeekApp.swift:170-187](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L170-L187) | Reader 无 `.id(fileURL)`，`@State` 跨文档残留（大纲选中行、旧 PDF 密码、跳页 popover、docx tab） | `.id(fileURL)` 或统一 onChange 重置 |
| R28 | [DocumentSidebarView.swift:474-480](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentSidebarView.swift#L474-L480) | 侧栏 body 每次重渲染同步 `FileManager.attributesOfItem`（PDF 滚动/缩放每 tick） | 在 `.task(id: fileURL)` 缓存 size |
| R29 | [DocumentReaderView.swift:255-271](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DocumentReaderView.swift#L255-L271) | 跳页接受任意 Int：Office 越界静默忽略、PDF clamp，行为不一致，popover 无条件关闭 | 先校验范围并给反馈 |
| R30 | [PDFKitReaderView.swift:36-38](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L36-L38) | 缩放 clamp 0.25–5.0；A0 页面 auto-fit ≈0.2 时显示 25%，首次缩小反被放大 | autoScales 时用相对步进或保留真实 scale |
| R31 | [PDFKitReaderView.swift:335-413](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L335-L413) | PDF 查找栏没有 `.onExitCommand`，help 却写「关闭查找栏 (Esc)」；需真机确认 TextField 是否吞掉 Esc | 与 OfficeSearchBarView 一样补 `.onExitCommand` |
| R32 | [PDFKitReaderView.swift:369-400](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/PDFKitReaderView.swift#L369-L400) | 可访问性：PDF 图标按钮无 accessibilityLabel；PPTX/XLSX 徽章对比度约 3.28:1 / 3.17:1；BrandLogo 重复播报 | 补标签；把徽章底色加深或改用深色文字 |
| R33 | [RecentFileCardView.swift:282](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/RecentFileCardView.swift#L282) | 「刚刚 / N 分钟前」只在 body 时计算，欢迎页停留不会刷新 | `TimelineView(.periodic(...))` 或定时刷新 now |
| R34 | [OfficeSearchResultsView.swift:43-48](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/OfficeSearchResultsView.swift#L43-L48) | 新查询把 currentMatchIndex 从 0 重置到 0 时 `.onChange` 不触发，结果列表保留旧滚动位置 | 同时监听结果集或 generation，滚回 0 |
| R35 | [DropOverlayView.swift:66-88](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Views/DropOverlayView.swift#L66-L88) | 只要存在 provider 就 return true；loadItem 无结果时静默无反馈；目录与非 file URL 也会落到 QuickLook | 校验 `isFileURL`/目录/扩展名并提示；无结果返回 false |
| R36 | [PresentationViewModel.swift:57-76](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Presentation/PresentationViewModel.swift#L57-L76) | 用 B/W 或导航键取消黑屏后没有 `revealHUD()`，HUD 要等鼠标移动才回来；blank 时 pointerMoved 仍记录 laserPoint | 记录 previousBlank，回到 `.none` 时 revealHUD；补测试 |
| R37 | [PresentationAppTests.swift:104-129](/Users/donglua/proj/opensource/OfficePeek/Tests/OfficePeekTests/PresentationAppTests.swift#L104-L129)、[ThemeTests.swift:9-66](/Users/donglua/proj/opensource/OfficePeek/Tests/OfficePeekTests/ThemeTests.swift#L9-L66) | HUD 测试靠 3× 余量的 wall-clock sleep；ThemeTests 重述字面量并有 `_ =` 空断言 | 注入测试时钟；删除无意义 token 镜像测试 |
| R38 | [PresentationAppTests.swift:205-224](/Users/donglua/proj/opensource/OfficePeek/Tests/OfficePeekTests/PresentationAppTests.swift#L205-L224) | 演示 window/controller/event monitor 零测试；spec 承诺的 lastSlide→currentPage 同步未断言；`.currentSlide` 用例等价于 `.beginning` | 抽出 Screen/SystemUI 接缝与纯事件路由函数，补测试 |
| R39 | [.gitignore:9](/Users/donglua/proj/opensource/OfficePeek/.gitignore#L9)、[README.md:23](/Users/donglua/proj/opensource/OfficePeek/README.md#L23) | `docs/` 被忽略，spec 未进 git 且写着旧路径 `JZOfficeAndroid`/不存在的 `PresentationTests.swift`；README 未列 PDF/QuickLook；Finder 双击依赖用户设置默认应用 | 把 spec 纳入版本控制并更新；README 补全 |
| R40 | [release.yml:28-29](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/release.yml#L28-L29)、[release.yml:55-65](/Users/donglua/proj/opensource/OfficePeek/.github/workflows/release.yml#L55-L65) | CI 供应链：JZOfficeKit 用可变 tag 而非 commit SHA；release job 默认 persist-credentials 且含写权限；actions 用 major tag；无 timeout | pin SHA；`persist-credentials: false`；拆 build/publish job 与权限；加 timeout |
| R41 | [build-app.sh:14-31](/Users/donglua/proj/opensource/OfficePeek/scripts/build-app.sh#L14-L31)、[Package.swift:29](/Users/donglua/proj/opensource/OfficePeek/Package.swift#L29) | build script 接受 `../JZOfficeAndroid`、`../JZOfficeViewer` 回退，但 `Package.swift` 硬编码 `../JZOfficeKit`，回退不可用（本次测试靠临时软链才跑通）；陈旧 xcframework 会被静默复用 | 与 Package.swift 保持一致；给 xcframework 写版本标记，版本变化时重建 |
| R42 | [OfficePeekApp.swift:18-21](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L18-L21) | `application(_:open:)` 与拖放都只处理第一个 URL，多选文件的其余项被静默忽略 | 明确单文档语义并在文档中注明，或按顺序打开/提示 |
| R43 | [AppState.swift:227-240](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/AppState.swift#L227-L240) | `try? await prewarmSearchIndexAsync` 吞掉错误后仍将路径标记为 `prewarmedSearchPath`，失败不会重试 | 区分成功/失败，失败清空标记并在下次 ⌘F 重试 |
| R44 | [OfficePeekApp.swift:8-15](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/App/OfficePeekApp.swift#L8-L15) | CLI 参数扫描把任何「存在的非 `-` 参数」当文件打开，`-NSDocumentRevisionsDebugMode YES` 之类若 `YES` 存在会被误开 | 只接受 `file://` 或受支持扩展的路径，跳过已知 `-NS*` 选项值 |
| R45 | [PresentationWindowController.swift:112](/Users/donglua/proj/opensource/OfficePeek/Sources/OfficePeek/Presentation/PresentationWindowController.swift#L112) | Presentation 窗口 `collectionBehavior` 只有 `.fullScreenNone`；从全屏 reader 启动时会跳过 presentationOptions，窗口也无法加入当前 fullscreen Space | 启动前退出 reader 全屏，或加 `.fullScreenAuxiliary` 并调整层级；真机确认 |

> 说明：R45 以及若干与窗口生命周期有关的观察（关闭最后一个窗口后从 Finder 打开是否会出现窗口、⌘W 与系统 Close Window 是否冲突、重复快捷键到底哪个 handler 生效、PDF 搜索 Esc 是否被 TextField 吞掉）均属于**需要真机复现**的疑点，未计入确定缺陷；原始 reviewer 报告里标注了置信度。

---

## 四、测试、构建与发布

### 已执行的验证

| 项目 | 结果 |
|---|---|
| `swift test --enable-swift-testing --disable-xctest` | 54 tests / 9 suites 全部通过，EXIT 0；耗时约 0.3 s（测试报告时间） |
| 编译警告 | 仅 7 条 linker search-path 警告，无 Swift 编译警告 |
| 端到端探针：metadata 成功 + 完整解析失败 | 复现：`OfficeMetadata.read` 返回 pptx/2 页成功，`NativeCore.parseDocument` 抛 `Invalid Office XML…`；确认不触发 QuickLook 降级 |
| `FileManager.replaceItemAt` 目标不存在 | 实测成功，排除「首次缩略图缓存写不进」的误报 |
| `Task.detached` 取消语义 | 实测不继承外部取消，`Task.isCancelled` 在 detached 内为 false；支撑 R8 |
| PDF 基准（reviewer-ui，600 页 / 897 KB 合成文本 PDF） | `PDFDocument(url:)` 197 ms；`findString("p")` 517 ms / 27,600 命中；`"pa"` 19 ms |
| 产物架构 | `.build/release/OfficePeek` → `Mach-O 64-bit executable arm64`（arm64-only） |
| Info.plist UTI | 9 个 UTI 均能解析并映射到预期扩展名 |
| 临时文件与仓库状态 | 探针测试文件已删除；`git status` clean；本地 `../JZOfficeKit` 软链为运行测试临时创建，结束后移除 |

### 测试覆盖：优点与缺口

- 优点：纯状态机（`PresentationSession`、`PresentationKeyMap`、`PresentationScrollAccumulator`）、路由、最近记录、`OfficePageRenderer` 的像素断言、搜索预热、演示状态机都有针对性测试；fixture 自包含、可重复，不依赖网络；临时目录用 UUID + defer 清理。
- 缺口（按价值排序）：
  1. `PDFReaderController` 只有 3 个纯 helper 的测试，`load` / `unlock` / `performSearch` / `attach` / `dismantle` 的完整状态机没有测试，也没有 PDF fixture。
  2. `PresentationWindowController`、事件 monitor、菜单命令、`OfficePeekApp` 的窗口生命周期 0 测试；演示测试用 FakePresenter 绕过了真实 controller。spec 声称要断言的 `lastSlide → currentPage` 同步没有出现在测试里。
  3. `RecentFilesStore` 缓存 GC、`maxRecords` 截断、损坏 JSON、`remove` 期间 in-flight 渲染没有测试；现有测试只断言「缓存文件数 == 1」的初回，不检查修改/删除后的文件数。
  4. `PageThumbnailCache` 只有两页 happy path，无 clear / 重开 / 并发 / 越界测试。
  5. `OfficePageRenderer` 没有错误路径（非法 page/maxSize）、图片总预算、导出原子性的测试。
  6. `ThemeTests` 基本是把 `ThemeColor` 字面量抄一遍，`_ = ThemeColor…` 是空语句；建议删除或换成有意义的行为断言。
  7. 3 个测试用 wall-clock sleep（30 ms 延迟等 200 ms、40 ms 等 120 ms、mtime 20 ms），在慢 CI 上有偶发失败风险；可注入时钟或设显式 mtime。

### 工程与发布

- `scripts/build-app.sh` 的 `set -euo pipefail`、错误注解、bundle 清理、zip 结构都正常；问题见 R15–R17、R41。
- release workflow 的「tag push」与「release released」双触发值得复核：工作流内用 `GITHUB_TOKEN` 创建的 release 不会再触发工作流（GitHub 递归保护），但在 GitHub UI 同时创建 tag 与 release、或手工发布 draft 时会各触发一次；`cancel-in-progress: false` 加上同组 concurrency 会排队重建。建议只保留一个触发源。
- 文档：`docs/` 在 `.gitignore` 中，目前 0 个 tracked 文件；spec/plan 里还写着旧的 `../JZOfficeAndroid` 路径与不存在的 `PresentationTests.swift`。README 的顶栏与特性列表没有提到 PDF 与旧格式 QuickLook 预览，而 RELEASE_NOTES 有。
- 版本一致性：当前 tag v0.11.1、Info.plist 0.11.1/12、README 的 JZOfficeKit v0.23.1、两个 workflow 的 `ref: v0.23.1`、RELEASE_NOTES 当前版本一致；唯一不一致是 WelcomeView 的 `v0.9.0`（R14）。

---

## 五、架构判断

### 做得好的地方

1. **分层清楚**：`OfficePeekKit` 放纯值状态机、路由、缓存与渲染辅助，`OfficePeek` 放 SwiftUI/AppKit 胶水；`PresentationSession` / `PresentationKeyMap` / `PresentationScrollAccumulator` 都是纯值类型，规则被逐条测试。
2. **演示模式的接缝设计**：`PresentationPresenting` 协议 + `presenterFactory` 注入，让 AppState 的启动/结束/切换文档逻辑可以脱离真实窗口测试；`MonitoredPresentationEvent` 也正确处理了 NSEvent 的 actor 边界。
3. **降级与错误态有体系**：`DocumentRouter` 统一路由；`DocumentFallbackReason`、QuickLook 横幅、toast、warnings sheet、PDF 密码提示与加载错误态都具备；PDF 与 QuickLook 的接入没有污染 Office 渲染核心。
4. **搜索按需预热**：不打开查找就不建索引；搜索状态、当前命中、结果列表集中在一个 controller，`OfficeSearchResultsView` 是纯展示。
5. **测试与文档意识**：54 个测试、自包含 fixture、像素级断言；README 详尽，release notes 有已知限制说明；MIT/Apache 双许可；CI 与 release 自动化基本齐全。

### 主要架构风险

1. **Office 文档加载由视图驱动，AppState 只旁路观察**：实际加载由 `OfficePreviewView` 的 `.task(id: fileURL)` 发起，AppState 看到的 `metadata`/`errorMessage` 是异步副作用；这直接造成 R2、R4、R5、R10、R14 这类不一致。更稳的做法是让 controller 提供显式的异步 `load(url:)` / `cancel` / `reset` API，由 AppState（或 reader ViewModel）统一编排，视图只消费状态。
2. **缓存生命周期与记录上限脱节**：records 有 40 条上限，但 `thumbnails`、磁盘 PNG、`cacheURLByRecordID`、`thumbnailTasks`、`pageImages` 彼此独立，没有统一所有权与清理入口。这是 R7、R9、R19、R22 的共同原因。建议一个 `ThumbnailCache` 收口。
3. **取消语义的错觉**：多处把 `Task.isCancelled` 写在 `Task.detached` 内，实际恒为 false（R8）。Swift 6 严格并发迁移前最好统一改为结构化任务或保存句柄，否则取消、内存与竞态问题会继续出现。
4. **两个解析入口的页数未校验**：`slideCount` 来自 metadata 轻量读，渲染用完整 parse 的 `pages.count`；不一致时可能越界转圈（R21）。`OfficeMetadata` 对 DOCX pageCount 恒为 1，而多页导出又支持 DOCX——这个隐含约定需要固定并在注释/测试中写清。
5. **渲染逻辑重复**：`OfficePageRenderer` 与 JZOffice `OfficeThumbnail` 有约 200 行类似逻辑，图片预算策略已经分叉（R6）。建议按页渲染收进 JZOffice 一套 API。
6. **PDF 状态机住在 View 文件里**：`PDFReaderController` 约 250 行定义在 `PDFKitReaderView.swift`，只测了 3 个 helper；将 controller 拆出文件并给 `PDFView` 一个协议接缝，能让状态转换可测（对 R1/R3 的修复也更稳）。

---

## 六、建议修复顺序

1. **一两天内可完成、收益最大**：R14 版本号读 bundle、R13 `isARepeat` 过滤、R4 接通 `onError` 降级、R5 关闭文档时重置 controller、R10 同路径重开刷新、R1 PDF 搜索防抖 + 后台化。
2. **随后一批（需要小改 JZOfficeKit）**：R2 取消检查 + R5 reset API、R3 PDF 异步加载/解锁、R6 导出图片总预算、R7–R9 缩略图缓存收口、R12 快捷键去重。
3. **发布硬化**：R15 版本单源、R16 双架构或声明 arm64、R17 签名失败中止并校验、R41 SDK 路径与 xcframework 版本标记、R40 CI 权限与 pin。
4. **补测试再收尾**：PDF controller 状态机、presentation controller 事件路由与 lastSlide 同步、缓存 GC / 并发边界、ThemeTests 清理、sleep 测试改时钟。

---

## 七、审查分工与证据

| 范围 | 报告 | 负责 reviewer |
|---|---|---|
| `OfficePeekKit` 核心、缓存、演示引擎 | [reviewer-kit.md](2026-12-30-appendices/reviewer-kit.md) | reviewer-kit |
| Reader Views、PDF/QuickLook、搜索、主题 | [reviewer-ui.md](2026-12-30-appendices/reviewer-ui.md) | reviewer-ui |
| 演示 UI、App/窗口生命周期、测试、CI、文档 | [reviewer-presentation.md](2026-12-30-appendices/reviewer-presentation.md) | reviewer-presentation |
| AppState、App 入口、跨层整合、复核与汇总 | 本文 | lead |

- 原始测试日志：[tests.log](2026-12-30-appendices/tests.log)
- 环境说明：本地同级依赖是 `../JZOfficeAndroid`（`v0.23.1-2-g3f50db5`），与 pinned `v0.23.1` 的 `OfficePreviewView.swift` 相比，`loadDocument` 的取消问题一致（后续两个提交只改文档）。为运行 `swift test` 曾临时创建 `../JZOfficeKit -> ../JZOfficeAndroid` 软链，验证后移除。
- 未进行真实 GUI 启动与交互测试；所有涉及菜单优先级、鼠标 hover 手势、fullscreen Space、TextField 吞 Esc 的结论都在正文标了置信度。
