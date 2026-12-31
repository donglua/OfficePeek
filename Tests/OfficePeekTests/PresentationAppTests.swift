import Testing
import Foundation
import AppKit
@testable import OfficePeek
@testable import OfficePeekKit

@MainActor
final class FakePresentationCursor: PresentationCursorControlling {
    var hideCount = 0
    var unhideCount = 0
    var hideUntilMovesCount = 0

    func hide() { hideCount += 1 }
    func unhide() { unhideCount += 1 }
    func hideUntilMouseMoves() { hideUntilMovesCount += 1 }
}

/// 手动推进的休眠时钟：测试不再依赖 wall-clock sleep 的时长。
/// `withTaskCancellationHandler` 保证任务取消时已挂起的 continuation 会被 resume，不泄漏。
final class ManualSleep: @unchecked Sendable {
    private final class Waiter {
        var continuation: CheckedContinuation<Void, Error>?
        var isCancelled = false
    }

    private let lock = NSLock()
    private var waiters: [Waiter] = []

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    func sleep(_ duration: Duration) async throws {
        let waiter = Waiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if waiter.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiter.continuation = continuation
                    waiters.append(waiter)
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            waiter.isCancelled = true
            let continuation: CheckedContinuation<Void, Error>?
            if let index = waiters.firstIndex(where: { $0 === waiter }) {
                waiters.remove(at: index)
                continuation = waiter.continuation
                waiter.continuation = nil
            } else {
                continuation = nil
            }
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }
    }

    func resumeAll() {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        var continuations: [CheckedContinuation<Void, Error>] = []
        for waiter in pending {
            if let continuation = waiter.continuation {
                continuations.append(continuation)
                waiter.continuation = nil
            }
        }
        lock.unlock()
        for continuation in continuations {
            continuation.resume()
        }
    }

    /// 非 Task 上下文的测试兜底：确保 finish 后所有取消路径的 continuation 都已结算。
    func drainAfterCancellation() async {
        for _ in 0..<20 where pendingCount > 0 {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

@Suite("PresentationViewModel HUD、光标与激光笔")
struct PresentationViewModelTests {

    @MainActor
    private func makeViewModel(
        cursor: FakePresentationCursor,
        delay: Duration = .seconds(60),
        sleep: PresentationSleep? = nil
    ) -> PresentationViewModel {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("vm-\(UUID().uuidString).pptx")
        let renderer = PresentationSlideRenderer(fileURL: missing, targetPixelSize: CGSize(width: 100, height: 100))
        return PresentationViewModel(
            renderer: renderer,
            slideCount: 5,
            startSlide: 2,
            cursor: cursor,
            hudAutoHideDelay: delay,
            sleep: sleep ?? { try await Task.sleep(for: $0) }
        )
    }

    @MainActor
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

    @Test("翻页更新会话、驱动渲染器焦点并显示 HUD")
    @MainActor
    func navigationDrivesRendererAndHUD() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()
        #expect(vm.renderer.focusSlide == 2)
        #expect(vm.isHUDVisible)

        vm.handle(.next)
        #expect(vm.session.currentSlide == 3)
        #expect(vm.renderer.focusSlide == 3)
        vm.finish()
    }

    @Test("Esc 触发 onExit 并回传当前页")
    @MainActor
    func cancelRequestsExit() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        var exitedAt: Int?
        vm.onExit = { exitedAt = $0 }
        vm.start()
        vm.handle(.cancel)
        #expect(exitedAt == 2)
        vm.finish()
    }

    @Test("激光笔隐藏/恢复光标成对调用，finish 兜底恢复且幂等")
    @MainActor
    func laserCursorPairing() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()

        vm.handle(.toggleLaser)
        #expect(cursor.hideCount == 1)
        #expect(vm.isCursorHiddenByLaser)
        vm.pointerMoved(to: CGPoint(x: 10, y: 20))
        #expect(vm.laserPoint == CGPoint(x: 10, y: 20))

        vm.handle(.toggleLaser)
        #expect(cursor.unhideCount == 1)
        #expect(vm.laserPoint == nil)

        vm.handle(.toggleLaser)
        #expect(cursor.hideCount == 2)
        vm.finish()
        #expect(cursor.unhideCount == 2)
        vm.finish()
        #expect(cursor.unhideCount == 2)
    }

    @Test("黑屏隐藏 HUD 且鼠标移动不再唤出")
    @MainActor
    func blankHidesHUD() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()
        vm.handle(.toggleBlack)
        #expect(!vm.isHUDVisible)
        vm.pointerMoved(to: CGPoint(x: 1, y: 1))
        #expect(!vm.isHUDVisible)
        vm.finish()
    }

    @Test("HUD 超时自动隐藏并让系统光标在静止时隐藏")
    @MainActor
    func hudAutoHides() async throws {
        let cursor = FakePresentationCursor()
        let sleeper = ManualSleep()
        let vm = makeViewModel(cursor: cursor, delay: .seconds(60), sleep: sleeper.sleep)
        vm.start()
        #expect(vm.isHUDVisible)
        #expect(await waitUntil { sleeper.pendingCount == 1 })

        sleeper.resumeAll()
        #expect(await waitUntil { !vm.isHUDVisible })
        #expect(cursor.hideUntilMovesCount == 1)
        vm.finish()
    }

    @Test("非黑白屏时切换激光笔重新显示并刷新 HUD 计时")
    @MainActor
    func toggleLaserRevealsHUD() async throws {
        let cursor = FakePresentationCursor()
        let sleeper = ManualSleep()
        let vm = makeViewModel(cursor: cursor, delay: .seconds(60), sleep: sleeper.sleep)
        vm.start()
        #expect(await waitUntil { sleeper.pendingCount == 1 })

        sleeper.resumeAll()
        #expect(await waitUntil { !vm.isHUDVisible })

        vm.handle(.toggleLaser)
        #expect(vm.isHUDVisible)
        #expect(await waitUntil { sleeper.pendingCount == 1 })
        vm.finish()
        await sleeper.drainAfterCancellation()
        #expect(sleeper.pendingCount == 0)
    }

    @Test("用 B/W 或导航键取消黑屏后会重新显示 HUD")
    @MainActor
    func unblankRevealsHUD() {
        let cursor = FakePresentationCursor()
        let vm = makeViewModel(cursor: cursor)
        vm.start()
        #expect(vm.isHUDVisible)

        vm.handle(.toggleBlack)
        #expect(!vm.isHUDVisible)
        vm.handle(.toggleBlack)
        #expect(vm.isHUDVisible)

        vm.handle(.toggleBlack)
        #expect(!vm.isHUDVisible)
        vm.handle(.next)
        #expect(vm.isHUDVisible)
        vm.finish()
    }
}

@MainActor
final class FakePresenter: PresentationPresenting {
    var dismissCount = 0
    func dismiss() { dismissCount += 1 }
}

@Suite("AppState 演示启动与结束")
struct AppStatePresentationTests {

    @MainActor
    private final class FactoryRecorder {
        var requests: [PresentationLaunchRequest] = []
        var exitHandlers: [@MainActor (Int) -> Void] = []
        var presenters: [FakePresenter] = []
    }

    @MainActor
    private func makeAppState(recorder: FactoryRecorder, dir: URL) -> AppState {
        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.presenterFactory = { request, onExit in
            let presenter = FakePresenter()
            recorder.requests.append(request)
            recorder.exitHandlers.append(onExit)
            recorder.presenters.append(presenter)
            return presenter
        }
        return appState
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-appstate-present-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("非 PPTX 文档不能启动演示")
    @MainActor
    func rejectsNonPptx() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let docxURL = dir.appendingPathComponent("doc.docx")
        try TestFixtures.writeMinimalFloatingDOCX(to: docxURL)

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: docxURL)
        appState.startPresentation(.beginning)

        #expect(!appState.isPresenting)
        #expect(!appState.canStartPresentation)
        #expect(recorder.requests.isEmpty)
    }

    @Test("PPTX 启动演示、忽略重复启动、Esc 回调结束并 dismiss 不重复")
    @MainActor
    func startsAndEndsPresentation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pptxURL = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: pptxURL, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2"),
            (backgroundHex: "0000FF", title: "3")
        ])

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: pptxURL)
        appState.presentSearch()
        #expect(appState.resolvePresentationSlideCount() == 3)

        appState.startPresentation(.currentSlide)
        #expect(appState.isPresenting)
        #expect(!appState.previewController.isSearchPresented)
        #expect(recorder.requests.count == 1)
        let request = try #require(recorder.requests.first)
        #expect(request.slideCount == 3)
        #expect(request.startSlide == 1)
        #expect(request.fileURL == pptxURL.standardizedFileURL)

        appState.startPresentation(.beginning)
        #expect(recorder.requests.count == 1)

        let onExit = try #require(recorder.exitHandlers.first)
        onExit(2)
        #expect(!appState.isPresenting)
        let presenter = try #require(recorder.presenters.first)
        #expect(presenter.dismissCount == 1)

        appState.endPresentation(lastSlide: 3)
        #expect(presenter.dismissCount == 1)
    }

    @Test("关闭或切换文档时自动结束演示")
    @MainActor
    func closingDocumentEndsPresentation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pptxURL = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: pptxURL, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2")
        ])

        let recorder = FactoryRecorder()
        let appState = makeAppState(recorder: recorder, dir: dir)
        appState.openDocument(at: pptxURL)
        appState.startPresentation(.beginning)
        #expect(appState.isPresenting)

        appState.closeDocument()
        #expect(!appState.isPresenting)
        let firstPresenter = try #require(recorder.presenters.first)
        #expect(firstPresenter.dismissCount == 1)

        appState.openDocument(at: pptxURL)
        appState.startPresentation(.beginning)
        #expect(appState.isPresenting)
        appState.openDocument(at: pptxURL)
        #expect(!appState.isPresenting)
        let secondPresenter = try #require(recorder.presenters.last)
        #expect(secondPresenter.dismissCount == 1)
    }
}
