import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers
import JZOffice
import OfficePeekKit

/// OfficePeek 全局应用状态控制器
@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var activeFileURL: URL?
    @Published public private(set) var activeRoute: DocumentRoute?
    @Published public var isSidebarVisible: Bool = true
    @Published public var showWarningsSheet: Bool = false
    @Published public var toastMessage: String?
    @Published public private(set) var isPresenting: Bool = false
    @Published public private(set) var canStartPresentation: Bool = false
    /// 每次打开文档递增；视图以它为 id，确保同一路径再次打开也会重建并重新加载预览。
    @Published public private(set) var documentGeneration: UInt = 0

    public let recentStore: RecentFilesStore
    @Published public private(set) var previewController = OfficePreviewController()
    public let pdfController = PDFReaderController()
    public let pageThumbnailCache = PageThumbnailCache()

    internal private(set) var searchPrewarmTask: Task<Void, Never>?
    internal private(set) var prewarmedSearchPath: String?
    private var prewarmingSearchPath: String?
    internal var presenterFactory: PresentationPresenterFactory = { request, onExit in
        PresentationWindowController.present(request, onExit: onExit)
    }
    private var activePresenter: (any PresentationPresenting)?
    private var cancellables: Set<AnyCancellable> = []
    private var previewControllerCancellable: AnyCancellable?

    public init(recentStore: RecentFilesStore? = nil) {
        self.recentStore = recentStore ?? RecentFilesStore()
        bindPreviewController()
        pdfController.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
    }

    /// 转发 OfficePreviewController 的变更，并刷新依赖 metadata 的演示可用状态。
    private func bindPreviewController() {
        previewControllerCancellable = previewController.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshPresentationAvailability()
                    self?.objectWillChange.send()
                }
            }
    }

    /// 关闭文档或切换文档时丢弃整个 controller，确保解析模型与图片缓存随文档释放。
    private func replacePreviewController() {
        previewController = OfficePreviewController()
        bindPreviewController()
    }

    public var activeViewerMode: DocumentViewerMode? {
        activeRoute?.mode
    }

    public var canSearchActiveDocument: Bool {
        guard let mode = activeViewerMode, !isPresenting else { return false }
        switch mode {
        case .jzOffice:
            return true
        case .pdfKit:
            return pdfController.document != nil && !pdfController.isLocked && pdfController.loadErrorMessage == nil
        case .quickLook:
            return false
        }
    }

    public var isActiveSearchPresented: Bool {
        switch activeViewerMode {
        case .jzOffice:
            return previewController.isSearchPresented
        case .pdfKit:
            return pdfController.isSearchPresented
        case .quickLook, nil:
            return false
        }
    }

    public var activeCurrentPage: Int {
        switch activeViewerMode {
        case .jzOffice:
            return previewController.currentPage
        case .pdfKit:
            return pdfController.currentPage
        case .quickLook, nil:
            return 1
        }
    }

    public var activePageCount: Int {
        switch activeViewerMode {
        case .jzOffice:
            return previewController.pageCount
        case .pdfKit:
            return pdfController.pageCount
        case .quickLook, nil:
            return 0
        }
    }

    public var activeZoom: Double {
        switch activeViewerMode {
        case .jzOffice:
            return previewController.zoom
        case .pdfKit:
            return pdfController.zoom
        case .quickLook, nil:
            return 1.0
        }
    }

    public var canZoomActiveDocument: Bool {
        guard let mode = activeViewerMode, !isPresenting else { return false }
        switch mode {
        case .jzOffice:
            return true
        case .pdfKit:
            return pdfController.document != nil && !pdfController.isLocked && pdfController.loadErrorMessage == nil
        case .quickLook:
            return false
        }
    }

    public var canExportOfficeDocument: Bool {
        activeViewerMode == .jzOffice && activeFileURL != nil && !isPresenting
    }

    public func openDocument(at url: URL) {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        guard FileManager.default.fileExists(atPath: stdURL.path) else {
            showToast("文件不存在：\(stdURL.lastPathComponent)")
            return
        }
        documentGeneration &+= 1
        let route = DocumentRouter.route(for: stdURL)
        endPresentation()
        cancelSearchPrewarm()
        previewController.dismissSearch()
        previewController.clearSelection()
        pdfController.reset()
        showWarningsSheet = false
        // 每次打开都用全新的 controller：正在进行的旧文档加载只会写入被丢弃的旧 controller，
        // 不会覆盖新文档的 metadata / document / 搜索状态（依赖侧 loadDocument 无取消守卫时的兜底）。
        replacePreviewController()

        activeRoute = route
        activeFileURL = stdURL

        switch route.mode {
        case .jzOffice:
            pageThumbnailCache.clear()
            refreshPresentationAvailability()
            let generation = documentGeneration
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                let recorded = await self.recentStore.recordOpened(url: stdURL)
                if recorded == nil {
                    await MainActor.run {
                        guard self.activeFileURL == stdURL,
                              self.documentGeneration == generation,
                              self.activeRoute?.mode == .jzOffice else {
                            return
                        }
                        self.fallbackToQuickLook(
                            for: stdURL,
                            message: "无法解析该 Office 文档，已降级为系统预览。"
                        )
                    }
                }
            }
        case .pdfKit:
            pageThumbnailCache.clear()
            refreshPresentationAvailability()
            let generation = documentGeneration
            Task { [weak self] in
                guard let self else { return }
                await self.pdfController.load(url: stdURL)
                guard self.documentGeneration == generation,
                      self.activeFileURL == stdURL,
                      self.activeRoute?.mode == .pdfKit else { return }
                self.refreshPresentationAvailability()
                self.recentStore.recordOpenedNonOffice(
                    url: stdURL,
                    viewerMode: .pdfKit,
                    pageCount: self.pdfController.pageCount
                )
            }
        case .quickLook:
            pageThumbnailCache.clear()
            refreshPresentationAvailability()
            recentStore.recordOpenedNonOffice(
                url: stdURL,
                viewerMode: .quickLook,
                pageCount: 0
            )
        }
    }

    /// OfficePreviewView 完整解析失败时调用：与 metadata 读取失败一样切换到 QuickLook 降级。
    public func handleOfficeLoadFailure(_ error: Error, for url: URL) {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        guard activeFileURL.map(DocumentRouter.canonicalFileURL(for:)) == stdURL,
              activeRoute?.mode == .jzOffice else { return }
        fallbackToQuickLook(
            for: stdURL,
            message: "无法解析该 Office 文档，已降级为系统预览。\(error.localizedDescription)"
        )
    }

    /// JZOfficeKit 解析失败时切换为 QuickLook 系统预览降级模式
    public func fallbackToQuickLook(for url: URL, message: String) {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        guard activeFileURL.map(DocumentRouter.canonicalFileURL(for:)) == stdURL,
              activeRoute?.mode == .jzOffice else { return }
        cancelSearchPrewarm()
        pageThumbnailCache.clear()
        previewController.dismissSearch()
        previewController.clearSelection()
        replacePreviewController()
        activeRoute = DocumentRouter.fallbackRoute(for: stdURL, errorMessage: message)
        refreshPresentationAvailability()
        recentStore.recordOpenedNonOffice(url: stdURL, viewerMode: .quickLook, pageCount: 0)
        showToast(message)
    }

    public func closeDocument() {
        endPresentation()
        cancelSearchPrewarm()
        previewController.dismissSearch()
        previewController.clearSelection()
        pdfController.reset()
        pageThumbnailCache.clear()
        activeFileURL = nil
        activeRoute = nil
        showWarningsSheet = false
        replacePreviewController()
        refreshPresentationAvailability()
    }

    /// 菜单里的 ⌘F：已打开查找栏时关闭，否则打开（与工具栏按钮的 toggle 语义一致）。
    public func toggleSearch() {
        if isActiveSearchPresented {
            dismissSearch()
        } else {
            presentSearch()
        }
    }

    /// 打开全文检索栏（JZOfficeKit 按需预热索引；PDFKit 打开内嵌搜索栏；QuickLook 忽略）
    public func presentSearch() {
        guard canSearchActiveDocument else { return }
        switch activeViewerMode {
        case .pdfKit:
            pdfController.presentSearch()
        case .jzOffice:
            previewController.presentSearch()
            guard let path = activeFileURL.map({ DocumentRouter.canonicalFileURL(for: $0).path }),
                  prewarmedSearchPath != path,
                  prewarmingSearchPath != path else {
                return
            }
            searchPrewarmTask?.cancel()
            prewarmingSearchPath = path
            searchPrewarmTask = Task { @MainActor [weak self] in
                do {
                    try await NativeCore.prewarmSearchIndexAsync(at: path)
                } catch {
                    // 预热失败（文档损坏、临时 I/O 错误）不能把路径记为已预热，否则不会重试。
                    guard let self else { return }
                    if self.prewarmingSearchPath == path {
                        self.prewarmingSearchPath = nil
                    }
                    return
                }
                guard let self else { return }
                if self.prewarmingSearchPath == path {
                    self.prewarmingSearchPath = nil
                }
                guard !Task.isCancelled,
                      self.activeFileURL.map({ DocumentRouter.canonicalFileURL(for: $0).path }) == path else {
                    return
                }
                self.prewarmedSearchPath = path
            }
        case .quickLook, nil:
            break
        }
    }

    public func dismissSearch() {
        switch activeViewerMode {
        case .jzOffice:
            previewController.dismissSearch()
        case .pdfKit:
            pdfController.dismissSearch()
        case .quickLook, nil:
            break
        }
    }

    public func findNext() {
        switch activeViewerMode {
        case .jzOffice:
            previewController.findNext()
        case .pdfKit:
            pdfController.findNext()
        case .quickLook, nil:
            break
        }
    }

    public func findPrevious() {
        switch activeViewerMode {
        case .jzOffice:
            previewController.findPrevious()
        case .pdfKit:
            pdfController.findPrevious()
        case .quickLook, nil:
            break
        }
    }

    public func jumpToPage(_ page: Int) {
        switch activeViewerMode {
        case .jzOffice:
            previewController.jumpToPage(page)
        case .pdfKit:
            pdfController.jumpToPage(page)
        case .quickLook, nil:
            break
        }
    }

    public func setZoom(_ zoom: Double) {
        switch activeViewerMode {
        case .jzOffice:
            previewController.setZoom(zoom)
        case .pdfKit:
            pdfController.setZoom(zoom)
        case .quickLook, nil:
            break
        }
    }

    public func resetZoom() {
        switch activeViewerMode {
        case .jzOffice:
            previewController.resetZoom()
        case .pdfKit:
            pdfController.resetZoom()
        case .quickLook, nil:
            break
        }
    }

    public func openWithDefaultApp(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private func cancelSearchPrewarm() {
        searchPrewarmTask?.cancel()
        searchPrewarmTask = nil
        prewarmingSearchPath = nil
        prewarmedSearchPath = nil
    }

    // MARK: - 演示模式

    /// 从当前页或首页开始全屏演示（仅 PPTX）
    public func startPresentation(_ start: PresentationStart, on screen: NSScreen? = nil) {
        guard !isPresenting,
              let url = activeFileURL,
              let slideCount = resolvePresentationSlideCount() else {
            return
        }
        previewController.dismissSearch()
        let request = PresentationLaunchRequest(
            fileURL: DocumentRouter.canonicalFileURL(for: url),
            slideCount: slideCount,
            startSlide: start.startSlide(currentPage: previewController.currentPage, slideCount: slideCount),
            screen: screen ?? NSScreen.main,
            placeholders: pageThumbnailCache.pageImages
        )
        isPresenting = true
        refreshPresentationAvailability()
        activePresenter = presenterFactory(request) { [weak self] lastSlide in
            self?.endPresentation(lastSlide: lastSlide)
        }
    }

    /// 结束演示；`lastSlide` 非空时把阅读视图同步到该页
    public func endPresentation(lastSlide: Int? = nil) {
        guard isPresenting else { return }
        let presenter = activePresenter
        activePresenter = nil
        isPresenting = false
        presenter?.dismiss()
        if let lastSlide {
            previewController.jumpToPage(lastSlide)
        }
        refreshPresentationAvailability()
    }

    /// 解析当前文档可演示的幻灯片数：优先使用预览控制器已加载的元数据，未加载时轻量读取
    internal func resolvePresentationSlideCount() -> Int? {
        guard let url = activeFileURL else { return nil }
        if let meta = previewController.metadata {
            return meta.format == .pptx && meta.pageCount > 0 ? meta.pageCount : nil
        }
        guard url.pathExtension.lowercased() == "pptx",
              let meta = try? OfficeMetadata.read(from: url),
              meta.format == .pptx,
              meta.pageCount > 0 else {
            return nil
        }
        return meta.pageCount
    }

    private func refreshPresentationAvailability() {
        let meta = previewController.metadata
        let available = !isPresenting
            && activeRoute?.mode == .jzOffice
            && activeFileURL?.pathExtension.lowercased() == "pptx"
            && meta?.format == .pptx
            && (meta?.pageCount ?? 0) > 0
        if available != canStartPresentation {
            canStartPresentation = available
        }
    }

    public func pickFileWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要预览的文档"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = DocumentRouter.allowedContentTypes
        if panel.runModal() == .OK, let url = panel.url {
            openDocument(at: url)
        }
    }

    public func exportPDF(for sourceURL: URL? = nil) {
        guard let targetURL = sourceURL ?? activeFileURL else { return }
        guard DocumentRouter.route(for: targetURL).mode == .jzOffice else {
            showToast("当前文档格式不支持导出为矢量 PDF。")
            return
        }
        let savePanel = NSSavePanel()
        savePanel.title = "导出为矢量 PDF"
        savePanel.allowedContentTypes = [.pdf]
        savePanel.nameFieldStringValue = targetURL.deletingPathExtension().lastPathComponent + ".pdf"
        guard savePanel.runModal() == .OK, let outURL = savePanel.url else { return }

        Task {
            do {
                try await OfficeExporter.exportPDFAsync(from: targetURL, to: outURL)
                showToast("已导出 PDF：\(outURL.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                showToast("导出 PDF 失败：\(error.localizedDescription)")
            }
        }
    }

    public func exportCurrentPagePNG() {
        guard let targetURL = activeFileURL else { return }
        guard activeRoute?.mode == .jzOffice else {
            showToast("当前文档格式不支持导出当前页为 PNG。")
            return
        }
        let page = max(1, previewController.currentPage)
        let savePanel = NSSavePanel()
        savePanel.title = "导出当前页为高清 PNG"
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = "\(targetURL.deletingPathExtension().lastPathComponent)-p\(page).png"
        guard savePanel.runModal() == .OK, let outURL = savePanel.url else { return }

        Task {
            do {
                try await OfficePageRenderer.exportPNGAsync(
                    from: targetURL,
                    pageNumber: page,
                    maxSize: CGSize(width: 2400, height: 2400),
                    to: outURL
                )
                showToast("已导出 PNG：\(outURL.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                showToast("导出 PNG 失败：\(error.localizedDescription)")
            }
        }
    }

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func showToast(_ text: String) {
        toastMessage = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.toastMessage == text {
                self.toastMessage = nil
            }
        }
    }
}
