import SwiftUI

struct MeetingNotesMarkdownDocument: Equatable, Sendable {
    enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case unorderedList([String])
        case table(headers: [String], rows: [[String]])
    }

    let blocks: [Block]

    init(markdown: String) {
        self.blocks = Self.parse(MeetingNotesMarkdown.standalone(markdown))
    }

    private static func parse(_ markdown: String) -> [Block] {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [Block] = []
        var index = 0

        while index < lines.count {
            if lines[index].markdownTrimmed.isEmpty {
                index += 1
                continue
            }

            if let heading = self.heading(from: lines[index]) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if self.isListItem(lines[index]) {
                var items: [String] = []
                while index < lines.count, self.isListItem(lines[index]) {
                    items.append(String(lines[index].markdownTrimmed.dropFirst(2)).markdownTrimmed)
                    index += 1
                }
                blocks.append(.unorderedList(items))
                continue
            }

            if index + 1 < lines.count,
               let headers = self.tableCells(from: lines[index]),
               self.isTableSeparator(lines[index + 1])
            {
                index += 2
                var rows: [[String]] = []
                while index < lines.count,
                      !lines[index].markdownTrimmed.isEmpty,
                      let cells = self.tableCells(from: lines[index])
                {
                    rows.append(cells)
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            var paragraphLines: [String] = []
            while index < lines.count, !lines[index].markdownTrimmed.isEmpty {
                if !paragraphLines.isEmpty,
                   self.heading(from: lines[index]) != nil || self.isListItem(lines[index])
                {
                    break
                }
                paragraphLines.append(lines[index].markdownTrimmed)
                index += 1
            }
            blocks.append(.paragraph(paragraphLines.joined(separator: " ")))
        }

        return blocks
    }

    private static func heading(from line: String) -> (level: Int, text: String)? {
        let line = line.markdownTrimmed
        let level = line.prefix { $0 == "#" }.count
        guard (1 ... 6).contains(level),
              line.count > level,
              line[line.index(line.startIndex, offsetBy: level)].isWhitespace
        else {
            return nil
        }
        return (level, String(line.dropFirst(level)).markdownTrimmed)
    }

    private static func isListItem(_ line: String) -> Bool {
        let line = line.markdownTrimmed
        return line.hasPrefix("- ") || line.hasPrefix("* ")
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        guard let cells = self.tableCells(from: line), !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let marker = cell.markdownTrimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return marker.count >= 3 && marker.allSatisfy { $0 == "-" }
        }
    }

    private static func tableCells(from line: String) -> [String]? {
        let line = line.markdownTrimmed
        guard line.hasPrefix("|"), line.hasSuffix("|") else { return nil }

        var cells: [String] = []
        var current = ""
        var isEscaped = false
        for character in line.dropFirst().dropLast() {
            if character == "|", !isEscaped {
                cells.append(current.markdownTrimmed)
                current = ""
            } else {
                current.append(character)
            }
            if character == "\\", !isEscaped {
                isEscaped = true
            } else {
                isEscaped = false
            }
        }
        cells.append(current.markdownTrimmed)
        return cells
    }
}

struct MeetingNotesMarkdownView: View {
    private let document: MeetingNotesMarkdownDocument

    init(markdown: String) {
        self.document = MeetingNotesMarkdownDocument(markdown: markdown)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(Array(self.document.blocks.enumerated()), id: \.offset) { _, block in
                self.view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MeetingNotesMarkdownDocument.Block) -> some View {
        switch block {
        case let .heading(level, text):
            MeetingNotesInlineMarkdown(text: text)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline.weight(.semibold))
                .padding(.top, 4)
        case let .paragraph(text):
            MeetingNotesInlineMarkdown(text: text)
                .font(.body)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case let .unorderedList(items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 5, height: 5)
                        MeetingNotesInlineMarkdown(text: item)
                            .font(.body)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .table(headers, rows):
            MeetingNotesMarkdownTable(headers: headers, rows: rows)
        }
    }
}

private struct MeetingNotesMarkdownTable: View {
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(self.rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 8) {
                    if let action = row.first {
                        self.field(
                            label: self.headers.first ?? "Action",
                            value: action,
                            prominent: true
                        )
                    }

                    if row.count > 1 {
                        HStack(alignment: .top, spacing: 18) {
                            ForEach(Array(row.dropFirst().enumerated()), id: \.offset) { index, value in
                                self.field(
                                    label: self.headers[safe: index + 1] ?? "",
                                    value: value,
                                    prominent: false
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.09))
                )
            }
        }
    }

    private func field(label: String, value: String, prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MeetingNotesInlineMarkdown(text: label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            MeetingNotesInlineMarkdown(text: value)
                .font(prominent ? .body.weight(.medium) : .callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MeetingNotesInlineMarkdown: View {
    let text: String

    var body: some View {
        if let attributed = try? AttributedString(
            markdown: self.text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            Text(attributed)
        } else {
            Text(self.text)
        }
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        self.indices.contains(index) ? self[index] : nil
    }
}

private extension String {
    var markdownTrimmed: String {
        self.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
