import Foundation
import AppKit
import JZOffice

/// 按页缩略图异步缓存（用于 PPTX 侧边栏幻灯片缩略图栏）
@MainActor
public final class PageThumbnailCache: ObservableObject {
    /// 侧栏浏览过的分页缩略图上限；超出后按完成顺序淘汰最旧的页面，避免长演示全量常驻。
    public static let maxRetainedPageImages = 24

    @Published public private(set) var pageImages: [Int: NSImage] = [:]
    private var currentFilePath: String = ""
    private var documentTask: Task<OfficeDocument, Error>?
    private var pageTasks: [Int: (id: UUID, task: Task<Void, Never>)] = [:]
    private var pageOrder: [Int] = []
    private let renderGate = ThumbnailRenderGate(limit: 2)

    public init() {}

    public func reset(for url: URL) {
        let stdPath = DocumentRouter.canonicalFileURL(for: url).path
        if currentFilePath != stdPath {
            clear(forPath: stdPath)
        }
    }

    public func clear() {
        clear(forPath: "")
    }

    private func clear(forPath newPath: String) {
        documentTask?.cancel()
        documentTask = nil
        for entry in pageTasks.values {
            entry.task.cancel()
        }
        pageTasks.removeAll()
        pageImages.removeAll()
        pageOrder.removeAll()
        currentFilePath = newPath
    }

    @discardableResult
    public func loadPageThumbnail(
        from url: URL,
        pageNumber: Int,
        maxSize: CGSize = CGSize(width: 220, height: 140)
    ) -> Task<Void, Never>? {
        let stdURL = DocumentRouter.canonicalFileURL(for: url)
        reset(for: stdURL)
        if pageImages[pageNumber] != nil { return nil }
        if let existing = pageTasks[pageNumber] { return existing.task }

        let expectedPath = stdURL.path
        let parseTask = sharedDocumentTask(for: expectedPath)
        let taskID = UUID()
        let task = Task { [weak self] in
            defer {
                if let self,
                   self.currentFilePath == expectedPath,
                   self.pageTasks[pageNumber]?.id == taskID {
                    self.pageTasks.removeValue(forKey: pageNumber)
                }
            }
            let doc: OfficeDocument
            do {
                doc = try await parseTask.value
            } catch {
                if self?.documentTask == parseTask {
                    self?.documentTask = nil
                }
                return
            }
            guard let self, !Task.isCancelled else { return }
            let cgImage: CGImage? = try? await self.renderGate.withPermit {
                guard !Task.isCancelled else { return nil }
                return try await Self.renderThumbnail(
                    document: doc,
                    filePath: expectedPath,
                    pageNumber: pageNumber,
                    maxSize: maxSize
                )
            }
            guard !Task.isCancelled,
                  self.currentFilePath == expectedPath,
                  let cgImage else {
                return
            }
            self.pageImages[pageNumber] = NSImage(
                cgImage: cgImage,
                size: NSSize(width: cgImage.width, height: cgImage.height)
            )
            self.recordPageImageAccess(pageNumber)
        }
        pageTasks[pageNumber] = (id: taskID, task: task)
        return task
    }

    /// 侧栏行消失时取消尚未完成的渲染；已渲染的缩略图仍保留在缓存中供回滚复用。
    public func cancelPageLoad(pageNumber: Int) {
        guard let entry = pageTasks.removeValue(forKey: pageNumber) else { return }
        entry.task.cancel()
    }

    /// 测试用：当前登记在案的页任务数量。
    var pendingPageLoadCount: Int { pageTasks.count }

    private func recordPageImageAccess(_ pageNumber: Int) {
        pageOrder.removeAll { $0 == pageNumber }
        pageOrder.append(pageNumber)
        while pageOrder.count > Self.maxRetainedPageImages {
            let evicted = pageOrder.removeFirst()
            pageImages.removeValue(forKey: evicted)
        }
    }

    /// nonisolated async 方法会在全局执行器上执行同步的离屏渲染，并继承当前任务取消。
    private nonisolated static func renderThumbnail(
        document: OfficeDocument,
        filePath: String,
        pageNumber: Int,
        maxSize: CGSize
    ) async throws -> CGImage {
        try OfficePageRenderer.renderPageCGImage(
            document: document,
            filePath: filePath,
            pageNumber: pageNumber,
            maxSize: maxSize
        )
    }

    private func sharedDocumentTask(for path: String) -> Task<OfficeDocument, Error> {
        if let existing = documentTask {
            return existing
        }
        let task = Task.detached(priority: .userInitiated) {
            try NativeCore.parseDocument(at: path)
        }
        documentTask = task
        return task
    }
}
