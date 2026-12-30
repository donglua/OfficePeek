import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import OfficePeek

/// PDF 审查修复相关测试：搜索防抖、异步查找、取消与结果截断。
@Suite("PDF 搜索异步化")
@MainActor
struct PDFReviewFixTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-pdf-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSearchPDF(to url: URL, pages: [String]) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw OfficePeekTestError("无法创建 PDF 上下文")
        }
        for text in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 14),
                    .foregroundColor: NSColor.black
                ]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 36, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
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

    private func writeEncryptedPDF(
        to url: URL,
        userPassword: String,
        pages: [String]
    ) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let auxiliary: [CFString: Any] = [
            kCGPDFContextUserPassword: userPassword,
            kCGPDFContextOwnerPassword: "officepeek-owner"
        ]
        guard let context = CGContext(url as CFURL, mediaBox: &box, auxiliary as CFDictionary) else {
            throw OfficePeekTestError("无法创建加密 PDF 上下文")
        }
        for text in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]
            )
            context.textPosition = CGPoint(x: 36, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    @Test("输入防抖后异步完成查找并聚焦首个命中")
    func debouncedAsyncSearchFindsMatches() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("search.pdf")
        try writeSearchPDF(to: url, pages: ["alpha payment beta payment", "payment terms here"])

        let controller = PDFReaderController(searchDebounce: .milliseconds(20), maxSearchResults: 100)
        await controller.load(url: url)
        controller.performSearch("payment")

        #expect(controller.isSearching)
        let finished = await waitUntil { controller.hasCompletedSearch }
        #expect(finished)
        #expect(controller.isSearching == false)
        #expect(controller.searchResults.count == 3)
        #expect(controller.currentSearchIndex == 0)
        #expect(controller.isSearchTruncated == false)
        #expect(controller.searchResults.allSatisfy {
            $0.string?.localizedCaseInsensitiveContains("payment") == true
        })
    }

    @Test("连续输入时只应用最后一次查询结果")
    func rapidQueriesOnlyApplyLatest() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("search.pdf")
        try writeSearchPDF(to: url, pages: ["alpha payment beta payment", "payment terms here"])

        let controller = PDFReaderController(searchDebounce: .milliseconds(20), maxSearchResults: 100)
        await controller.load(url: url)
        controller.performSearch("payment")
        controller.performSearch("terms")

        let finished = await waitUntil { controller.hasCompletedSearch }
        #expect(finished)
        #expect(controller.searchResults.count == 1)
        #expect(controller.searchResults.first?.string?.localizedCaseInsensitiveContains("terms") == true)
    }

    @Test("命中数量超过上限时截断并结束搜索")
    func searchTruncatesAtResultLimit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("search.pdf")
        try writeSearchPDF(to: url, pages: ["payment payment payment", "payment payment"])

        let controller = PDFReaderController(searchDebounce: .milliseconds(20), maxSearchResults: 2)
        await controller.load(url: url)
        controller.performSearch("payment")

        let finished = await waitUntil { controller.hasCompletedSearch }
        #expect(finished)
        #expect(controller.searchResults.count == 2)
        #expect(controller.isSearchTruncated)
        #expect(controller.isSearching == false)
    }

    @Test("搜索尚未完成时关闭查找栏会取消任务并清空状态")
    func dismissDuringSearchCancelsEverything() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("search.pdf")
        try writeSearchPDF(to: url, pages: ["payment payment payment"])

        let controller = PDFReaderController(searchDebounce: .milliseconds(15), maxSearchResults: 100)
        await controller.load(url: url)
        controller.presentSearch()
        controller.performSearch("payment")
        controller.dismissSearch()

        try await Task.sleep(for: .milliseconds(120))
        #expect(controller.isSearching == false)
        #expect(controller.searchResults.isEmpty)
        #expect(controller.hasCompletedSearch == false)
        #expect(controller.searchQuery.isEmpty)
    }

    @Test("清空查询会立即清理上一轮搜索结果")
    func emptyQueryClearsResults() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("search.pdf")
        try writeSearchPDF(to: url, pages: ["payment payment"])

        let controller = PDFReaderController(searchDebounce: .milliseconds(15), maxSearchResults: 100)
        await controller.load(url: url)
        controller.performSearch("payment")
        _ = await waitUntil { controller.hasCompletedSearch }
        #expect(!controller.searchResults.isEmpty)

        controller.performSearch("   ")
        #expect(controller.searchResults.isEmpty)
        #expect(controller.isSearching == false)
        #expect(controller.hasCompletedSearch == false)
    }

    @Test("PDF 异步加载完成后发布页数并退出加载状态")
    func asyncLoadPublishesDocumentState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("load.pdf")
        try writeSearchPDF(to: url, pages: ["alpha", "beta", "gamma"])

        let controller = PDFReaderController()
        let loadTask = Task { await controller.load(url: url) }
        let sawLoadingState = await waitUntil { controller.isLoading || controller.document != nil }
        #expect(sawLoadingState)
        let completed = await waitUntil { controller.document != nil && !controller.isLoading }
        #expect(completed)
        await loadTask.value

        #expect(controller.fileURL == url.standardizedFileURL)
        #expect(controller.pageCount == 3)
        #expect(controller.currentPage == 1)
        #expect(controller.loadErrorMessage == nil)
        #expect(controller.isLocked == false)
    }

    @Test("连续切换 PDF 时旧的异步加载结果不会覆盖新文档")
    func staleLoadDoesNotOverwriteNewerDocument() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let firstURL = dir.appendingPathComponent("first.pdf")
        let secondURL = dir.appendingPathComponent("second.pdf")
        try writeSearchPDF(to: firstURL, pages: ["only one page"])
        try writeSearchPDF(to: secondURL, pages: ["one", "two", "three", "four", "five"])

        let controller = PDFReaderController()
        let firstLoad = Task { await controller.load(url: firstURL) }
        let firstStarted = await waitUntil { controller.fileURL == firstURL.standardizedFileURL }
        #expect(firstStarted)

        let secondLoad = Task { await controller.load(url: secondURL) }
        await secondLoad.value
        await firstLoad.value

        #expect(controller.fileURL == secondURL.standardizedFileURL)
        #expect(controller.pageCount == 5)
        #expect(controller.isLoading == false)
        #expect(controller.document != nil)
    }

    @Test("加密 PDF 在异步解锁后发布页数，错误密码给出提示")
    func asyncUnlockPublishesState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("locked.pdf")
        try writeEncryptedPDF(to: url, userPassword: "secret", pages: ["payment secret"])

        let controller = PDFReaderController()
        await controller.load(url: url)
        #expect(controller.isLocked)
        #expect(controller.pageCount == 0)
        #expect(controller.document != nil)

        let wrongResult = await controller.unlock(password: "wrong")
        #expect(wrongResult == false)
        #expect(controller.isLocked)
        #expect(controller.unlockErrorMessage != nil)

        let rightResult = await controller.unlock(password: "secret")
        #expect(rightResult)
        #expect(controller.isLocked == false)
        #expect(controller.pageCount == 1)
        #expect(controller.unlockErrorMessage == nil)
    }

    @Test("外部取消正在进行的 load 会结束 loading 状态且不发布文档")
    func cancelledLoadClearsLoadingState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cancelled.pdf")
        try writeSearchPDF(to: url, pages: ["alpha"])

        let controller = PDFReaderController()
        let task = Task { await controller.load(url: url) }
        task.cancel()
        await task.value

        #expect(controller.isLoading == false)
        #expect(controller.document == nil)
    }
}

private struct OfficePeekTestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
