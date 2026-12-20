import SwiftUI

// MARK: - 用户手册 / 系统设计

/// 用户手册：节目录（固定顺序）+ 条目栏 + 正文栏三栏下钻。
struct HelpView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var pickedTopic: HelpTopic?
    @State private var pickedItemID: String?

    /// 当前节：未手动选过则取第一节目录
    private var selectedTopic: HelpTopic { pickedTopic ?? HelpTopic.allCases[0] }
    private var items: [DocItem] { HelpContent.items(for: selectedTopic) }
    private var selectedItem: DocItem? {
        items.first { $0.id == pickedItemID } ?? items.first
    }

    /// 条目栏只在多条目时出现：单条目那一行与正文标题完全重复，多一栏纯属噪音。
    private var showsItemColumn: Bool { items.count > 1 }

    private static let topicWidth: CGFloat = 152

    var body: some View {
        HStack(spacing: 0) {
            DocTopicColumn(
                topics: HelpTopic.allCases,
                title: { $0.title },
                systemImage: { $0.systemImage },
                selection: selectedTopic,
                onSelect: { pickedTopic = $0 }
            )
            .frame(width: Self.topicWidth)
            .frame(maxHeight: .infinity, alignment: .top)

            Rectangle().fill(AppTheme.hairline(scheme)).frame(width: 1)

            if showsItemColumn {
                DocItemColumn(items: items, selectedID: selectedItem?.id) { pickedItemID = $0.id }
                    .frame(width: DocItemColumn.width(for: items))
                    .frame(maxHeight: .infinity, alignment: .top)

                Rectangle().fill(AppTheme.hairline(scheme)).frame(width: 1)
            }

            DocDetailColumn(item: selectedItem)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 切节时清空条目选中，正文回到该节第一条
        .onChange(of: selectedTopic) { _, _ in pickedItemID = nil }
    }
}

/// 系统设计：与手册同一套三栏版式，节目录固定顺序。
struct SystemDesignView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var pickedTopic: DesignTopic?
    @State private var pickedItemID: String?

    private var selectedTopic: DesignTopic { pickedTopic ?? DesignTopic.allCases[0] }
    private var items: [DocItem] { DesignContent.items(for: selectedTopic) }
    private var selectedItem: DocItem? {
        items.first { $0.id == pickedItemID } ?? items.first
    }

    /// 条目栏只在多条目时出现（同 HelpView）。
    private var showsItemColumn: Bool { items.count > 1 }

    private static let topicWidth: CGFloat = 152

    var body: some View {
        HStack(spacing: 0) {
            DocTopicColumn(
                topics: DesignTopic.allCases,
                title: { $0.title },
                systemImage: { $0.systemImage },
                selection: selectedTopic,
                onSelect: { pickedTopic = $0 }
            )
            .frame(width: Self.topicWidth)
            .frame(maxHeight: .infinity, alignment: .top)

            Rectangle().fill(AppTheme.hairline(scheme)).frame(width: 1)

            if showsItemColumn {
                DocItemColumn(items: items, selectedID: selectedItem?.id) { pickedItemID = $0.id }
                    .frame(width: DocItemColumn.width(for: items))
                    .frame(maxHeight: .infinity, alignment: .top)

                Rectangle().fill(AppTheme.hairline(scheme)).frame(width: 1)
            }

            DocDetailColumn(item: selectedItem)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: selectedTopic) { _, _ in pickedItemID = nil }
    }
}
