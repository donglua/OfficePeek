import AppKit
import JZOffice
import SwiftUI
import Testing
@testable import OfficePeek

@Suite("主题与格式徽章")
struct ThemeTests {

    @Test("CSV/TSV 复用 XLSX 主题，徽章文案保持独立")
    func formatBadgeMapping() {
        let base = URL(fileURLWithPath: "/tmp")

        #expect(FormatBadgeView.badgeLabel(for: .xlsx, fileURL: base.appendingPathComponent("data.csv")) == "CSV")
        #expect(FormatBadgeView.badgeLabel(for: .xlsx, fileURL: base.appendingPathComponent("data.tsv")) == "TSV")
        #expect(FormatBadgeView.badgeLabel(for: .xlsx, fileURL: base.appendingPathComponent("data.xlsx")) == "XLSX")
        #expect(FormatBadgeView.badgeLabel(for: .docx, fileURL: base.appendingPathComponent("doc.csv")) == "DOCX")

        #expect(ThemeColor.color(for: .docx) == ThemeColor.docxPrimary)
        #expect(ThemeColor.color(for: .pptx) == ThemeColor.pptxPrimary)
        #expect(ThemeColor.color(for: .xlsx) == ThemeColor.xlsxPrimary)
        #expect(ThemeColor.tint(for: .docx) == ThemeColor.docxTint)
        #expect(ThemeColor.tint(for: .pptx) == ThemeColor.pptxTint)
        #expect(ThemeColor.tint(for: .xlsx) == ThemeColor.xlsxTint)
    }

    @Test("格式徽章白字对比度不低于 WCAG AA 4.5:1")
    func badgeTextContrast() throws {
        func relativeLuminance(of color: Color) throws -> Double {
            let nsColor = try #require(NSColor(color).usingColorSpace(.sRGB))
            func linear(_ component: CGFloat) -> Double {
                let value = Double(component)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(nsColor.redComponent)
                + 0.7152 * linear(nsColor.greenComponent)
                + 0.0722 * linear(nsColor.blueComponent)
        }

        for color in [ThemeColor.docxPrimary, ThemeColor.pptxPrimary, ThemeColor.xlsxPrimary] {
            let contrast = 1.05 / (try relativeLuminance(of: color) + 0.05)
            #expect(contrast >= 4.5)
        }
    }
}
