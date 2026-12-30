// Donglu Huang (donglua)

import SwiftUI
import JZOffice

/// JZOffice 文档全文检索结果列表：浮动面板，紧贴阅读器右上查找栏下方。
/// 每条命中展示语义位置（DOCX 区域/块、PPTX 页码、XLSX 工作表/单元格）与
/// 上下文摘要，点击任意一条即经 `OfficePreviewController.selectMatch(at:)`
/// 定位到该命中（页/表切换、滚动与高亮由控制器统一驱动），
/// 当前命中随查找栏的上一个/下一个导航同步高亮并自动滚动到可见区。
struct OfficeSearchResultsView: View {
    @ObservedObject var controller: OfficePreviewController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Text("\(controller.searchResults.count) 个结果")
                    .font(ThemeTypography.bodySecondary)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle()
                .fill(ThemeColor.hairlineSeparator)
                .frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(controller.searchResults.enumerated()), id: \.offset) { index, match in
                            resultRow(index: index, match: match)
                                .id(index)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 288)
                .onChange(of: controller.currentMatchIndex) { _, newIndex in
                    guard newIndex >= 0 else { return }
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
                .onChange(of: controller.searchResults) { _, newResults in
                    // 监听结果集本身而不是 searchQuery：异步搜索完成、真正换成新结果时再滚回顶部，
                    // 避免旧查询刚改字符时就对旧结果做一次无意义的滚动。
                    guard !newResults.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            }
        }
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ThemeColor.subtleBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
    }

    private func resultRow(index: Int, match: OfficeSearchMatch) -> some View {
        let isCurrent = index == controller.currentMatchIndex
        return Button {
            _ = controller.selectMatch(at: index)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(locationLabel(for: match))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isCurrent ? .accentColor : .secondary)
                    .lineLimit(1)
                Text(match.snippet)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isCurrent ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// 命中位置文案：与 core 搜索的语义位置契约对齐——DOCX 的 pageIndex 固定为 0，
    /// 用区域 + 块序号定位；PPTX 用幻灯片序号；XLSX 用工作表名 + 单元格引用。
    private func locationLabel(for match: OfficeSearchMatch) -> String {
        switch controller.metadata?.format {
        case .xlsx:
            var label = sheetLabel(for: match)
            if let row = match.row, let column = match.column {
                label += " · \(Self.cellReference(row: row, column: column))"
            }
            return label
        case .pptx:
            return "第 \(match.pageIndex + 1) 页"
        case .docx, nil:
            return docxLocationLabel(for: match)
        }
    }

    private func sheetLabel(for match: OfficeSearchMatch) -> String {
        if controller.sheetNames.indices.contains(match.pageIndex) {
            return controller.sheetNames[match.pageIndex]
        }
        return "工作表 \(match.pageIndex + 1)"
    }

    private func docxLocationLabel(for match: OfficeSearchMatch) -> String {
        var parts: [String] = []
        switch match.region {
        case "HEADER":
            parts.append("页眉")
        case "FOOTER":
            parts.append("页脚")
        default:
            parts.append("正文")
        }
        if let blockIndex = match.blockIndex {
            parts.append("第 \(blockIndex + 1) 块")
        }
        if let row = match.row, let column = match.column {
            parts.append("表格第 \(row + 1) 行第 \(column + 1) 列")
        } else if match.blockIndex == nil {
            parts.append("段落 \(match.paragraphIndex + 1)")
        }
        return parts.joined(separator: " · ")
    }

    /// 0-based 行列转 A1 单元格引用（列字母 + 1-based 行号）
    static func cellReference(row: Int, column: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var letters = ""
        var value = column + 1
        while value > 0 {
            letters = String(alphabet[(value - 1) % 26]) + letters
            value = (value - 1) / 26
        }
        return "\(letters)\(row + 1)"
    }
}
