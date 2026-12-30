# OfficePeekKit 核心审查报告（reviewer-kit）

- 仓库：`/Users/donglua/proj/opensource/OfficePeek`，branch `main`，HEAD `8fd8ae2`（v0.11.1）
- 范围：`Sources/OfficePeekKit/DocumentRouting.swift`、`OfficePageRenderer.swift`、`PageThumbnailCache.swift`、`RecentFilesStore.swift`、`Presentation/PresentationInput.swift`、`PresentationSession.swift`、`PresentationSlideRenderer.swift`，以及相关测试、JZOffice API 语义与调用点。
- 方式：只读静态审查 + 对照 `../JZOfficeAndroid/viewer-macos/Sources/JZOffice` 源码；未修改仓库。`/tmp/officepeek-review/tests.log` 显示当前 HEAD 54 个测试通过（非本次运行）。另用 `/tmp` 下小脚本验证了两条 Swift 语义（`FileManager.replaceItemAt` 目标不存在时可用；`Task.detached` 不继承取消）。
- 结论：核心状态机逻辑扎实；问题集中在**大文档图像内存无总预算**、**缩略图缓存/磁盘缓存无回收**、**取消无法触达 `Task.detached`**、**Sidebar 缩略图无并发/内存上限**。

## 优先级总表

| ID | 严重度 | 标题 | 位置 | 置信度 |
|---|---|---|---|---|
| KIT-1 | P2 | `loadImages` 只有单图预算、没有总量预算；DOCX 单页导出解码整篇文档所有图片 | `OfficePageRenderer.swift:141-165, 209-232` | high |
| KIT-2 | P2 | 缩略图磁盘缓存与内存 `thumbnails` 无回收：淘汰记录/跨启动修改/删除后留下孤儿 PNG 与常驻 NSImage | `RecentFilesStore.swift:544-552, 431-435, 514-542, 189/360` | high |
| KIT-3 | P2 | 取消无法传到 `Task.detached` 渲染任务；`remove` 后仍在写缓存，`Task.isCancelled` 守卫实际恒为 false | `RecentFilesStore.swift:394-437, 514-519`; `PageThumbnailCache.swift:66-73`; `PresentationSlideRenderer.swift:99-106` | high |
| KIT-4 | P2 | `PageThumbnailCache` 无淘汰、无并发上限：滚动浏览长 PPTX 后整本缩略图常驻，快速滚动触发数十个并发渲染 | `PageThumbnailCache.swift:8-11, 38-84` | high |
| KIT-5 | P3 | 同一路径文件被修改后重开，侧栏页码缩略图仍显示旧图（`reset(for:)` 只按路径比较） | `PageThumbnailCache.swift:15-20, 43-46` | high |
| KIT-6 | P3 | `recent_files.json` 全量解码失败即静默清空全部最近记录，无版本号/容错/备份，随后被覆盖 | `RecentFilesStore.swift:554-567` | high |
| KIT-7 | P3 | `maxRecords` 截断让置顶记录挤掉刚打开的新记录；且新记录已被丢弃后仍会为它生成/缓存缩略图 | `RecentFilesStore.swift:544-552, 325-327` | high |
| KIT-8 | P3 | 不发送 `NSEvent.phase` 的 precise 滚动设备（平滑滚轮驱动）首次翻页后 `hasFiredInGesture` 永不复位，之后无法再滚动翻页 | `PresentationInput.swift:97-113` | medium |
| KIT-9 | P3 | 幻灯片索引超出解析页数时 `render` 静默 return，既不进 `failedSlides` 也不报错 → 视图永久 `ProgressView` | `PresentationSlideRenderer.swift:93-97`; `PresentationView.swift:82-97` | medium |
| KIT-10 | P3 | `PageThumbnailCache` defer 按 page 而非任务身份清理 `pageTasks`；clear 后快速重开同一路径可误删新任务登记 → 重复解析/渲染 | `PageThumbnailCache.swift:51-55` | high |
| KIT-11 | P3 | PNG 导出直接写目标 URL（非原子），失败可截断已有文件；`maxSize` 无上限/无有限性校验 | `OfficePageRenderer.swift:81-92, 130-132, 141-146` | high |
| KIT-12 | P3 | 死代码：`refreshThumbnails`、`recordOpenedSync`、`supportedExtensions/isSupportedExtension`、`PresentationCommand.goTo` 无生产调用 | `RecentFilesStore.swift:277-281, 331-337`; `DocumentRouting.swift:45-47, 64-66`; `PresentationSession.swift:16` | high |
| KIT-13 | P3 | 路径仅 `standardizedFileURL`（不解析符号链接/大小写），同一文件经 `/tmp` 与 `/private/tmp` 产生两条记录（id=path） | `RecentFilesStore.swift:11, 293, 485`; `PageThumbnailCache.swift:16` | medium |

> 严重度说明：KIT-1/2/3/4 是本次范围内最值得先修的四项；KIT-2 与 KIT-3 部分重叠（孤儿 PNG 有两个来源），可合并成一个“缩略图缓存生命周期”工单。未发现 P0（常规使用路径上的崩溃/数据破坏/越权）。

---

## 详细发现

### KIT-1（P2）`loadImages` 只有单图预算、无总预算；DOCX 任意一页导出都会解码整篇文档所有图片

**位置**：`Sources/OfficePeekKit/OfficePageRenderer.swift:141-165`（`pixelBudget`/`loadImages`）、`182-184`（PPTX）、`209-232`（DOCX 收集图片）、`282-289`（XLSX）

**证据链**
- `pixelBudget` 只给**单张图**一个上限：`max(100_000, min(2_000_000, outW * outH * 2))`（141-146）。导出 `maxSize = 2400×2400` 时 PPTX 典型 16:9 输出 2400×1350，单图上限 2,000,000 px ≈ 8 MB。
- `loadImages` 把每个 part 解码成 `CGImage` 放进 `[String: CGImage]` 并**整批持有到本次绘制结束**（148-165），没有任何总像素/总字节预算，也不像 `ImageStore` 那样 LRU 淘汰。
- PPTX：加载该页所有 `.image` 元素（182-184）。一页 30 张照片 → 30 × 8 MB ≈ 240 MB 常驻；100 张 → ~800 MB。
- DOCX：`for block in (document.headerBlocks + document.blocks + document.footerBlocks)` 收集**全文**图片（211-232），未按 `targetPage` 过滤。而 `OfficeMetadata` 对 DOCX 的 `pageCount` 恒为 1，导出第 1 页也会遍历/解码整本 100 图文档。
- 对照：JZOffice 自己的 `ImageStore`（`Render/ImageStore.swift:13-16, 22-27`）有 `maxTotalPixels = 8_000_000`、`maxDocumentPixels = 32_000_000` 总预算并用 `preload` 按总量等比降采样；本文件绕开 `ImageStore` 手工 `loadImages` 后退化了这层保护（JZOffice `OfficeThumbnail` 对 DOCX 用 `loadSync` 时也受 `pixelBudget` 的 8M 总预算约束）。
- XLSX 稍好（`4_000_000 / neededParts.count`，287-288），但 `max(200_000, ...)` 在 >20 张可见图时总量仍线性增长（100 张 ≈ 80 MB）。

**触发/失败场景**：打开 30~100 张内嵌照片的 PPTX/DOCX → 菜单导出当前页 PNG（`AppState.exportCurrentPagePNG`，`maxSize 2400×2400`）。进程瞬时内存可达数百 MB 至 1 GB+，触发内存压力/被系统终止；导出大 DOCX 时还会为与目标页无关的每一张图做 zip 读取 + ImageIO 解码（CPU 浪费）。

**置信度**：high（纯代码路径，预算公式明确）。实际是否 OOM 取决于图片数/源图尺寸。

**建议修复**：按目标页收集 part（DOCX 只取 `targetPage.bodyIndices`/header/footer 引用到的图片）；把它们交给 `ImageStore.preload(parts:perImageBudget:)` 或在 `loadImages` 内先统计 part 数并计算 `totalBudget / count`，总量上限建议 ≤ 32M px；同时设置超总预算时继续等比缩小而不是只缩单图。

---

### KIT-2（P2）缩略图磁盘缓存与内存 `thumbnails` 无回收：淘汰记录 / 跨启动修改 / 删除后留下孤儿 PNG 与常驻 NSImage

**位置**：`Sources/OfficePeekKit/RecentFilesStore.swift:544-552`（`upsert` 截断）、`431-435`（只删 `previousCacheURL`）、`514-542`（`remove`/`pruneMissingFiles` 只删 map 中的 URL）、`188-189` + `360` + `378`（`cacheURLByRecordID` 仅内存、仅当前会话填充）、`439-450`（key = path|size|mtimeNanos，每次修改都是新文件）、`554-560`（`loadFromDisk` 不重建 map）

**证据链**
- 唯一删除缓存文件的入口是 `remove(id:)` / `pruneMissingFiles()` 中 `if let cacheURL = cacheURLByRecordID.removeValue(forKey: id) { removeItem(at: cacheURL) }`（517-519、536-538）。`cacheURLByRecordID` 初始为空（189），只在当前会话成功 load 后写入（378）。
- **跨启动**：`loadFromDisk`（554-560）不重建 `cacheURLByRecordID`。冷启动后 `loadThumbnailIfNeeded` 用**新算出的** cacheURL 读缓存；之后删除记录时 map 里已有这个 URL（命中缓存也会经 `loaded.cacheURL` 写回，378），能删掉“当前版本”这个文件。但**旧版本** PNG 在冷启动前就无 map 引用，永远不会删。
- **修改失效**（现有测试就覆盖了触发，但没断言文件数）`tests/OfficePeekTests/OfficePeekTests.swift:583-597`：`store1` 写入红色缓存 X → 修改文件 → `store3`（新实例，`previousCacheURL == nil`）计算新 key Y 并写入蓝色缓存；`loadOrRenderThumbnail` 中 `if let previousCacheURL, previousCacheURL != cacheURL` 因 nil 不执行（431-433）→ **X 永久残留**；随后 `store3.remove(id:)` 只删 Y。整个过程无任何目录级 GC（全仓库 grep 无 `thumbnailCacheDirectory` 清理逻辑）。
- **淘汰**：`upsert` 超过 `maxRecords`（40）时只做 `records = Array((pinned + unpinned).prefix(maxRecords))`（547-551），不清理被挤掉记录的 `thumbnails[id]`、`thumbnailTasks[id]`、`cacheURLByRecordID[id]` 与磁盘 PNG；`remove` 无法再被 UI 调到（卡片已消失），孤儿永久存在。`thumbnails` 字典本身也**无上限**（每条 NSImage 360×260 ≈ 0.37 MB，长期运行可累积几十 MB）。
- 另一个来源是 KIT-3：`remove` 时正在 `Task.detached` 渲染的缩略图，取消后仍会执行 `writeCachedCGImage`（434），把刚删掉的文件重新写回 → 永久孤儿。

**触发/失败场景**：用户日常会编辑同一批 pptx/xlsx（文件 mtime/size 变）并重启应用；旧缓存按 key 成为孤儿。or 打开第 41 个文档 → 最早一条被挤出列表，其内存缩略图与磁盘 PNG 永不释放。or 删除文件后重启点“清理失效记录” → 记录消失但 PNG 仍在。缓存目录 `~/Library/Caches/OfficePeek/Thumbnails` 无上限增长，内存随会话增长。

**置信度**：high（代码无 GC 路径；key 随 mtime 变化）。

**建议修复**：缓存文件改为按 record id 命名（`<sha256(path)>.png`，mtime 只写进文件名或元数据并替换复用），冷启动时用 `records` 的 path 重建 map；`upsert` 截断/`pruneMissingFiles`/`remove` 统一走一个清理函数（删 `thumbnails`、取消 `thumbnailTasks`、删缓存文件）；启动或退出时扫描 cache 目录，删除不属于任何 record 的 PNG；`thumbnails` 用 `NSCache` 或按 `records` 白名单清理。

---

### KIT-3（P2）取消无法传到 `Task.detached` 渲染任务；`remove` 后仍在写缓存，`Task.isCancelled` 守卫实际恒为 false

**位置**：`RecentFilesStore.swift:362-386`（外层 Task）与 `394-437`（`nonisolated` → `Task.detached`，内部检查 402、421、427）；`PageThumbnailCache.swift:50-83`（66-73 的 detached）；`PresentationSlideRenderer.swift:79-115`（99-106 的 detached，45-51 `cancelAll`）

**证据链**
- `Task.detached` 不继承调用者取消状态，也没有保留句柄去 `cancel()` 它；我在 `/tmp` 用 Swift 6.4 实测：外层 `cancel()` 后，detached 内 `Task.isCancelled` 在开始与 sleep 后均为 `false`，仅外层恢复后为 `true`。
- 因此 `loadOrRenderThumbnail` 的 detached 闭包里 `guard !Task.isCancelled`（402、421、427）永远为假条件；`loadThumbnailIfNeeded` 取消外层 Task（351）**不能阻止**已经进入 detached 的 `OfficeThumbnail.renderCGImage`、`previousCacheURL` 删除（431-433）、以及 `writeCachedCGImage`（434）。
- `remove(id:)` 先删 `cacheURLByRecordID` 并 `removeItem`（517-519），之后 detached 完成 → 重建 PNG 且 map 已无该 id → **孤儿文件**（与 KIT-2 叠加）。
- `PageThumbnailCache` 同样：`clear`/`reset` 取消 page task 后，已进入 66-73 的 `Task.detached` 仍在渲染（`guard !Task.isCancelled` 在 detached 内恒 false，74-79 的**外层**守卫能防止写回，所以不会显示旧文档图，但白做 CPU/内存）；切文档后旧文档的整批渲染继续跑。
- `PresentationSlideRenderer` 同样：`cancelAll`/`evictOutsideWindow` 取消外层（45-51、61-63）后 detached 渲染继续；107-108 的 `!Task.isCancelled, self.isInWindow(slide)` 在外层，能确保**不写回**旧图（正确性 OK），但退出/跳页后仍在白耗解码与一个屏幕大小的 CGContext。`render` 的错误路径 110-111 也检查外层取消，OK。

**触发/失败场景**：用户在缩略图还没出完时删除记录（或退出演示/快速翻页）→ 后台还在跑，删除的缓存被重写/工作浪费。

**置信度**：high（detached 语义经实测；守卫位置经读码确认）。

**建议修复**：保存 detached 的 `Task` 句柄并在外层取消时 `cancel()` 它，或直接在结构化子 Task 里做同步 parse/render（子 Task 继承取消，`Task.isCancelled` 才有意义）；在写缓存前最后检查取消。`loadOrRenderThumbnail` 里改用 `withTaskCancellationHandler` 或直接去掉 `Task.detached`，把 `nonisolated async` 函数本身交给全局执行器即可（不阻塞 MainActor）。`remove` 若允许继续写缓存，则改成 generation token，丢弃过期写。

---

### KIT-4（P2）`PageThumbnailCache` 无淘汰、无并发上限：长 PPTX 缩略图全常驻 + 快速滚动并发渲染风暴

**位置**：`Sources/OfficePeekKit/PageThumbnailCache.swift:8-11`（`pageImages: [Int: NSImage]` + `documentTask`）、`38-84`（每次 `loadPageThumbnail` 直接起 `Task` 和 `Task.detached`，无 gate）；调用点 `Sources/OfficePeek/Views/DocumentSidebarView.swift:159-170`（`LazyVStack` + `ForEach(1...pageCount)` 的 `.onAppear`，无 `.onDisappear`）

**证据链**
- `pageImages` 只在 `clear(forPath:)` 整体清空（26-35），没有容量/窗口上限，也没有“离开页面就丢弃”。
- `loadPageThumbnail` 每次 1 个 page 直接 `Task { ... Task.detached { renderPageImage } }`，没有 `ThumbnailRenderGate` 之类的限流（对照 `RecentFilesStore` 有 limit=3 的 gate）。
- 侧栏 `LazyVStack` 的每个可见项 `.onAppear` 调 `loadPageThumbnail`；`ForEach(1...max(1,pageCount))` 覆盖全部页。快速滚动 200 页的 PPTX → 200 个 page task 共享同一个 `parseTask`，parse 完成后**同时**进入 detached 渲染（每张都要建 CGContext、读 zip part、解码图片）。没有取消/丢弃。
- 内存：`pageImages` 全量保留 220×140 的 NSImage（16:9 约 220×124 → ~109 KB/张）→ 1000 页 ≈ 110 MB；同时 `documentTask` 保留整本 `OfficeDocument`（含所有页元素/段落）直到切文档。`currentFilePath` 不变时（同一文档），永不释放。
- 另外缩略图以 1× 像素渲染：`NSImage(cgImage:size:)` 的 size = 像素尺寸（`OfficePageRenderer.swift:24`），在 2× 屏显示 220 pt 宽仅有 220 px → 清晰度偏低（质量小问题，一并提）。

**触发/失败场景**：打开 300+ 页的 PPTX，进入阅读页（侧栏默认显示）并快速滚动 → 数十个并发全页渲染，CPU 尖峰、内存上升；浏览过的页全部留在 `pageImages` 不释放，直到切换/关闭文档。

**置信度**：high（无 gate/无淘汰，直接可证）。

**建议修复**：给 `PageThumbnailCache` 加并发 gate（可与 `RecentFilesStore` 共享/复制 `ThumbnailRenderGate`，limit 2-3），或让 page 渲染串行；按当前可见窗口（如当前页 ± N）淘汰 `pageImages`，或 `NSCache<NSNumber, NSImage>` 设 `totalCostLimit`；`.onDisappear` 取消该页任务（需要按 page 管理 Task 句柄）；按 `NSScreen.backingScaleFactor` 以 2× 请求缩略图。

---

### KIT-5（P3）同一路径文件被修改后重开，侧栏页码缩略图仍显示旧图

**位置**：`Sources/OfficePeekKit/PageThumbnailCache.swift:15-20`（`reset(for:)` 仅比较 path）、`43-46`（`pageImages[pageNumber] != nil` 直接返回）、`48-49`（复用 `documentTask`；成功后不清除）

**证据链**：`reset(for:)` 只在 `currentFilePath != stdPath` 时清空；`loadPageThumbnail` 的 `reset(for:)` 之后发现 `pageImages[pageNumber] != nil` 直接 return nil（45）。`AppState.openDocument` 重开同一路径时只调用 `pageThumbnailCache.reset(for:)`（`AppState.swift:151`），不触发清空；`RecentFilesStore.recordOpened(forceRefresh: true)` 只刷新封面缩略图，不碰 `PageThumbnailCache`。同时 `documentTask` 仍指向旧解析结果（86-95 只在 documentTask == nil 时新建）。
**触发**：打开 `deck.pptx` → 用别的应用修改并保存 → 在 OfficePeek 从最近列表重开同一路径（或再次打开同一文件）→ 主预览重新加载了新内容（JZOffice 的 `load` 会重新解析），但侧栏 `pageImages` 还是旧幻灯片。
**置信度**：high（纯代码逻辑）；修改文件后重开是常见工作流。
**建议修复**：缓存 identity 加入 mtime/size（或提供 `invalidate()` 由 `AppState.openDocument` 在每次打开时强制清空）；或在 `reset(for:)` 之外提供 `reload(for:)` 强制清空。注意 `clear()` 已存在，AppState 可在每次 open 都调用它（简单）。

---

### KIT-6（P3）`recent_files.json` 全量解码失败会静默清空全部最近记录，随后被覆盖

**位置**：`Sources/OfficePeekKit/RecentFilesStore.swift:554-560`（`loadFromDisk`）、`562-567`（`saveToDisk`）、`10-21`（`Codable` 结构，无 schema 版本；`viewerMode: DocumentViewerMode?` 是 raw string 枚举）

**证据链**：`guard let data = ..., let decoded = try? JSONDecoder().decode([RecentFileRecord].self, from: data) else { return }`——**任一条**记录任一字段不合法（例如未来版本新增 `viewerMode` raw value，或手工/半写文件损坏），整份数组解码失败 → `records` 保持 `[]`，且不记日志/不备份；下次 `register`/`togglePin` 调 `saveToDisk` 时用空列表覆盖原文件 → 用户历史记录**静默丢失**。`Date`/`Int` 等字段无校验；`fileSizeBytes`/`lastOpenedAt` 可任意（`relativeLastOpenedText` 中 `Int(elapsed / 60)` 对极端大值会 trap，仅本地篡改可触发，属加固项）。
**触发**：升级后改了枚举名、或磁盘写一半被中断（虽然有 `.atomic` 写，但手工编辑/迁移场景）、或 JSON 被另一进程写坏一条 → 重启后最近列表清空。
**置信度**：high（全量 decode 失败即 return 的事实清楚）；“将来改字段”属前瞻性。
**建议修复**：加带 `schemaVersion` 的顶层 envelope；逐条 `try? decode` 容错并保留可解码记录；解码失败时把原文件重命名备份并在 UI 提示/日志；保存前保留 `bak`；为 `RecentFileRecord` 写迁移测试。

---

### KIT-7（P3）`maxRecords` 截断让置顶记录挤掉刚打开的新记录；随后仍为被丢弃记录生成缩略图

**位置**：`Sources/OfficePeekKit/RecentFilesStore.swift:544-552`（`upsert` 的 `(pinned + unpinned).prefix(maxRecords)`）、`325-327`（`recordOpened` 在 commit 后无条件 `loadThumbnailIfNeeded(for: item, forceRefresh: true)`）

**证据链**：`upsert` 先 `records.insert(item, at: 0)`，超限时 `pinned` 在 `unpinned` 之前，`prefix(maxRecords)` 只保留置顶。若用户置顶了 40 条（`maxRecords` 默认 40），再打开新文档：`pinned` = 40 条、`unpinned` = [新 item] → 新 item 被完全丢掉（结果仍是 40 条 pinned）。随后 `recordOpened` 仍会把 `item` 传给 `loadThumbnailIfNeeded` → 为该“不在 records 里”的路径生成并缓存缩略图（`thumbnails[item.id]`、磁盘 PNG），UI 无入口删除（`remove` 需 card，且 `recordOpened` 的 records 无此 id）→ 又一处孤儿。
更一般地：置顶数接近总上限后，新打开文档完全不出现在“最近打开”，用户会以为没记录。
**置信度**：high（代码直接可推）；触发需近 40 条置顶，属边缘。
**建议修复**：限制只作用于非置顶记录（置顶永久保留，另外给 unpinned 一个上限），或把 `maxRecords` 解释为 unpinned 上限；`recordOpened` 在 `loadThumbnailIfNeeded` 前检查 `records.contains(item.id)`；`upsert` 被截断时同步清理缩略图（并入 KIT-2 的清理函数）。

---

### KIT-8（P3，中等置信）不发送 `NSEvent.phase` 的 precise 滚动设备首次翻页后卡死

**位置**：`Sources/OfficePeekKit/Presentation/PresentationInput.swift:97-113`（precise 分支）；`115-117`（wheel 分支）

**证据链**：`hasPreciseDeltas` 分支的复位只在 `phase.contains(.began) || .mayBegin`（98-101）与 `defer` 的 `.ended/.cancelled`（102-107）发生。若设备报告 `hasPreciseScrollingDeltas == true` 但 `phase == []`（例如某些平滑滚轮驱动、以 pixel 单位合成的 CGEvent、部分第三方鼠标驱动），`hasFiredInGesture` 永远不会被复位：第一次累计过 40 pt 后置 true（110-112），之后每次 `guard !hasFiredInGesture else { return nil }`（108）都返回 nil，直到出现 `.began` —— 若该设备从不发 phase，则演示期间滚动翻页永久失效，只剩键盘能翻页。
**置信度**：medium（设备行为依赖驱动；代码状态机缺陷确定，测试全部显式带 `.began`，未覆盖 `phase == []` 的 precise 序列）。
**建议修复**：当 `phase.isEmpty` 的 precise 事件退化为“滚轮冷却”路径（用 timestamp 0.25s 重置）或记录最近一次事件时间，间隔 >0.3s 自动复位 `accumulated/hasFiredInGesture`；补一条无 phase 的 precise 测试。

---

### KIT-9（P3，中等置信）幻灯片索引超出解析页数时静默无状态，界面可能永久转圈

**位置**：`Sources/OfficePeekKit/Presentation/PresentationSlideRenderer.swift:93-97`（`document.pages.isEmpty` 设 `loadError`；`guard slide <= document.pages.count else { return }` 什么都不做）；消费方 `Sources/OfficePeek/Presentation/PresentationView.swift:82-97`（无图、非 failed、无 loadError、无 placeholder → `ProgressView()`）

**证据链**：`slideCount` 来自 `OfficeMetadata.read` / `previewController.metadata.pageCount`（`AppState.resolvePresentationSlideCount`），而实际渲染用 `NativeCore.parseDocument` 的 `pages.count`。二者由不同 core 入口产生；如果元数据页数 > 完整解析出的页数（异常/损坏 PPTX、或元数据缓存与全文不一致），`PresentationSession` 允许翻到 > `pages.count` 的页；`render` 在 97 行直接 return（不写 `failedSlides`、不设 `loadError`），`PresentationView` 条件均不满足 → `ProgressView` 永久显示，无退出提示（除 Esc）。
**置信度**：medium（需要两个解析入口页数不一致；代码分支确定存在）。
**建议修复**：`guard slide <= document.pages.count else { self.failedSlides.insert(slide); return }`；或 `show(slide:)` 在拿到 document 后把 focus 钳制到实际页数并通知 VM；另可预取越界页时提前不建 task（需知道总页数）。

---

### KIT-10（P3）`PageThumbnailCache` defer 按 page 清理 `pageTasks` 而不是按任务身份，误删新任务登记

**位置**：`Sources/OfficePeekKit/PageThumbnailCache.swift:51-55`；对照 `PresentationSlideRenderer.swift:80-84` 有 `id` 校验

**证据链**：`defer { if let self, self.currentFilePath == expectedPath { self.pageTasks.removeValue(forKey: pageNumber) } }` 只看 path 与 page，不校验当前 `pageTasks[pageNumber]` 是否还是自己。序列：A 页 1 task1 在等 parse → `clear()`（取消，pageTasks 清空，currentFilePath=""）→ `reset(for: A)`（clear(forPath: A)，currentFilePath=A）→ 新 `loadPageThumbnail(A, page 1)` 建 task2 并登记 `pageTasks[1]` → task1 的 `await parseTask.value` 结束，defer 里 `currentFilePath == A` 成立 → **把 task2 的登记删掉**。之后第三次请求同页会再起 task3 → 重复渲染（结果幂等，但浪费）。另：旧 task 若在 clear 后与重开同路径间竞争，也可能把旧图写入？不会——74-79 的 `!Task.isCancelled` + path 守卫能挡住。
**置信度**：high（逻辑清楚，触发窗口窄）。
**建议修复**：复用 Slides 的 `(id: UUID, task)` 方案，defer 仅当 id 匹配时删除。

---

### KIT-11（P3）PNG 导出非原子；导出 API 对 `maxSize` 无上限/有限性校验

**位置**：`Sources/OfficePeekKit/OfficePageRenderer.swift:81-92`（直接 `CGImageDestinationCreateWithURL(destinationURL)`，失败抛 `renderFailed`）、`28-39`（只校验 `> 0`）、`130-132` 与 `141-146`（`Int(round(...))` 与 `outW * outH * 2`）

**证据链**：`exportPNG` 直接对用户选定目标写入，Finalize 失败时不会删/恢复；若用户确认覆盖已有 PNG 且磁盘满/写失败，原文件可能已被截断，导出结果不确定。`renderPageCGImage` 只 guard `maxSize.width > 0 && height > 0`（34）；`maxSize = .infinity` 或极大的有限值会让 `Int(round(logicalSize.width * scale))`/`outW*outH*2` 溢出 trap（Swift `Int(Double)` 越界/无限会 fatalError；`*` 溢出 trap），且可能尝试分配数 GB 的 CGContext。`AppState` 目前固定 2400×2400，风险仅来自库的 public API 直接调用。
**置信度**：high（API 层）；实际用户路径暂不触发。
**建议修复**：写入同目录临时文件后 `replaceItemAt`（与 `writeCachedCGImage` 一致），失败清理临时文件；校验 `maxSize.isFinite`，并给输出像素数设上限（如 64M px）或按上限 clamp；对 `outW` 用 `multipliedReportingOverflow` 或先按像素上限计算。

---

### KIT-12（P3）死代码 / 无生产调用的 API

- `RecentFilesStore.refreshThumbnails()`：331-337；全仓库无调用。且它本身有并发/孤儿隐患：为 `records` 快照里的每个 item 起 `Task`，若期间 `remove(id:)`，任务仍会为已删记录启动 `loadThumbnailIfNeeded` → 新任务 + `thumbnails` 条目 + 磁盘缓存（与 KIT-2 叠加）。
- `RecentFilesStore.recordOpenedSync(url:now:)`：277-281；仅测试/无调用。
- `DocumentRouter.supportedExtensions`（45-47）与 `isSupportedExtension`（64-66）：只有测试使用；路由实际用 `route(for:)` 内的集合。二者与 `route` 的“全部其他扩展 → quickLook”语义不一致（如 `rtf` 路由到 quickLook 但 `isSupportedExtension` 为 false），若将来被 UI 使用会出现不一致。
- `PresentationCommand.goTo(Int)`：16，`PresentationSession.navigate` 的 `.goTo` 分支 113-114；无生产调用（spec 称供 HUD 使用，但 HUD 只发 previous/next/toggleLaser）。`apply(.goTo)` 在黑屏时也只会退出黑屏不跳页（92-97），与“goTo 跳页”的直觉不符——若接入 HUD 需明确行为。

**建议**：删除或接线；dead API 会掩盖测试缺口（如 `refreshThumbnails` 的竞态不会被测到）。

---

### KIT-13（P3，中等置信）路径未做符号链接/大小写归一，同一文件可能产生两条记录

**位置**：`RecentFilesStore.swift:11`（`id = path`）、`293/485`（`standardizedFileURL.path`）、`PageThumbnailCache.swift:16`

**证据链**：`URL.standardizedFileURL` 只规范化 `.`/`..`，不解析 symlink（需 `resolvingSymlinksInPath()`）。macOS 上 `/tmp` 是 `/private/tmp` 的 symlink：从 Finder 打开 `/private/tmp/foo.pptx` 与从终端/拖放以 `/tmp/foo.pptx` 打开会得到两个不同 `id`（path）→ 最近列表出现两条同一文件记录、两份缩略图缓存。APFS 大小写不敏感卷上 `/Users/x/Foo.docx` 与 `/Users/x/foo.docx` 同理。
**置信度**：medium（平台行为；非核心场景）。
**建议**：统一用 `resolvingSymlinksInPath().standardizedFileURL`，或 `URL.resourceValues(forKeys: [.fileResourceIdentifierKey])` 作为记录 identity。

---

## 已核实无问题（verified sound）

- **`DocumentRouter`**：扩展名大小写归一（`.lowercased()`）、jzOffice/pdfKit/legacy/unsupported 四路判定、`fallbackRoute`、`badgeLabel` 九种扩展名均正确；`allowedContentTypes` 构造合法（`compactMap` 容错）。无路径打开/URL 创建行为，不存在 URL scheme 风险。
- **`OfficePageRenderer.renderDocxPage` 的索引安全**：`targetPage.bodyIndices` 全部来自 `CGElementDrawer.layoutDocxBlocks` 构建 placement 时记录的 `pageBehind/pageFlow/pageFront`，均 `< placements.count`；`tableSlices[idx]` 是 `[Int: DocxTableSlice]` 下标（optional）；页号经 `max(0, min(...))` 钳制；`targetPage == nil` 的 else 分支 `plan.zOrder` 索引有效。对照 JZOffice `CGElementDrawer.swift:1541-2085` 未发现可越界组合。
- **尺寸与比例**：三种文档的 `logicalSize` 均有正值兜底（docx 595/1.414、pptx 720×405、xlsx 200×150 上下限），`scale` 不会为 0/负；`outW/outH` 用 `max(1, ...)` 兜底。`makeTopDownContext` 的 y 翻转与 `OfficeThumbnail` 一致。
- **`ThumbnailRenderGate` 信号量**：`activeCount` 只在 `acquire` 成功 / `release` 无 waiter 时递减，waiter 被 resume 时保持计数（正确移交许可），`defer { release() }` 覆盖抛错路径；未发现死锁/许可丢失。取消的 waiter 仍会被 resume 后立即 `!Task.isCancelled` 检查（虽在 detached 场景失效，见 KIT-3，但不会泄漏许可）。
- **取消后的写回守卫**：`PageThumbnailCache` 74-79（外层 `!Task.isCancelled` + path 相等 + `self` weak）与 `PresentationSlideRenderer` 107-108（`!Task.isCancelled && isInWindow`）能阻止过期结果写入 `@Published` 状态；`RecentFilesStore` token 校验（364-366）能阻止旧任务 defer 误删新任务。
- **缩略图磁盘缓存 key**：`path|fileSize|mtimeNanos` SHA-256 文件名，修改后 key 改变且缓存失效逻辑（同一会话内）正确；`writeCachedCGImage` 先写临时文件再 `replaceItemAt`，我在本机 Swift 6.4 实测**目标不存在时 `replaceItemAt` 成功**（不会出现“首次缓存永远写不进去”），失败路径清理 temp。
- **`RecentFilesStore` 过滤/计数**：`recomputeCounts` 与 `recomputeFilteredRecords` 对 PDF/QuickLook 的排除口径一致（f50c08f 修复有效，测试覆盖）；置顶优先 + `lastOpenedAt` 倒序排序正确；`records[idx].isPinned.toggle()` 能触发 `didSet` 重算（测试已验证）；重新打开保留 `isPinned`（293、486）；`upsert` 去重按 path。
- **持久化写入**：`saveToDisk` 使用 `.atomic`，不会出现半写 JSON（异常见 KIT-6）。
- **`PresentationSession` 状态机**：与 spec F3–F8 一致——起始/目标页钳制、首末页原地不动、数字缓冲 4 位上限/0 无效/越界钳制/空缓冲 Return 等于 next、黑屏时导航只恢复不翻页、`commitJump` 清黑屏并跳页、Esc 三级优先级、`toggleLaser` 独立；无越界/溢出（`Int(jumpBuffer)` ≤ 4 位）。
- **`PresentationKeyMap`**：⌘/⌃/⌥ 全透传；方向/功能键用键码（布局无关）；字母大小写归一（含 Shift）；仅 ASCII 数字映射 `.digit`（非 ASCII 数字不误触发）；无副作用。Shift+方向/空格仍翻页属可接受设计。
- **`PresentationScrollAccumulator` 常规路径**：`.began` 复位、`.ended/.cancelled` 复位、同一手势只触发一次、惯性 `momentumPhase != []` 全忽略、主轴 `|ΔY| ≥ |ΔX|`、滚轮 0.25s 冷却与 0 delta 忽略——测试覆盖且与 spec 一致（唯 KIT-8 的 phase-less 边界）。
- **`PresentationSlideRenderer`**：`show` 先 focus+淘汰再渲染 `[slide, slide+1, slide-1]`；`evictOutsideWindow` 的 `abs(slide-focus) <= retainRadius` 窗口与取消一致；`waitUntilIdle`（38-42）每个 task 无论成败都在 defer 中（或 eviction 时）被移出 `renderTasks`，我未找到使其永久循环的路径；文档只解析一次；解析失败/空 PPTX 设定 `loadError`；单页渲染异常记 `failedSlides` 不影响翻页；自引用均为 `[weak self]`，未发现 retain cycle。
- **线程/隔离**：`RecentFilesStore`、`PageThumbnailCache`、`PresentationSlideRenderer` 均为 `@MainActor`，状态读写都在主 actor；重活进入 `nonisolated`/`Task.detached`；没有发现 actor 隔离违规（Swift 5 语言模式下无编译诊断）。
- **测试结果**：`/tmp/officepeek-review/tests.log` 显示 54 tests / 9 suites 全过（EXIT:0），非本次运行。测试里的错误路径、多页导出、像素断言质量总体不错。

---

## 测试覆盖缺口（按价值排序）

1. **RecentFilesStore 缓存 GC**：`OfficePeekTests.swift:538-598` 只断言“初回缓存文件数 == 1”，修改/删除/跨实例后**不检查** cacheDir 的文件数（本可暴露 KIT-2）；无 `maxRecords` 截断用例（KIT-7）、无置顶占满上限用例、无损坏 JSON/未知 `viewerMode` 用例（KIT-6）、无 `remove` 时 in-flight 渲染 / 取消用例（KIT-3）。
2. **PageThumbnailCache**：仅 1 个 happy-path（两页 PPTX，182-246），没有 clear/切换文档/同文档重开（KIT-5）、解析失败、越界页、同页并发去重、快速重复 reset（KIT-10）、缩略图内存上限（KIT-4）的测试。
3. **OfficePageRenderer**：无 `pageNumber <= 0` / `maxSize <= 0` 的 throws 断言（34-39 的校验没测）；无越界页钳制语义测试；无“图片多时内存/预算”测试（KIT-1）；无 export 失败/覆盖已有目标文件（原子性，KIT-11）测试；无 DOCX 第 2+ 页内嵌图片正确性（现有 v0.20 测试只验背景色块）。
4. **PresentationSlideRenderer**：无 `cancelAll` 后状态/任务清理测试；无快速连续 `show` 的竞态/取消测试；无 `slide > pages.count`（KIT-9）、单页 `failedSlides` 重试、`retainRadius` 边界（focus=1 时 slide-1 不渲染已测）测试；`waitUntilIdle` 在取消后的终止没测。
5. **PresentationScrollAccumulator**：无 `phase == []` 的 precise 序列（KIT-8）、`.cancelled` 复位、时间戳回退、无 `.began` 直接 `.changed` 的测试。
6. **PresentationKeyMap**：无 Shift+数字（应非 digit）、带 `.numericPad`/`.capsLock` 组合、keypad digit 的断言（现有 1 条 numericPad 方向键）。
7. **DocumentRouter**：无“无扩展名/超长扩展名/仅大小写差异”的 route 用例；`allowedContentTypes` 只断言非空，未断言包含 9 种类型/无 nil 丢失；`supportedExtensions`/`isSupportedExtension` 与 `route` 不一致没有测试（KIT-12）。

---

## 架构观察

- **Kit 分层清晰**：纯值状态机（`PresentationSession`/`PresentationKeyMap`/`PresentationScrollAccumulator`/`PresentationStart`）与 `@MainActor ObservableObject`（Store/Renderer）+ nonisolated 重活分离，可测性好；`PresentationSlideRenderer` 的窗口淘汰是正确思路。
- **`OfficePageRenderer` 与 JZOffice `OfficeThumbnail` 大量重复**（约 200 行：docx/pptx/xlsx 离屏渲染、image 预算、上下文创建）。两者预算策略已经**分叉**（`ImageStore` 有总预算，本文件没有 → KIT-1）。建议把按页渲染上收进 JZOffice（导出与封面共用一套），或至少让 `OfficePageRenderer` 复用 `ImageStore.preload` 的总预算逻辑，避免后续 JZOffice 渲染修复还要二次同步。
- **缓存生命周期与记录容量脱节**：`records` 有 40 上限，但 `thumbnails`、`thumbnailCacheDirectory`、`cacheURLByRecordID`、`thumbnailTasks`、`pageImages` 都不受它约束；这是 KIT-2/4/7 的共同根因。建议建一个“缓存所有权”模块统一枚举/清理（记录删除、淘汰、启动、退出）。
- **取消语义错觉**：代码里多处 `Task.isCancelled` 写在 `Task.detached` 内（KIT-3）。Swift 的 detached 任务既不继承 actor 也不继承取消，应统一改为结构化子任务（或保存句柄 + 手工 cancel），否则“取消”只在测试/正常路径看上去成立。
- **文档计数与元数据一致性**：Presentation 的 `slideCount`（metadata）与渲染 `pages.count`（full parse）来自两个解析入口，缺少一致性校验（KIT-9）；`OfficeMetadata` 对 DOCX `pageCount = 1` 但 `OfficePageRenderer` 支持多页 DOCX 导出——当前 `AppState` 用 `previewController.currentPage`（JZOffice 的 docx 分页）绕开了这个差异；这是需要保持的隐含约定，宜在 `OfficePageRenderer` 文档/测试中显式固定。
- **spec 与实现**：presentation 设计的 `goTo` “供 HUD/外部使用”未落地（死代码）；`retainRadius = 2` 最多 5 张全屏位图（3456×1944 ≈ 27 MB/张 → ~135 MB）是 spec 明确的取舍，可接受，但可考虑自适应（内存压力/屏幕较小时 radius 1）。
- **可访问性/安全**：范围内无网络请求、无 URL 打开、无 CSV 导出（TSV 导出在 JZOffice `OfficeExporter`，不在本范围）；导出目标由 NSSavePanel 指定；缓存文件名 SHA-256 无路径注入；本地持久化 JSON 不含敏感内容。安全面基本干净，主要风险是磁盘/内存资源耗尽而非越权。
