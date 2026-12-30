import Foundation
import JZOffice
import Testing
@testable import OfficePeek
@testable import OfficePeekKit

/// AppState 层审查修复相关测试：完整解析失败时的 QuickLook 降级。
@Suite("AppState 加载失败与降级")
@MainActor
struct AppReviewFixTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-app-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    @Test("完整解析失败会切换到 QuickLook 并记录 parseFailed 原因")
    func fullParseFailureFallsBackToQuickLook() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("document.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: url)

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: url)
        // 等 metadata 登记完成，模拟“metadata 成功、完整解析失败”的时序。
        _ = await waitUntil { !store.records.isEmpty }
        #expect(appState.activeRoute?.mode == .jzOffice)

        appState.handleOfficeLoadFailure(OfficePeekTestFailure("corrupt body"), for: url)

        #expect(appState.activeFileURL == url.standardizedFileURL)
        #expect(appState.activeRoute?.mode == .quickLook)
        guard case .parseFailed(let message) = appState.activeRoute?.fallbackReason else {
            Issue.record("fallbackReason 应为 parseFailed")
            return
        }
        #expect(message.contains("corrupt body"))
        #expect(appState.canSearchActiveDocument == false)
        #expect(appState.activePageCount == 0)
        #expect(store.records.first?.effectiveViewerMode == .quickLook)
        #expect(appState.toastMessage?.contains("corrupt body") == true)
    }

    @Test("切换文档后迟到的失败回调不会影响当前文档")
    func staleFailureCallbackIsIgnored() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let firstURL = dir.appendingPathComponent("first.docx")
        let secondURL = dir.appendingPathComponent("second.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: firstURL)
        try TestFixtures.writeMinimalFloatingDOCX(to: secondURL)

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: firstURL)
        appState.openDocument(at: secondURL)

        appState.handleOfficeLoadFailure(OfficePeekTestFailure("late"), for: firstURL)

        #expect(appState.activeFileURL == secondURL.standardizedFileURL)
        #expect(appState.activeRoute?.mode == .jzOffice)
    }

    @Test("关闭文档会替换 previewController，旧控制器与搜索状态一起释放")
    func closeDocumentReplacesPreviewController() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("document.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: url)

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: url)
        _ = await waitUntil { !store.records.isEmpty }

        var old: OfficePreviewController? = appState.previewController
        weak var weakOld = old
        old?.presentSearch()
        #expect(old?.isSearchPresented == true)

        appState.closeDocument()

        #expect(appState.previewController !== old)
        #expect(appState.previewController.isSearchPresented == false)
        #expect(appState.activeFileURL == nil)
        old = nil
        #expect(weakOld == nil)
    }

    @Test("切换文档会替换 previewController，旧文档的搜索与加载状态不会带入新文档")
    func openDocumentReplacesPreviewController() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let firstURL = dir.appendingPathComponent("first.docx")
        let secondURL = dir.appendingPathComponent("second.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: firstURL)
        try TestFixtures.writeMinimalFloatingDOCX(to: secondURL)

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: firstURL)
        let firstController = appState.previewController
        firstController.presentSearch()
        #expect(firstController.isSearchPresented)

        appState.openDocument(at: secondURL)

        #expect(appState.previewController !== firstController)
        #expect(appState.previewController.isSearchPresented == false)
        #expect(appState.previewController.metadata == nil)
    }

    @Test("同一路径再次打开会递增文档序号并清空分页缩略图缓存")
    func reopeningSamePathRefreshesDocumentState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "One"),
            (backgroundHex: "00FF00", title: "Two")
        ])

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: url)
        let firstController = appState.previewController
        let firstGeneration = appState.documentGeneration

        let thumbnailTask = appState.pageThumbnailCache.loadPageThumbnail(from: url, pageNumber: 1)
        await thumbnailTask?.value
        #expect(appState.pageThumbnailCache.pageImages[1] != nil)

        appState.openDocument(at: url)

        #expect(appState.documentGeneration == firstGeneration + 1)
        #expect(appState.previewController !== firstController)
        #expect(appState.pageThumbnailCache.pageImages.isEmpty)
    }

    @Test("页码跳转输入会校验范围并给出提示，不再静默钳制")
    func pageJumpInputValidation() {
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "2", pageCount: 5) == 2)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: " 3 ", pageCount: 5) == 3)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "5", pageCount: 5) == 5)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "99", pageCount: 5) == nil)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "0", pageCount: 5) == nil)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "-1", pageCount: 5) == nil)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "abc", pageCount: 5) == nil)
        #expect(DocumentReaderView.resolvedPageJumpTarget(input: "2", pageCount: 0) == nil)

        #expect(DocumentReaderView.pageJumpValidationMessage(input: "99", pageCount: 5) != nil)
        #expect(DocumentReaderView.pageJumpValidationMessage(input: "0", pageCount: 5) != nil)
        #expect(DocumentReaderView.pageJumpValidationMessage(input: "2", pageCount: 5) == nil)
        #expect(DocumentReaderView.pageJumpValidationMessage(input: "  ", pageCount: 5) == nil)
    }

    @Test("索引预热失败后不会把路径记为已预热")
    func prewarmFailureDoesNotMarkPathPrewarmed() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("broken.docx")
        try Data("not-an-office-package".utf8).write(to: url)
        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)

        appState.openDocument(at: url)
        appState.presentSearch()
        await appState.searchPrewarmTask?.value

        #expect(appState.prewarmedSearchPath == nil)
    }

    @Test("toggleSearch 在打开与关闭当前查找栏之间切换")
    func toggleSearchTogglesSearchBar() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("document.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: url)
        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: url)

        #expect(!appState.isActiveSearchPresented)
        appState.toggleSearch()
        #expect(appState.isActiveSearchPresented)
        appState.toggleSearch()
        #expect(!appState.isActiveSearchPresented)
    }

    @Test("CLI 启动参数只接受存在的受支持文档文件")
    func commandLineDocumentURLValidation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let docx = dir.appendingPathComponent("document.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: docx)
        let legacy = dir.appendingPathComponent("legacy.doc")
        try Data("doc".utf8).write(to: legacy)
        let unsupported = dir.appendingPathComponent("notes.txt")
        try Data("txt".utf8).write(to: unsupported)

        #expect(
            DocumentLaunchPolicy.documentURL(fromCommandLineArgument: docx.path)
                == DocumentRouter.canonicalFileURL(for: docx)
        )
        #expect(
            DocumentLaunchPolicy.documentURL(fromCommandLineArgument: docx.absoluteString)
                == DocumentRouter.canonicalFileURL(for: docx)
        )
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: legacy.path) != nil)
        // 不支持的扩展名仍允许进入 QuickLook 降级，与拖放入口保持一致。
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: unsupported.path) != nil)
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: dir.path) == nil)
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: "-NSDocumentRevisionsDebugMode") == nil)
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: "YES") == nil)
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: dir.appendingPathComponent("missing.docx").path) == nil)

        let noExtension = dir.appendingPathComponent("just-a-file")
        try Data("x".utf8).write(to: noExtension)
        #expect(DocumentLaunchPolicy.documentURL(fromCommandLineArgument: noExtension.path) == nil)
        #expect(DocumentLaunchPolicy.isOpenableDocument(unsupported) == true)
        #expect(DocumentLaunchPolicy.isOpenableDocument(dir) == false)

        // 多选打开只保留最后一个可打开的文档，避免 N-1 次立刻被替换的异步加载。
        #expect(DocumentLaunchPolicy.documentURLToOpen(from: []) == nil)
        #expect(
            DocumentLaunchPolicy.documentURLToOpen(from: [docx, dir, unsupported])
                == DocumentRouter.canonicalFileURL(for: unsupported)
        )
        #expect(
            DocumentLaunchPolicy.documentURLToOpen(from: [docx, dir])
                == DocumentRouter.canonicalFileURL(for: docx)
        )
    }
}

private struct OfficePeekTestFailure: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
