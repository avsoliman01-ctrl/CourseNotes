// Runs handwritten code samples through the app's own recognizer on a Mac and prints a Markdown
// report: Vision's candidates, the recognized lines, the code without and with autocorrect, and
// how close each is to what was written.
//
// Built and run by .github/workflows/recognition-test.yml together with CourseNotes/Code/*.swift
// (everything there except CodeBlock.swift, which needs UIKit):
//
//     ./recognition-test Tools/RecognitionTest/cases.json
//
// Each case selects the strokes of a sample drawing whose bounds are centred in `rect` (page
// coordinates, as if lassoed) and prepares them exactly like LassoSelection.codeInk(scale:).
//
// With a GEMINI_API_KEY in the environment it also asks Gemini (CodeGemini, as the code sheet
// does) in both modes, and scores its answers the same way. GEMINI_MODEL picks the model.

import AppKit
import Foundation
import PencilKit
import Vision

struct TestCase: Decodable {
    let name: String
    let drawing: String
    /// x0, y0, x1, y1 in page coordinates.
    let rect: [Double]
    let language: String
    let expected: String
}

/// The selected strokes in black on white, as the app hands them to the recognizer.
@MainActor
func makeInk(from drawing: PKDrawing, in area: CGRect, scale: CGFloat = 3) -> (CodeInk, Int, Double, Bool)? {
    let strokes = drawing.strokes.filter { stroke in
        area.contains(CGPoint(x: stroke.renderBounds.midX, y: stroke.renderBounds.midY))
    }
    guard !strokes.isEmpty else { return nil }
    let inkBounds = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
    let rect = inkBounds.insetBy(dx: -24, dy: -24)
    let black = strokes.map { stroke -> PKStroke in
        var copy = stroke
        copy.ink = PKInk(stroke.ink.inkType == .marker ? .pen : stroke.ink.inkType, color: .black)
        return copy
    }
    var image = NSImage()
    let light = NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
    light.performAsCurrentDrawingAppearance {
        image = PKDrawing(strokes: black).image(from: rect, scale: scale)
    }

    let width = Int((rect.width * scale).rounded())
    let height = Int((rect.height * scale).rounded())
    func blankContext() -> CGContext? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
    func coverage(_ context: CGContext) -> Double {
        guard let data = context.data else { return 0 }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var dark = 0
        for k in stride(from: 0, to: width * height * 4, by: 4) where bytes[k] < 128 { dark += 1 }
        return Double(dark) / Double(max(1, width * height))
    }

    guard var context = blankContext() else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    var ratio = coverage(context)

    // PencilKit draws with Metal, which a virtual Mac may not have: then draw the strokes as lines.
    var fallback = false
    if ratio < 0.0005, let replacement = blankContext() {
        fallback = true
        context = replacement
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            let points = Array(stroke.path.interpolatedPoints(by: .distance(0.5)))
            for k in points.indices.dropFirst() {
                let a = points[k - 1].location.applying(stroke.transform)
                let b = points[k].location.applying(stroke.transform)
                context.setLineWidth(max(1, min(points[k].size.width, 8)))
                context.move(to: a)
                context.addLine(to: b)
                context.strokePath()
            }
        }
        ratio = coverage(context)
    }
    guard let cgImage = context.makeImage() else { return nil }
    let points = strokes.map { stroke in
        stroke.path.interpolatedPoints(by: .distance(3)).map { $0.location.applying(stroke.transform) }
    }
    return (CodeInk(cgImage: cgImage, imageRect: rect, strokes: points, bounds: inkBounds), strokes.count, ratio, fallback)
}

/// Every candidate Vision offers, top to bottom, with the same settings as CodeRecognizer.
func visionCandidates(_ ink: CodeInk) throws -> [[(String, Float)]] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    request.automaticallyDetectsLanguage = false
    try VNImageRequestHandler(cgImage: ink.cgImage, options: [:]).perform([request])
    return (request.results ?? [])
        .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        .map { $0.topCandidates(5).map { ($0.string, $0.confidence) } }
}

func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var previous = Array(0...b.count)
    for i in 1...a.count {
        var current = [i] + Array(repeating: 0, count: b.count)
        for j in 1...b.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return previous[b.count]
}

func normalized(_ text: String) -> [String] {
    text.components(separatedBy: "\n")
        .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        .filter { !$0.isEmpty }
}

/// Character error rate against the expected code, whitespace-insensitive, and exact lines.
func score(_ actual: String, expected: String) -> (cer: Double, exact: Int, total: Int) {
    let a = normalized(actual)
    let e = normalized(expected)
    let distance = levenshtein(Array(a.joined(separator: "\n")), Array(e.joined(separator: "\n")))
    let exact = e.filter { a.contains($0) }.count
    return (Double(distance) / Double(max(1, e.joined(separator: "\n").count)), exact, e.count)
}

func percent(_ value: Double) -> String { String(format: "%.1f%%", value * 100) }

func fence(_ text: String) -> String { "```text\n" + text + "\n```" }

/// Lines of `expected` that `actual` doesn't have, each with the closest line it does have.
func differences(_ actual: String, expected: String) -> String {
    let actualLines = normalized(actual)
    var result: [String] = []
    for wanted in normalized(expected) where !actualLines.contains(wanted) {
        let closest = actualLines.min { levenshtein(Array($0), Array(wanted)) < levenshtein(Array($1), Array(wanted)) } ?? ""
        result.append("got   \(closest)\nwant  \(wanted)\n")
    }
    return result.isEmpty ? "(none)" : result.joined(separator: "\n")
}

// MARK: Run

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: recognition-test cases.json")
    exit(2)
}
let casesURL = URL(fileURLWithPath: arguments[1])
let baseURL = casesURL.deletingLastPathComponent()
let cases = try JSONDecoder().decode([TestCase].self, from: Data(contentsOf: casesURL))

let geminiKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ""
let geminiModel = ProcessInfo.processInfo.environment["GEMINI_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? CodeGemini.defaultModel

print("# Handwritten code recognition\n")
print(geminiKey.isEmpty
      ? "Gemini: not run (add a `GEMINI_API_KEY` repository secret to compare it).\n"
      : "Gemini: \(geminiModel), both modes.\n")
var summary: [String] = []
for test in cases {
    guard let language = CodeLanguage(rawValue: test.language) else {
        print("## \(test.name)\n\nUnknown language `\(test.language)`.\n")
        continue
    }
    print("## \(test.name) (\(language.displayName))\n")
    let drawing: PKDrawing
    do {
        drawing = try PKDrawing(data: Data(contentsOf: baseURL.appendingPathComponent(test.drawing)))
    } catch {
        print("Could not load `\(test.drawing)`: \(error)\n")
        continue
    }
    let area = CGRect(x: test.rect[0], y: test.rect[1], width: test.rect[2] - test.rect[0], height: test.rect[3] - test.rect[1])
    guard let (ink, strokeCount, coverage, fallback) = makeInk(from: drawing, in: area) else {
        print("No strokes in \(test.rect).\n")
        continue
    }
    print("\(strokeCount) strokes, image \(ink.cgImage.width)×\(ink.cgImage.height) px, ink covers \(percent(coverage))"
          + (fallback ? " (PencilKit drew nothing here, so the strokes were drawn as lines)" : "") + ".\n")

    let started = Date()
    let candidates = try visionCandidates(ink)
    let lines = try await CodeRecognizer.recognize(ink, language: language)
    let elapsed = Date().timeIntervalSince(started)

    print("### Vision's candidates, best first\n")
    var candidateLines: [String] = []
    for (index, row) in candidates.enumerated() {
        for (k, candidate) in row.enumerated() {
            let label = k == 0 ? String(format: "%2d ", index + 1) : "   "
            candidateLines.append(label + String(format: "%.2f  ", Double(candidate.1)) + candidate.0)
        }
    }
    print(fence(candidateLines.joined(separator: "\n")))

    print("\n### Recognized lines (indent level, text)\n")
    print(fence(lines.map { "\($0.level)  \($0.text)" }.joined(separator: "\n")))

    let plain = CodeFormatter.format(lines, language: language, indentWidth: 4)
    let corrected = CodeAutocorrect.correct(lines, language: language)
    let final = CodeFormatter.format(corrected.lines, language: language, indentWidth: 4)

    print("\n### Without autocorrect\n")
    print(fence(plain))
    print("\n### Autocorrect's changes\n")
    print(fence(corrected.corrections.isEmpty ? "(none)" : corrected.corrections.map { "\($0.original)  →  \($0.corrected)" }.joined(separator: "\n")))
    print("\n### With autocorrect\n")
    print(fence(final))
    print("\n### Written\n")
    print(fence(test.expected))

    print("\n### Lines that differ (with autocorrect / written)\n")
    print(fence(differences(final, expected: test.expected)))

    let before = score(plain, expected: test.expected)
    let after = score(final, expected: test.expected)
    let line = "\(test.name): character errors \(percent(before.cer)) → \(percent(after.cer)), "
        + "exact lines \(before.exact)/\(before.total) → \(after.exact)/\(after.total), \(String(format: "%.1f", elapsed)) s"
    summary.append(line)
    print("\n**\(line)**\n")

    guard !geminiKey.isEmpty else { continue }
    for mode in CodeGemini.Mode.allCases {
        print("### Gemini, \(mode.title)\n")
        let asked = Date()
        do {
            let answer = try await CodeGemini.read(image: ink.cgImage, onDevice: final, language: language, mode: mode,
                                                   model: geminiModel, apiKey: geminiKey, indentWidth: 4)
            let seconds = Date().timeIntervalSince(asked)
            print(fence(answer))
            print("\nLines that differ (Gemini / written):\n")
            print(fence(differences(answer, expected: test.expected)))
            let result = score(answer, expected: test.expected)
            let geminiLine = "\(test.name), Gemini \(mode.title): character errors \(percent(result.cer)), "
                + "exact lines \(result.exact)/\(result.total), \(String(format: "%.1f", seconds)) s"
            summary.append(geminiLine)
            print("\n**\(geminiLine)**\n")
        } catch {
            let geminiLine = "\(test.name), Gemini \(mode.title): failed: \(error.localizedDescription)"
            summary.append(geminiLine)
            print("\(geminiLine)\n")
        }
    }
}

print("## Summary\n")
print(summary.map { "- " + $0 }.joined(separator: "\n"))
