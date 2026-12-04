import UIKit

/// A box of formatted code placed on a note's page.
struct CodeBlock: Identifiable, Codable, Equatable {
    var id = UUID()
    var language: CodeLanguage
    var code: String
    /// Top-left corner, in canvas content coordinates (the same space as the ink).
    var origin: CGPoint
    var createdAt = Date()
}

/// What `<note id>.code.json` holds: the note's code boxes, kept beside its ink.
struct CodeBlocksFile: Codable {
    var version = 1
    var blocks: [CodeBlock]
}

/// Colors for code boxes on white or black paper.
struct CodeTheme {
    let background: UIColor
    let border: UIColor
    let header: UIColor
    let text: UIColor
    let keyword: UIColor
    let type: UIColor
    let string: UIColor
    let number: UIColor
    let comment: UIColor
    let directive: UIColor
    let function: UIColor
    let lineNumber: UIColor

    static func theme(for appearance: PaperAppearance) -> CodeTheme {
        appearance == .dark ? .dark : .light
    }

    static let light = CodeTheme(
        background: UIColor(red: 0.965, green: 0.969, blue: 0.976, alpha: 1),
        border: UIColor(white: 0.80, alpha: 1),
        header: UIColor(white: 0.42, alpha: 1),
        text: UIColor(red: 0.12, green: 0.14, blue: 0.16, alpha: 1),
        keyword: UIColor(red: 0.66, green: 0.13, blue: 0.56, alpha: 1),
        type: UIColor(red: 0.42, green: 0.22, blue: 0.68, alpha: 1),
        string: UIColor(red: 0.77, green: 0.10, blue: 0.09, alpha: 1),
        number: UIColor(red: 0.11, green: 0.20, blue: 0.81, alpha: 1),
        comment: UIColor(red: 0.37, green: 0.45, blue: 0.40, alpha: 1),
        directive: UIColor(red: 0.55, green: 0.33, blue: 0.10, alpha: 1),
        function: UIColor(red: 0.16, green: 0.42, blue: 0.46, alpha: 1),
        lineNumber: UIColor(white: 0.62, alpha: 1)
    )

    static let dark = CodeTheme(
        background: UIColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1),
        border: UIColor(white: 0.30, alpha: 1),
        header: UIColor(white: 0.62, alpha: 1),
        text: UIColor(white: 0.90, alpha: 1),
        keyword: UIColor(red: 0.99, green: 0.42, blue: 0.69, alpha: 1),
        type: UIColor(red: 0.82, green: 0.70, blue: 1.00, alpha: 1),
        string: UIColor(red: 0.99, green: 0.50, blue: 0.44, alpha: 1),
        number: UIColor(red: 0.85, green: 0.79, blue: 0.49, alpha: 1),
        comment: UIColor(red: 0.50, green: 0.60, blue: 0.53, alpha: 1),
        directive: UIColor(red: 0.99, green: 0.63, blue: 0.31, alpha: 1),
        function: UIColor(red: 0.40, green: 0.76, blue: 0.70, alpha: 1),
        lineNumber: UIColor(white: 0.42, alpha: 1)
    )
}

/// Syntax coloring for code boxes.
enum CodeHighlighter {
    static func highlight(_ code: String, language: CodeLanguage, theme: CodeTheme,
                          attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var base = attributes
        base[.foregroundColor] = theme.text
        let result = NSMutableAttributedString(string: code, attributes: base)
        guard language != .plainText else { return result }

        let u = Array(code.utf16)
        let n = u.count
        func paint(_ start: Int, _ end: Int, _ color: UIColor) {
            guard end > start else { return }
            result.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
        }
        func at(_ marker: String, _ index: Int) -> Bool {
            let m = Array(marker.utf16)
            guard !m.isEmpty, index + m.count <= n else { return false }
            for k in 0..<m.count where u[index + k] != m[k] { return false }
            return true
        }
        func endOfLine(_ index: Int) -> Int {
            var j = index
            while j < n, u[j] != 10 { j += 1 }
            return j
        }
        func isWordUnit(_ c: UInt16) -> Bool {
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
        }
        func isLetterUnit(_ c: UInt16) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
        }
        func isDigitUnit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        func followsWord(_ index: Int) -> Bool {
            guard index > 0 else { return false }
            let p = u[index - 1]
            return isWordUnit(p) || p == 41 || p == 93 || p == 39
        }
        /// The end (after `>`) of a header name like `<avr/io.h>` starting at `index`.
        func includeEnd(_ index: Int) -> Int? {
            var j = index + 1
            while j < n, isWordUnit(u[j]) || u[j] == 46 || u[j] == 47 || u[j] == 45 || u[j] == 43 { j += 1 }
            return j > index + 1 && j < n && u[j] == 62 ? j + 1 : nil
        }
        let hasIncludes = language == .c || language == .cpp

        let quote: UInt16 = 39
        let delimiters = Set(language.stringDelimiters.compactMap { $0.utf16.first })
        let directive = language.directivePrefix?.utf16.first
        let isVerilog = language == .verilog || language == .systemVerilog
        let isAssembly = language.blockStyle == .assembly
        let keywords = language.keywords
        let types = language.types

        var i = 0
        var atLineStart = true
        while i < n {
            let c = u[i]
            if c == 10 {
                atLineStart = true
                i += 1
                continue
            }
            if c == 32 || c == 9 {
                i += 1
                continue
            }
            let wasLineStart = atLineStart
            atLineStart = false

            if language.lineComments.contains(where: { at($0, i) }) {
                let end = endOfLine(i)
                paint(i, end, theme.comment)
                i = end
                continue
            }
            if let block = language.blockComment, at(block.open, i) {
                var j = i + block.open.utf16.count
                while j < n, !at(block.close, j) { j += 1 }
                j = min(n, j + block.close.utf16.count)
                paint(i, j, theme.comment)
                i = j
                continue
            }
            if let directive, c == directive {
                if directive == 35 {
                    if wasLineStart {
                        var j = i + 1
                        while j < n, u[j] == 32 || u[j] == 9 { j += 1 }
                        let wordStart = j
                        while j < n, isWordUnit(u[j]) { j += 1 }
                        let word = String(decoding: u[wordStart..<j], as: UTF16.self)
                        if ["include", "import", "include_next"].contains(word) {
                            // `#include <avr/io.h>`: the directive, then the file like a string.
                            paint(i, j, theme.directive)
                            var k = j
                            while k < n, u[k] == 32 || u[k] == 9 { k += 1 }
                            if k < n, u[k] == 60, let close = includeEnd(k) {
                                paint(k, close, theme.string)
                                i = close
                            } else {
                                i = j
                            }
                            continue
                        }
                        // `#define F_CPU 16000000UL`: the whole line.
                        let end = endOfLine(i)
                        paint(i, end, theme.directive)
                        i = end
                        continue
                    }
                } else if i + 1 < n, isLetterUnit(u[i + 1]), i == 0 || !isWordUnit(u[i - 1]) {
                    var j = i + 1
                    while j < n, isWordUnit(u[j]) { j += 1 }
                    paint(i, j, theme.directive)
                    i = j
                    continue
                }
            }
            if hasIncludes, wasLineStart, c == 60, let close = includeEnd(i) {
                // A header name alone on its line (`<avr/io.h>` written without `#include`).
                var k = close
                while k < n, u[k] == 32 || u[k] == 9 { k += 1 }
                if k == n || u[k] == 10 {
                    paint(i, close, theme.string)
                    i = close
                    continue
                }
            }
            if c == quote, language == .vhdl || language == .rust, i + 2 < n, u[i + 2] == quote, !followsWord(i) {
                paint(i, i + 3, theme.string)
                i += 3
                continue
            }
            if delimiters.contains(c), !(c == quote && followsWord(i)) {
                var j = i + 1
                while j < n, u[j] != 10 {
                    if u[j] == 92 { j += 2; continue }
                    if u[j] == c { j += 1; break }
                    j += 1
                }
                j = min(j, n)
                paint(i, j, theme.string)
                i = j
                continue
            }
            let hexDollar = isAssembly && c == 36 && i + 1 < n && isWordUnit(u[i + 1])
            if isDigitUnit(c) || hexDollar {
                var j = i + 1
                while j < n, isWordUnit(u[j]) || u[j] == 46 { j += 1 }
                if isVerilog, j < n, u[j] == quote {
                    j += 1
                    while j < n, isWordUnit(u[j]) || u[j] == 63 { j += 1 }
                }
                paint(i, j, theme.number)
                i = j
                continue
            }
            if isVerilog, c == quote, i + 1 < n, isLetterUnit(u[i + 1]) {
                var j = i + 1
                while j < n, isWordUnit(u[j]) || u[j] == 63 { j += 1 }
                paint(i, j, theme.number)
                i = j
                continue
            }
            if isLetterUnit(c) || (isVerilog && c == 36) {
                var j = i + 1
                while j < n, isWordUnit(u[j]) { j += 1 }
                let word = String(decoding: u[i..<j], as: UTF16.self)
                let key = language.isCaseSensitive ? word : word.lowercased()
                var next = j
                while next < n, u[next] == 32 { next += 1 }
                if keywords.contains(key) {
                    paint(i, j, theme.keyword)
                } else if types.contains(key) {
                    paint(i, j, theme.type)
                } else if word.hasPrefix("$") || (next < n && u[next] == 40) {
                    paint(i, j, theme.function)
                } else if isAssembly, wasLineStart, next < n, u[next] == 58 {
                    // An assembly label.
                    paint(i, j, theme.function)
                }
                i = j
                continue
            }
            i += 1
        }
        return result
    }
}

/// Size and drawing of code boxes. The same routine draws them on the canvas, in PDFs and in
/// thumbnails, so they always match.
enum CodeBlockRenderer {
    static let baseFontSize: CGFloat = 16
    static let minimumFontSize: CGFloat = 9
    static let padding: CGFloat = 12
    static let headerHeight: CGFloat = 26
    static let minimumWidth: CGFloat = 200
    static let cornerRadius: CGFloat = 10
    /// Boxes stay this far inside the page's left and right edges.
    static let pageMargin: CGFloat = 16

    struct Layout {
        let size: CGSize
        let fontSize: CGFloat
        let lineHeight: CGFloat
        let gutterWidth: CGFloat
        let lines: [String]
    }

    static func font(ofSize size: CGFloat) -> UIFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func lines(of code: String) -> [String] {
        let lines = code.replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        return lines.isEmpty ? [""] : lines
    }

    private static func characterWidth(_ size: CGFloat) -> CGFloat {
        ("M" as NSString).size(withAttributes: [.font: font(ofSize: size)]).width
    }

    private static func gutterWidth(lineCount: Int, characterWidth: CGFloat) -> CGFloat {
        CGFloat(max(2, String(lineCount).count)) * characterWidth + 14
    }

    /// Long lines shrink the font (never below `minimumFontSize`) so the box fits the page width.
    static func layout(for block: CodeBlock) -> Layout {
        let rows = lines(of: block.code)
        let columns = max(1, rows.map(\.count).max() ?? 1)
        let available = CanvasMetrics.pageWidth - 2 * pageMargin

        func width(at size: CGFloat) -> CGFloat {
            let char = characterWidth(size)
            let gutter = gutterWidth(lineCount: rows.count, characterWidth: char)
            return max(minimumWidth, 2 * padding + gutter + CGFloat(columns) * char)
        }

        var fontSize = baseFontSize
        while fontSize > minimumFontSize, width(at: fontSize) > available {
            fontSize -= 0.5
        }
        let char = characterWidth(fontSize)
        let lineHeight = ceil(font(ofSize: fontSize).lineHeight * 1.2)
        let size = CGSize(width: ceil(min(available, width(at: fontSize))),
                          height: ceil(headerHeight + padding * 0.6 + CGFloat(rows.count) * lineHeight + padding * 0.8))
        return Layout(size: size, fontSize: fontSize, lineHeight: lineHeight,
                      gutterWidth: gutterWidth(lineCount: rows.count, characterWidth: char), lines: rows)
    }

    static func frame(of block: CodeBlock) -> CGRect {
        CGRect(origin: block.origin, size: layout(for: block).size)
    }

    /// Keeps a box on the page: inside the left and right margins and below the top.
    static func clampedOrigin(_ origin: CGPoint, size: CGSize) -> CGPoint {
        let maxX = max(pageMargin, CanvasMetrics.pageWidth - pageMargin - size.width)
        return CGPoint(x: min(max(pageMargin, origin.x), maxX), y: max(pageMargin, origin.y))
    }

    /// Draws a code box with its top-left corner at `origin`, into the current UIKit context.
    static func draw(_ block: CodeBlock, at origin: CGPoint, appearance: PaperAppearance, isSelected: Bool = false) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let metrics = layout(for: block)
        let theme = CodeTheme.theme(for: appearance)
        let rect = CGRect(origin: origin, size: metrics.size)

        context.saveGState()
        defer { context.restoreGState() }

        let box = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: cornerRadius)
        theme.background.setFill()
        box.fill()

        let headerFont = UIFont.systemFont(ofSize: 11, weight: .semibold)
        let title = block.language.displayName.uppercased() as NSString
        title.draw(at: CGPoint(x: rect.minX + padding, y: rect.minY + (headerHeight - headerFont.lineHeight) / 2),
                   withAttributes: [.font: headerFont, .foregroundColor: theme.header, .kern: 0.6])

        let separatorY = rect.minY + headerHeight
        context.setStrokeColor(theme.border.cgColor)
        context.setLineWidth(0.75)
        context.move(to: CGPoint(x: rect.minX, y: separatorY))
        context.addLine(to: CGPoint(x: rect.maxX, y: separatorY))
        context.strokePath()

        context.saveGState()
        box.addClip()
        let codeFont = font(ofSize: metrics.fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = metrics.lineHeight
        paragraph.maximumLineHeight = metrics.lineHeight
        paragraph.lineBreakMode = .byClipping
        let numberParagraph = NSMutableParagraphStyle()
        numberParagraph.setParagraphStyle(paragraph)
        numberParagraph.alignment = .right

        let top = separatorY + padding * 0.6
        let textHeight = CGFloat(metrics.lines.count) * metrics.lineHeight + metrics.lineHeight
        let numbers = (1...metrics.lines.count).map { String($0) }.joined(separator: "\n") as NSString
        numbers.draw(with: CGRect(x: rect.minX + padding / 2, y: top, width: metrics.gutterWidth - 4, height: textHeight),
                     options: [.usesLineFragmentOrigin],
                     attributes: [.font: codeFont, .paragraphStyle: numberParagraph, .foregroundColor: theme.lineNumber],
                     context: nil)

        let codeX = rect.minX + padding + metrics.gutterWidth
        let highlighted = CodeHighlighter.highlight(metrics.lines.joined(separator: "\n"), language: block.language,
                                                    theme: theme, attributes: [.font: codeFont, .paragraphStyle: paragraph])
        highlighted.draw(with: CGRect(x: codeX, y: top, width: max(1, rect.maxX - codeX), height: textHeight),
                         options: [.usesLineFragmentOrigin], context: nil)
        context.restoreGState()

        (isSelected ? UIColor.systemBlue : theme.border).setStroke()
        box.lineWidth = isSelected ? 2.5 : 1
        box.stroke()
    }

    /// The box as an image, for previews.
    static func image(for block: CodeBlock, appearance: PaperAppearance) -> UIImage {
        let size = layout(for: block).size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(block, at: .zero, appearance: appearance)
        }
    }

    /// Draws every box that overlaps `rect` (content coordinates) into a context already
    /// transformed into content coordinates.
    static func drawBlocks(_ blocks: [CodeBlock], in rect: CGRect, appearance: PaperAppearance) {
        for block in blocks where frame(of: block).intersects(rect) {
            draw(block, at: block.origin, appearance: appearance)
        }
    }
}
