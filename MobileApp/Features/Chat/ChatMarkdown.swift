import SwiftUI

// Block-level Markdown for assistant replies. `Text` only lays out inline Markdown, so headings, lists,
// code fences, quotes and tables are split out here and each one gets its own view.
// Staff messages never come through here: they are shown exactly as typed.

enum ChatMarkdownBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case list([ChatMarkdownItem])
    case code(String)
    case quote(String)
    case table([[String]])
    case rule
}

struct ChatMarkdownItem: Equatable {
    let level: Int
    let marker: String
    let text: String
}

enum ChatMarkdown {
    static func parse(_ source: String) -> [ChatMarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [ChatMarkdownBlock] = []
        var para: [String] = []
        var items: [(indent: Int, marker: String, text: String)] = []

        func flushPara() {
            guard !para.isEmpty else { return }
            blocks.append(.paragraph(para.joined(separator: "\n")))
            para = []
        }
        func flushList() {
            guard !items.isEmpty else { return }
            let indents = Set(items.map(\.indent)).sorted()
            blocks.append(.list(items.map {
                let level = indents.firstIndex(of: $0.indent) ?? 0
                return ChatMarkdownItem(level: level, marker: $0.marker == "•" && level > 0 ? "◦" : $0.marker, text: $0.text)
            }))
            items = []
        }
        func flush() { flushPara(); flushList() }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = fence(trimmed) {
                flush()
                let indent = leadingSpaces(line)
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(fence), t.allSatisfy({ $0 == fence.first }) { break }
                    code.append(dropIndent(lines[i], indent))
                    i += 1
                }
                i += 1  // closing fence; a reply cut off mid-block just ends here
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushPara()
                if !items.isEmpty {
                    // A blank line between two items keeps them in one list.
                    var j = i + 1
                    while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                    if j >= lines.count || listItem(lines[j]) == nil { flushList() }
                }
                i += 1
                continue
            }

            if let (level, text) = heading(trimmed) {
                flush()
                blocks.append(.heading(level, text))
                i += 1
                continue
            }

            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    let rest = t.dropFirst()
                    quoted.append(String(rest.hasPrefix(" ") ? rest.dropFirst() : rest))
                    i += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }

            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flush()
                let header = cells(trimmed)
                var rows = [header]
                i += 2
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, t.contains("|") else { break }
                    var row = Array(cells(t).prefix(header.count))
                    while row.count < header.count { row.append("") }
                    rows.append(row)
                    i += 1
                }
                blocks.append(.table(rows))
                continue
            }

            if let item = listItem(line) {
                flushPara()
                items.append(item)
                i += 1
                continue
            }

            if !items.isEmpty, leadingSpaces(line) >= 2 {
                // Wrapped or indented text under a list item belongs to that item.
                items[items.count - 1].text += "\n" + trimmed
                i += 1
                continue
            }

            flushList()
            para.append(trimmed)
            i += 1
        }
        flush()
        return blocks
    }

    /// Inline formatting and tappable links for one block, with inline code set in a monospaced face.
    static func inline(_ s: String) -> AttributedString {
        var out = ChatFormat.attributed(s, markdown: true)
        for run in out.runs where run.inlinePresentationIntent?.contains(.code) == true {
            out[run.range].swiftUI.font = .system(.callout, design: .monospaced)
            out[run.range].swiftUI.backgroundColor = Color(uiColor: .secondarySystemBackground)
        }
        return out
    }

    // MARK: Line classifiers

    private static func leadingSpaces(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static func dropIndent(_ line: String, _ indent: Int) -> String {
        var rest = Substring(line)
        var left = indent
        while left > 0, rest.first == " " {
            rest = rest.dropFirst()
            left -= 1
        }
        return String(rest)
    }

    private static func fence(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private static func heading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let chars = trimmed.filter { $0 != " " }
        guard chars.count >= 3, let first = chars.first, "-*_".contains(first) else { return false }
        return chars.allSatisfy { $0 == first }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|:- ".contains($0) }
    }

    private static func cells(_ trimmed: String) -> [String] {
        var row = Substring(trimmed)
        if row.hasPrefix("|") { row = row.dropFirst() }
        if row.hasSuffix("|") { row = row.dropLast() }
        // Split on pipes, except inside `code` (shell pipelines) or after a backslash.
        var out: [String] = []
        var cell = ""
        var inCode = false
        var escaped = false
        for ch in row {
            if escaped {
                cell.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|", !inCode {
                out.append(cell)
                cell = ""
            } else {
                if ch == "`" { inCode.toggle() }
                cell.append(ch)
            }
        }
        out.append(cell)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !isRule(trimmed) else { return nil }
        let indent = leadingSpaces(line)

        if let first = trimmed.first, "-*+".contains(first), trimmed.dropFirst().first == " " {
            var text = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            var marker = "•"
            for (box, symbol) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(box) {
                marker = symbol
                text = String(text.dropFirst(box.count))
            }
            return (indent, marker, text)
        }

        let digits = trimmed.prefix(while: \.isNumber)
        guard (1...9).contains(digits.count) else { return nil }
        let rest = trimmed.dropFirst(digits.count)
        guard let delimiter = rest.first, ".)".contains(delimiter), rest.dropFirst().first == " " else { return nil }
        return (indent, "\(digits).", rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }
}

struct ChatMarkdownView: View {
    private let blocks: [ChatMarkdownBlock]

    init(_ source: String) { blocks = ChatMarkdown.parse(source) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(for: block) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: ChatMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(ChatMarkdown.inline(text))
                .font(level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
                

        case .paragraph(let text):
            Text(ChatMarkdown.inline(text))

        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(ChatMarkdown.inline(item.text))
                    }
                    .padding(.leading, CGFloat(item.level) * 18)
                }
            }

        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))

        case .quote(let text):
            ChatMarkdownView(text)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 3)
                }

        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(ChatMarkdown.inline(cell))
                                    .font(index == 0 ? .footnote.weight(.semibold) : .footnote)
                                    .frame(maxWidth: 220, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    
                            }
                        }
                        if index == 0 { Divider() }
                    }
                }
                .padding(10)
            }
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))

        case .rule:
            Divider()
        }
    }
}
