import Foundation
import AppKit
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import JZOffice

/// 最近打开的 Office 文档记录项
public struct RecentFileRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public var displayName: String
    public var format: OfficeKind
    public var pageCount: Int
    public var sheetNames: [String]
    public var fileSizeBytes: Int64
    public var lastOpenedAt: Date
    public var isPinned: Bool
    /// 可选的预览后端标识（旧版 recent_files.json 缺省时为 nil，兼容视为按扩展名路由）
    public var viewerMode: DocumentViewerMode?

    public var fileURL: URL {
        URL(fileURLWithPath: path)
    }

    public var effectiveViewerMode: DocumentViewerMode {
        viewerMode ?? DocumentRouter.route(for: fileURL).mode
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var pageSummary: String {
        switch effectiveViewerMode {
        case .pdfKit:
            return pageCount > 0 ? "\(pageCount) 页 PDF" : "PDF 文档"
        case .quickLook:
            return "系统预览"
        case .jzOffice:
            switch format {
            case .docx:
                return "Word 文档"
            case .pptx:
                return "\(pageCount) 张幻灯片"
            case .xlsx:
                switch fileURL.pathExtension.lowercased() {
                case "csv":
                    return "CSV 数据表"
                case "tsv":
                    return "TSV 数据表"
                default:
                    return "\(pageCount) 个工作表"
                }
            }
        }
    }

    /// 相对于给定参考时间的简短打开时间文案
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
        let refDay = calendar.startOfDay(for: referenceDate)
        let targetDay = calendar.startOfDay(for: lastOpenedAt)
        if let dayDiff = calendar.dateComponents([.day], from: targetDay, to: refDay).day, dayDiff == 1 {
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

    public init(
        path: String,
        displayName: String,
        format: OfficeKind,
        pageCount: Int,
        sheetNames: [String],
        fileSizeBytes: Int64,
        lastOpenedAt: Date = Date(),
        isPinned: Bool = false,
        viewerMode: DocumentViewerMode? = nil
    ) {
        self.path = path
        self.displayName = displayName
        self.format = format
        self.pageCount = pageCount
        self.sheetNames = sheetNames
        self.fileSizeBytes = fileSizeBytes
        self.lastOpenedAt = lastOpenedAt
        self.isPinned = isPinned
        self.viewerMode = viewerMode
    }
}

/// 逐条容错解码：单条记录损坏时只丢弃该条，而不是让整个最近记录数组解码失败。
private struct LossyRecentFileRecord: Decodable {
    let value: RecentFileRecord?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try? container.decode(RecentFileRecord.self)
    }
}

/// 带 schema 版本的持久化外层；读取仍兼容旧版裸数组。
private struct RecentFilesFile: Codable {
    let schemaVersion: Int
    let records: [RecentFileRecord]

    static let currentSchemaVersion = 1
}

private struct LossyRecentFilesFile: Decodable {
    let records: [LossyRecentFileRecord]

    enum CodingKeys: String, CodingKey { case schemaVersion, records }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        records = try container.decode([LossyRecentFileRecord].self, forKey: .records)
    }
}

/// 限制封面缩略图同时离屏渲染的并发数量，避免启动时抢占主预览或打满线程池
actor ThumbnailRenderGate {
    private let limit: Int
    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = 3) {
        self.limit = max(1, limit)
    }

    func withPermit<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if activeCount < limit {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }
}

/// 最近打开文档管理器（支持 JSON 持久化、磁盘缩略图缓存、格式过滤、搜索及并发受控异步缩略图生成）
@MainActor
public final class RecentFilesStore: ObservableObject {
    @Published public private(set) var records: [RecentFileRecord] = [] {
        didSet {
            recomputeCounts()
            recomputeFilteredRecords()
        }
    }
    @Published public private(set) var filteredRecords: [RecentFileRecord] = []
    public var pinnedFilteredRecords: [RecentFileRecord] {
        filteredRecords.filter(\.isPinned)
    }
    public var unpinnedFilteredRecords: [RecentFileRecord] {
        filteredRecords.filter { !$0.isPinned }
    }
    @Published public private(set) var docxCount: Int = 0
    @Published public private(set) var pptxCount: Int = 0
    @Published public private(set) var xlsxCount: Int = 0
    @Published public private(set) var pdfCount: Int = 0
    @Published public private(set) var legacyCount: Int = 0
    @Published public private(set) var thumbnails: [String: NSImage] = [:]
    @Published public var searchQuery: String = "" {
        didSet {
            recomputeFilteredRecords()
        }
    }
    @Published public var selectedFormatFilter: OfficeKind? = nil {
        didSet {
            recomputeFilteredRecords()
        }
    }

    /// 最近记录文件损坏并恢复时的一次性提示，由欢迎页消费后调用 consumeRecoveryNotice()。
    @Published public private(set) var recoveryNotice: String?
    public private(set) var corruptBackupURL: URL?

    private let storageURL: URL
    public let thumbnailCacheDirectory: URL
    private let maxRecords: Int
    private let renderGate = ThumbnailRenderGate(limit: 3)
    private var thumbnailTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private(set) var cacheURLByRecordID: [String: URL] = [:]
    private var cacheMaintenanceTask: Task<Void, Never>?

    public init(
        storageURL: URL? = nil,
        thumbnailCacheDirectory: URL? = nil,
        maxRecords: Int = 40
    ) {
        if let storageURL {
            self.storageURL = storageURL
            self.thumbnailCacheDirectory = thumbnailCacheDirectory
                ?? storageURL.deletingLastPathComponent().appendingPathComponent("thumbnails", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("OfficePeek", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("recent_files.json")

            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.thumbnailCacheDirectory = thumbnailCacheDirectory
                ?? caches.appendingPathComponent("OfficePeek/Thumbnails", isDirectory: true)
        }
        self.maxRecords = maxRecords
        loadFromDisk()
        // 历史版本可能存过符号链接别名路径（如 /tmp 与 /private/tmp）；读取时统一规范并去重。
        if !records.isEmpty {
            records = Self.canonicalizedLoadedRecords(records)
        }
        // 冷启动只做本地 JSON 解码；文件 stat、目录扫描与孤儿清理放到后台异步执行，
        // 避免最近记录多或位于网络卷时拖慢应用启动。
        cacheMaintenanceTask = Task { [weak self] in
            await self?.performThumbnailCacheMaintenance()
        }
    }

    private func recomputeCounts() {
        var docx = 0
        var pptx = 0
        var xlsx = 0
        var pdf = 0
        var legacy = 0
        for record in records {
            switch record.effectiveViewerMode {
            case .pdfKit:
                pdf += 1
            case .quickLook:
                legacy += 1
            case .jzOffice:
                switch record.format {
                case .docx: docx += 1
                case .pptx: pptx += 1
                case .xlsx: xlsx += 1
                }
            }
        }
        docxCount = docx
        pptxCount = pptx
        xlsxCount = xlsx
        pdfCount = pdf
        legacyCount = legacy
    }

    private func recomputeFilteredRecords() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = selectedFormatFilter
        filteredRecords = records
            .filter { record in
                if let filter {
                    // 格式筛选只作用于 JZOfficeKit 解析的文档，分类口径与 recomputeCounts
                    // 保持一致：PDF 与系统预览记录的 format 只是登记时的兜底值，
                    // 不能据此混入 DOCX / PPTX / XLSX 的筛选结果。
                    guard record.effectiveViewerMode == .jzOffice, record.format == filter else {
                        return false
                    }
                }
                if !query.isEmpty {
                    return record.displayName.localizedCaseInsensitiveContains(query)
                        || record.path.localizedCaseInsensitiveContains(query)
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned {
                    return lhs.isPinned && !rhs.isPinned
                }
                return lhs.lastOpenedAt > rhs.lastOpenedAt
            }
    }

    /// 登记自定义记录项并持久化
    public func register(record: RecentFileRecord) {
        upsert(record)
        saveToDisk()
    }

    /// 登记 PDF 或 QuickLook 系统预览文件（不调用 JZOfficeKit 解析，保持旧版 JSON 兼容）
    @discardableResult
    public func recordOpenedNonOffice(
        url: URL,
        viewerMode: DocumentViewerMode,
        pageCount: Int = 0,
        now: Date = Date()
    ) -> RecentFileRecord {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        let path = stdURL.path
        let existingPin = records.first(where: { $0.path == path })?.isPinned ?? false
        let fallbackFormat: OfficeKind
        switch stdURL.pathExtension.lowercased() {
        case "ppt":
            fallbackFormat = .pptx
        case "xls":
            fallbackFormat = .xlsx
        default:
            fallbackFormat = .docx
        }
        let item = RecentFileRecord(
            path: path,
            displayName: stdURL.lastPathComponent,
            format: fallbackFormat,
            pageCount: max(0, pageCount),
            sheetNames: [],
            fileSizeBytes: Self.fileSize(atPath: path),
            lastOpenedAt: now,
            isPinned: existingPin,
            viewerMode: viewerMode
        )
        upsert(item)
        saveToDisk()
        return item
    }

    /// 异步读取轻量元数据并登记打开的文档，同时生成或刷新首页缩略图
    @discardableResult
    public func recordOpened(url: URL, now: Date = Date()) async -> RecentFileRecord? {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        guard let meta = try? await OfficeMetadata.readAsync(from: stdURL) else { return nil }
        let size = Self.fileSize(atPath: stdURL.path)
        let item = commitOpenedRecord(url: stdURL, meta: meta, size: size, now: now)
        if records.contains(where: { $0.id == item.id }) {
            await loadThumbnailIfNeeded(for: item, forceRefresh: true)
        }
        return item
    }

    public func loadThumbnailIfNeeded(for record: RecentFileRecord, forceRefresh: Bool = false) async {
        guard record.effectiveViewerMode == .jzOffice else {
            return
        }
        if !forceRefresh && thumbnails[record.id] != nil {
            return
        }
        if !forceRefresh, let existing = thumbnailTasks[record.id] {
            await existing.task.value
            return
        }
        if forceRefresh, let existing = thumbnailTasks[record.id] {
            existing.task.cancel()
            thumbnailTasks.removeValue(forKey: record.id)
        }

        let token = UUID()
        let recordID = record.id
        let fileURL = record.fileURL
        let cacheDir = thumbnailCacheDirectory
        let gate = renderGate
        let previousCacheURL = cacheURLByRecordID[recordID]

        let task = Task { [weak self] in
            defer {
                if let self, self.thumbnailTasks[recordID]?.token == token {
                    self.thumbnailTasks.removeValue(forKey: recordID)
                }
            }

            let loaded = await Self.loadOrRenderThumbnail(
                fileURL: fileURL,
                cacheDirectory: cacheDir,
                forceRefresh: forceRefresh,
                previousCacheURL: previousCacheURL,
                renderGate: gate
            )
            guard !Task.isCancelled, let self, let loaded else { return }

            // 缓存写入放在 MainActor 任务里、取消守卫之后无挂起地完成：
            // 这样 remove(id:) 取消任务后不会再有刚刚渲染完的 PNG 被写回。
            if loaded.needsWrite {
                if let previous = loaded.previousCacheURL, previous != loaded.cacheURL {
                    try? FileManager.default.removeItem(at: previous)
                }
                Self.writeCachedCGImage(loaded.cgImage, to: loaded.cacheURL)
            }
            self.cacheURLByRecordID[recordID] = loaded.cacheURL
            self.thumbnails[recordID] = NSImage(
                cgImage: loaded.cgImage,
                size: NSSize(width: loaded.cgImage.width, height: loaded.cgImage.height)
            )
            self.trimInMemoryThumbnails()
        }

        thumbnailTasks[recordID] = (token: token, task: task)
        await task.value
    }

    private struct LoadedThumbnail: Sendable {
        let cgImage: CGImage
        let cacheURL: URL
        let previousCacheURL: URL?
        let needsWrite: Bool
    }

    private nonisolated static func loadOrRenderThumbnail(
        fileURL: URL,
        cacheDirectory: URL,
        forceRefresh: Bool,
        previousCacheURL: URL?,
        renderGate: ThumbnailRenderGate
    ) async -> LoadedThumbnail? {
        // 这里已经是 nonisolated async 函数，会运行在全局执行器上；
        // 不再套 Task.detached，取消才能沿外层的 thumbnail task 传进来。
        guard !Task.isCancelled else { return nil }
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheURL = thumbnailCacheFileURL(
            forPath: path,
            fileSize: fileSize,
            modificationTimestamp: modDate,
            in: cacheDirectory
        )

        if !forceRefresh, let cached = readCachedCGImage(at: cacheURL) {
            return LoadedThumbnail(
                cgImage: cached,
                cacheURL: cacheURL,
                previousCacheURL: nil,
                needsWrite: false
            )
        }

        let rendered: CGImage? = try? await renderGate.withPermit {
            guard !Task.isCancelled else { return nil }
            return try OfficeThumbnail.renderCGImage(
                from: fileURL,
                maxSize: CGSize(width: 360, height: 260)
            )
        }
        guard !Task.isCancelled, let cgImage = rendered else {
            return nil
        }

        return LoadedThumbnail(
            cgImage: cgImage,
            cacheURL: cacheURL,
            previousCacheURL: previousCacheURL,
            needsWrite: true
        )
    }

    private nonisolated static func thumbnailCacheFileURL(
        forPath path: String,
        fileSize: Int64,
        modificationTimestamp: TimeInterval,
        in directory: URL
    ) -> URL {
        let mtimeNanos = Int64((modificationTimestamp * 1_000_000_000).rounded())
        let key = "\(path)|\(fileSize)|\(mtimeNanos)"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).png")
    }

    private nonisolated static func readCachedCGImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private nonisolated static func writeCachedCGImage(_ image: CGImage, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent("\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        guard let dest = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tempURL)
    }

    private func commitOpenedRecord(
        url stdURL: URL,
        meta: OfficeMetadata,
        size: Int64,
        now: Date
    ) -> RecentFileRecord {
        let path = stdURL.path
        let existingPin = records.first(where: { $0.path == path })?.isPinned ?? false
        let item = RecentFileRecord(
            path: path,
            displayName: stdURL.lastPathComponent,
            format: meta.format,
            pageCount: meta.pageCount,
            sheetNames: meta.sheetNames,
            fileSizeBytes: size,
            lastOpenedAt: now,
            isPinned: existingPin,
            viewerMode: .jzOffice
        )
        upsert(item)
        saveToDisk()
        return item
    }

    private static func fileSize(atPath path: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    public func togglePin(for id: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].isPinned.toggle()
        saveToDisk()
    }

    public func remove(id: String) {
        discardRecordArtifacts(for: id)
        records.removeAll { $0.id == id }
        saveToDisk()
    }

    public func pruneMissingFiles() {
        let missingIDs = Set(
            records
                .filter { !FileManager.default.fileExists(atPath: $0.path) }
                .map(\.id)
        )
        guard !missingIDs.isEmpty else { return }
        for id in missingIDs {
            discardRecordArtifacts(for: id)
        }
        records.removeAll { missingIDs.contains($0.id) }
        saveToDisk()
    }

    private func upsert(_ item: RecentFileRecord) {
        let previousIDs = Set(records.map(\.id))
        records.removeAll { $0.path == item.path }
        records.insert(item, at: 0)
        let pinned = records.filter(\.isPinned)
        let unpinned = records.filter { !$0.isPinned }
        // 置顶记录不占 maxRecords 的普通记录名额，否则置顶占满后新打开的文档会被直接挤掉。
        if unpinned.count > maxRecords {
            records = pinned + Array(unpinned.prefix(maxRecords))
        }
        let keptIDs = Set(records.map(\.id))
        for id in previousIDs.subtracting(keptIDs) {
            discardRecordArtifacts(for: id)
        }
    }

    /// 内存里的 NSImage 也设独立上限（最近记录上限的两倍），超出时优先淘汰较旧记录；
    /// 记录被删除/淘汰后残留的 thumbnails 条目同样在此清掉。
    /// 测试用：当前登记在案的缩略图任务数量。
    var pendingThumbnailTaskCount: Int { thumbnailTasks.count }

    private func trimInMemoryThumbnails() {
        let allowedIDs = Set(records.map(\.id))
        for id in thumbnails.keys where !allowedIDs.contains(id) {
            thumbnails.removeValue(forKey: id)
        }
        let limit = max(maxRecords * 2, 1)
        guard thumbnails.count > limit else { return }
        let keepIDs = Set(
            records.sorted { $0.lastOpenedAt > $1.lastOpenedAt }.prefix(limit).map(\.id)
        )
        for id in thumbnails.keys where !keepIDs.contains(id) {
            thumbnails.removeValue(forKey: id)
        }
    }

    /// 清理单条记录的所有缓存产物，并取消正在进行的缩略图任务。
    private func discardRecordArtifacts(for id: String) {
        thumbnailTasks[id]?.task.cancel()
        thumbnailTasks.removeValue(forKey: id)
        if let cacheURL = cacheURLByRecordID.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: cacheURL)
        }
        thumbnails.removeValue(forKey: id)
    }

    /// 测试用：等待启动时的异步缓存维护完成。
    func waitForThumbnailCacheMaintenance() async {
        await cacheMaintenanceTask?.value
    }

    struct ThumbnailCacheMaintenanceOutcome: Sendable {
        let index: [String: URL]
        let orphans: [URL]
    }

    /// 扫描期间记录可能变化（同 id 重开 / 刷新、增删）；最多重扫几轮，稳定后再应用。
    private func performThumbnailCacheMaintenance() async {
        var outcome: ThumbnailCacheMaintenanceOutcome?
        for _ in 0..<3 {
            let snapshot = records
            outcome = await Self.scanThumbnailCache(
                records: snapshot,
                cacheDirectory: thumbnailCacheDirectory
            )
            if Self.cacheMaintenanceSignature(snapshot) == Self.cacheMaintenanceSignature(records) {
                break
            }
        }
        if let outcome {
            applyThumbnailCacheMaintenance(outcome)
        }
    }

    /// 判断记录是否在扫描期间发生影响缓存 URL 的变化。
    nonisolated static func cacheMaintenanceSignature(_ records: [RecentFileRecord]) -> [String] {
        records.map {
            "\($0.id)|\($0.lastOpenedAt.timeIntervalSince1970)|\($0.fileSizeBytes)"
        }
    }

    /// 应用扫描结果：只补缺失/与当前文件状态一致的索引（不覆盖刷新得到的新 URL），
    /// 删除孤儿前按当前记录与 cacheURLByRecordID 再校验一遍，避免删掉刚写入的新缓存。
    func applyThumbnailCacheMaintenance(_ outcome: ThumbnailCacheMaintenanceOutcome) {
        let currentRecordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let expectedByID = currentRecordsByID.mapValues {
            Self.cacheURL(forPath: $0.path, in: thumbnailCacheDirectory)?.standardizedFileURL
        }
        for (id, url) in outcome.index where cacheURLByRecordID[id] == nil {
            guard let expected = expectedByID[id] ?? nil,
                  expected == url.standardizedFileURL else {
                continue
            }
            cacheURLByRecordID[id] = url
        }
        let referencedURLs = Set(cacheURLByRecordID.values.map(\.standardizedFileURL))
        var expectedURLs: Set<URL> = []
        for value in expectedByID.values {
            if let value { expectedURLs.insert(value) }
        }
        for file in outcome.orphans {
            let standardized = file.standardizedFileURL
            if referencedURLs.contains(standardized) || expectedURLs.contains(standardized) {
                continue
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private nonisolated static func scanThumbnailCache(
        records: [RecentFileRecord],
        cacheDirectory: URL
    ) async -> ThumbnailCacheMaintenanceOutcome {
        var index: [String: URL] = [:]
        var validURLs: Set<URL> = []
        for record in records {
            guard let cacheURL = Self.cacheURL(
                forPath: record.path,
                in: cacheDirectory
            ) else { continue }
            index[record.id] = cacheURL
            validURLs.insert(cacheURL.standardizedFileURL)
        }
        var orphans: [URL] = []
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil
        ) else { return ThumbnailCacheMaintenanceOutcome(index: index, orphans: []) }
        for file in files {
            let name = file.lastPathComponent
            let isCacheArtifact = name.hasSuffix(".png") || name.contains(".tmp-")
            guard isCacheArtifact else { continue }
            if !validURLs.contains(file.standardizedFileURL) {
                orphans.append(file)
            }
        }
        return ThumbnailCacheMaintenanceOutcome(index: index, orphans: orphans)
    }

    private nonisolated static func cacheURL(forPath path: String, in directory: URL) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return thumbnailCacheFileURL(
            forPath: path,
            fileSize: fileSize,
            modificationTimestamp: modDate,
            in: directory
        )
    }

    /// 把历史记录中的别名路径规范为同一 canonical path，并按 lastOpenedAt 合并（置顶取或）。
    private static func canonicalizedLoadedRecords(_ input: [RecentFileRecord]) -> [RecentFileRecord] {
        var byPath: [String: RecentFileRecord] = [:]
        var order: [String] = []
        for record in input {
            let canonicalPath = DocumentRouter.canonicalFileURL(for: record.fileURL).path
            let candidate: RecentFileRecord
            if canonicalPath == record.path {
                candidate = record
            } else {
                candidate = RecentFileRecord(
                    path: canonicalPath,
                    displayName: record.displayName,
                    format: record.format,
                    pageCount: record.pageCount,
                    sheetNames: record.sheetNames,
                    fileSizeBytes: record.fileSizeBytes,
                    lastOpenedAt: record.lastOpenedAt,
                    isPinned: record.isPinned,
                    viewerMode: record.viewerMode
                )
            }
            if let existing = byPath[canonicalPath] {
                var merged = candidate.lastOpenedAt >= existing.lastOpenedAt ? candidate : existing
                merged.isPinned = existing.isPinned || candidate.isPinned
                byPath[canonicalPath] = merged
            } else {
                byPath[canonicalPath] = candidate
                order.append(canonicalPath)
            }
        }
        return order.compactMap { byPath[$0] }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL), !data.isEmpty else { return }
        if let file = try? JSONDecoder().decode(RecentFilesFile.self, from: data) {
            records = file.records
            return
        }
        // 旧版裸数组格式：保持向后兼容。
        if let legacy = try? JSONDecoder().decode([RecentFileRecord].self, from: data) {
            records = legacy
            return
        }
        // 整份解码失败时退回逐条解码，保留仍可读的记录，并先把原文件备份下来。
        if let envelope = try? JSONDecoder().decode(LossyRecentFilesFile.self, from: data) {
            backupCorruptRecentsFile(data)
            records = envelope.records.compactMap(\.value)
            return
        }
        if let legacyLossy = try? JSONDecoder().decode([LossyRecentFileRecord].self, from: data) {
            backupCorruptRecentsFile(data)
            records = legacyLossy.compactMap(\.value)
            return
        }
        backupCorruptRecentsFile(data)
        records = []
    }

    public func consumeRecoveryNotice() -> String? {
        guard let notice = recoveryNotice else { return nil }
        recoveryNotice = nil
        return notice
    }

    @discardableResult
    private func backupCorruptRecentsFile(_ data: Data) -> URL {
        let backupURL = storageURL.appendingPathExtension(
            "corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).bak"
        )
        try? data.write(to: backupURL, options: .atomic)
        corruptBackupURL = backupURL
        recoveryNotice = "最近记录文件已损坏，已备份原文件并恢复可读记录。"
        return backupURL
    }

    private func saveToDisk() {
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = RecentFilesFile(schemaVersion: RecentFilesFile.currentSchemaVersion, records: records)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}
