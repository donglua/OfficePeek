import SwiftUI
import AppKit
import UniformTypeIdentifiers
import JZOffice
import OfficePeekKit

/// 文档阅读器主视图（系统级工具栏 + 可折叠侧边栏 + 主预览画布 + 底部工作表标签栏 + 全窗拖拽切换）
struct DocumentReaderView: View {
    let fileURL: URL
    @ObservedObject var appState: AppState
    @ObservedObject var controller: OfficePreviewController
    @ObservedObject var pdfController: PDFReaderController
    @ObservedObject var pageThumbnailCache: PageThumbnailCache

    private typealias ViewState = SwiftUI.State
    @ViewState private var isDragTargeted = false
    @ViewState private var showPageJumpPopover = false
    @ViewState private var pageJumpInput = ""

    private var activeMode: DocumentViewerMode {
        appState.activeViewerMode ?? .jzOffice
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                if appState.isSidebarVisible {
                    DocumentSidebarView(
                        fileURL: fileURL,
                        activeRoute: appState.activeRoute,
                        controller: controller,
                        pdfController: pdfController,
                        pageThumbnailCache: pageThumbnailCache,
                        onOpenWithDefaultApp: { appState.openWithDefaultApp(fileURL) }
                    )
                    .transition(.move(edge: .leading).combined(with: .opacity))

                    Rectangle()
                        .fill(ThemeColor.hairlineSeparator)
                        .frame(width: 1)
                }

                VStack(spacing: 0) {
                    switch activeMode {
                    case .jzOffice:
                        ZStack(alignment: .bottomLeading) {
                            OfficePreviewView(
                                fileURL: fileURL,
                                controller: controller,
                                onError: { error in
                                    appState.handleOfficeLoadFailure(error, for: fileURL)
                                }
                            )
                            .id(appState.documentGeneration)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if let hoveredLink = controller.hoveredLink, !hoveredLink.isEmpty {
                                HStack(spacing: 5) {
                                    Image(systemName: hoveredLink.hasPrefix("#") ? "arrow.turn.down.right" : "link")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.secondary)
                                    Text(hoveredLink)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(ThemeColor.subtleBorder, lineWidth: 0.75)
                                )
                                .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                                .padding(.leading, 14)
                                .padding(.bottom, 12)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                            }

                            if controller.isSearchPresented && !controller.searchResults.isEmpty {
                                OfficeSearchResultsView(controller: controller)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                    .padding(.top, 58)
                                    .padding(.trailing, 18)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }

                        OfficeSheetTabs(controller: controller)

                    case .pdfKit:
                        if pdfController.isLoading {
                            VStack(spacing: 12) {
                                ProgressView()
                                Text("正在读取 PDF…")
                                    .font(ThemeTypography.bodySecondary)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if pdfController.isLocked {
                            PDFPasswordPromptView(
                                fileURL: fileURL,
                                controller: pdfController,
                                onOpenWithDefaultApp: { appState.openWithDefaultApp(fileURL) }
                            )
                        } else if let loadError = pdfController.loadErrorMessage {
                            VStack(spacing: 14) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 32))
                                    .foregroundColor(.orange)
                                Text("无法预览此 PDF")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(loadError)
                                    .font(ThemeTypography.bodySecondary)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("用默认应用打开") {
                                    appState.openWithDefaultApp(fileURL)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(32)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            if pdfController.isSearchPresented {
                                PDFSearchBarView(controller: pdfController)
                            }
                            PDFKitViewRepresentable(controller: pdfController)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }

                    case .quickLook:
                        QuickLookFallbackBannerView(
                            fileURL: fileURL,
                            reason: appState.activeRoute?.fallbackReason,
                            onOpenWithDefaultApp: { appState.openWithDefaultApp(fileURL) }
                        )
                        QuickLookPreviewRepresentable(fileURL: fileURL)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(ThemeColor.canvasBackground)

            DropOverlayView(isTargeted: isDragTargeted)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    appState.closeDocument()
                } label: {
                    Label("返回主页", systemImage: "chevron.backward")
                }
                .help("返回欢迎主页 (⌘W)")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appState.isSidebarVisible.toggle()
                    }
                } label: {
                    Label(appState.isSidebarVisible ? "隐藏侧栏" : "显示侧栏", systemImage: "sidebar.left")
                }
                .help("显示/隐藏侧边栏 (⌘\\)")
            }

            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    switch activeMode {
                    case .jzOffice:
                        if let kind = controller.metadata?.format {
                            FormatBadgeView(
                                kind: kind,
                                label: FormatBadgeView.badgeLabel(for: kind, fileURL: fileURL),
                                compact: true
                            )
                        }
                    case .pdfKit:
                        FormatBadgeView(
                            kind: .docx,
                            label: "PDF",
                            compact: true,
                            tintColor: ThemeColor.pdfPrimary
                        )
                    case .quickLook:
                        FormatBadgeView(
                            kind: .docx,
                            label: DocumentRouter.badgeLabel(for: fileURL),
                            compact: true,
                            tintColor: ThemeColor.quickLookPrimary
                        )
                    }
                    Text(fileURL.lastPathComponent)
                        .font(ThemeTypography.windowTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if activeMode == .quickLook {
                        Text("系统预览")
                            .font(ThemeTypography.sidebarBadge)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(ThemeColor.segmentedTrackBackground)
                            )
                    }
                }
                .padding(.horizontal, 6)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if activeMode == .jzOffice && controller.metadata?.format == .pptx && controller.pageCount > 0 {
                    Menu {
                        Button("从头开始播放") {
                            appState.startPresentation(.beginning)
                        }
                        Button("从当前幻灯片播放") {
                            appState.startPresentation(.currentSlide)
                        }
                        if NSScreen.screens.count > 1 {
                            Divider()
                            Section("在指定显示器上播放") {
                                ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                                    Button(screen.localizedName) {
                                        appState.startPresentation(.currentSlide, on: screen)
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    } primaryAction: {
                        appState.startPresentation(.currentSlide)
                    }
                    .disabled(appState.isPresenting)
                    .help("播放幻灯片（⌘↩ 从当前页，⌘⇧↩ 从头）")
                }

                ControlGroup {
                    Button {
                        appState.jumpToPage(max(1, appState.activeCurrentPage - 1))
                    } label: {
                        Label("上一页", systemImage: "chevron.left")
                    }
                    .disabled(activeMode == .quickLook || appState.activePageCount <= 1 || appState.activeCurrentPage <= 1)
                    .help(activeMode == .quickLook ? "系统预览模式不支持精确页码跳转" : "上一页")

                    Button {
                        pageJumpInput = "\(appState.activeCurrentPage)"
                        showPageJumpPopover = true
                    } label: {
                        Text(activeMode == .quickLook || appState.activePageCount == 0
                             ? "—"
                             : "\(appState.activeCurrentPage) / \(appState.activePageCount)")
                            .font(ThemeTypography.monospacedValue)
                            .monospacedDigit()
                            .frame(minWidth: 50)
                    }
                    .disabled(activeMode == .quickLook || appState.activePageCount <= 1)
                    .help(activeMode == .quickLook ? "系统预览模式不支持精确页码跳转" : "点击输入页码跳转")
                    .popover(isPresented: $showPageJumpPopover) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("跳转到页码")
                                    .font(ThemeTypography.bodySecondary)
                                TextField("1-\(appState.activePageCount)", text: $pageJumpInput)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 64)
                                    .onSubmit {
                                        submitPageJump()
                                    }
                                Button("跳转") {
                                    submitPageJump()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(resolvedPageJumpTarget == nil)
                            }
                            if let message = pageJumpValidationMessage {
                                Text(message)
                                    .font(ThemeTypography.metaCaption)
                                    .foregroundColor(.orange)
                            }
                        }
                        .padding(12)
                    }

                    Button {
                        appState.jumpToPage(min(appState.activePageCount, appState.activeCurrentPage + 1))
                    } label: {
                        Label("下一页", systemImage: "chevron.right")
                    }
                    .disabled(activeMode == .quickLook || appState.activePageCount <= 1 || appState.activeCurrentPage >= appState.activePageCount)
                    .help(activeMode == .quickLook ? "系统预览模式不支持精确页码跳转" : "下一页")
                }

                ControlGroup {
                    Button {
                        appState.setZoom(appState.activeZoom - 0.25)
                    } label: {
                        Label("缩小", systemImage: "minus")
                    }
                    .disabled(!appState.canZoomActiveDocument)
                    .help(appState.canZoomActiveDocument ? "缩小 (⌘-)" : "系统预览模式不支持工具栏缩放")

                    Button {
                        appState.resetZoom()
                    } label: {
                        Text(appState.canZoomActiveDocument ? "\(Int(round(appState.activeZoom * 100)))%" : "自动")
                            .font(ThemeTypography.monospacedValue)
                            .monospacedDigit()
                            .frame(minWidth: 46)
                    }
                    .disabled(!appState.canZoomActiveDocument)
                    .help(appState.canZoomActiveDocument ? "恢复 100% (⌘0)" : "系统预览模式不支持工具栏缩放")

                    Button {
                        appState.setZoom(appState.activeZoom + 0.25)
                    } label: {
                        Label("放大", systemImage: "plus")
                    }
                    .disabled(!appState.canZoomActiveDocument)
                    .help(appState.canZoomActiveDocument ? "放大 (⌘=)" : "系统预览模式不支持工具栏缩放")
                }

                if activeMode == .pdfKit {
                    Button {
                        pdfController.fitWidth()
                    } label: {
                        Label("适应宽度", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    .disabled(!appState.canZoomActiveDocument)
                    .help("适应窗口宽度")
                }

                Button {
                    if appState.isActiveSearchPresented {
                        appState.dismissSearch()
                    } else {
                        appState.presentSearch()
                    }
                } label: {
                    Label("查找", systemImage: "magnifyingglass")
                }
                .foregroundColor(appState.isActiveSearchPresented ? .accentColor : .primary)
                .disabled(!appState.canSearchActiveDocument)
                .help(appState.canSearchActiveDocument ? "全文检索 (⌘F)" : (activeMode == .quickLook ? "系统预览模式不支持结构化全文检索" : "当前状态不可检索"))

                if activeMode == .jzOffice, let warnings = controller.metadata?.warnings, !warnings.isEmpty {
                    Button {
                        appState.showWarningsSheet = true
                    } label: {
                        Label("\(warnings.count) 条提示", systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                    .help("查看文档兼容性提示")
                }

                Menu {
                    Button("用默认应用打开") {
                        appState.openWithDefaultApp(fileURL)
                    }

                    Divider()

                    Button("导出为矢量 PDF…") {
                        appState.exportPDF(for: fileURL)
                    }
                    .disabled(!appState.canExportOfficeDocument)

                    Button("导出当前页为高清 PNG…") {
                        appState.exportCurrentPagePNG()
                    }
                    .disabled(!appState.canExportOfficeDocument)

                    Divider()

                    Button("在 Finder 中显示") {
                        appState.revealInFinder(fileURL)
                    }

                    Button("打开其他文档…") {
                        appState.pickFileWithPanel()
                    }
                } label: {
                    Label("更多", systemImage: "square.and.arrow.up")
                }
                .help("导出或更多操作")
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDragTargeted) { providers in
            DropOverlayView.extractFirstFileURL(
                from: providers,
                onResolved: { url in appState.openDocument(at: url) },
                onRejected: { message in appState.showToast(message) }
            )
        }
        .sheet(isPresented: $appState.showWarningsSheet) {
            warningsDialog
        }
    }

    private var warningsDialog: some View {
        let warnings = controller.metadata?.warnings ?? []
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: ThemeRadius.medium, style: .continuous)
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.orange)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("文档兼容性提示 (\(warnings.count))")
                        .font(.system(size: 15, weight: .semibold))
                    Text("以下元素已按最优兼容策略降级渲染，不影响正文阅读。")
                        .font(ThemeTypography.bodySecondary)
                        .foregroundColor(.secondary)
                }

                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { idx, msg in
                        HStack(alignment: .top, spacing: 10) {
                            Text(String(format: "%02d", idx + 1))
                                .font(ThemeTypography.monospacedValue)
                                .foregroundColor(.secondary)
                                .padding(.top, 1)

                            Text(msg)
                                .font(.system(size: 12.5))
                                .foregroundColor(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .background(
                            RoundedRectangle(cornerRadius: ThemeRadius.medium, style: .continuous)
                                .fill(ThemeColor.thumbnailStageBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ThemeRadius.medium, style: .continuous)
                                .strokeBorder(ThemeColor.hairlineSeparator, lineWidth: 0.75)
                        )
                    }
                }
            }
            .frame(minHeight: 160, maxHeight: 280)

            HStack {
                Spacer()
                Button("完成") {
                    appState.showWarningsSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
    }

    /// 页码输入的统一校验：必须是 1...pageCount 内的整数，越界/非数字返回 nil（不再静默钳制）。
    static func resolvedPageJumpTarget(input: String, pageCount: Int) -> Int? {
        guard pageCount > 0,
              let raw = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...pageCount).contains(raw) else { return nil }
        return raw
    }

    static func pageJumpValidationMessage(input: String, pageCount: Int) -> String? {
        guard pageCount > 0 else { return nil }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, resolvedPageJumpTarget(input: trimmed, pageCount: pageCount) == nil else {
            return nil
        }
        return "请输入 1–\(pageCount) 之间的页码"
    }

    private var resolvedPageJumpTarget: Int? {
        Self.resolvedPageJumpTarget(input: pageJumpInput, pageCount: appState.activePageCount)
    }

    private var pageJumpValidationMessage: String? {
        Self.pageJumpValidationMessage(input: pageJumpInput, pageCount: appState.activePageCount)
    }

    private func submitPageJump() {
        guard let target = resolvedPageJumpTarget else { return }
        appState.jumpToPage(target)
        showPageJumpPopover = false
    }
}
