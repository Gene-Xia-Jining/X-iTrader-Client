import SwiftUI

// MARK: - 应用内文档的 Markdown 渲染
//
// 参考 X-Ai-Agent 的 ChatMarkdownView：块级自己切，行内交给系统
// AttributedString(markdown:) 解析（粗体 / 行内代码 / 链接），表格用 Grid 自绘。
// 系统 markdown 不支持 GFM 表格，所以表格单独识别、逐格渲染。
// 这里只实现文档实际会用到的语法：标题 / 段落 / 无序列表 / 有序列表 /
// 表格 / 代码块 / 分隔线 / 空行；纯文本正文（旧条目的 • 与 1，列表）也能照常显示。

struct DocMarkdownView: View {
    let markdown: String

    @Environment(\.colorScheme) private var scheme

    private var blocks: [DocMarkdownBlock] {
        DocMarkdownParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: DocMarkdownBlock) -> some View {
        switch block {
        case .text(_, let text):
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))
                .lineSpacing(4)
                .tint(AppTheme.link)
                .fixedSize(horizontal: false, vertical: true)

        case .heading(_, let level, let text):
            Text(text)
                .font(.system(size: level <= 2 ? 14 : 13, weight: .semibold))
                .foregroundColor(AppTheme.ink(scheme))
                .tint(AppTheme.link)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

        case .bullet(_, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                Text(text)
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                    .lineSpacing(4)
                    .tint(AppTheme.link)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .ordered(_, let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(AppTheme.dim(scheme))
                    .monospacedDigit()
                Text(text)
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                    .lineSpacing(4)
                    .tint(AppTheme.link)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .table(_, let header, let rows):
            tableBlock(header: header, rows: rows)

        case .code(_, let code):
            Text(code)
                .font(AppTheme.monoFont)
                .foregroundColor(AppTheme.ink(scheme))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(AppTheme.pearl(scheme))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppTheme.hairline(scheme), lineWidth: 1)
                )

        case .rule:
            Rectangle()
                .fill(AppTheme.hairline(scheme))
                .frame(height: 1)
                .padding(.vertical, 4)

        case .blank:
            Spacer(minLength: 6)
        }
    }

    /// 表格按列对齐；列多到正文栏放不下时整张表横向滚动，不压扁每一列。
    private func tableBlock(header: [AttributedString], rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(header.indices, id: \.self) { column in
                        tableCell(header[column], isHeader: true)
                    }
                }
                Divider()
                    .gridCellColumns(max(1, header.count))
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(header.indices, id: \.self) { column in
                            let cell = column < rows[row].count
                                ? rows[row][column]
                                : AttributedString()
                            tableCell(cell, isHeader: false)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(AppTheme.hairline(scheme), lineWidth: 1)
            )
        }
    }

    private func tableCell(_ text: AttributedString, isHeader: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: isHeader ? .semibold : .regular))
            .foregroundColor(isHeader ? AppTheme.ink(scheme) : AppTheme.dim(scheme))
            .tint(AppTheme.link)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minWidth: 56, maxWidth: 260, alignment: .leading)
    }
}

// MARK: - 块模型

enum DocMarkdownBlock: Identifiable {
    case text(id: Int, text: AttributedString)
    case heading(id: Int, level: Int, text: AttributedString)
    case bullet(id: Int, text: AttributedString)
    case ordered(id: Int, number: Int, text: AttributedString)
    case table(id: Int, header: [AttributedString], rows: [[AttributedString]])
    case code(id: Int, code: String)
    case rule(id: Int)
    case blank(id: Int)

    var id: Int {
        switch self {
        case .text(let id, _), .heading(let id, _, _), .bullet(let id, _),
             .ordered(let id, _, _), .table(let id, _, _), .code(let id, _),
             .rule(let id), .blank(let id):
            return id
        }
    }
}

// MARK: - 解析

enum DocMarkdownParser {
    static func parse(_ markdown: String) -> [DocMarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var blocks: [DocMarkdownBlock] = []
        var index = 0
        var nextID = 0

        func takeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }
        func appendBlank() {
            guard !blocks.isEmpty else { return }
            if case .blank? = blocks.last { return }
            blocks.append(.blank(id: takeID()))
        }

        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                appendBlank()
                index += 1
                continue
            }

            // 围栏代码块：整段原样收下，不做行内解析。
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.hasPrefix("```") ? "```" : "~~~"
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(marker) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.code(id: takeID(), code: codeLines.joined(separator: "\n")))
                continue
            }

            // 表格：当前行是表头、下一行是 |---|---| 分隔行才算。
            if trimmed.hasPrefix("|"),
               index + 1 < lines.count,
               isTableDivider(lines[index + 1]) {
                var header = tableCells(trimmed)
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("|") else { break }
                    rows.append(tableCells(row))
                    index += 1
                }
                let width = max(header.count, rows.map(\.count).max() ?? 0)
                if width > header.count {
                    header.append(contentsOf: Array(repeating: "", count: width - header.count))
                }
                let renderedRows = rows.map { row -> [AttributedString] in
                    let padded = row + Array(repeating: "", count: max(0, width - row.count))
                    return padded.map(inline)
                }
                blocks.append(.table(
                    id: takeID(),
                    header: header.map(inline),
                    rows: renderedRows
                ))
                continue
            }

            // 标题：# / ## / ### …
            if let (level, text) = heading(trimmed) {
                blocks.append(.heading(id: takeID(), level: level, text: inline(text)))
                index += 1
                continue
            }

            // 分隔线：--- / ***
            if isRule(trimmed) {
                blocks.append(.rule(id: takeID()))
                index += 1
                continue
            }

            // 无序列表：- / * / +
            if let text = bulletItem(trimmed) {
                blocks.append(.bullet(id: takeID(), text: inline(text)))
                index += 1
                continue
            }

            // 有序列表：1. / 2)
            if let (number, text) = orderedItem(trimmed) {
                blocks.append(.ordered(id: takeID(), number: number, text: inline(text)))
                index += 1
                continue
            }

            blocks.append(.text(id: takeID(), text: inline(lines[index])))
            index += 1
        }

        return blocks
    }

    static func inline(_ text: String) -> AttributedString {
        guard !text.isEmpty else { return AttributedString() }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: text, options: options))
            ?? AttributedString(text)
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let hashes = trimmed.prefix { $0 == "#" }
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        var body = String(rest).trimmingCharacters(in: .whitespaces)
        if body.hasSuffix("#") {
            body = String(body.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return (hashes.count, body)
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func bulletItem(_ line: String) -> String? {
        guard line.count >= 2,
              let first = line.first,
              "-*+".contains(first),
              line[line.index(after: line.startIndex)] == " "
        else { return nil }
        return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    private static func orderedItem(_ line: String) -> (Int, String)? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, let number = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let separator = rest.first, separator == "." || separator == ")" else { return nil }
        let after = rest.dropFirst()
        guard after.first == " " else { return nil }
        return (number, after.trimmingCharacters(in: .whitespaces))
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") || trimmed.hasSuffix("|"),
              trimmed.contains("-") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func tableCells(_ line: String) -> [String] {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        return body
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
