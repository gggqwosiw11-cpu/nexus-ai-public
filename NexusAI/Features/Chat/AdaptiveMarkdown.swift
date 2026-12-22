import SwiftUI
import SwiftStreamingMarkdown

/// Renders ordinary markdown with the pinned renderer and adapts GFM tables to the chat width.
struct AdaptiveMarkdown: View {
    let blocks: [Block]
    let config: MarkdownRenderConfig
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: config.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .markdown(let source):
                    if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        CachedMarkdown(text: source, config: config)
                    }
                case .plot(let plot):
                    ChatPlotView(plot: plot)
                case .table(let table):
                    tableView(table)
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func tableView(_ table: Table) -> some View {
        let font = config.tableStyle.textFonts.normal
        let weights = Self.columnWeights(headers: table.headers, rows: table.rows)
        let minimum = min(90, max(62, font.pointSize * 4.5))
        let extra = max(0, width - minimum * CGFloat(weights.count))
        let total = weights.reduce(0, +)
        let widths = weights.map { minimum + extra * CGFloat($0 / total) }
        let stacked = weights.count > 3 || width < minimum * CGFloat(weights.count) || font.pointSize > 22
        return VStack(alignment: .leading, spacing: 0) {
            if stacked && !table.rows.isEmpty {
                ForEach(table.rows.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(table.headers.indices, id: \.self) { column in
                            let heading = table.headers[column]
                            let value = table.rows[index][column]
                            if font.pointSize > 22 || width < 260 {
                                VStack(alignment: .leading, spacing: 2) {
                                    cell(heading, header: true)
                                    cell(value)
                                }
                            } else {
                                HStack(alignment: .top, spacing: 8) {
                                    cell(heading, header: true).frame(width: width * 0.31, alignment: .leading)
                                    cell(value)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(config.tableStyle.headerBackgroundColor.opacity(index.isMultiple(of: 2) ? 0.45 : 0.2))
                    .overlay(alignment: .bottom) { divider }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("adaptiveMarkdownRow_\(index)")
                }
            } else if stacked {
                ForEach(table.headers.indices, id: \.self) { cell(table.headers[$0], header: true).padding(6) }
            } else {
                row(table.headers, widths: widths, header: true)
                ForEach(table.rows.indices, id: \.self) { index in
                    row(table.rows[index], widths: widths, header: false)
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(config.tableStyle.borderColor, lineWidth: 0.7))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adaptiveMarkdownTable")
    }

    private var divider: some View {
        Rectangle().fill(config.tableStyle.borderColor).frame(height: 0.5)
    }

    private func row(_ values: [String], widths: [CGFloat], header: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(values.indices, id: \.self) { column in
                cell(values[column], header: header)
                    .padding(6)
                    .frame(width: widths[column], alignment: .leading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .overlay(alignment: .trailing) {
                        if column + 1 < values.count { Rectangle().fill(config.tableStyle.borderColor).frame(width: 0.5) }
                    }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(header ? config.tableStyle.headerBackgroundColor : .clear)
        .overlay(alignment: .bottom) { divider }
    }

    private func cell(_ source: String, header: Bool = false) -> some View {
        TableCell(source: source, header: header, style: config.tableStyle).equatable()
    }

    private struct TableCell: View, Equatable {
        let source: String
        let header: Bool
        let style: MarkdownRenderConfig.MarkdownTableTextStyle

        var body: some View {
            let value = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(source)
            Text(value)
                .font(Font(style.textFonts.normal)).fontWeight(header ? .semibold : nil)
                .foregroundStyle(header ? style.headerTextColor : style.regularTextColor)
                .lineLimit(nil).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    static func tableBlocks(in text: String) -> [Block]? {
        guard (text.utf8.contains(124) && text.contains("-")) || text.contains("```") || text.contains("~~~") || text.contains("→") else { return nil }
        let blocks = parse(text)
        for case .plot in blocks { return blocks }
        for case .table in blocks { return blocks }
        return nil
    }

    static func columnWeights(headers: [String], rows: [[String]]) -> [Double] {
        guard !headers.isEmpty else { return [] }
        var lengths = headers.map(\.count)
        for row in rows {
            for index in row.indices where index < lengths.count {
                lengths[index] = max(lengths[index], row[index].count)
            }
        }
        return lengths.map { min(3, max(1, sqrt(Double($0) / 8))) }
    }

    enum Block { case markdown(String), table(Table), plot(ChatPlot) }
    struct Table { let headers: [String]; let rows: [[String]] }

    static func parse(_ text: String) -> [Block] {
        guard text.utf8.contains(124) || text.contains("```") || text.contains("~~~") || text.contains("→") else { return [.markdown(text)] }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Block] = [], prose: [String] = [], index = 0, fence: Character?
        func flush() { if !prose.isEmpty { result.append(.markdown(prose.joined(separator: "\n"))); prose = [] } }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, (marker == "`" || marker == "~"), trimmed.prefix(while: { $0 == marker }).count >= 3 {
                let delimiter = String(trimmed.prefix(while: { $0 == marker }))
                let language = trimmed.dropFirst(delimiter.count).trimmingCharacters(in: .whitespaces).lowercased()
                if fence == nil, ["chart", "plot", "json", "text", ""].contains(language),
                   let end = lines[(index+1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == delimiter }),
                   let plot = ChatPlot.decode(lines[(index+1)..<end].joined(separator: "\n"), language: language) {
                    flush()
                    result.append(.plot(plot))
                    index = end + 1
                    continue
                }
                if fence == nil { fence = marker } else if marker == fence { fence = nil }
                prose.append(line); index += 1; continue
            }
            if fence == nil, index + 1 < lines.count, let headers = cells(line), isSeparator(lines[index + 1]), headers.count == cells(lines[index + 1])?.count {
                flush()
                index += 2
                var rows: [[String]] = []
                while index < lines.count, var parsed = cells(lines[index]) {
                    if parsed.count < headers.count { parsed += Array(repeating: "", count: headers.count - parsed.count) }
                    rows.append(Array(parsed.prefix(headers.count)))
                    index += 1
                }
                result.append(.table(Table(headers: headers, rows: rows)))
                continue
            }
            prose.append(line); index += 1
        }
        flush()
        if text.contains("→"), !text.contains("```"), !text.contains("~~~") {
            return result.flatMap { block -> [Block] in
                guard case .markdown(let source) = block else { return [block] }
                return directionalPlots(source)
            }
        }
        return result
    }

    private static func isSeparator(_ line: String) -> Bool {
        guard let values = cells(line), !values.isEmpty else { return false }
        return values.allSatisfy { value in
            let normalized = value.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !normalized.isEmpty && normalized.allSatisfy { $0 == "-" }
        }
    }

    private static func cells(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var output: [String] = [], current = "", escaped = false, codeTicks = 0
        for character in line {
            if escaped {
                if character != "|" { current.append("\\") }
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" { escaped = true; continue }
            if character == "`" { codeTicks = codeTicks == 0 ? 1 : 0; current.append(character); continue }
            if character == "|" && codeTicks == 0 { output.append(current.trimmingCharacters(in: .whitespaces)); current = "" }
            else { current.append(character) }
        }
        if escaped { current.append("\\") }
        output.append(current.trimmingCharacters(in: .whitespaces))
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("|") { output.removeFirst() }
        if output.last == "", line.trimmingCharacters(in: .whitespaces).hasSuffix("|") { output.removeLast() }
        return !output.isEmpty ? output : nil
    }
}

/// Reuse laid-out text when a LazyVStack row comes back on screen.
private struct CachedMarkdown: View {
    private final class Entry {
        let config: MarkdownRenderConfig
        let document: RenderableDocument
        init(_ config: MarkdownRenderConfig, _ document: RenderableDocument) {
            self.config = config
            self.document = document
        }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 96
        cache.totalCostLimit = 2 * 1024 * 1024 // Source bytes, prior to rendering.
        return cache
    }()

    let text: String
    let config: MarkdownRenderConfig
    @State private var rendered: (request: Request, document: RenderableDocument)?

    var body: some View {
        let entry = Self.cache.object(forKey: text as NSString)
        let hit = entry?.config == config ? entry?.document : nil
        let request = Request(text: text, config: config)
        Group {
            if let document = hit ?? (rendered?.request == request ? rendered?.document : nil) {
                DocumentView(renderableDocument: document, config: config)
            } else {
                // A zero-height placeholder makes the scroll view discard whole screens of history.
                Text(verbatim: text)
                    .font(Font(config.paragraphStyle.textFonts.normal))
                    .foregroundStyle(config.paragraphStyle.textColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: request) {
            if let hit { rendered = (request, hit); return }
            let parsed = await MarkdownParserImpl().parse(text: text, config: config)
            guard !Task.isCancelled else { return }
            Self.cache.setObject(Entry(config, parsed), forKey: text as NSString, cost: text.utf8.count)
            rendered = (request, parsed)
        }
    }

    private struct Request: Equatable {
        let text: String
        let config: MarkdownRenderConfig
    }
}
