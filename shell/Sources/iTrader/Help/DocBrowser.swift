import AppKit
import SwiftUI

// MARK: - 三栏文档浏览器（照搬 X-Ai-Agent 的 DocBrowser）
//
// 三栏：节目录（调用方自绘，固定宽 152）｜条目栏（按最长标题自适应，最小 148）｜正文栏（吃剩余）。
// 只有一条条目的节不显示条目栏——那一行与正文标题完全重复。
// 本文件只提供后两栏的通用组件，三栏骨架与节目录由 HelpView / SystemDesignView
// 各自的 body 组装——两份文档的节目录数据源不同（固定顺序），骨架一致。

/// 三栏里的第二栏：条目列表。分组之间插一行小号标题。
struct DocItemColumn: View {
    let items: [DocItem]
    let selectedID: String?
    let onSelect: (DocItem) -> Void

    /// 条目栏最小宽度（与设置弹窗左栏同值）。
    static let minWidth: CGFloat = 148

    /// 条目栏宽度：最长标题实测宽 + 行内左右各 8 + 列内左右各 8。
    ///
    /// 不能靠 `fixedSize` 让 ScrollView 自己撑开：垂直 ScrollView 的横向理想宽度不可靠
    /// （常常退化成 10pt），所以这里直接量文字。
    static func width(for items: [DocItem]) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12)
        let widest = items
            .map { ($0.title as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return max(minWidth, ceil(widest) + 32)
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if let group = item.group, group != previousGroup(of: index) {
                        Text(group)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(AppTheme.dim(scheme))
                            .padding(.horizontal, 8)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                    }
                    row(item)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .background(AppTheme.pearl(scheme).opacity(scheme == .dark ? 0.5 : 0.45))
    }

    private func previousGroup(of index: Int) -> String? {
        guard index > 0 else { return nil }
        return items[index - 1].group
    }

    private func row(_ item: DocItem) -> some View {
        let isSelected = item.id == selectedID
        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: 0) {
                Text(item.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? AppTheme.ink(scheme) : AppTheme.dim(scheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? AppTheme.primary(scheme).opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
    }
}

/// 三栏里的第三栏：当前条目的标题与正文，单列可滚动。
struct DocDetailColumn: View {
    let item: DocItem?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            if let item {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AppTheme.ink(scheme))
                    Text(item.detail)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.dim(scheme))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            } else {
                Text("在左侧选一条目查看说明。")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(16)
            }
        }
    }
}

/// 三栏里的第一栏：节目录（固定顺序，不可拖动）。
/// 两份文档共用，只是传入的节目录不同。
struct DocTopicColumn<T: Identifiable & Equatable>: View where T.ID == String {
    let topics: [T]
    let title: (T) -> String
    let systemImage: (T) -> String
    let selection: T
    let onSelect: (T) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(topics) { topic in
                let isSelected = topic == selection
                Button {
                    onSelect(topic)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: systemImage(topic))
                            .font(.system(size: 11))
                            .frame(width: 16)
                        Text(title(topic))
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(isSelected ? AppTheme.ink(scheme) : AppTheme.dim(scheme))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isSelected ? AppTheme.primary(scheme).opacity(0.10) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(AppTheme.chrome(scheme).opacity(scheme == .dark ? 0.35 : 0.55))
    }
}
