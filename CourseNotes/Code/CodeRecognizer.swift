import CoreGraphics
import Foundation
import Vision

/// Selected handwriting, prepared for code recognition.
struct CodeInk {
    /// The strokes in black on white, in pixels.
    let cgImage: CGImage
    /// The part of the page the image shows, in canvas content coordinates.
    let imageRect: CGRect
    /// Points along each stroke, in canvas content coordinates.
    let strokes: [[CGPoint]]
    /// Bounds of the selected ink.
    let bounds: CGRect
}

/// Reads handwritten code.
///
/// Apple's Vision text recognizer is built for prose. Its language correction turns code into
/// words, so it is switched off; even so, a handwritten `{` is often read as `E` and a lone `}`
/// is often dropped. Each stroke is therefore also checked against the shape of a brace
/// (`BraceClassifier`): where a stroke is clearly a brace, it overrides whatever Vision read there,
/// and a brace Vision skipped entirely is put back in its place.
enum CodeRecognizer {
    static func recognize(_ ink: CodeInk, language: CodeLanguage) async throws -> [CodeLine] {
        try await Task.detached(priority: .userInitiated) {
            try readLines(ink, language: language)
        }.value
    }

    private struct Token {
        var text: String
        /// Where the word is on the page, when Vision reports it.
        var box: CGRect?
    }

    private struct Row {
        var tokens: [Token]
        var box: CGRect
        var text: String { tokens.map(\.text).joined(separator: " ") }
    }

    private static func readLines(_ ink: CodeInk, language: CodeLanguage) throws -> [CodeLine] {
        let cgImage = ink.cgImage
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Code isn't prose: language correction turns `{` into letters and rewrites names.
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.automaticallyDetectsLanguage = false
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])

        let vocabulary = CodeAutocorrect.vocabulary(for: language)
        var rows = (request.results ?? []).compactMap { row(from: $0, ink: ink, language: language, vocabulary: vocabulary) }
        rows = mergeRows(rows)
        applyBraceStrokes(ink, to: &rows)
        rows.sort { $0.box.midY < $1.box.midY }
        guard !rows.isEmpty else { return [] }

        let heights = rows.map(\.box.height).sorted()
        let typicalHeight = heights[heights.count / 2]
        let characterWidths = rows.flatMap { row in
            row.tokens.compactMap { token in token.box.map { $0.width / CGFloat(max(1, token.text.count)) } }
        }.sorted()
        let characterWidth = characterWidths.isEmpty ? typicalHeight * 0.5 : characterWidths[characterWidths.count / 2]
        // An indent is at least about two characters, or half a line height, to the right.
        let step = max(1.5 * characterWidth, 0.5 * typicalHeight)
        let levels = CodeFormatter.indentLevels(for: rows.map(\.box.minX), step: step)
        return zip(rows, levels).map { CodeLine(text: $0.text, level: $1) }
    }

    private static func row(from observation: VNRecognizedTextObservation, ink: CodeInk,
                            language: CodeLanguage, vocabulary: CodeAutocorrect.Vocabulary) -> Row? {
        let candidates = observation.topCandidates(5)
        // Vision's first guess, unless a close runner-up reads more like code in this language.
        guard let best = candidates.enumerated().max(by: {
            score($0.element.string, language: language, vocabulary: vocabulary) - Double($0.offset) * 0.75
                < score($1.element.string, language: language, vocabulary: vocabulary) - Double($1.offset) * 0.75
        })?.element else { return nil }

        let text = best.string
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard let start = text[index...].firstIndex(where: { !$0.isWhitespace }) else { break }
            let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            let box = (try? best.boundingBox(for: start..<end)).map { pageRect($0.boundingBox, ink: ink) }
            tokens.append(Token(text: String(text[start..<end]), box: box))
            index = end
        }
        guard !tokens.isEmpty else { return nil }
        return Row(tokens: tokens, box: pageRect(observation.boundingBox, ink: ink))
    }

    /// Vision's normalized rectangle (origin at the bottom left) in page coordinates.
    private static func pageRect(_ normalized: CGRect, ink: CodeInk) -> CGRect {
        let r = ink.imageRect
        return CGRect(x: r.minX + normalized.minX * r.width,
                      y: r.minY + (1 - normalized.maxY) * r.height,
                      width: normalized.width * r.width,
                      height: normalized.height * r.height)
    }

    /// Higher for text that looks like code in `language`: known words and names, a real comment
    /// marker, balanced brackets, ASCII.
    private static func score(_ text: String, language: CodeLanguage, vocabulary: CodeAutocorrect.Vocabulary) -> Double {
        var score = 0.0
        for word in text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }) {
            let key = language.isCaseSensitive ? String(word) : word.lowercased()
            if language.keywords.contains(key) {
                score += 2
            } else if language.types.contains(key) || (word.count >= 3 && vocabulary.contains(String(word))) {
                score += 1
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if language.lineComments.contains(where: { trimmed.hasPrefix($0) }) { score += 1.5 }
        if let block = language.blockComment, trimmed.hasPrefix(block.open) { score += 1.5 }
        for (open, close) in [("(", ")"), ("[", "]")] {
            let opens = text.filter { String($0) == open }.count
            let closes = text.filter { String($0) == close }.count
            score -= 0.5 * Double(abs(opens - closes))
        }
        score -= Double(text.unicodeScalars.filter { !$0.isASCII }.count)
        return score
    }

    /// Joins pieces of the same written line that Vision reported separately.
    private static func mergeRows(_ rows: [Row]) -> [Row] {
        var merged: [Row] = []
        for row in rows.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let last = merged.last {
                let overlap = min(last.box.maxY, row.box.maxY) - max(last.box.minY, row.box.minY)
                if overlap > 0.5 * min(last.box.height, row.box.height) {
                    let (left, right) = last.box.minX <= row.box.minX ? (last, row) : (row, last)
                    merged[merged.count - 1] = Row(tokens: left.tokens + right.tokens, box: left.box.union(right.box))
                    continue
                }
            }
            merged.append(row)
        }
        return merged
    }

    /// Puts every brace-shaped stroke into the text: replacing what Vision read in its place, or
    /// adding it where Vision read nothing.
    private static func applyBraceStrokes(_ ink: CodeInk, to rows: inout [Row]) {
        let heights = rows.map(\.box.height).sorted()
        let typicalHeight = heights.isEmpty ? nil : heights[heights.count / 2]

        var braces: [(glyph: Character, bounds: CGRect)] = []
        var paired = Set<Int>()
        for brace in BraceClassifier.twoStrokeBraces(ink.strokes) {
            braces.append((brace.glyph, brace.bounds))
            paired.formUnion(brace.strokes)
        }
        for (index, points) in ink.strokes.enumerated() where !paired.contains(index) {
            guard let glyph = BraceClassifier.classify(points) else { continue }
            braces.append((glyph, BraceClassifier.bounds(of: points)))
        }

        for (glyph, bounds) in braces {
            let center = CGPoint(x: bounds.midX, y: bounds.midY)

            let candidates = rows.indices.filter { i in
                let box = rows[i].box
                return center.y >= box.minY - 0.25 * box.height && center.y <= box.maxY + 0.25 * box.height
            }
            if let rowIndex = candidates.min(by: { abs(rows[$0].box.midY - center.y) < abs(rows[$1].box.midY - center.y) }) {
                // Braces are as tall as the line; a short stroke is a letter like `<` or `c`.
                guard bounds.height >= 0.6 * rows[rowIndex].box.height else { continue }
                place(glyph, bounds: bounds, in: &rows[rowIndex])
            } else {
                if let typicalHeight, bounds.height < 0.5 * typicalHeight { continue }
                rows.append(Row(tokens: [Token(text: String(glyph), box: bounds)], box: bounds))
            }
        }
    }

    private static func place(_ glyph: Character, bounds: CGRect, in row: inout Row) {
        let x = bounds.midX
        let slack = 0.15 * row.box.height
        let containing = row.tokens.firstIndex { token in
            guard let box = token.box else { return false }
            return x >= box.minX && x <= box.maxX
        } ?? row.tokens.firstIndex { token in
            guard let box = token.box else { return false }
            return x >= box.minX - slack && x <= box.maxX + slack
        }

        guard let index = containing, let box = row.tokens[index].box else {
            // Vision didn't read anything here: add the brace in reading order.
            let position = row.tokens.firstIndex { ($0.box?.midX ?? .greatestFiniteMagnitude) > x } ?? row.tokens.count
            row.tokens.insert(Token(text: String(glyph), box: bounds), at: position)
            row.box = row.box.union(bounds)
            return
        }

        var text = row.tokens[index].text
        if text.count == 1 {
            text = String(glyph)
        } else {
            let characterWidth = box.width / CGFloat(text.count)
            if x >= box.maxX - 1.5 * characterWidth, let last = text.last, CodeFormatter.braceLookalikes.contains(last) {
                text = String(text.dropLast()) + String(glyph)
            } else if x <= box.minX + 1.5 * characterWidth, let first = text.first, CodeFormatter.braceLookalikes.contains(first) {
                text = String(glyph) + String(text.dropFirst())
            } else {
                return
            }
        }
        row.tokens[index].text = text
    }
}

/// Recognizes `{` and `}` from the shape of a single stroke.
///
/// A handwritten `{` runs from top to bottom with both ends hooking right, a "spine" down the
/// middle, and a sharp point jutting left halfway down. That point is what sets it apart from
/// look-alikes: `(` is a smooth curve with no spine, `E` and `ε` have their middle pointing right,
/// `[` hugs the left edge, `<` is short and wide. A `}` is the mirror image.
enum BraceClassifier {
    static func bounds(of points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    static func classify(_ points: [CGPoint]) -> Character? {
        guard points.count >= 8 else { return nil }
        let box = bounds(of: points)
        guard box.height >= 12, box.height >= 1.5 * box.width, box.width >= 0.1 * box.height else { return nil }
        let samples = resample(points, count: 48)
        guard samples.count >= 16 else { return nil }
        if isLeftBrace(samples, in: box) { return "{" }
        let mirrored = samples.map { CGPoint(x: box.minX + box.maxX - $0.x, y: $0.y) }
        if isLeftBrace(mirrored, in: box) { return "}" }
        return nil
    }

    /// Braces drawn in two strokes: a square bracket and a short tick at its middle pointing out,
    /// `[` with a tick to the left for `{` and `]` with a tick to the right for `}`. Returns each
    /// brace with the indices of its two strokes.
    static func twoStrokeBraces(_ strokes: [[CGPoint]]) -> [(glyph: Character, bounds: CGRect, strokes: [Int])] {
        let boxes = strokes.map { bounds(of: $0) }
        var result: [(glyph: Character, bounds: CGRect, strokes: [Int])] = []
        var used = Set<Int>()
        for (i, points) in strokes.enumerated() where !used.contains(i) {
            let box = boxes[i]
            guard points.count >= 4, box.height >= 12, box.width >= 0.2 * box.height, box.width <= 0.85 * box.height,
                  let side = bracketSide(points, in: box) else { continue }
            let h = box.height
            let tick = strokes.indices.first { j in
                guard j != i, !used.contains(j) else { return false }
                let t = boxes[j]
                guard t.height <= max(3, 0.22 * h), t.width >= 0.15 * h, t.width <= 0.9 * h else { return false }
                let middle = (t.midY - box.minY) / h
                guard middle >= 0.3, middle <= 0.7 else { return false }
                if side == "]" {
                    return t.minX >= box.maxX - 0.5 * box.width && t.minX <= box.maxX + 0.15 * h
                        && t.maxX >= box.maxX + 0.1 * h
                }
                return t.maxX <= box.minX + 0.5 * box.width && t.maxX >= box.minX - 0.15 * h
                    && t.minX <= box.minX - 0.1 * h
            }
            guard let j = tick else { continue }
            used.formUnion([i, j])
            result.append((side == "]" ? "}" : "{", box.union(boxes[j]), [i, j]))
        }
        return result
    }

    /// `[` or `]` for a square bracket stroke: a straight spine down one side, and a flat serif
    /// across the top or bottom reaching the other side (which a curved `(` or `)` doesn't have).
    private static func bracketSide(_ points: [CGPoint], in box: CGRect) -> Character? {
        let samples = resample(points, count: 32)
        guard samples.count >= 16 else { return nil }
        let w = max(box.width, 1)
        let h = box.height
        let spine = samples.filter { (0.25...0.75).contains(($0.y - box.minY) / h) }.map { ($0.x - box.minX) / w }
        guard spine.count >= 4, let low = spine.min(), let high = spine.max(), high - low <= 0.4 else { return nil }
        let right = low >= 0.55
        guard right || high <= 0.45 else { return nil }
        // A serif: points near the top or bottom edge that span most of the width and reach the
        // side away from the spine.
        func serif(_ band: ClosedRange<CGFloat>) -> Bool {
            let xs = samples.filter { band.contains(($0.y - box.minY) / h) }.map { ($0.x - box.minX) / w }
            guard let a = xs.min(), let b = xs.max(), b - a >= 0.5 else { return false }
            return right ? a <= 0.3 : b >= 0.7
        }
        guard serif(0...0.18) || serif(0.78...1) else { return nil }
        return right ? "]" : "["
    }

    private static func isLeftBrace(_ p: [CGPoint], in box: CGRect) -> Bool {
        let w = max(box.width, 1)
        let h = box.height
        func rx(_ q: CGPoint) -> CGFloat { (q.x - box.minX) / w }
        func ry(_ q: CGPoint) -> CGFloat { (q.y - box.minY) / h }

        // Ends at the top and bottom, both to the right of the point.
        guard let first = p.first, let last = p.last else { return false }
        let ends = [first, last].sorted { $0.y < $1.y }
        guard ry(ends[0]) <= 0.22, ry(ends[1]) >= 0.78, rx(ends[0]) >= 0.4, rx(ends[1]) >= 0.4 else { return false }

        // The point: the leftmost sample, about halfway down.
        guard let tipIndex = p.indices.min(by: { p[$0].x < p[$1].x }) else { return false }
        let tip = p[tipIndex]
        guard (0.3...0.7).contains(ry(tip)) else { return false }

        // Nothing at the point's height reaches right (rules out E and ε).
        guard p.filter({ abs($0.y - tip.y) <= 0.1 * h }).allSatisfy({ rx($0) <= 0.65 }) else { return false }

        // Above and below the point the stroke runs down the middle (rules out "(").
        let upper = p.filter { (0.18...0.32).contains(ry($0)) }
        let lower = p.filter { (0.68...0.82).contains(ry($0)) }
        guard !upper.isEmpty, !lower.isEmpty else { return false }
        let upperX = upper.map(rx).reduce(0, +) / CGFloat(upper.count)
        let lowerX = lower.map(rx).reduce(0, +) / CGFloat(lower.count)
        guard upperX >= 0.25, lowerX >= 0.25 else { return false }

        // A sharp turn at the point: the stroke arrives from the upper right and leaves to the lower right.
        let k = max(3, p.count / 8)
        guard tipIndex - k >= 0, tipIndex + k < p.count else { return false }
        let a = CGVector(dx: p[tipIndex - k].x - tip.x, dy: p[tipIndex - k].y - tip.y)
        let b = CGVector(dx: p[tipIndex + k].x - tip.x, dy: p[tipIndex + k].y - tip.y)
        guard a.dx > 0, b.dx > 0, a.dy * b.dy < 0 else { return false }
        let lengths = hypot(a.dx, a.dy) * hypot(b.dx, b.dy)
        guard lengths > 0 else { return false }
        let cosine = (a.dx * b.dx + a.dy * b.dy) / lengths
        return cosine > cos(150 * CGFloat.pi / 180)
    }

    /// `count` points evenly spaced along the stroke.
    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        var lengths: [CGFloat] = [0]
        for i in 1..<points.count {
            lengths.append(lengths[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y))
        }
        guard let total = lengths.last, total > 0 else { return [] }
        var result: [CGPoint] = []
        var segment = 1
        for k in 0..<count {
            let target = total * CGFloat(k) / CGFloat(count - 1)
            while segment < points.count - 1, lengths[segment] < target { segment += 1 }
            let span = lengths[segment] - lengths[segment - 1]
            let t = span > 0 ? (target - lengths[segment - 1]) / span : 0
            let a = points[segment - 1]
            let b = points[segment]
            result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return result
    }
}
