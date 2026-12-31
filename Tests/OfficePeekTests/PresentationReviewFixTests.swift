import AppKit
import Foundation
import Testing
@testable import JZOffice
@testable import OfficePeek
@testable import OfficePeekKit

/// 演示模式审查修复相关测试：启动页 / 退出回写、按键事件路由（重复键、目标窗口、修饰键）。
@Suite("演示模式审查修复")
@MainActor
struct PresentationReviewFixTests {

    private final class RecordingPresenter: PresentationPresenting {
        var dismissCount = 0
        func dismiss() { dismissCount += 1 }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("officepeek-presentation-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("从当前页启动演示，退出后回写最后停留页；从头播放总是第 1 页")
    func startFromCurrentSlideAndSyncLastSlide() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("deck.pptx")
        try TestFixtures.writeMinimalPPTX(to: url, slides: [
            (backgroundHex: "FF0000", title: "1"),
            (backgroundHex: "00FF00", title: "2"),
            (backgroundHex: "0000FF", title: "3")
        ])
        let store = RecentFilesStore(storageURL: dir.appendingPathComponent("recent.json"))
        let appState = AppState(recentStore: store)
        appState.openDocument(at: url)

        // 用内省 setter 模拟预览视图已加载 3 页并停留在第 2 页。
        appState.previewController.pageCount = 3
        appState.previewController.jumpToPage(2)
        #expect(appState.previewController.currentPage == 2)

        var requests: [PresentationLaunchRequest] = []
        var exitHandlers: [@MainActor (Int) -> Void] = []
        var presenters: [RecordingPresenter] = []
        appState.presenterFactory = { request, onExit in
            let presenter = RecordingPresenter()
            requests.append(request)
            exitHandlers.append(onExit)
            presenters.append(presenter)
            return presenter
        }

        appState.startPresentation(.currentSlide)
        #expect(requests.last?.startSlide == 2)
        #expect(requests.last?.slideCount == 3)
        #expect(appState.isPresenting)

        // 播放期间阅读页停在第 1 页，退出回传 2 应同步到当前页（F8）。
        appState.previewController.jumpToPage(1)
        #expect(appState.previewController.currentPage == 1)
        exitHandlers.last?(2)
        #expect(!appState.isPresenting)
        #expect(appState.previewController.currentPage == 2)
        #expect(presenters.last?.dismissCount == 1)

        appState.startPresentation(.beginning)
        #expect(requests.last?.startSlide == 1)
        #expect(requests.last?.slideCount == 3)
    }

    @Test("fullscreen reader 启动演示时不登记也不恢复 presentationOptions")
    func fullscreenPresentationOptionsAreNotTouched() {
        let fullscreen: NSApplication.PresentationOptions = [.fullScreen, .hideDock, .hideMenuBar]
        let fullscreenTransition = PresentationWindowController.presentationOptionsTransition(
            current: fullscreen
        )
        #expect(fullscreenTransition.previous == nil)
        #expect(fullscreenTransition.next == nil)

        let normal: NSApplication.PresentationOptions = [.autoHideDock]
        let normalTransition = PresentationWindowController.presentationOptionsTransition(current: normal)
        #expect(normalTransition.previous == normal)
        #expect(normalTransition.next == [.hideDock, .hideMenuBar])
    }

    @Test("按键路由：重复键被消费但不执行，非目标窗口与带命令修饰键透传")
    func keyDispositionRouting() {
        let targetObject = NSObject()
        let otherObject = NSObject()
        let target = ObjectIdentifier(targetObject)
        let other = ObjectIdentifier(otherObject)

        let repeatNext = MonitoredPresentationEvent.keyDown(
            windowID: target,
            keyCode: 124,
            charactersIgnoringModifiers: nil,
            modifierFlags: [],
            isARepeat: true
        )
        #expect(
            PresentationWindowController.keyDisposition(for: repeatNext, targetWindowID: target) == .consume
        )

        let singleNext = MonitoredPresentationEvent.keyDown(
            windowID: target,
            keyCode: 124,
            charactersIgnoringModifiers: nil,
            modifierFlags: [],
            isARepeat: false
        )
        #expect(
            PresentationWindowController.keyDisposition(for: singleNext, targetWindowID: target) == .command(.next)
        )

        let foreignWindow = MonitoredPresentationEvent.keyDown(
            windowID: other,
            keyCode: 124,
            charactersIgnoringModifiers: nil,
            modifierFlags: [],
            isARepeat: false
        )
        #expect(
            PresentationWindowController.keyDisposition(for: foreignWindow, targetWindowID: target) == .passThrough
        )

        let commandModified = MonitoredPresentationEvent.keyDown(
            windowID: target,
            keyCode: 124,
            charactersIgnoringModifiers: nil,
            modifierFlags: [.command],
            isARepeat: false
        )
        #expect(
            PresentationWindowController.keyDisposition(for: commandModified, targetWindowID: target) == .passThrough
        )

        let unknownKey = MonitoredPresentationEvent.keyDown(
            windowID: target,
            keyCode: 0,
            charactersIgnoringModifiers: "a",
            modifierFlags: [],
            isARepeat: false
        )
        #expect(
            PresentationWindowController.keyDisposition(for: unknownKey, targetWindowID: target) == .passThrough
        )

        let letterNext = MonitoredPresentationEvent.keyDown(
            windowID: target,
            keyCode: 0,
            charactersIgnoringModifiers: "n",
            modifierFlags: [],
            isARepeat: false
        )
        #expect(
            PresentationWindowController.keyDisposition(for: letterNext, targetWindowID: target) == .command(.next)
        )
    }
}
