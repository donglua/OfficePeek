import Foundation
import JZOffice
import Testing
@testable import OfficePeek
@testable import OfficePeekKit

/// OfficePeekKit 审查修复相关测试：缩略图缓存回收与文件代次失效。
@Suite("缩略图缓存回收")
@MainActor
struct KitReviewFixTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-kit-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cacheFiles(in dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("淘汰与删除记录时回收内存缩略图与磁盘 PNG")
    func evictedAndRemovedRecordsReleaseThumbnailCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            thumbnailCacheDirectory: cacheDir,
            maxRecords: 2
        )

        var records: [RecentFileRecord] = []
        for index in 0..<3 {
            let url = dir.appendingPathComponent("deck-\(index).pptx")
            try TestFixtures.writeMinimalPPTX(to: url, slides: [
                (backgroundHex: "FF0000", title: "Slide")
            ])
            let record = try #require(await store.recordOpened(url: url))
            records.append(record)
        }

        #expect(store.records.count == 2)
        #expect(store.records.map(\.id) == [records[2].id, records[1].id])
        #expect(store.thumbnails[records[0].id] == nil)
        #expect(cacheFiles(in: cacheDir).count == 2)

        store.remove(id: records[2].id)
        #expect(store.thumbnails[records[2].id] == nil)
        #expect(cacheFiles(in: cacheDir).count == 1)

        store.remove(id: records[1].id)
        #expect(cacheFiles(in: cacheDir).isEmpty)
    }

    @Test("冷启动会清理不再对应当前文件代次的旧缩略图，并可在重新加载后写回新文件")
    func launchSweepRemovesStaleCacheVersions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let storageURL = dir.appendingPathComponent("recent.json")
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "Original")
        ])

        let firstStore = RecentFilesStore(storageURL: storageURL, thumbnailCacheDirectory: cacheDir)
        let record = try #require(await firstStore.recordOpened(url: url))
        let oldFiles = cacheFiles(in: cacheDir)
        #expect(oldFiles.count == 1)

        // 改变 mtime 模拟文件已被更新：旧 key 的 PNG 不再是当前代次。
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_900_000_000)],
            ofItemAtPath: url.path
        )

        let secondStore = RecentFilesStore(storageURL: storageURL, thumbnailCacheDirectory: cacheDir)
        await secondStore.waitForThumbnailCacheMaintenance()
        #expect(cacheFiles(in: cacheDir).isEmpty)

        await secondStore.loadThumbnailIfNeeded(for: record)
        #expect(secondStore.thumbnails[record.id] != nil)
        let newFiles = cacheFiles(in: cacheDir)
        #expect(newFiles.count == 1)
        #expect(newFiles.first != oldFiles.first)
    }

    @Test("清理失效记录时会删除其缩略图 PNG")
    func pruneMissingFilesReleasesThumbnailCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            thumbnailCacheDirectory: cacheDir
        )
        let url = dir.appendingPathComponent("gone.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "Slide")
        ])
        let record = try #require(await store.recordOpened(url: url))
        #expect(cacheFiles(in: cacheDir).count == 1)

        try FileManager.default.removeItem(at: url)
        store.pruneMissingFiles()

        #expect(store.records.isEmpty)
        #expect(store.thumbnails[record.id] == nil)
        #expect(cacheFiles(in: cacheDir).isEmpty)
    }

    @Test("分页缩略图缓存会淘汰超出上限的页面")
    func pageThumbnailCacheEvictsOldPages() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("long-deck.pptx")
        let slides = (1...26).map { index in
            (backgroundHex: index % 2 == 0 ? "FF0000" : "00FF00", title: "Slide \(index)")
        }
        try TestFixtures.writeMinimalPPTX(to: url, slides: slides)

        let cache = PageThumbnailCache()
        var tasks: [Task<Void, Never>?] = []
        for page in 1...26 {
            tasks.append(cache.loadPageThumbnail(from: url, pageNumber: page))
        }
        for task in tasks {
            await task?.value
        }

        #expect(cache.pageImages.count == PageThumbnailCache.maxRetainedPageImages)
        #expect(cache.pageImages.count < 26)
    }

    @Test("读取历史记录时会规范化并合并符号链接别名")
    func loadedRecordsCanonicalizeSymlinkAliases() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let realURL = dir.appendingPathComponent("manual.pdf")
        try Data("pdf".utf8).write(to: realURL)
        let aliasURL = dir.appendingPathComponent("alias.pdf")
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: realURL)
        let canonicalPath = DocumentRouter.canonicalFileURL(for: realURL).path

        let older = RecentFileRecord(
            path: aliasURL.path,
            displayName: "alias.pdf",
            format: .docx,
            pageCount: 1,
            sheetNames: [],
            fileSizeBytes: 3,
            lastOpenedAt: Date(timeIntervalSince1970: 100),
            isPinned: false,
            viewerMode: .pdfKit
        )
        let newer = RecentFileRecord(
            path: canonicalPath,
            displayName: "manual.pdf",
            format: .docx,
            pageCount: 2,
            sheetNames: [],
            fileSizeBytes: 3,
            lastOpenedAt: Date(timeIntervalSince1970: 200),
            isPinned: true,
            viewerMode: .pdfKit
        )
        let storageURL = dir.appendingPathComponent("recent.json")
        try JSONEncoder().encode([older, newer]).write(to: storageURL)

        let store = RecentFilesStore(storageURL: storageURL)

        #expect(store.records.count == 1)
        #expect(store.records.first?.id == canonicalPath)
        #expect(store.records.first?.isPinned == true)
        #expect(store.records.first?.lastOpenedAt == Date(timeIntervalSince1970: 200))
        #expect(store.records.first?.pageCount == 2)
    }

    @Test("内存缩略图数量超过记录上限两倍时会淘汰最旧记录")
    func inMemoryThumbnailsAreCapped() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            maxRecords: 2
        )
        var opened: [RecentFileRecord] = []
        for index in 0..<5 {
            let url = dir.appendingPathComponent("pinned-\(index).pptx")
            try TestFixtures.writeMinimalPPTX(to: url, slides: [
                (backgroundHex: "FF0000", title: "Slide")
            ])
            let record = try #require(await store.recordOpened(url: url))
            opened.append(record)
            store.togglePin(for: record.id)
        }

        let limit = 2 * 2
        #expect(store.records.count == 5)
        #expect(store.thumbnails.count <= limit)
        #expect(store.thumbnails.count == limit)
        #expect(Set(store.thumbnails.keys).isSubset(of: Set(store.records.map(\.id))))
    }

    @Test("删除记录会取消进行中的缩略图刷新，不再写回孤立的缓存 PNG")
    func removeCancelsInFlightThumbnailRefresh() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            thumbnailCacheDirectory: cacheDir
        )
        let url = dir.appendingPathComponent("charts.pptx")
        try TestFixtures.writeChartsAndDashedGeometryPPTX(to: url)
        let record = try #require(await store.recordOpened(url: url))
        #expect(cacheFiles(in: cacheDir).count == 1)

        let refresh = Task { await store.loadThumbnailIfNeeded(for: record, forceRefresh: true) }
        var observedPending = false
        for _ in 0..<50 where !observedPending {
            if store.pendingThumbnailTaskCount > 0 {
                observedPending = true
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(observedPending)
        store.remove(id: record.id)
        await refresh.value

        #expect(store.thumbnails[record.id] == nil)
        #expect(store.pendingThumbnailTaskCount == 0)
        #expect(cacheFiles(in: cacheDir).isEmpty)
    }

    @Test("缓存维护不会覆盖新索引，也不会删掉刚写入的当前 PNG")
    func cacheMaintenanceDoesNotClobberNewerState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            thumbnailCacheDirectory: cacheDir
        )
        await store.waitForThumbnailCacheMaintenance()

        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "Slide")
        ])
        let record = try #require(await store.recordOpened(url: url))
        let newURL = try #require(store.cacheURLByRecordID[record.id])
        let staleURL = cacheDir.appendingPathComponent("stale-old.png")
        try Data("stale".utf8).write(to: staleURL)

        // 模拟扫描开始时捕获的旧索引/旧孤儿列表，在应用前记录已刷新到新缓存。
        let outcome = RecentFilesStore.ThumbnailCacheMaintenanceOutcome(
            index: [record.id: staleURL],
            orphans: [staleURL, newURL]
        )
        store.applyThumbnailCacheMaintenance(outcome)

        #expect(store.cacheURLByRecordID[record.id] == newURL)
        #expect(FileManager.default.fileExists(atPath: newURL.path))
        #expect(!FileManager.default.fileExists(atPath: staleURL.path))
    }

    @Test("取消离屏页任务会移除待处理任务且不写入该页缩略图")
    func cancellingOffscreenPageLoad() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: (1...5).map { index in
            (backgroundHex: "FF0000", title: "Slide \(index)")
        })

        let cache = PageThumbnailCache()
        var tasks: [Int: Task<Void, Never>?] = [:]
        for page in 1...5 {
            tasks[page] = cache.loadPageThumbnail(from: url, pageNumber: page)
        }
        cache.cancelPageLoad(pageNumber: 4)
        #expect(cache.pendingPageLoadCount == 4)
        for page in 1...5 where page != 4 {
            await tasks[page]??.value
        }
        #expect(cache.pageImages[4] == nil)
        #expect(cache.pendingPageLoadCount == 0)
    }

    @Test("DOCX 按页收集图片 part，不把第二页的图片算进第一页")
    func docxImagePartsArePageScoped() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("two-page.docx")
        try TestFixtures.writeTwoPageImageDOCX(to: url)

        let document = try NativeCore.parseDocument(at: url.path)
        let plan = CGElementDrawer.layoutDocxBlocks(in: document)
        #expect(plan.pages.count == 2)

        let firstPageParts = OfficePageRenderer.docxImageParts(plan: plan, page: plan.pages[0])
        let secondPageParts = OfficePageRenderer.docxImageParts(plan: plan, page: plan.pages[1])
        #expect(firstPageParts.contains("word/media/first.png"))
        #expect(!firstPageParts.contains("word/media/second.png"))
        #expect(secondPageParts.contains("word/media/second.png"))
        #expect(!secondPageParts.contains("word/media/first.png"))
    }

    @Test("多图导出按共享总预算均摊，单张图不会突破总像素上限")
    func sharedImagePixelBudgetIsStrict() {
        #expect(
            OfficePageRenderer.perImagePixelBudget(
                partCount: 1,
                totalPixelBudget: 32_000_000,
                maxPixelPerImage: 2_000_000
            ) == 2_000_000
        )
        #expect(
            OfficePageRenderer.perImagePixelBudget(
                partCount: 100,
                totalPixelBudget: 32_000_000,
                maxPixelPerImage: 2_000_000
            ) == 320_000
        )
        let perImage = OfficePageRenderer.perImagePixelBudget(
            partCount: 10_000,
            totalPixelBudget: 32_000_000,
            maxPixelPerImage: 2_000_000
        )
        #expect(perImage == 3_200)
        #expect(perImage * 10_000 <= 32_000_000)
    }

    @Test("PNG 导出拒绝非有限或超过像素上限的 maxSize")
    func exportRejectsInvalidMaxSizes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [(backgroundHex: "FF0000", title: "One")])
        let document = try NativeCore.parseDocument(at: url.path)

        for maxSize in [
            CGSize(width: CGFloat.infinity, height: 100),
            CGSize(width: 0, height: 100),
            CGSize(width: 10_000, height: 10_000)
        ] {
            var rejected = false
            do {
                _ = try OfficePageRenderer.renderPageCGImage(
                    document: document,
                    filePath: url.path,
                    pageNumber: 1,
                    maxSize: maxSize
                )
            } catch {
                rejected = true
            }
            #expect(rejected)
        }
    }

    @Test("PNG 导出可以原子覆盖已有目标文件")
    func exportPNGReplacesExistingDestination() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [(backgroundHex: "FF0000", title: "One")])
        let destination = dir.appendingPathComponent("slide.png")
        try Data("stale-file".utf8).write(to: destination)

        try await OfficePageRenderer.exportPNGAsync(
            from: url,
            pageNumber: 1,
            maxSize: CGSize(width: 320, height: 320),
            to: destination
        )

        let data = try Data(contentsOf: destination)
        #expect(data.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))
        #expect(data.count > 100)
    }

    @Test("最近记录 JSON 单条损坏时保留其余记录并备份原文件")
    func corruptedRecentRecordKeepsValidEntries() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storageURL = dir.appendingPathComponent("recent.json")
        let valid = RecentFileRecord(
            path: dir.appendingPathComponent("valid.docx").path,
            displayName: "valid.docx",
            format: .docx,
            pageCount: 2,
            sheetNames: [],
            fileSizeBytes: 100,
            viewerMode: .jzOffice
        )
        let validData = try JSONEncoder().encode([valid])
        var array = try #require(
            JSONSerialization.jsonObject(with: validData) as? [[String: Any]]
        )
        array.append(["path": NSNull(), "displayName": "broken"])
        try JSONSerialization.data(withJSONObject: array).write(to: storageURL)

        let store = RecentFilesStore(storageURL: storageURL)

        #expect(store.records.map(\.id) == [valid.id])
        #expect(store.recoveryNotice != nil)
        #expect(store.consumeRecoveryNotice() != nil)
        #expect(store.consumeRecoveryNotice() == nil)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("recent.json.corrupt-") }
        #expect(backups.count == 1)
    }

    @Test("同一秒内连续两次损坏恢复会生成不同的备份文件")
    func multipleCorruptBackupsDoNotOverwriteEachOther() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storageURL = dir.appendingPathComponent("recent.json")

        for _ in 0..<2 {
            try Data("not-json".utf8).write(to: storageURL)
            _ = RecentFilesStore(storageURL: storageURL)
        }

        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("recent.json.corrupt-") }
        #expect(backups.count == 2)
        #expect(Set(backups).count == 2)
    }

    @Test("最近记录文件完全无法解析时备份原文件而不是静默覆盖")
    func unreadableRecentFileIsBackedUp() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storageURL = dir.appendingPathComponent("recent.json")
        try Data("not-json".utf8).write(to: storageURL)

        let store = RecentFilesStore(storageURL: storageURL)
        #expect(store.records.isEmpty)

        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("recent.json.corrupt-") }
        #expect(backups.count == 1)
        #expect(
            try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8)
                == "not-json"
        )
    }

    @Test("置顶记录不占用普通记录名额，新打开文档仍保留")
    func pinnedRecordsDoNotCrowdOutNewDocument() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RecentFilesStore(
            storageURL: dir.appendingPathComponent("recent.json"),
            maxRecords: 2
        )
        var urls: [URL] = []
        for index in 0..<5 {
            let url = dir.appendingPathComponent("deck-\(index).pptx")
            try TestFixtures.writeMinimalPPTX(to: url, slides: [
                (backgroundHex: "FF0000", title: "Slide")
            ])
            urls.append(url)
        }

        let first = try #require(await store.recordOpened(url: urls[0]))
        let second = try #require(await store.recordOpened(url: urls[1]))
        store.togglePin(for: first.id)
        store.togglePin(for: second.id)
        let third = try #require(await store.recordOpened(url: urls[2]))

        // 两条置顶占满后，新打开的第三条仍应保留，而不是被 maxRecords=2 截断。
        #expect(store.records.contains(where: { $0.id == third.id }))
        #expect(store.records.count == 3)
        #expect(store.thumbnails[third.id] != nil)

        // 普通记录仍受 maxRecords 约束：再打开两条后最旧的普通记录被淘汰并清理缩略图。
        let fourth = try #require(await store.recordOpened(url: urls[3]))
        let fifth = try #require(await store.recordOpened(url: urls[4]))
        #expect(store.records.contains(where: { $0.id == fifth.id }))
        #expect(store.records.contains(where: { $0.id == fourth.id }))
        #expect(!store.records.contains(where: { $0.id == third.id }))
        #expect(store.records.count == 4)
        #expect(store.thumbnails[third.id] == nil)
    }
}
