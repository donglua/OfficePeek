import SwiftUI
import AppKit
import PDFKit
import OfficePeekKit

/// PDFKit 阅读器状态控制器（页码、缩放、加密解锁与文档内高亮搜索）
@MainActor
public final class PDFReaderController: ObservableObject {
    @Published public private(set) var document: PDFDocument?
    @Published public private(set) var fileURL: URL?
    @Published public private(set) var currentPage: Int = 1
    @Published public private(set) var pageCount: Int = 0
    @Published public private(set) var zoom: Double = 1.0
    @Published public private(set) var isLocked: Bool = false
    @Published public private(set) var unlockErrorMessage: String?
    @Published public private(set) var loadErrorMessage: String?
    @Published public private(set) var isLoading: Bool = false

    @Published public var isSearchPresented: Bool = false
    @Published public var searchQuery: String = ""
    @Published public private(set) var searchResults: [PDFSelection] = []
    @Published public private(set) var currentSearchIndex: Int = 0
    @Published public private(set) var hasCompletedSearch: Bool = false
    @Published public private(set) var isSearching: Bool = false
    @Published public private(set) var isSearchTruncated: Bool = false

    private weak var pdfView: PDFView?
    private var isUpdatingScaleInternally = false
    private var loadGeneration: UInt = 0
    private let searchDebounce: Duration
    private let maxSearchResults: Int
    private var searchDebounceTask: Task<Void, Never>?
    private var searchGeneration: UInt = 0
    private var activeFindDocument: PDFDocument?
    private var activeFindMatches: [PDFSelection] = []
    private var activeFindObservers: [NSObjectProtocol] = []

    public init(
        searchDebounce: Duration = .milliseconds(220),
        maxSearchResults: Int = 2000
    ) {
        self.searchDebounce = searchDebounce
        self.maxSearchResults = max(1, maxSearchResults)
    }

    deinit {
        searchDebounceTask?.cancel()
        activeFindDocument?.cancelFindString()
        for observer in activeFindObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Pure helpers (unit-testable)

    public static func clampedPage(_ page: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 1 }
        return max(1, min(pageCount, page))
    }

    public static func clampedZoom(_ zoom: Double) -> Double {
        // auto-fit 可能远小于 0.25（A0/海报页）或大于 5（极小页面）；过窄的 clamp
        // 会把自动适配的显示值改错，并让第一次缩小反而放大页面。
        max(0.05, min(20.0, zoom))
    }

    public static func nextSearchIndex(current: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        let normalized = ((current % count) + count) % count
        return forward ? (normalized + 1) % count : (normalized - 1 + count) % count
    }

    // MARK: - Lifecycle

    public func attach(_ view: PDFView) {
        self.pdfView = view
        if view.document !== document {
            view.document = document
        }
        syncZoomFromView()
        syncPageFromView()
    }

    /// 异步加载 PDF：`PDFDocument(url:)` 可能在数百页 PDF 或网络卷上阻塞数秒，不能在主 actor 同步执行。
    public func load(url: URL) async {
        reset()
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        fileURL = stdURL
        let generation = loadGeneration
        isLoading = true

        let loaded = await Task.detached(priority: .userInitiated) {
            PDFDocument(url: stdURL)
        }.value
        guard generation == loadGeneration, fileURL == stdURL else {
            return
        }
        isLoading = false
        guard !Task.isCancelled else { return }

        guard let doc = loaded else {
            loadErrorMessage = "无法读取 PDF 文件，文件可能已损坏或格式不受支持。"
            return
        }

        document = doc
        if doc.isLocked {
            isLocked = true
            pageCount = 0
            currentPage = 1
        } else {
            isLocked = false
            pageCount = max(0, doc.pageCount)
            currentPage = 1
        }

        if let pdfView {
            pdfView.document = doc
            pdfView.autoScales = true
            syncZoomFromView()
            syncPageFromView()
        }
    }

    public func reset() {
        loadGeneration &+= 1
        isLoading = false
        dismissSearch()
        document = nil
        fileURL = nil
        currentPage = 1
        pageCount = 0
        zoom = 1.0
        isLocked = false
        unlockErrorMessage = nil
        loadErrorMessage = nil
        pdfView?.document = nil
        pdfView?.highlightedSelections = nil
    }

    // MARK: - Password Unlock

    @discardableResult
    public func unlock(password: String) async -> Bool {
        guard let currentDocument = document, isLocked, let url = fileURL else { return false }
        let generation = loadGeneration
        // PDFDocument 已由主 actor / PDFView 持有，不在后台直接解锁同一个实例；
        // 后台重新打开并解锁一份独立文档，成功后再交回主 actor 替换。
        let unlockedDocument: PDFDocument? = await Task.detached(priority: .userInitiated) {
            guard let candidate = PDFDocument(url: url), candidate.isLocked else { return nil }
            return candidate.unlock(withPassword: password) ? candidate : nil
        }.value
        guard generation == loadGeneration, document === currentDocument else { return false }
        guard let doc = unlockedDocument else {
            unlockErrorMessage = "密码不正确，请重新输入。"
            return false
        }
        document = doc
        isLocked = false
        unlockErrorMessage = nil
        pageCount = max(0, doc.pageCount)
        currentPage = 1
        if let pdfView {
            pdfView.document = doc
            pdfView.autoScales = true
            if let firstPage = doc.page(at: 0) {
                pdfView.go(to: firstPage)
            }
            syncZoomFromView()
            syncPageFromView()
        }
        return true
    }

    // MARK: - Navigation & Zoom

    public func jumpToPage(_ page: Int) {
        guard let doc = document, !isLocked, doc.pageCount > 0 else { return }
        let target = Self.clampedPage(page, pageCount: doc.pageCount)
        currentPage = target
        if let pdfPage = doc.page(at: target - 1) {
            pdfView?.go(to: pdfPage)
        }
    }

    public func setZoom(_ newZoom: Double) {
        let clamped = Self.clampedZoom(newZoom)
        zoom = clamped
        guard let pdfView else { return }
        isUpdatingScaleInternally = true
        pdfView.autoScales = false
        pdfView.scaleFactor = CGFloat(clamped)
        isUpdatingScaleInternally = false
    }

    public func resetZoom() {
        setZoom(1.0)
    }

    public func fitWidth() {
        guard let pdfView else { return }
        isUpdatingScaleInternally = true
        pdfView.autoScales = true
        isUpdatingScaleInternally = false
        syncZoomFromView()
    }

    func syncPageFromView() {
        guard let pdfView,
              let doc = pdfView.document,
              !isLocked,
              let page = pdfView.currentPage else {
            return
        }
        let idx = doc.index(for: page)
        if idx != NSNotFound {
            let oneBased = idx + 1
            if currentPage != oneBased {
                currentPage = oneBased
            }
        }
    }

    func syncZoomFromView() {
        guard !isUpdatingScaleInternally, let pdfView else { return }
        let scale = Double(pdfView.scaleFactor)
        if scale.isFinite && scale > 0 && abs(scale - zoom) > 0.005 {
            zoom = Self.clampedZoom(scale)
        }
    }

    // MARK: - In-Document Search

    public func presentSearch() {
        guard document != nil, !isLocked, loadErrorMessage == nil else { return }
        isSearchPresented = true
    }

    public func dismissSearch() {
        searchGeneration &+= 1
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        cancelActiveFind()
        isSearchPresented = false
        searchQuery = ""
        clearSearchResults()
    }

    public func performSearch(_ query: String) {
        searchQuery = query
        searchGeneration &+= 1
        let generation = searchGeneration
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        cancelActiveFind()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let doc = document, !isLocked, loadErrorMessage == nil else {
            clearSearchResults()
            return
        }

        // 先清掉上一轮结果并进入搜索中状态；真正扫描在防抖结束后用 PDFKit 的异步查找，
        // 避免每个按键都在主线程同步 findString（长 PDF 的单次扫描可达数百毫秒）。
        clearSearchResults()
        isSearching = true
        searchDebounceTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: self.searchDebounce)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.beginAsyncFind(on: doc, query: trimmed, generation: generation)
        }
    }

    private func clearSearchResults() {
        isSearching = false
        isSearchTruncated = false
        searchResults = []
        currentSearchIndex = 0
        hasCompletedSearch = false
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
    }

    private func beginAsyncFind(on doc: PDFDocument, query: String, generation: UInt) {
        guard generation == searchGeneration, !isLocked, doc === document else { return }
        removeFindObservers()
        activeFindDocument = doc
        activeFindMatches = []
        isSearchTruncated = false

        let center = NotificationCenter.default
        let matchObserver = center.addObserver(
            forName: .PDFDocumentDidFindMatch,
            object: doc,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleFindMatch(notification, generation: generation)
            }
        }
        let endObserver = center.addObserver(
            forName: .PDFDocumentDidEndFind,
            object: doc,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishAsyncFind(generation: generation)
            }
        }
        activeFindObservers = [matchObserver, endObserver]
        doc.beginFindString(query, withOptions: [.caseInsensitive])
    }

    private func handleFindMatch(_ notification: Notification, generation: UInt) {
        guard generation == searchGeneration, isSearching else { return }
        guard let selection = notification.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection else {
            return
        }
        guard activeFindMatches.count < maxSearchResults else { return }
        activeFindMatches.append(selection)
        if activeFindMatches.count >= maxSearchResults {
            isSearchTruncated = true
            activeFindDocument?.cancelFindString()
            finishAsyncFind(generation: generation)
        }
    }

    private func finishAsyncFind(generation: UInt) {
        guard generation == searchGeneration, isSearching else { return }
        removeFindObservers()
        activeFindDocument = nil
        let matches = activeFindMatches
        activeFindMatches = []
        isSearching = false
        searchResults = matches
        currentSearchIndex = 0
        hasCompletedSearch = true
        pdfView?.highlightedSelections = matches.isEmpty ? nil : matches
        if let first = matches.first {
            focusSelection(first)
        } else {
            pdfView?.clearSelection()
        }
    }

    private func cancelActiveFind() {
        activeFindDocument?.cancelFindString()
        activeFindDocument = nil
        activeFindMatches = []
        removeFindObservers()
    }

    private func removeFindObservers() {
        let center = NotificationCenter.default
        for observer in activeFindObservers {
            center.removeObserver(observer)
        }
        activeFindObservers = []
    }

    public func findNext() {
        guard !searchResults.isEmpty else { return }
        currentSearchIndex = Self.nextSearchIndex(
            current: currentSearchIndex,
            count: searchResults.count,
            forward: true
        )
        focusSelection(searchResults[currentSearchIndex])
    }

    public func findPrevious() {
        guard !searchResults.isEmpty else { return }
        currentSearchIndex = Self.nextSearchIndex(
            current: currentSearchIndex,
            count: searchResults.count,
            forward: false
        )
        focusSelection(searchResults[currentSearchIndex])
    }

    private func focusSelection(_ selection: PDFSelection) {
        pdfView?.setCurrentSelection(selection, animate: true)
        pdfView?.go(to: selection)
        syncPageFromView()
    }
}

/// PDFKit `PDFView` 的 SwiftUI 封装（连续滚动、文本选择/复制、缩放与页码同步）
struct PDFKitViewRepresentable: NSViewRepresentable {
    @ObservedObject var controller: PDFReaderController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor.underPageBackgroundColor

        context.coordinator.observe(view)
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== controller.document {
            nsView.document = controller.document
            nsView.autoScales = true
            controller.syncZoomFromView()
            controller.syncPageFromView()
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
        nsView.highlightedSelections = nil
        nsView.document = nil
    }

    final class Coordinator: NSObject {
        private let controller: PDFReaderController
        private var observers: [NSObjectProtocol] = []

        init(controller: PDFReaderController) {
            self.controller = controller
        }

        func observe(_ pdfView: PDFView) {
            stopObserving()
            let nc = NotificationCenter.default
            let pageObs = nc.addObserver(
                forName: Notification.Name.PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.controller.syncPageFromView()
                }
            }
            let scaleObs = nc.addObserver(
                forName: Notification.Name.PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.controller.syncZoomFromView()
                }
            }
            observers = [pageObs, scaleObs]
        }

        func stopObserving() {
            let nc = NotificationCenter.default
            for obs in observers {
                nc.removeObserver(obs)
            }
            observers.removeAll()
        }

        deinit {
            stopObserving()
        }
    }
}

/// PDF 内嵌搜索栏
struct PDFSearchBarView: View {
    @ObservedObject var controller: PDFReaderController
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)

            TextField("在 PDF 中查找…", text: Binding(
                get: { controller.searchQuery },
                set: { controller.performSearch($0) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .focused($isFieldFocused)
            .onSubmit {
                controller.findNext()
            }

            if controller.isSearching {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("搜索中…")
                        .font(ThemeTypography.bodySecondary)
                        .foregroundColor(.secondary)
                }
            } else if controller.hasCompletedSearch {
                if controller.searchResults.isEmpty {
                    Text("无匹配结果")
                        .font(ThemeTypography.bodySecondary)
                        .foregroundColor(.orange)
                } else {
                    Text(controller.isSearchTruncated
                         ? "\(controller.currentSearchIndex + 1) / \(controller.searchResults.count)（仅前 \(controller.searchResults.count) 条）"
                         : "\(controller.currentSearchIndex + 1) / \(controller.searchResults.count)")
                        .font(ThemeTypography.monospacedValue)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 2) {
                Button {
                    controller.findPrevious()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(controller.searchResults.isEmpty)
                .help("上一个匹配 (⌘⇧G)")
                .accessibilityLabel("上一个匹配")

                Button {
                    controller.findNext()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(controller.searchResults.isEmpty)
                .help("下一个匹配 (⌘G)")
                .accessibilityLabel("下一个匹配")
            }

            Button {
                controller.dismissSearch()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭查找栏 (Esc)")
            .accessibilityLabel("关闭查找栏")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ThemeColor.hairlineSeparator)
                .frame(height: 1)
        }
        .onAppear {
            isFieldFocused = true
        }
        .onExitCommand {
            controller.dismissSearch()
        }
    }
}

/// 加密 PDF 密码解锁提示卡片
struct PDFPasswordPromptView: View {
    let fileURL: URL
    @ObservedObject var controller: PDFReaderController
    let onOpenWithDefaultApp: () -> Void

    private typealias ViewState = SwiftUI.State
    @ViewState private var password: String = ""
    @ViewState private var isUnlocking = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: ThemeRadius.large, style: .continuous)
                    .fill(ThemeColor.pdfTint)
                    .frame(width: 56, height: 56)
                Image(systemName: "lock.doc.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(ThemeColor.pdfPrimary)
            }

            VStack(spacing: 4) {
                Text("此 PDF 已加密")
                    .font(.system(size: 16, weight: .semibold))
                Text(fileURL.lastPathComponent)
                    .font(ThemeTypography.bodySecondary)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            SecureField("输入打开密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .onSubmit {
                    submitPassword()
                }

            if let error = controller.unlockErrorMessage {
                Text(error)
                    .font(ThemeTypography.bodySecondary)
                    .foregroundColor(.red)
            }

            HStack(spacing: 10) {
                Button("用默认应用打开") {
                    onOpenWithDefaultApp()
                }
                .buttonStyle(.bordered)

                Button("解锁") {
                    submitPassword()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || isUnlocking)
            }
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: ThemeRadius.extraLarge, style: .continuous)
                .fill(ThemeColor.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeRadius.extraLarge, style: .continuous)
                .strokeBorder(ThemeColor.subtleBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submitPassword() {
        guard !password.isEmpty, !isUnlocking else { return }
        let candidate = password
        isUnlocking = true
        Task { @MainActor in
            let unlocked = await controller.unlock(password: candidate)
            isUnlocking = false
            if unlocked {
                password = ""
            }
        }
    }
}
