import Testing
import SwiftUI
import AppKit
import JZOffice
@testable import OfficePeek

@Suite("Theme Design Tokens 测试")
struct ThemeTests {

    @Test("ThemeColor 格式专用色与微调色值对齐设计规范")
    func formatColors() {
        let expectedDocx = Color(red: 0.10, green: 0.36, blue: 0.86)
        let expectedPptx = Color(red: 0.78, green: 0.27, blue: 0.05)
        let expectedXlsx = Color(red: 0.05, green: 0.47, blue: 0.22)

        #expect(ThemeColor.docxPrimary == expectedDocx)
        #expect(ThemeColor.pptxPrimary == expectedPptx)
        #expect(ThemeColor.xlsxPrimary == expectedXlsx)

        #expect(ThemeColor.color(for: .docx) == expectedDocx)
        #expect(ThemeColor.color(for: .pptx) == expectedPptx)
        #expect(ThemeColor.color(for: .xlsx) == expectedXlsx)

        #expect(ThemeColor.tint(for: .docx) == ThemeColor.docxTint)
        #expect(ThemeColor.tint(for: .pptx) == ThemeColor.pptxTint)
        #expect(ThemeColor.tint(for: .xlsx) == ThemeColor.xlsxTint)

        _ = ThemeColor.subtleBorder
        _ = ThemeColor.subtleBorderDark
        _ = ThemeColor.thumbnailStageBackground
        _ = ThemeColor.segmentedTrackBackground
        _ = ThemeColor.segmentedPillBackground
        _ = ThemeColor.elevatedBorder
        _ = ThemeColor.hairlineSeparator
        _ = ThemeColor.skeletonFill
    }

    @Test("ThemeTypography 字阶完整性")
    func typographyTokens() {
        _ = ThemeTypography.heroTitle
        _ = ThemeTypography.windowTitle
        _ = ThemeTypography.sectionHeader
        _ = ThemeTypography.bodyPrimary
        _ = ThemeTypography.bodySecondary
        _ = ThemeTypography.captionBadge
        _ = ThemeTypography.monospacedValue
        _ = ThemeTypography.cardTitle
        _ = ThemeTypography.metaCaption
        _ = ThemeTypography.sidebarBadge
    }

    @Test("ThemeSpacing 与 ThemeRadius 间距和圆角数值满足排版阶梯")
    func spacingAndRadiusTokens() {
        #expect(ThemeSpacing.xxs == 2)
        #expect(ThemeSpacing.xs == 4)
        #expect(ThemeSpacing.sm == 8)
        #expect(ThemeSpacing.md == 12)
        #expect(ThemeSpacing.lg == 16)
        #expect(ThemeSpacing.xl == 24)
        #expect(ThemeSpacing.xxl == 32)

        #expect(ThemeRadius.small == 6)
        #expect(ThemeRadius.medium == 10)
        #expect(ThemeRadius.card == 12)
        #expect(ThemeRadius.large == 14)
        #expect(ThemeRadius.squircle == 18)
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
