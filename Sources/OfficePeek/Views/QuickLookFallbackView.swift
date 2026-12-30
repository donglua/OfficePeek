import SwiftUI
import AppKit
import QuickLookUI
import OfficePeekKit

/// `QLPreviewView` 的 SwiftUI 封装，用于旧版格式（.doc/.xls/.ppt）、不支持格式或解析失败时的离线系统预览降级
struct QuickLookPreviewRepresentable: NSViewRepresentable {
    let fileURL: URL

    func makeNSView(context: Context) -> NSView {
        // QLPreviewView(frame:style:) is failable; fall back to an empty view
        // (the banner still offers opening with the default app) instead of
        // force-unwrapping.
        guard let previewView = QLPreviewView(frame: .zero, style: .normal) else {
            return NSView(frame: .zero)
        }
        previewView.previewItem = fileURL as NSURL
        return previewView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let previewView = nsView as? QLPreviewView else { return }
        if previewView.previewItem?.previewItemURL.map(DocumentRouter.canonicalFileURL(for:)) != DocumentRouter.canonicalFileURL(for: fileURL) {
            previewView.previewItem = fileURL as NSURL
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        guard let previewView = nsView as? QLPreviewView else { return }
        previewView.previewItem = nil
        previewView.close()
    }
}

/// 系统预览模式顶部提示条（明确告知不支持结构化检索与精确页码跳转，并提供用默认应用打开）
struct QuickLookFallbackBannerView: View {
    let fileURL: URL
    let reason: DocumentFallbackReason?
    let onOpenWithDefaultApp: () -> Void

    private var isParseFailure: Bool {
        if case .parseFailed = reason {
            return true
        }
        return false
    }

    private var iconName: String {
        isParseFailure ? "exclamationmark.triangle.fill" : "eye.fill"
    }

    private var iconColor: Color {
        isParseFailure ? .orange : .secondary
    }

    private var titleText: String {
        switch reason {
        case .legacyFormat(let ext):
            return "系统预览模式（.\(ext) 旧版格式）"
        case .unsupportedFormat(let ext):
            return ext.isEmpty ? "系统预览模式" : "系统预览模式（.\(ext)）"
        case .parseFailed:
            return "核心解析失败，已切换至系统预览模式"
        case nil:
            return "系统预览模式"
        }
    }

    private var detailText: String {
        switch reason {
        case .parseFailed(let message):
            return "\(message) · 当前模式不支持结构化检索与精确页码跳转。"
        default:
            return "离线 QuickLook 预览，不支持结构化全文检索与精确页码跳转。"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(iconColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(titleText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                Text(detailText)
                    .font(ThemeTypography.metaCaption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button {
                onOpenWithDefaultApp()
            } label: {
                Label("用默认应用打开", systemImage: "arrow.up.forward.app")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isParseFailure ? Color.orange.opacity(0.08) : ThemeColor.cardBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ThemeColor.hairlineSeparator)
                .frame(height: 1)
        }
    }
}
