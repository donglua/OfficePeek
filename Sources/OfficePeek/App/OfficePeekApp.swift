import SwiftUI
import AppKit
import OfficePeekKit

/// CLI 启动参数与拖放入口的统一文件判定：接受「存在、非目录、带扩展名的本地文件」。
/// 不支持的扩展名仍走 QuickLook 降级，所以这里不按 DocumentRouter 的受支持白名单过滤，
/// 只排除选项值、目录与无扩展名的杂项文件。
enum DocumentLaunchPolicy {
    static func documentURL(fromCommandLineArgument arg: String) -> URL? {
        guard !arg.hasPrefix("-") else { return nil }
        let url: URL
        if let candidate = URL(string: arg), candidate.isFileURL {
            url = candidate
        } else {
            url = URL(fileURLWithPath: arg)
        }
        guard isOpenableDocument(url) else { return nil }
        return DocumentRouter.canonicalFileURL(for: url)
    }

    /// 多选打开时取最后一个可打开的 URL（单窗口只展示一个文档）。
    static func documentURLToOpen(from urls: [URL]) -> URL? {
        urls.reversed().first(where: isOpenableDocument).map(DocumentRouter.canonicalFileURL(for:))
    }

    static func isOpenableDocument(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        return !url.pathExtension.isEmpty
    }
}

final class OfficePeekAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        let args = CommandLine.arguments.dropFirst()
        for arg in args {
            guard let url = DocumentLaunchPolicy.documentURL(fromCommandLineArgument: arg) else { continue }
            openOnMainActor(url)
            break
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // 单窗口应用只保留最后一个可选中的文件作为当前文档；逐个调用 openDocument
        // 会让前 N-1 个文件立刻进入异步加载后又被下一次打开替换，纯属浪费。
        guard let target = DocumentLaunchPolicy.documentURLToOpen(from: urls) else { return }
        openOnMainActor(target)
    }

    private func openOnMainActor(_ url: URL) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                AppState.shared.openDocument(at: url)
            }
        } else {
            Task { @MainActor in
                AppState.shared.openDocument(at: url)
            }
        }
    }
}

@main
struct OfficePeekApp: App {
    @NSApplicationDelegateAdaptor(OfficePeekAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState.shared

    var body: some Scene {
        WindowGroup("OfficePeek") {
            RootContainerView(appState: appState)
                .frame(minWidth: 920, minHeight: 640)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文档…") {
                    appState.pickFileWithPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(appState.isPresenting)

                Button("返回欢迎主页") {
                    appState.closeDocument()
                }
                .keyboardShortcut("w", modifiers: [.command])
                .disabled(appState.activeFileURL == nil)

                Divider()

                Button("导出为矢量 PDF…") {
                    appState.exportPDF()
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!appState.canExportOfficeDocument)

                Button("导出当前页为高清 PNG…") {
                    appState.exportCurrentPagePNG()
                }
                .disabled(!appState.canExportOfficeDocument)
            }

            CommandGroup(after: .sidebar) {
                Button(appState.isSidebarVisible ? "隐藏侧边栏" : "显示侧边栏") {
                    withAnimation {
                        appState.isSidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: [.command])
                .disabled(appState.activeFileURL == nil || appState.isPresenting)
            }

            CommandMenu("查找与导航") {
                Button("在文档中查找…") {
                    appState.toggleSearch()
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!appState.canSearchActiveDocument)

                Button("查找下一个") {
                    appState.findNext()
                }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(!appState.isActiveSearchPresented || appState.isPresenting)

                Button("查找上一个") {
                    appState.findPrevious()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!appState.isActiveSearchPresented || appState.isPresenting)

                Button("关闭查找栏") {
                    appState.dismissSearch()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!appState.isActiveSearchPresented || appState.isPresenting)

                Divider()

                Button("上一页 / 工作表") {
                    appState.jumpToPage(max(1, appState.activeCurrentPage - 1))
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(appState.activePageCount <= 1 || appState.activeCurrentPage <= 1 || appState.isPresenting)

                Button("下一页 / 工作表") {
                    appState.jumpToPage(min(appState.activePageCount, appState.activeCurrentPage + 1))
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(appState.activePageCount <= 1 || appState.activeCurrentPage >= appState.activePageCount || appState.isPresenting)
            }

            CommandMenu("播放") {
                Button("从头开始播放") {
                    appState.startPresentation(.beginning)
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!appState.canStartPresentation)

                Button("从当前幻灯片播放") {
                    appState.startPresentation(.currentSlide)
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!appState.canStartPresentation)
            }

            CommandMenu("视图") {
                Button("放大") {
                    appState.setZoom(appState.activeZoom + 0.25)
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(!appState.canZoomActiveDocument)

                Button("缩小") {
                    appState.setZoom(appState.activeZoom - 0.25)
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(!appState.canZoomActiveDocument)

                Button("实际大小 (100%)") {
                    appState.resetZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(!appState.canZoomActiveDocument)
            }

            TextEditingCommands()
        }
    }
}

struct RootContainerView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let fileURL = appState.activeFileURL {
                    DocumentReaderView(
                        fileURL: fileURL,
                        appState: appState,
                        controller: appState.previewController,
                        pdfController: appState.pdfController,
                        pageThumbnailCache: appState.pageThumbnailCache
                    )
                    // 每次打开文档都重建阅读器视图，清掉大纲选中行、PDF 密码输入、
                    // 跳页 popover 等 @State，避免上一个文档的状态残留到下一个文档。
                    .id(appState.documentGeneration)
                    .transition(.opacity)
                } else {
                    WelcomeView(
                        appState: appState,
                        recentStore: appState.recentStore
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: appState.activeFileURL)

            if let toast = appState.toastMessage {
                ToastBannerView(message: toast)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: appState.toastMessage)
    }
}

private struct ToastBannerView: View {
    let message: String

    private var iconName: String {
        if message.contains("失败") || message.contains("不存在") {
            return "exclamationmark.triangle.fill"
        }
        if message.contains("已导出") {
            return "checkmark.circle.fill"
        }
        return "info.circle.fill"
    }

    private var iconColor: Color {
        if message.contains("失败") || message.contains("不存在") {
            return .orange
        }
        if message.contains("已导出") {
            return .green
        }
        return .accentColor
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(iconColor)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(.regularMaterial)
        )
        .overlay(
            Capsule()
                .strokeBorder(ThemeColor.subtleBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 5)
    }
}
