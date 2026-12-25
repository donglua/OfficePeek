import Foundation
import UniformTypeIdentifiers
import JZOffice

/// 文档渲染/预览后端类型
public enum DocumentViewerMode: String, Codable, Equatable, Sendable {
    /// JZOfficeKit 原生矢量渲染（.docx / .xlsx / .pptx / .csv / .tsv）
    case jzOffice
    /// 系统 PDFKit 渲染（.pdf）
    case pdfKit
    /// 系统 QuickLook 离线预览降级（.doc / .xls / .ppt / 不支持格式 / 解析失败）
    case quickLook
}

/// 降级至 QuickLook 系统预览的原因
public enum DocumentFallbackReason: Equatable, Sendable {
    case legacyFormat(ext: String)
    case unsupportedFormat(ext: String)
    case parseFailed(message: String)
}

/// 单次打开文档的路由决策结果
public struct DocumentRoute: Equatable, Sendable {
    public let mode: DocumentViewerMode
    public let fallbackReason: DocumentFallbackReason?
    public let fileExtension: String

    public init(
        mode: DocumentViewerMode,
        fallbackReason: DocumentFallbackReason? = nil,
        fileExtension: String
    ) {
        self.mode = mode
        self.fallbackReason = fallbackReason
        self.fileExtension = fileExtension
    }
}

/// 统一文档类型路由器（不依赖第三方库，仅使用系统 Foundation / UniformTypeIdentifiers）
public enum DocumentRouter {
    public static let jzOfficeExtensions: Set<String> = ["docx", "xlsx", "pptx", "csv", "tsv"]
    public static let pdfExtensions: Set<String> = ["pdf"]
    public static let legacyOfficeExtensions: Set<String> = ["doc", "xls", "ppt"]

    public static var supportedExtensions: Set<String> {
        jzOfficeExtensions.union(pdfExtensions).union(legacyOfficeExtensions)
    }

    /// 供 NSOpenPanel 使用的统一允许类型列表
    public static var allowedContentTypes: [UTType] {
        [
            UTType(filenameExtension: "docx"),
            UTType(filenameExtension: "pptx"),
            UTType(filenameExtension: "xlsx"),
            UTType.commaSeparatedText,
            UTType.tabSeparatedText,
            UTType.pdf,
            UTType(filenameExtension: "doc"),
            UTType(filenameExtension: "xls"),
            UTType(filenameExtension: "ppt")
        ].compactMap { $0 }
    }

    public static func isSupportedExtension(_ ext: String) -> Bool {
        supportedExtensions.contains(ext.lowercased())
    }

    /// 根据文件扩展名决定主预览引擎
    public static func route(for url: URL) -> DocumentRoute {
        let ext = url.pathExtension.lowercased()
        if jzOfficeExtensions.contains(ext) {
            return DocumentRoute(mode: .jzOffice, fallbackReason: nil, fileExtension: ext)
        }
        if pdfExtensions.contains(ext) {
            return DocumentRoute(mode: .pdfKit, fallbackReason: nil, fileExtension: ext)
        }
        if legacyOfficeExtensions.contains(ext) {
            return DocumentRoute(
                mode: .quickLook,
                fallbackReason: .legacyFormat(ext: ext),
                fileExtension: ext
            )
        }
        return DocumentRoute(
            mode: .quickLook,
            fallbackReason: .unsupportedFormat(ext: ext),
            fileExtension: ext
        )
    }

    /// JZOfficeKit 解析失败时构造降级到 QuickLook 的路由
    public static func fallbackRoute(for url: URL, errorMessage: String) -> DocumentRoute {
        let ext = url.pathExtension.lowercased()
        return DocumentRoute(
            mode: .quickLook,
            fallbackReason: .parseFailed(message: errorMessage),
            fileExtension: ext
        )
    }

    /// 统一徽章文案（覆盖 .pdf / .doc / .xls / .ppt / .csv / .tsv / .docx / .pptx / .xlsx）
    public static func badgeLabel(for url: URL, fallbackFormat: OfficeKind? = nil) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            return "PDF"
        case "doc":
            return "DOC"
        case "xls":
            return "XLS"
        case "ppt":
            return "PPT"
        case "csv":
            return "CSV"
        case "tsv":
            return "TSV"
        case "docx":
            return "DOCX"
        case "pptx":
            return "PPTX"
        case "xlsx":
            return "XLSX"
        default:
            if let fallbackFormat {
                return fallbackFormat.rawValue
            }
            return ext.isEmpty ? "QL" : ext.uppercased()
        }
    }
}
