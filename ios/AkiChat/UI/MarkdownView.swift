import SwiftUI
import UIKit

struct StreamingMarkdownView: View {
    let source: String
    let size: Double
    var body: some View {
        MarkdownView(source: source, size: size, cacheResult: false, streaming: true)
    }
}

struct MarkdownBlock: Identifiable, Equatable {
    enum Kind: Equatable { case paragraph, heading(Int), quote, code(String), table }
    var id: Int
    var kind: Kind
    var text: String
}
enum MarkdownParser {
    private static let tableSeparator = try! NSRegularExpression(pattern: "^\\|?:?-+:?(?:\\|:?-+:?)*\\|?$")
    private static let orderedList = try! NSRegularExpression(pattern: "^(\\s*)(\\d+[.)])\\s+(.*)$")
    private static func isTableSeparator(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.contains("|") && compact.contains("-") else { return false }
        return tableSeparator.firstMatch(in: compact, range: NSRange(location: 0, length: (compact as NSString).length)) != nil
    }
    private static func fenceMarker(_ line: String) -> (char: Character, count: Int, rest: String)? {
        // Only the first four spaces matter. Avoid full Unicode String.count scans
        // on every ordinary line or long line inside a code fence.
        let indent = line.prefix(4).prefix(while: { $0 == " " }).count
        guard indent <= 3 else { return nil }
        let trimmed = line.dropFirst(indent)
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        return (first, count, String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces))
    }
    static func blocks(_ source: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = [], lines: [String] = [], quoteLines: [String] = []
        var codeFence: (char: Character, count: Int, language: String)?
        func append(_ kind: MarkdownBlock.Kind, _ text: String) {
            guard !text.isEmpty else { return }
            result.append(MarkdownBlock(id: result.count, kind: kind, text: text))
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            append(.quote, quoteLines.joined(separator: "\n"))
            quoteLines = []
        }
        func flush() {
            flushQuote()
            guard !lines.isEmpty else { return }
            var index = 0
            var paragraph: [String] = []
            func emitParagraph() {
                guard !paragraph.isEmpty else { return }
                append(.paragraph, paragraph.joined(separator: "\n"))
                paragraph = []
            }
            while index < lines.count {
                if index + 1 < lines.count, lines[index].contains("|"), isTableSeparator(lines[index + 1]) {
                    emitParagraph()
                    var tableEnd = index + 2
                    while tableEnd < lines.count && lines[tableEnd].contains("|") { tableEnd += 1 }
                    append(.table, lines[index..<tableEnd].joined(separator: "\n"))
                    index = tableEnd
                } else {
                    paragraph.append(lines[index])
                    index += 1
                }
            }
            emitParagraph()
            lines = []
        }
        for line in source.components(separatedBy: .newlines) {
            if let fence = fenceMarker(line) {
                if let open = codeFence {
                    if fence.char == open.char && fence.count >= open.count && fence.rest.isEmpty {
                        append(.code(open.language), lines.joined(separator: "\n"))
                        lines = []; codeFence = nil
                        continue
                    }
                } else if !(fence.char == "`" && fence.rest.contains("`")) {
                    flush()
                    codeFence = (fence.char, fence.count, fence.rest)
                    continue
                }
            }
            if codeFence != nil { lines.append(line); continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }
            if line.hasPrefix("> ") || line == ">" {
                if !lines.isEmpty { flush() }
                quoteLines.append(line == ">" ? "" : String(line.dropFirst(2)))
                continue
            }
            flushQuote()
            let level = line.prefix(while: { $0 == "#" }).count
            if level > 0 && level <= 6 && line.dropFirst(level).hasPrefix(" ") {
                flush(); append(.heading(level), String(line.dropFirst(level + 1)))
                continue
            }
            let leadingSpaces = line.prefix(while: { $0 == " " }).count
            let stripped = String(line.dropFirst(leadingSpaces))
            if stripped.hasPrefix("- ") || stripped.hasPrefix("* ") || stripped.hasPrefix("+ ") {
                flush()
                let indent = String(repeating: "  ", count: min(3, leadingSpaces / 2))
                append(.paragraph, indent + "• " + String(stripped.dropFirst(2)))
                continue
            }
            let nsLine = line as NSString
            if let match = orderedList.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)) {
                flush()
                let spaces = nsLine.substring(with: match.range(at: 1)).count
                let marker = nsLine.substring(with: match.range(at: 2))
                let content = nsLine.substring(with: match.range(at: 3))
                let indent = String(repeating: "  ", count: min(3, spaces / 2))
                append(.paragraph, indent + marker + " " + content)
                continue
            }
            lines.append(line)
        }
        if let open = codeFence { append(.code(open.language), lines.joined(separator: "\n")) } else { flush() }
        return result
    }
}

final class MarkdownDocument: ObservableObject {
    final class Entry: NSObject { let blocks: [MarkdownBlock]; init(_ blocks: [MarkdownBlock]) { self.blocks = blocks } }
    private static let queue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .userInitiated; return queue
    }()
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>(); cache.totalCostLimit = 12 * 1024 * 1024; cache.countLimit = 96; return cache
    }()
    @Published private(set) var blocks: [MarkdownBlock] = []
    private var request = UUID()
    private var requestedSource: String?
    private var renderedRequest: UUID?
    #if DEBUG
    private(set) var parseSubmissions = 0
    #endif
    private var pending: BlockOperation?
    private var throttleWork: DispatchWorkItem?
    private var lastStreamRender = Date.distantPast
    private let parser: (String) -> [MarkdownBlock]
    init(parser: @escaping (String) -> [MarkdownBlock] = MarkdownParser.blocks) { self.parser = parser }
    func load(_ source: String, cacheResult: Bool = true, streaming: Bool = false) {
        if streaming {
            guard source != requestedSource else { return }
            let elapsed = Date().timeIntervalSince(lastStreamRender)
            if elapsed >= 0.30 {
                throttleWork?.cancel(); throttleWork = nil
                latestStreamSource = nil
                lastStreamRender = Date()
                runParse(source, cacheResult: false)
            } else if throttleWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.throttleWork = nil
                    self.lastStreamRender = Date()
                    if let latest = self.latestStreamSource {
                        self.latestStreamSource = nil
                        self.runParse(latest, cacheResult: false)
                    }
                }
                latestStreamSource = source
                throttleWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, 0.30 - elapsed), execute: work)
            } else {
                latestStreamSource = source
            }
            return
        }
        throttleWork?.cancel(); throttleWork = nil; latestStreamSource = nil
        if renderedRequest == request && source == requestedSource {
            if cacheResult && Self.cache.object(forKey: source as NSString) == nil {
                Self.cache.setObject(Entry(blocks), forKey: source as NSString, cost: source.utf8.count * 3)
            }
            return
        }
        runParse(source, cacheResult: cacheResult)
    }
    private var latestStreamSource: String?
    private func runParse(_ source: String, cacheResult: Bool) {
        pending?.cancel()
        requestedSource = source; let token = UUID(); request = token
        if cacheResult, let cached = Self.cache.object(forKey: source as NSString) { renderedRequest = token; blocks = cached.blocks; return }
        #if DEBUG
        parseSubmissions += 1
        #endif
        let operation = BlockOperation()
        let parser = parser
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let blocks = parser(source)
            guard operation?.isCancelled == false else { return }
            if cacheResult { Self.cache.setObject(Entry(blocks), forKey: source as NSString, cost: source.utf8.count * 3) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.request == token else { return }
                self.renderedRequest = token
                self.blocks = blocks
            }
        }
        pending = operation; Self.queue.addOperation(operation)
    }
    deinit { throttleWork?.cancel(); pending?.cancel() }
}

struct MarkdownView: View {
    let source: String
    let size: Double
    var cacheResult = true
    var streaming = false
    @StateObject private var document = MarkdownDocument()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(document.blocks) { block in MarkdownBlockView(block: block, size: size).equatable() }
        }
        .onAppear { document.load(source, cacheResult: cacheResult, streaming: streaming) }
        .onChange(of: source) { document.load($0, cacheResult: cacheResult, streaming: streaming) }
        .onChange(of: streaming) { document.load(source, cacheResult: cacheResult, streaming: $0) }
    }
}
private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let size: Double
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.block == rhs.block && lhs.size == rhs.size }
    var body: some View {
        switch block.kind {
        case .code(let language): CodeBlockView(language: language, text: block.text, size: size)
        case .heading(let level): NativeRichText(text: block.text, size: size + Double(max(0, 4 - level)) * 2, bold: true, markdown: true)
        case .quote:
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.accent.opacity(0.6)).frame(width: 3)
                NativeRichText(text: block.text, size: size, color: .secondaryLabel, markdown: true)
            }
        case .table: MarkdownTable(text: block.text, size: size)
        case .paragraph: NativeRichText(text: block.text, size: size, markdown: true)
        }
    }
}

/// One line split per render keeps long historical code blocks from repeatedly
/// scanning and allocating the same line array just to show count and preview.
struct CodeBlockDisplay {
    let lineCount: Int
    let isLong: Bool
    let visibleText: String

    init(text: String, expanded: Bool) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        lineCount = lines.count
        let long = lines.count > 26
        isLong = long
        visibleText = long && !expanded ? lines.prefix(20).joined(separator: "\n") : text
    }
}

private struct CodeBlockView: View {
    let language: String
    let text: String
    let size: Double
    @State private var copied = false
    @State private var expanded = false
    var body: some View {
        let display = CodeBlockDisplay(text: text, expanded: expanded)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "代码" : language)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                if display.lineCount > 1 {
                    Text("\(display.lineCount) 行").font(.caption2).foregroundColor(.secondary.opacity(0.75))
                }
                Spacer()
                copyButton
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.codeHeader)
            Divider().opacity(0.35)
            ScrollView(.horizontal, showsIndicators: true) {
                Text(display.visibleText)
                    .font(.system(size: CGFloat(max(12, size - 2)), design: .monospaced))
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
            if display.isLong {
                Divider().opacity(0.35)
                HStack {
                    Button { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } label: {
                        Label(expanded ? "收起代码" : "展开全部（\(display.lineCount) 行）", systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundColor(Theme.accent)
                    }
                    Spacer()
                    copyButton
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.codeHeader.opacity(0.7))
            }
        }
        .background(Theme.codeBackground)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 0.6))
    }
    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption).foregroundColor(copied ? Theme.accent : .secondary)
        }
    }
}
struct MarkdownTable: View {
    let text: String
    let size: Double
    var rows: [[String]] {
        text.components(separatedBy: "\n").enumerated().filter { $0.offset != 1 }.map {
            var cells = $0.element.components(separatedBy: "|")
            if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
            if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
            return cells.map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
    var body: some View {
        let tableRows = rows
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(tableRows.enumerated()), id: \.offset) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.element.enumerated()), id: \.offset) { column in
                            NativeRichText(text: column.element, size: max(12, size - 2), bold: row.offset == 0, markdown: true)
                                .frame(width: 144, alignment: .leading).padding(10)
                        }
                    }.background(row.offset == 0 ? Theme.accent.opacity(0.08) : Theme.card)
                    Divider()
                }
            }
        }.cornerRadius(10)
    }
}

/// iOS 14 UITextView supplies text selection, accessible native text, and tappable links.
struct NativeRichText: View {
    var text: String
    var size: Double
    var color: UIColor = .label
    var bold = false
    var markdown = false
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.colorScheme) private var colorScheme
    @State private var height: CGFloat = 24
    var body: some View {
        GeometryReader { geometry in
            MeasuredText(text: text, size: size, color: color, bold: bold, markdown: markdown,
                         sizeCategory: sizeCategory, colorScheme: colorScheme,
                         width: geometry.size.width, height: $height)
        }.frame(height: height)
    }
}
private struct MeasuredText: UIViewRepresentable {
    let text: String
    let size: Double
    let color: UIColor
    let bold: Bool
    let markdown: Bool
    let sizeCategory: ContentSizeCategory
    let colorScheme: ColorScheme
    let width: CGFloat
    @Binding var height: CGFloat
    final class Coordinator {
        var text = ""
        var size: Double = 0
        var bold = false
        var markdown = false
        var colorScheme: ColorScheme?
        var sizeCategory: ContentSizeCategory?
        var style: UIUserInterfaceStyle = .unspecified
        var category: UIContentSizeCategory = .large
        var width: CGFloat = 0
        var color: UIColor?
        var revision = 0
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false; view.isScrollEnabled = false; view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.linkTextAttributes = [.foregroundColor: UIColor.systemBlue]
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let cache = context.coordinator
        let sameStyle = cache.size == size && cache.bold == bold && cache.markdown == markdown &&
            cache.colorScheme == colorScheme && cache.sizeCategory == sizeCategory &&
            cache.style == view.traitCollection.userInterfaceStyle &&
            cache.category == view.traitCollection.preferredContentSizeCategory && cache.color == color
        let changed = cache.text != text || !sameStyle
        if changed {
            if !markdown && sameStyle && text.hasPrefix(cache.text) {
                let suffix = String(text.dropFirst(cache.text.count))
                view.textStorage.append(InlineMarkdown.render(suffix, size: CGFloat(size), color: color, bold: bold, enabled: false))
            } else {
                view.attributedText = InlineMarkdown.render(text, size: CGFloat(size), color: color, bold: bold, enabled: markdown)
            }
            cache.text = text; cache.size = size; cache.bold = bold; cache.markdown = markdown
            cache.colorScheme = colorScheme; cache.sizeCategory = sizeCategory
            cache.style = view.traitCollection.userInterfaceStyle
            cache.category = view.traitCollection.preferredContentSizeCategory; cache.color = color
        }
        guard width > 1 else { cache.width = 0; return }
        guard changed || abs(cache.width - width) > 0.5 else { return }
        cache.width = width; cache.revision += 1
        let revision = cache.revision
        let measured = ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        if abs(height - measured) > 0.5 {
            DispatchQueue.main.async { if cache.revision == revision { height = measured } }
        }
    }
}
enum InlineMarkdown {
    private static let pattern = "`([^`\n]+)`|\\[([^\\]]+)\\]\\(((?:https?://(?:[^\\s()]+|\\([^\\s()]*\\))+)|(?:mailto:[^\\s)]+))\\)|\\*\\*(.+?)\\*\\*|(?<!\\*)\\*([^*\n]+)\\*(?!\\*)|__([^_\n]+)__|(?<![\\w_])_([^_\n]+)_(?![\\w_])"
    private static let regex = try? NSRegularExpression(pattern: pattern)
    static func render(_ source: String, size: CGFloat, color: UIColor, bold: Bool, enabled: Bool) -> NSAttributedString {
        let metrics = UIFontMetrics(forTextStyle: .body)
        let base = metrics.scaledFont(for: UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular))
        let baseAttributes: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color]
        guard enabled else { return NSAttributedString(string: source, attributes: baseAttributes) }
        // One pass keeps code spans literal and avoids reinterpreting their contents as emphasis.
        guard let regex = regex else { return NSAttributedString(string: source, attributes: baseAttributes) }
        let input = source as NSString
        let result = NSMutableAttributedString(string: "")
        var cursor = 0
        for match in regex.matches(in: source, range: NSRange(location: 0, length: input.length)) {
            if match.range.location > cursor {
                result.append(NSAttributedString(string: input.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), attributes: baseAttributes))
            }
            var attributes = baseAttributes
            var group = 1
            if match.range(at: 1).location != NSNotFound {
                attributes[.font] = metrics.scaledFont(for: UIFont.monospacedSystemFont(ofSize: max(11, size - 1), weight: .regular))
                attributes[.backgroundColor] = UIColor.secondarySystemBackground
            } else if match.range(at: 2).location != NSNotFound {
                group = 2
                let destination = input.substring(with: match.range(at: 3))
                if destination.lowercased().hasPrefix("mailto:") || ToolPolicy.publicURL(destination) != nil {
                    attributes[.link] = destination
                }
            } else {
                group = (4...7).first(where: { match.range(at: $0).location != NSNotFound }) ?? 4
                let rawFont = (group == 4 || group == 6) ? UIFont.boldSystemFont(ofSize: size) : UIFont.italicSystemFont(ofSize: size)
                attributes[.font] = metrics.scaledFont(for: rawFont)
            }
            result.append(NSAttributedString(string: input.substring(with: match.range(at: group)), attributes: attributes))
            cursor = NSMaxRange(match.range)
        }
        if cursor < input.length { result.append(NSAttributedString(string: input.substring(from: cursor), attributes: baseAttributes)) }
        return result
    }
}
