import Testing
import Foundation
import JZOffice
@testable import OfficePeek
@testable import OfficePeekKit

@Suite("文档路由与多模式状态测试")
struct DocumentRoutingTests {

    @Test("DocumentRouter 正确分流 JZOffice / PDFKit / QuickLook")
    func routingMatrix() {
        let base = URL(fileURLWithPath: "/tmp")

        for ext in ["docx", "xlsx", "pptx", "csv", "tsv", "DOCX", "XLSX", "PPTX"] {
            let route = DocumentRouter.route(for: base.appendingPathComponent("sample.\(ext)"))
            #expect(route.mode == .jzOffice)
            #expect(route.fallbackReason == nil)
        }

        for ext in ["pdf", "PDF", "Pdf"] {
            let route = DocumentRouter.route(for: base.appendingPathComponent("report.\(ext)"))
            #expect(route.mode == .pdfKit)
            #expect(route.fallbackReason == nil)
        }

        for ext in ["doc", "xls", "ppt", "DOC", "XLS", "PPT"] {
            let route = DocumentRouter.route(for: base.appendingPathComponent("legacy.\(ext)"))
            #expect(route.mode == .quickLook)
            #expect(route.fallbackReason == .legacyFormat(ext: ext.lowercased()))
        }

        let unsupported = DocumentRouter.route(for: base.appendingPathComponent("note.rtf"))
        #expect(unsupported.mode == .quickLook)
        #expect(unsupported.fallbackReason == .unsupportedFormat(ext: "rtf"))

        let failed = DocumentRouter.fallbackRoute(
            for: base.appendingPathComponent("broken.docx"),
            errorMessage: "corrupt archive"
        )
        #expect(failed.mode == .quickLook)
        #expect(failed.fallbackReason == .parseFailed(message: "corrupt archive"))
    }

    @Test("DocumentRouter 徽章文案与 allowedContentTypes 覆盖 PDF 和旧版 Office 扩展名")
    func badgeLabelsAndAllowedTypes() {
        let base = URL(fileURLWithPath: "/tmp")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.pdf")) == "PDF")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.doc")) == "DOC")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.xls")) == "XLS")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.ppt")) == "PPT")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.csv")) == "CSV")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.tsv")) == "TSV")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.docx")) == "DOCX")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a")) == "QL")
        #expect(DocumentRouter.badgeLabel(for: base.appendingPathComponent("a.txt")) == "TXT")

        #expect(!DocumentRouter.allowedContentTypes.isEmpty)
    }

    @Test("RecentFilesStore 兼容旧版 JSON 并正确统计 PDF 与旧版系统预览记录")
    @MainActor
    func recentFilesBackwardCompatibilityAndCounts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-routing-recent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("recent.json")
        let legacyJSON = """
        [
          {
            "path": "\(tempDir.appendingPathComponent("old.docx").path)",
            "displayName": "old.docx",
            "format": "DOCX",
            "pageCount": 2,
            "sheetNames": [],
            "fileSizeBytes": 1234,
            "lastOpenedAt": 0,
            "isPinned": false
          }
        ]
        """
        try legacyJSON.write(to: storageURL, atomically: true, encoding: .utf8)

        let store = RecentFilesStore(storageURL: storageURL)
        #expect(store.records.count == 1)
        #expect(store.records.first?.effectiveViewerMode == .jzOffice)
        #expect(store.docxCount == 1)
        #expect(store.pdfCount == 0)
        #expect(store.legacyCount == 0)

        let pdfURL = tempDir.appendingPathComponent("manual.pdf")
        let docURL = tempDir.appendingPathComponent("legacy.doc")
        try "pdf".write(to: pdfURL, atomically: true, encoding: .utf8)
        try "doc".write(to: docURL, atomically: true, encoding: .utf8)

        let pdfRecord = store.recordOpenedNonOffice(url: pdfURL, viewerMode: .pdfKit, pageCount: 5)
        let docRecord = store.recordOpenedNonOffice(url: docURL, viewerMode: .quickLook, pageCount: 0)

        #expect(pdfRecord.effectiveViewerMode == .pdfKit)
        #expect(pdfRecord.pageSummary == "5 页 PDF")
        #expect(docRecord.effectiveViewerMode == .quickLook)
        #expect(docRecord.pageSummary == "系统预览")
        #expect(store.docxCount == 1)
        #expect(store.pdfCount == 1)
        #expect(store.legacyCount == 1)
    }

    @Test("欢迎页格式筛选不混入 PDF 与系统预览记录")
    @MainActor
    func welcomeFormatFilterExcludesNonOfficeRecords() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-filter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("recent.json")
        let store = RecentFilesStore(storageURL: storageURL)

        let pdfURL = tempDir.appendingPathComponent("manual.pdf")
        let docURL = tempDir.appendingPathComponent("legacy.doc")
        let pptURL = tempDir.appendingPathComponent("legacy.ppt")
        try "pdf".write(to: pdfURL, atomically: true, encoding: .utf8)
        try "doc".write(to: docURL, atomically: true, encoding: .utf8)
        try "ppt".write(to: pptURL, atomically: true, encoding: .utf8)

        store.recordOpenedNonOffice(url: pdfURL, viewerMode: .pdfKit, pageCount: 5)
        store.recordOpenedNonOffice(url: docURL, viewerMode: .quickLook, pageCount: 0)
        store.recordOpenedNonOffice(url: pptURL, viewerMode: .quickLook, pageCount: 0)
        let officeRecord = RecentFileRecord(
            path: tempDir.appendingPathComponent("real.docx").path,
            displayName: "real.docx",
            format: .docx,
            pageCount: 2,
            sheetNames: [],
            fileSizeBytes: 100,
            viewerMode: .jzOffice
        )
        store.register(record: officeRecord)

        // PDF 与 .doc 登记时的兜底 format 都是 .docx，但 DOCX 筛选只能命中真实 DOCX，
        // 且筛选结果要与 docxCount 的计数口径一致。
        store.selectedFormatFilter = .docx
        #expect(store.filteredRecords.map(\.id) == [officeRecord.id])
        #expect(store.docxCount == 1)

        // .ppt 登记时的兜底 format 是 .pptx，PPTX 筛选同样不能命中系统预览记录。
        store.selectedFormatFilter = .pptx
        #expect(store.filteredRecords.isEmpty)
        #expect(store.pptxCount == 0)

        store.selectedFormatFilter = nil
        #expect(store.filteredRecords.count == 4)
    }

    @Test("PDFReaderController 页码、缩放与搜索索引边界逻辑")
    @MainActor
    func pdfControllerPureHelpers() {
        #expect(PDFReaderController.clampedPage(0, pageCount: 10) == 1)
        #expect(PDFReaderController.clampedPage(12, pageCount: 10) == 10)
        #expect(PDFReaderController.clampedPage(4, pageCount: 10) == 4)
        #expect(PDFReaderController.clampedPage(3, pageCount: 0) == 1)

        #expect(PDFReaderController.clampedZoom(0.01) == 0.05)
        #expect(PDFReaderController.clampedZoom(50.0) == 20.0)
        #expect(PDFReaderController.clampedZoom(0.19) == 0.19)
        #expect(PDFReaderController.clampedZoom(1.5) == 1.5)

        #expect(PDFReaderController.nextSearchIndex(current: 0, count: 0, forward: true) == 0)
        #expect(PDFReaderController.nextSearchIndex(current: 2, count: 3, forward: true) == 0)
        #expect(PDFReaderController.nextSearchIndex(current: 0, count: 3, forward: false) == 2)
        #expect(PDFReaderController.nextSearchIndex(current: 1, count: 3, forward: false) == 0)
    }

    @Test("规范 URL 会解析符号链接，同一文件的别名只产生一条最近记录")
    @MainActor
    func canonicalURLResolvesSymlinkAliases() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let realURL = dir.appendingPathComponent("manual.pdf")
        try Data("pdf".utf8).write(to: realURL)
        let linkURL = dir.appendingPathComponent("alias.pdf")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: realURL)

        #expect(DocumentRouter.canonicalFileURL(for: linkURL) == DocumentRouter.canonicalFileURL(for: realURL))
        #expect(
            DocumentRouter.canonicalFileURL(for: dir.appendingPathComponent("sub/../manual.pdf"))
                == DocumentRouter.canonicalFileURL(for: realURL)
        )

        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        store.recordOpenedNonOffice(url: realURL, viewerMode: .pdfKit, pageCount: 1)
        store.recordOpenedNonOffice(url: linkURL, viewerMode: .pdfKit, pageCount: 1)
        #expect(store.records.count == 1)
    }
}
