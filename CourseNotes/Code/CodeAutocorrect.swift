import Foundation

/// Autocorrect for handwritten code: runs on what Vision recognized, before formatting.
///
/// Vision reads code as if it were prose. What it typically gets wrong, and what fixes it:
/// - **Comment markers**: `//` read as `11` or `ll`, `/*` as `1#`, `*/` as `#1`. They are recognized
///   by where they stand (the start of a line, or after `;`, `{` or `}`) and by what follows (text
///   rather than code).
/// - **Spaces inside code**: `DMA. CTRL`, `uint16 _t`, `DMA_ CTRL`, `p - > next`, `std : : cout`,
///   `= =`, `# include < stdio. h >`.
/// - **Misread names**: a word that isn't a keyword, a library name or a word you have taught it is
///   compared with those, and lookalike characters (`1`/`l`/`I`, `0`/`O`, `6`/`G`, `u`/`v`, `rn`/`m`
///   …) count as small differences. `uintl6_t`, `uint1G_t` and `vint16_t` all become `uint16_t`.
///   Digits are never swapped for other digits, so `uint16_t` never turns into `uint32_t`.
/// - **Consistency**: a name used several times in the same code corrects its one-off misreadings.
/// - **Words split by a stray symbol**: `uin+16_t`, `uint16-t`, `print f`.
/// - **Your corrections**: names you type or fix in the code sheet are remembered (`learn`), so the
///   same misreading is corrected next time.
enum CodeAutocorrect {
    struct Correction: Hashable, Identifiable {
        let original: String
        let corrected: String
        var id: String { original + "\u{1}" + corrected }
    }

    struct Result {
        var lines: [CodeLine]
        var corrections: [Correction]
    }

    // MARK: Vocabulary

    struct Target {
        let word: String
        let characters: [Character]
        /// Everyday names (`count`, `data`): never changed, and only corrected toward through
        /// lookalike characters, never through a real edit.
        let isWeak: Bool
    }

    /// Words autocorrect accepts as written, and corrects other words toward.
    struct Vocabulary {
        let language: CodeLanguage
        let replacements: [String: String]
        private(set) var words: Set<String> = []
        private var lowercasedWords: Set<String> = []
        /// Correction targets (three letters or more) by length.
        private(set) var targets: [Int: [Target]] = [:]
        /// Pieces of known `A_B_C` names (`DMA`, `CH`, `ENABLE`, `TCC0`), for correcting one piece
        /// of a longer name (`EVSYS_MUX_TCCO_OVF_gc`).
        private(set) var parts: Set<String> = []
        private(set) var partTargets: [Int: [Target]] = [:]
        /// The constant suffix that follows a piece in known names: `REPEAT` → `bm`
        /// (`DMA_CH_REPEAT_bm`), `INC` → `gc` (`DMA_CH_SRCDIR_INC_gc`).
        private(set) var suffixAfter: [String: String] = [:]

        init(language: CodeLanguage, strong: Set<String>, weak: Set<String>, replacements: [String: String]) {
            self.language = language
            self.replacements = replacements
            for word in strong { insert(word, isWeak: false) }
            for word in weak { insert(word, isWeak: true) }
            var suffixCounts: [String: [String: Int]] = [:]
            for word in strong {
                let pieces = word.contains("_") ? word.split(separator: "_").map(String.init) : [word]
                for piece in pieces where piece.count >= 3 && parts.insert(piece).inserted {
                    partTargets[piece.count, default: []].append(Target(word: piece, characters: Array(piece), isWeak: false))
                }
                if pieces.count >= 2, let last = pieces.last, CodeAutocorrect.constantSuffixes.contains(last) {
                    suffixCounts[pieces[pieces.count - 2], default: [:]][last, default: 0] += 1
                }
            }
            for (piece, counts) in suffixCounts {
                suffixAfter[piece] = counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
            }
        }

        private mutating func insert(_ word: String, isWeak: Bool) {
            guard !word.isEmpty, words.insert(word).inserted else { return }
            lowercasedWords.insert(word.lowercased())
            guard word.count >= 3 else { return }
            targets[word.count, default: []].append(Target(word: word, characters: Array(word), isWeak: isWeak))
        }

        func contains(_ word: String) -> Bool {
            words.contains(word) || (!language.isCaseSensitive && lowercasedWords.contains(word.lowercased()))
        }
    }

    /// Keywords, types, library names, everyday names and what you have taught it.
    static func vocabulary(for language: CodeLanguage) -> Vocabulary {
        var strong = language.keywords.union(language.types).union(language.directives)
        strong.formUnion(CodeLibraryWords.words(for: language))
        strong.formUnion(learnedWords(for: language).keys)
        return Vocabulary(language: language, strong: strong, weak: CodeLibraryWords.commonNames,
                          replacements: learnedReplacements(for: language))
    }

    // MARK: Correcting

    private final class Log {
        private(set) var items: [Correction] = []
        private var seen = Set<Correction>()

        func record(_ original: String, _ corrected: String) {
            let a = original.trimmingCharacters(in: .whitespaces)
            let b = corrected.trimmingCharacters(in: .whitespaces)
            guard a != b, !a.isEmpty else { return }
            let correction = Correction(original: a, corrected: b)
            if seen.insert(correction).inserted { items.append(correction) }
        }
    }

    static func correct(_ input: [CodeLine], language: CodeLanguage, vocabulary: Vocabulary? = nil) -> Result {
        guard language != .plainText, !input.isEmpty else { return Result(lines: input, corrections: []) }
        let vocabulary = vocabulary ?? self.vocabulary(for: language)
        let log = Log()
        var lines = input
        var startsInComment = Array(repeating: false, count: lines.count)

        // Pass 1: characters, comment markers, directives and spacing.
        var inBlockComment = false
        var previousCode = ""
        for i in lines.indices {
            startsInComment[i] = inBlockComment
            var text = CodeFormatter.normalizeCharacters(lines[i].text, language: language)
            let next = lines.indices.contains(i + 1) ? lines[i + 1].text : nil
            text = fixCommentMarkers(text, next: next, language: language, inBlockComment: &inBlockComment, log: log)
            if !startsInComment[i] {
                text = fixDirective(text, language: language, vocabulary: vocabulary, log: log)
                text = fixLeadingBar(text, previousCode: previousCode, language: language, vocabulary: vocabulary, log: log)
                text = mapCode(text, language: language) { fixSpacing($0, language: language, vocabulary: vocabulary, log: log) }
                let code = CodeLexer.code(of: text, language: language).trimmingCharacters(in: .whitespaces)
                if !code.isEmpty { previousCode = code }
            }
            lines[i].text = text
        }

        // How often each name is used, for consistency corrections.
        var counts: [String: Int] = [:]
        for i in lines.indices where !startsInComment[i] {
            for word in names(in: CodeLexer.code(of: lines[i].text, language: language)) {
                counts[word, default: 0] += 1
            }
        }

        // Pass 2: your corrections, split words, misread names.
        for i in lines.indices where !startsInComment[i] {
            var text = applyReplacements(lines[i].text, vocabulary: vocabulary, log: log)
            text = mapCode(text, language: language) { code in
                let merged = mergeSplitWords(code, language: language, vocabulary: vocabulary, counts: counts, log: log)
                return correctWords(merged, language: language, vocabulary: vocabulary, counts: counts, log: log)
            }
            lines[i].text = text
        }
        return Result(lines: lines, corrections: log.items)
    }

    /// Applies `transform` to the code parts of a line, leaving strings and comments alone.
    private static func mapCode(_ line: String, language: CodeLanguage, _ transform: (String) -> String) -> String {
        CodeLexer.segments(of: line, language: language).map { segment in
            segment.kind == .code ? transform(segment.text) : segment.text
        }.joined()
    }

    private static func names(in code: String) -> [String] {
        matches("[A-Za-z_][A-Za-z0-9_]*", in: code).map(\.groups[0])
    }

    // MARK: Comment markers

    private static func fixCommentMarkers(_ text: String, next: String?, language: CodeLanguage,
                                          inBlockComment: inout Bool, log: Log) -> String {
        let startedInComment = inBlockComment
        var t = text
        if language.blockComment != nil {
            t = fixBlockComment(t, next: next, language: language, inBlockComment: &inBlockComment, log: log)
        }
        // Inside a block comment, `11` is just text.
        guard !startedInComment, !inBlockComment else { return t }
        if language.lineComments.contains("//") {
            t = fixLineComment(t, marker: "//", pattern: "[/1lI|\\\\]\\s?[/1lI|\\\\]", language: language, log: log)
        }
        if language == .vhdl {
            // `--` read as `- -`, `=` or `~`.
            t = fixLineComment(t, marker: "--", pattern: "(?:-\\s-|=|~|-)", language: language, log: log)
        }
        return t
    }

    /// `11 set up the timer` → `// set up the timer`, also after `;`, `{` or `}`.
    private static func fixLineComment(_ text: String, marker: String, pattern: String,
                                       language: CodeLanguage, log: Log) -> String {
        if let m = firstMatch("^(\\s*)(\(pattern))(?=\\s|$)", in: text) {
            let found = m.groups[2]
            let rest = m.after.trimmingCharacters(in: .whitespaces)
            guard found != marker, looksLikeComment(rest, marker: found) else { return text }
            log.record(found, marker)
            return m.groups[1] + marker + (rest.isEmpty ? "" : " " + rest)
        }
        // Written against its first word: `l/enable DMA` → `//enable DMA`.
        if let glued = gluedMarker(in: text, at: "^(\\s*)", marker: marker, pattern: pattern) {
            log.record(glued.found, marker + glued.word)
            return glued.text
        }
        // In assembly `;` starts a comment itself.
        guard !language.lineComments.contains(";") else { return text }
        for m in matches("([;{}])(\\s*)(\(pattern))([A-Za-z]*)(?=\\s|$)", in: text) {
            let found = m.groups[3]
            let word = m.groups[4]
            guard found != marker else { continue }
            let before = m.before + m.groups[1]
            // The `;` must be code, not part of a string or an earlier comment.
            guard CodeLexer.segments(of: before, language: language).last?.kind == .code else { continue }
            // Inside parentheses (`for (i = 0; 11 …`) it can't be a comment.
            let code = CodeLexer.code(of: before, language: language)
            guard code.filter({ $0 == "(" }).count <= code.filter({ $0 == ")" }).count else { continue }
            let rest = m.after.trimmingCharacters(in: .whitespaces)
            if word.isEmpty {
                guard !m.groups[2].isEmpty, looksLikeComment(rest, marker: found) else { continue }
                log.record(found, marker)
                return before + m.groups[2] + marker + (rest.isEmpty ? "" : " " + rest)
            }
            // `; llincrements through burst` → `; //increments through burst`
            guard isGluedComment(found: found, word: word, rest: rest) else { continue }
            log.record(found + word, marker + word)
            return before + (m.groups[2].isEmpty ? " " : m.groups[2]) + marker + word + (rest.isEmpty ? "" : " " + rest)
        }
        return text
    }

    /// A comment marker written with no space before the comment's first word, at `prefix`.
    private static func gluedMarker(in text: String, at prefix: String, marker: String,
                                    pattern: String) -> (text: String, found: String, word: String)? {
        guard let m = firstMatch(prefix + "(\(pattern))([A-Za-z]{3,})(?=\\s|$)", in: text) else { return nil }
        let found = m.groups[2]
        let word = m.groups[3]
        let rest = m.after.trimmingCharacters(in: .whitespaces)
        guard found != marker, isGluedComment(found: found, word: word, rest: rest) else { return nil }
        return (m.groups[1] + marker + word + (rest.isEmpty ? "" : " " + rest), found, word)
    }

    /// `ll` + `increments` + `through burst`: a misread marker only if it has no space in it and the
    /// word after it is a word (`llabs(x)` and `l1 = 2;` are code).
    private static func isGluedComment(found: String, word: String, rest: String) -> Bool {
        guard found.count == 2, !found.contains(" "), word.count >= 3,
              word.dropFirst().allSatisfy(\.isLowercase) else { return false }
        return !rest.contains(where: { "=;(){}".contains($0) }) && looksLikeComment(word + " " + rest, marker: found)
    }

    /// Whether what follows a possible comment marker reads as comment text rather than code.
    private static func looksLikeComment(_ rest: String, marker: String) -> Bool {
        guard let first = rest.first, let last = rest.last else {
            // A lone `||` is an operator split over lines; a lone `11` or `ll` is an empty comment.
            return !marker.contains("|")
        }
        if "=+-*/%<>!&|^?:;,.)]([{}".contains(first) { return false }
        if marker.allSatisfy(\.isNumber), first.isNumber { return false }
        if last == ";" || last == "{" || rest.hasSuffix("&&") || rest.hasSuffix("||") { return false }
        // `|| ready)` continues a condition.
        if marker.contains("|"), last == ")" { return false }
        return true
    }

    /// `1# note #1` → `/* note */`, and the end of a comment that spans lines.
    private static func fixBlockComment(_ text: String, next: String?, language: CodeLanguage,
                                        inBlockComment: inout Bool, log: Log) -> String {
        var t = text
        var openedHere = false
        if inBlockComment {
            // ` # note` inside a comment is the ` * ` of a comment block.
            if let m = firstMatch("^(\\s*)#(?=\\s|$)", in: t) {
                t = m.groups[1] + "*" + m.after
            }
        } else {
            // `/ *`, `1#`, `l*`, `|#` … (never `1 *`, which can be arithmetic).
            let opener = "((?:[/lI|]\\s?[*#]|1[*#]))(?=\\s|$)"
            if let m = firstMatch("^(\\s*)" + opener, in: t), m.groups[2] != "/*" {
                log.record(m.groups[2], "/*")
                t = m.groups[1] + "/*" + m.after
            } else if let m = firstMatch("([;{}]\\s+)" + opener, in: t), m.groups[2] != "/*" {
                log.record(m.groups[2], "/*")
                t = m.before + m.groups[1] + "/*" + m.after
            } else if let m = firstMatch("([;{}])\\s*([/lI1|\\\\][*#sS])\\s+([A-Za-z].*?)\\s*(\\*/|[*#]\\s?[/1lI|]|[*#])$", in: t),
                      CodeLexer.segments(of: m.before + m.groups[1], language: language).last?.kind == .code,
                      isProse(m.groups[3]) {
                // `; ls output overflow on CH0*`: a comment after code, with both markers misread.
                log.record(m.groups[2] + " … " + m.groups[4], "/* … */")
                t = m.before + m.groups[1] + " /* " + m.groups[3] + " */"
            }
            // Did this line open a comment that it doesn't close?
            guard let last = CodeLexer.segments(of: t, language: language).last, last.kind == .comment,
                  last.text.hasPrefix("/*"), !(last.text.count >= 4 && last.text.hasSuffix("*/")) else { return t }
            inBlockComment = true
            openedHere = true
        }

        let searchStart = openedHere ? (t.range(of: "/*")?.upperBound ?? t.startIndex) : t.startIndex
        let tail = String(t[searchStart...])
        if tail.contains("*/") {
            inBlockComment = false
            return t
        }
        // A misread `*/` at the end: `*1`, `#/`, or `#1` when it can't be ordinary text. Also
        // written against the last word (`on CH1#/`), when it can't be a `*` in the text (`x*1`).
        guard let m = firstMatch("(^|\\s|[A-Za-z0-9])([*#]\\s?[/1lI|])\\s*$", in: tail) else { return t }
        let closer = m.groups[2]
        let glued = m.groups[1].first?.isLetter == true || m.groups[1].first?.isNumber == true
        if glued, !closer.hasSuffix("/"), !closer.hasPrefix("#") { return t }
        let onlyCloser = m.before.trimmingCharacters(in: .whitespaces).isEmpty && !glued
        let nextIsCode = next.map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("*") && !trimmed.hasPrefix("#") && trimmed.contains(where: { ";{}()=".contains($0) })
        } ?? true
        guard closer.hasPrefix("*") || closer.hasSuffix("/") || onlyCloser || openedHere || nextIsCode else { return t }
        let lastWord = glued ? (m.before.split(separator: " ").last.map(String.init) ?? "") + m.groups[1] : ""
        log.record(lastWord + closer, glued ? lastWord + " */" : "*/")
        inBlockComment = false
        return String(t[..<searchStart]) + m.before + m.groups[1] + (glued ? " */" : "*/")
    }

    /// Words of a comment rather than code: two words or more, none of code's punctuation.
    private static func isProse(_ text: String) -> Bool {
        text.split(separator: " ").count >= 2 && !text.contains(where: { "=;(){}\"".contains($0) })
    }

    // MARK: Directives

    private static let directiveTargets: [String] = ["include", "define", "undef", "ifdef", "ifndef", "endif",
                                                     "pragma", "if", "elif", "else", "error", "region", "endregion"]

    /// `Hinclude` / `# inc1ude < stdio. h >` → `#include <stdio.h>`; Verilog `'define` → `` `define ``.
    private static func fixDirective(_ text: String, language: CodeLanguage, vocabulary: Vocabulary, log: Log) -> String {
        if language == .verilog || language == .systemVerilog {
            guard let m = firstMatch("^(\\s*)'(define|include|timescale|ifdef|ifndef|else|endif|undef)\\b", in: text) else { return text }
            log.record("'" + m.groups[2], "`" + m.groups[2])
            return m.groups[1] + "`" + m.groups[2] + m.after
        }
        // A header name alone on its line, or `include` without its `#`: `<avr/io.h>`,
        // `include < stdio. h >` → `#include <avr/io.h>`, `#include <stdio.h>`.
        if language == .c || language == .cpp,
           let m = firstMatch("^(\\s*)(include\\s*)?<\\s*([A-Za-z0-9_][A-Za-z0-9_./\\s+-]*?\\.\\s*(?:h|hpp|hh))\\s*>\\s*$", in: text) {
            let fixed = m.groups[1] + "#include <" + correctedHeader(m.groups[3].replacingOccurrences(of: " ", with: "")) + ">"
            log.record(text, fixed)
            return fixed
        }
        guard language.directivePrefix == "#",
              let m = firstMatch("^(\\s*)(#|H|tt|TT|Ht|ff|FF)\\s*([A-Za-z0-9]{2,})(?![A-Za-z0-9_])", in: text) else { return text }
        let word = m.groups[3]
        let directive: String
        if directiveTargets.contains(word) {
            directive = word
        } else {
            let candidates = directiveTargets.map { target in
                (target, distance(Array(word.lowercased()), Array(target), caseInsensitive: true, limit: threshold(for: word.count)))
            }.sorted { $0.1 < $1.1 }
            guard let best = candidates.first, best.1 <= threshold(for: word.count),
                  candidates.count < 2 || candidates[1].1 - best.1 >= 0.3 else { return text }
            directive = best.0
        }
        var t = m.groups[1] + "#" + directive + m.after
        if m.groups[2] != "#" || word != directive { log.record(m.groups[2] + word, "#" + directive) }

        // `#include < stdio. h >` / `#include (avr/io.h)` → `#include <stdio.h>`
        if directive == "include", let inc = firstMatch("^(\\s*#include)\\s*([<(\"])(.*?)([>)\"])\\s*$", in: t) {
            let open = inc.groups[2] == "\"" ? "\"" : "<"
            let close = inc.groups[4] == "\"" ? "\"" : ">"
            var path = inc.groups[3].replacingOccurrences(of: " ", with: "")
            // Your own headers (`"lcd.h"`) aren't known; library ones (`<avr/io.h>`) are.
            if open == "<" { path = correctedHeader(path) }
            let fixed = inc.groups[1] + " " + open + path + close
            if fixed != t { log.record(t, fixed) }
            t = fixed
        }
        return t
    }

    /// Library headers, for correcting a misread `#include <avc/io.h>`.
    private static let knownHeaders: [String] = [
        "stdio.h", "stdlib.h", "string.h", "stdint.h", "stdbool.h", "stddef.h", "stdarg.h", "math.h", "ctype.h",
        "time.h", "assert.h", "limits.h", "float.h", "errno.h", "signal.h", "unistd.h", "fcntl.h", "pthread.h",
        "avr/io.h", "avr/interrupt.h", "avr/pgmspace.h", "avr/eeprom.h", "avr/sleep.h", "avr/wdt.h",
        "avr/power.h", "util/delay.h", "util/atomic.h", "util/twi.h", "util/crc16.h", "Arduino.h", "Wire.h",
        "msp430.h", "iostream", "vector", "string", "algorithm", "memory", "cstdio", "cstdlib", "cstdint",
        "cstring", "cmath", "fstream", "sstream", "iomanip", "array", "queue", "stack", "deque", "unordered_map",
        "unordered_set", "functional", "utility", "numeric", "thread", "mutex", "chrono", "random", "optional",
        "stdexcept", "cassert", "climits", "bitset"
    ]

    /// The known header `path` is a misreading of, if it's close to exactly one.
    private static func correctedHeader(_ path: String) -> String {
        guard path.count >= 5, !knownHeaders.contains(path) else { return path }
        let limit = threshold(for: path.count)
        var best: String?
        var bestCost = Double.infinity
        var secondCost = Double.infinity
        for header in knownHeaders {
            let cost = distance(Array(path), Array(header), caseInsensitive: false, limit: limit)
            if cost < bestCost {
                secondCost = bestCost
                bestCost = cost
                best = header
            } else if cost < secondCost {
                secondCost = cost
            }
        }
        guard let best, bestCost <= limit, secondCost - bestCost >= 0.3 else { return path }
        return best
    }

    // MARK: Spacing

    /// Removes the spaces Vision puts inside names, member accesses and operators.
    private static func fixSpacing(_ segment: String, language: CodeLanguage, vocabulary: Vocabulary, log: Log) -> String {
        var s = segment
        func apply(_ pattern: String, _ transform: (RegexMatch) -> String) {
            s = replace(pattern, in: s) { m in
                let fixed = transform(m)
                if fixed != m.groups[0] { log.record(m.groups[0], fixed) }
                return fixed
            }
        }
        let isAssembly = language.blockStyle == .assembly
        let cFamily = language == .c || language == .cpp

        // `DMA_ CTRL` → `DMA_CTRL`
        apply("([A-Za-z0-9]_)\\s+([A-Za-z])") { $0.groups[1] + $0.groups[2] }
        // `uint16 _t` → `uint16_t`; never `int _count`.
        apply("([A-Za-z0-9_]+)\\s+(_[A-Za-z0-9_]+)") { m in
            let left = m.groups[1]
            let right = m.groups[2]
            let isKnown = language.keywords.contains(left) || language.types.contains(left)
            let joins = !isKnown && (left.last?.isNumber == true || vocabulary.contains(left + right))
            return joins ? left + right : m.groups[0]
        }
        // `0 x1F` → `0x1F`
        apply("\\b0\\s+([xXbB][0-9A-Fa-f]+)\\b") { "0" + $0.groups[1] }
        guard !isAssembly else { return s }

        // `DMA. CTRL` → `DMA.CTRL`, `foo() . bar` → `foo().bar`; `return .none` stays.
        for _ in 0..<3 {
            let before = s
            apply("([A-Za-z_][A-Za-z0-9_]*|[)\\]])(\\s*)\\.(\\s*)([A-Za-z_][A-Za-z0-9_]*)") { m in
                let lead = m.groups[1]
                guard !(m.groups[2].isEmpty && m.groups[3].isEmpty) else { return m.groups[0] }
                // `return .none`, `case .left`, `from . import x` are written that way on purpose.
                if !m.groups[2].isEmpty, language.keywords.contains(lead) { return m.groups[0] }
                return lead + "." + m.groups[4]
            }
            if s == before { break }
        }
        // `3. 14` → `3.14`
        apply("(\\d)\\.\\s+(\\d)") { $0.groups[1] + "." + $0.groups[2] }

        // Operators split by a space.
        let joined: [(String, String)] = [
            ("=\\s+=", "=="), ("!\\s+=", "!="), ("<\\s+=", "<="), (">\\s+=", ">="), ("&\\s+&", "&&"),
            ("\\|\\s+\\|", "||"), ("<\\s+<", "<<"), (">\\s+>", ">>"), ("-\\s+>", "->"), ("=\\s+>", "=>"),
            (":\\s+=", ":=")
        ]
        for (pattern, symbol) in joined {
            apply(pattern) { _ in symbol }
        }
        // `x + = 1` → `x += 1`
        apply("([+\\-*/%&|^])\\s+=(?!=)") { $0.groups[1] + "=" }
        if language.blockStyle == .braces {
            // `i + +;` → `i++;`, `- - i` → `--i`
            for sign in ["+", "-"] {
                let e = "\\" + sign
                apply("([A-Za-z0-9_)\\]])\\s*\(e)\\s+\(e)(?=\\s*(?:[;),\\]]|$))") { $0.groups[1] + sign + sign }
                // Only where an operand can't precede it: `b + +c` stays.
                apply("(^\\s*|[;(,=]\\s*)\(e)\\s+\(e)(?=[A-Za-z_])") { $0.groups[1] + sign + sign }
            }
            // `! ready` → `!ready` (Swift's `try! x` keeps its space).
            if language != .swift {
                apply("!\\s+(?=[A-Za-z_(])") { _ in "!" }
            }
        }
        if language == .python || language == .javascript {
            apply("\\*\\s+\\*") { _ in "**" }
        }
        if cFamily {
            // `p - > next`, `p -> next` → `p->next`. In C++ `f() -> int` and `f() const -> int`
            // are return types: left alone.
            apply("([A-Za-z0-9_]+|[)\\]])\\s*->\\s*([A-Za-z_])") { m in
                let lead = m.groups[1]
                if language == .cpp, lead == ")" || language.keywords.contains(lead) { return m.groups[0] }
                return lead + "->" + m.groups[2]
            }
        }
        if language == .cpp || language == .rust || language == .csharp {
            // `std : : cout` → `std::cout`
            apply("([A-Za-z0-9_>])\\s*:\\s*:\\s*([A-Za-z_~])") { $0.groups[1] + "::" + $0.groups[2] }
        }
        if language.blockStyle == .braces, !s.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            // `C#1MUX` → `CH1MUX`: an `H` read as `#` inside a capitalized name.
            apply("([A-Za-z0-9_]*[A-Z])#([A-Z0-9][A-Za-z0-9_]*)") { $0.groups[1] + "H" + $0.groups[2] }
            // `DMA_CH_ENABLE_bm l DMA_CH_REPEAT_bm`: a `|` between two constants read as a letter.
            apply("([A-Z][A-Z0-9]*_[A-Za-z0-9_]*)\\s+[lI1!]\\s+(?=[A-Z][A-Z0-9]*_)") { $0.groups[1] + " | " }
        }
        return s
    }

    /// `IDMA_CH_SINGLE_bm | …` under a line that isn't finished → `| DMA_CH_SINGLE_bm | …`:
    /// the `|` that starts a continued line, read as a letter in front of the name.
    private static func fixLeadingBar(_ text: String, previousCode: String, language: CodeLanguage,
                                      vocabulary: Vocabulary, log: Log) -> String {
        guard language.blockStyle == .braces, let last = previousCode.last,
              last.isLetter || last.isNumber || last == "_" || last == ")",
              !previousCode.hasPrefix("#"), !CodeFormatter.isBlockHeader(previousCode),
              let m = firstMatch("^(\\s*)([Il1!])\\s*([A-Z][A-Z0-9]*)(?=_)", in: text),
              !CodeLexer.code(of: m.after, language: language).contains("=") else { return text }
        let (bar, name) = (m.groups[2], m.groups[3])
        let isKnown = { (word: String) in vocabulary.contains(word) || vocabulary.parts.contains(word) }
        guard isKnown(name), !isKnown(bar + name) else { return text }
        log.record(bar + name, "| " + name)
        return m.groups[1] + "| " + name + m.after
    }

    // MARK: Words

    private static func applyReplacements(_ text: String, vocabulary: Vocabulary, log: Log) -> String {
        guard !vocabulary.replacements.isEmpty else { return text }
        var changed = false
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false).map { token -> String in
            let word = String(token)
            guard let replacement = vocabulary.replacements[word] else { return word }
            changed = true
            log.record(word, replacement)
            return replacement
        }
        return changed ? tokens.joined(separator: " ") : text
    }

    /// What a stray symbol inside a word probably was.
    private static let symbolLetters: [String: [String]] = [
        "+": ["t"], "|": ["l", "I", "1"], "!": ["l", "i", "1"], "$": ["S", "s"], "@": ["a"], "&": ["8"]
    ]

    /// `uin+16_t` → `uint16_t`, `uint16-t` → `uint16_t`, `print f(` → `printf(`.
    private static func mergeSplitWords(_ segment: String, language: CodeLanguage, vocabulary: Vocabulary,
                                        counts: [String: Int], log: Log) -> String {
        var s = segment
        let symbols = language.blockStyle == .assembly || language == .verilog || language == .systemVerilog
            ? "[+|!&]" : "[+|!$@&]"
        s = replace("([A-Za-z0-9_]+)(\(symbols))([A-Za-z0-9_]+)", in: s) { m in
            let (a, symbol, b) = (m.groups[1], m.groups[2], m.groups[3])
            guard a.count + b.count >= 4, !(vocabulary.contains(a) && vocabulary.contains(b)) else { return m.groups[0] }
            for letter in symbolLetters[symbol] ?? [] {
                let merged = a + letter + b
                let fixed = vocabulary.contains(merged)
                    ? merged
                    : bestMatch(for: merged, vocabulary: vocabulary, counts: counts, limit: 0.4)
                if let fixed {
                    log.record(m.groups[0], fixed)
                    return fixed
                }
            }
            return m.groups[0]
        }
        // `void init-Event(void)` → `init_Event`: a declared name can't have a minus in it.
        s = replace("\\b([A-Za-z_][A-Za-z0-9_]*)(\\s+\\**\\s*)([A-Za-z_][A-Za-z0-9_]*(?:-[A-Za-z_][A-Za-z0-9_]*)+)(?=\\s*\\()", in: s) { m in
            let type = m.groups[1]
            guard language.types.contains(type) || type.hasSuffix("_t") else { return m.groups[0] }
            let merged = m.groups[3].replacingOccurrences(of: "-", with: "_")
            log.record(m.groups[3], merged)
            return type + m.groups[2] + merged
        }
        // `DMA-ENABLE_bm`, `DMA_CH_SRCDIR_INC-g0`, `EVSYS_MUX_TCC0-OVF-ge`: a register constant with
        // its `_` read as `-`. Only when it ends like one (`_bm`, `_gc`), so `BUFFER_SIZE-1` stays.
        s = replace("(?<![A-Za-z0-9_.>])([A-Za-z_][A-Za-z0-9_]*(?:-[A-Za-z0-9_]+)+)(?![A-Za-z0-9_])", in: s) { m in
            let chain = m.groups[1]
            let merged = chain.replacingOccurrences(of: "-", with: "_")
            let pieces = merged.split(separator: "_").map(String.init)
            guard let last = pieces.last else { return chain }
            let endsLikeConstant = constantSuffixes.contains(last)
                || (last.count == 2 && constantSuffix(for: last, after: Array(pieces.dropLast()), vocabulary: vocabulary) != nil)
            guard vocabulary.contains(merged) || (isConstantStyle(pieces) && endsLikeConstant) else { return chain }
            log.record(chain, merged)
            return merged
        }
        // `uint16-t`, `size.t` → `uint16_t`, `size_t`
        s = replace("([A-Za-z0-9]+)[-.~]([A-Za-z0-9]{1,2})\\b", in: s) { m in
            let merged = m.groups[1] + "_" + m.groups[2]
            guard vocabulary.contains(merged) else { return m.groups[0] }
            log.record(m.groups[0], merged)
            return merged
        }
        // `print f` → `printf`, `uint 16_t` → `uint16_t`, `count er` → `counter` (used elsewhere)
        s = replace("([A-Za-z_][A-Za-z0-9_]*) ([A-Za-z0-9_]+)", in: s) { m in
            let (a, b) = (m.groups[1], m.groups[2])
            let merged = a + b
            guard vocabulary.contains(merged) || (counts[merged] ?? 0) >= 2,
                  !(vocabulary.contains(a) && vocabulary.contains(b)),
                  !language.keywords.contains(a) else { return m.groups[0] }
            log.record(m.groups[0], merged)
            return merged
        }
        return s
    }

    private static func correctWords(_ segment: String, language: CodeLanguage, vocabulary: Vocabulary,
                                     counts: [String: Int], log: Log) -> String {
        replace("[A-Za-z0-9_]+", in: segment) { m in
            let token = m.groups[0]
            let preceding = m.before.last
            // Literal bases (`4'b1010`, `clk'event`), escapes, assembly hex (`$1F`).
            if preceding == "'" || preceding == "\\" { return token }
            if preceding == "$", language.blockStyle == .assembly { return token }
            // `DMA.CTRL = D;`, `x = f(O)`: a zero read as a letter, where a value goes and the
            // letter isn't a name used anywhere else.
            if ["O", "o", "D"].contains(token), (counts[token] ?? 0) <= 1, language.blockStyle == .braces,
               let left = m.before.last(where: { $0 != " " }), "=(,[".contains(left),
               m.after.first(where: { $0 != " " }).map({ ";),]".contains($0) }) ?? true {
                log.record(token, "0")
                return "0"
            }
            guard let fixed = corrected(token, language: language, vocabulary: vocabulary, counts: counts) else { return token }
            log.record(token, fixed)
            return fixed
        }
    }

    private static let numberPattern = try? NSRegularExpression(pattern: "^(0[xX][0-9A-Fa-f]+|0[bB][01]+|[0-9]+)[uUlLfF]*$")

    private static func corrected(_ token: String, language: CodeLanguage, vocabulary: Vocabulary,
                                  counts: [String: Int]) -> String? {
        guard let first = token.first, !vocabulary.contains(token) else { return nil }
        if first.isNumber {
            let range = NSRange(location: 0, length: (token as NSString).length)
            if numberPattern?.firstMatch(in: token, range: range) != nil { return nil }
            // `1G` → `16`, `2O` → `20`: a number with letters that look like digits.
            let digits: [Character: Character] = ["o": "0", "O": "0", "l": "1", "I": "1", "|": "1",
                                                  "G": "6", "S": "5", "Z": "2", "B": "8", "g": "9", "q": "9"]
            guard token.allSatisfy({ $0.isNumber || digits[$0] != nil }) else { return nil }
            return String(token.map { digits[$0] ?? $0 })
        }
        guard token.count >= 3 else { return nil }
        if language.isCaseSensitive, let shouted = capitalized(token, vocabulary: vocabulary, counts: counts) { return shouted }
        if let match = bestMatch(for: token, vocabulary: vocabulary, counts: counts) {
            guard !language.isCaseSensitive else { return match }
            // VHDL and assembly ignore case: keep the case it was written in.
            return token == token.uppercased() ? match.uppercased() : match.lowercased()
        }
        return token.contains("_") ? correctedParts(token, vocabulary: vocabulary) : nil
    }

    /// Lowercase letters whose capital is written the same way, only bigger.
    private static let sameShapeLetters = Set("cosuvwxzkp")

    /// A register-style name written partly in small letters: `EvSys` → `EVSYS`, `CH1Mux` → `CH1MUX`,
    /// and with a misread capital too, `EuSys` → `EVSYS`. Only when the capitalized name is known,
    /// and the word isn't an ordinary `Title` (`Data`, `Status` stay): it has a capital after a
    /// small letter, or its small letters look like capitals.
    private static func capitalized(_ token: String, vocabulary: Vocabulary, counts: [String: Int]) -> String? {
        let upper = token.uppercased()
        guard upper != token, token.first?.isUppercase == true else { return nil }
        let letters = Array(token)
        let capitalAfterSmall = letters.indices.dropFirst().contains { letters[$0].isUppercase && letters[$0 - 1].isLowercase }
        let smallLookCapital = letters.filter(\.isLowercase).allSatisfy { sameShapeLetters.contains($0) }
        guard capitalAfterSmall || smallLookCapital else { return nil }
        if vocabulary.words.contains(upper) { return upper }
        // A `CamelCase` name used again elsewhere is one of yours.
        guard (counts[token] ?? 0) <= 1,
              let match = bestMatch(for: upper, vocabulary: vocabulary, counts: [:], limit: 0.75),
              match == match.uppercased() else { return nil }
        return match
    }

    /// Suffixes of AVR register constants, written in small letters (`DMA_CH_ENABLE_bm`).
    static let constantSuffixes: Set<String> = ["gc", "gm", "gp", "bm", "bp", "vect"]

    /// Corrects the pieces of an `A_B_C` name one at a time: `EVSYS_Mux_TCCO_OVF_gc` →
    /// `EVSYS_MUX_TCC0_OVF_gc`.
    private static func correctedParts(_ token: String, vocabulary: Vocabulary) -> String? {
        var pieces = token.split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        // Mostly capitals, like a register constant: small letters in a piece were meant big.
        let isConstant = isConstantStyle(pieces)
        var changed = false
        for k in pieces.indices {
            let piece = pieces[k]
            guard piece.count >= 3, !constantSuffixes.contains(piece), !vocabulary.contains(piece),
                  !vocabulary.parts.contains(piece) else { continue }
            var fixed = piece
            if isConstant, piece.first?.isUppercase == true,
               piece.filter(\.isLowercase).allSatisfy({ sameShapeLetters.contains($0) }) {
                fixed = piece.uppercased()
            }
            if !vocabulary.parts.contains(fixed),
               let match = bestMatch(for: fixed, vocabulary: vocabulary, counts: [:], parts: true) {
                fixed = match
            }
            if fixed != piece {
                pieces[k] = fixed
                changed = true
            }
        }
        // The `_bm` / `_gc` suffix, misread as `ge`, `g0`, `96`, `Dn` …
        if isConstant, pieces.count >= 2, let last = pieces.last, last.count == 2, !constantSuffixes.contains(last),
           let suffix = constantSuffix(for: last, after: Array(pieces.dropLast()), vocabulary: vocabulary) {
            pieces[pieces.count - 1] = suffix
            changed = true
        }
        return changed ? pieces.joined(separator: "_") : nil
    }

    /// Pieces mostly in capitals, like a register constant (`DMA_CH_Enable_bm`).
    private static func isConstantStyle(_ pieces: [String]) -> Bool {
        let named = pieces.filter { $0.count >= 2 && $0.contains(where: \.isLetter) && !constantSuffixes.contains($0) }
        let capitals = named.filter { $0 == $0.uppercased() }.count
        return capitals > 0 && capitals * 2 > named.count
    }

    /// The suffix a misread `_gc` / `_bm` was: the one that makes a known name, else the one that
    /// usually follows the piece before it, else the one it looks like.
    private static func constantSuffix(for written: String, after pieces: [String], vocabulary: Vocabulary) -> String? {
        let stem = pieces.joined(separator: "_")
        let candidates = ["gc", "bm", "bp", "gm", "gp"]
        if let known = candidates.first(where: { vocabulary.contains(stem + "_" + $0) }) { return known }
        if let previous = pieces.last, let usual = vocabulary.suffixAfter[previous] { return usual }
        // By its look only when it can't be a number or a piece of a name (`SIZE_64`, `PORT_PA`).
        let hasSmall = written.contains(where: \.isLowercase)
        let mixed = written.contains(where: \.isNumber) && written.contains(where: \.isLetter)
        guard hasSmall || mixed else { return nil }
        let first = written.first.map { Character($0.lowercased()) }
        let second = written.last.map { Character($0.lowercased()) }
        let g: Set<Character> = ["g", "9", "q", "6"]
        let b: Set<Character> = ["b", "d", "h", "6"]
        if let first, g.contains(first) {
            return second == "m" || second == "n" ? "gm" : (second == "p" ? "gp" : "gc")
        }
        if let first, b.contains(first) {
            return second == "p" ? "bp" : "bm"
        }
        return nil
    }

    /// Most edits a word of this length may need to count as a misreading of another word.
    /// A lookalike character costs 0.35; any other change 1.
    static func threshold(for length: Int) -> Double {
        switch length {
        case ..<3: 0
        case 3: 0.4
        case 4...5: 0.75
        case 6...8: 1.1
        default: 1.5
        }
    }

    /// The one word `token` is most likely a misreading of, if there is a clear one.
    private static func bestMatch(for token: String, vocabulary: Vocabulary, counts: [String: Int],
                                  limit: Double? = nil, parts: Bool = false) -> String? {
        let chars = Array(token)
        let length = chars.count
        let tokenCount = counts[token] ?? 0
        var maximum = limit ?? threshold(for: length)
        // A name written the same way several times was probably meant: only lookalikes may change it.
        if tokenCount >= 2 { maximum = min(maximum, 0.75) }
        guard maximum > 0 else { return nil }
        let caseInsensitive = !vocabulary.language.isCaseSensitive
        // In a long capitalized name one misread capital is affordable (`ADDRITRL` → `ADDRCTRL`);
        // in a short one it makes another name (`COMPA` / `COMPB`).
        let capitalSwap = !caseInsensitive && length >= 7 && token == token.uppercased()
            && token.filter(\.isLetter).count >= 6 ? 1.0 : 2.0

        var best: String?
        var bestCost = Double.infinity
        var secondCost = Double.infinity
        func consider(_ word: String, _ wordChars: [Character], weak: Bool) {
            // `Counter` (a type) is not a misread `counter`.
            if weak, !caseInsensitive, chars.first?.isUppercase != wordChars.first?.isUppercase { return }
            let cap = weak ? min(maximum, 0.75) : maximum
            let cost = distance(chars, wordChars, caseInsensitive: caseInsensitive, limit: cap, capitalSwap: capitalSwap)
            guard cost <= cap else { return }
            if let current = best, current.lowercased() == word.lowercased() {
                // The same word in another case is not a rival: keep the closer spelling.
                if cost < bestCost {
                    bestCost = cost
                    best = word
                }
            } else if cost < bestCost {
                secondCost = bestCost
                bestCost = cost
                best = word
            } else if cost < secondCost {
                secondCost = cost
            }
        }

        let table = parts ? vocabulary.partTargets : vocabulary.targets
        for targetLength in max(3, length - 2)...(length + 2) {
            for target in table[targetLength] ?? [] {
                consider(target.word, target.characters, weak: target.isWeak)
            }
        }
        // Names used more often in this code correct their one-off misreadings, through lookalike
        // characters only (`setLed` is not a misread `getLed`).
        for (word, count) in counts where count >= 2 && count > tokenCount && word.count >= 3
            && abs(word.count - length) <= 2 && !vocabulary.contains(word) {
            consider(word, Array(word), weak: true)
        }
        guard let best, secondCost - bestCost >= 0.3 else { return nil }
        return best
    }

    // MARK: Lookalike edit distance

    /// Pairs of characters handwriting recognition mixes up (lowercase).
    private static let lookalikes: Set<String> = {
        let pairs = [
            "1l", "1i", "li", "1|", "l|", "i|", "1!", "l!", "i!", "ij", "1/", "l/", "|/",
            "0o", "0d", "5s", "6g", "6b", "8b", "2z", "9g", "9q", "gq", "7t", "t+", "tf",
            "uv", "nh", "nu", "ao", "ce", "*#"
        ]
        return Set(pairs.map { pair in String(pair.sorted()) })
    }()
    /// Capital letters handwriting recognition mixes up with each other (`D` for a round `O`).
    private static let capitalLookalikes: Set<String> = ["il", "uv", "do"]
    /// Letters whose capital looks like the small letter.
    private static let caseAlike: Set<String> = ["c", "o", "s", "u", "v", "w", "x", "z", "k", "p"]
    /// Two characters read for one: `rn` for `m`, `vv` for `w`, `cl` for `d`, `ri` for `n`.
    private static let merges: [String: String] = ["rn": "m", "vv": "w", "cl": "d", "ri": "n"]

    /// Digits and capital letters carry meaning (`uint16_t`/`uint32_t`, `COMPA`/`COMPB`), so they
    /// only ever change into a lookalike, except in long capitalized names (`capitalSwap`).
    private static func substitutionCost(_ x: Character, _ y: Character, caseInsensitive: Bool,
                                         capitalSwap: Double = 2) -> Double {
        if x == y { return 0 }
        let lx = x.lowercased()
        let ly = y.lowercased()
        if lx == ly {
            if caseInsensitive { return 0 }
            return caseAlike.contains(lx) ? 0.15 : 0.8
        }
        let pair = String((lx + ly).sorted())
        let capitals = x.isUppercase && y.isUppercase && !caseInsensitive
        if capitals { return capitalLookalikes.contains(pair) ? 0.35 : capitalSwap }
        if lookalikes.contains(pair) { return 0.35 }
        if x.isNumber || y.isNumber { return 2 }
        return 1
    }

    private static func indelCost(_ c: Character, caseInsensitive: Bool) -> Double {
        if c == "_" { return 0.4 }
        if c.isNumber || (c.isUppercase && !caseInsensitive) { return 2 }
        return 1
    }

    private static func isMerge(_ p: Character, _ q: Character, into r: Character) -> Bool {
        merges[(String(p) + String(q)).lowercased()] == r.lowercased()
    }

    /// Edit distance where lookalike characters are cheap and digits are expensive. Returns
    /// infinity as soon as the result must exceed `limit`.
    static func distance(_ a: [Character], _ b: [Character], caseInsensitive: Bool, limit: Double,
                         capitalSwap: Double = 2) -> Double {
        let n = a.count
        let m = b.count
        guard abs(n - m) <= 2 else { return .infinity }
        let width = m + 1
        var d = [Double](repeating: .infinity, count: (n + 1) * width)
        d[0] = 0
        for j in stride(from: 1, through: m, by: 1) {
            d[j] = d[j - 1] + indelCost(b[j - 1], caseInsensitive: caseInsensitive)
        }
        // A merge (`rn` → `m`) reaches back two rows, so give up only when two rows in a row are
        // over the limit.
        var previousRowMinimum = 0.0
        for i in stride(from: 1, through: n, by: 1) {
            d[i * width] = d[(i - 1) * width] + indelCost(a[i - 1], caseInsensitive: caseInsensitive)
            var rowMinimum = d[i * width]
            for j in stride(from: 1, through: m, by: 1) {
                var cost = min(d[(i - 1) * width + j] + indelCost(a[i - 1], caseInsensitive: caseInsensitive),
                               d[i * width + j - 1] + indelCost(b[j - 1], caseInsensitive: caseInsensitive),
                               d[(i - 1) * width + j - 1] + substitutionCost(a[i - 1], b[j - 1], caseInsensitive: caseInsensitive,
                                                                             capitalSwap: capitalSwap))
                if i >= 2, isMerge(a[i - 2], a[i - 1], into: b[j - 1]) {
                    cost = min(cost, d[(i - 2) * width + j - 1] + 0.35)
                }
                if j >= 2, isMerge(b[j - 2], b[j - 1], into: a[i - 1]) {
                    cost = min(cost, d[(i - 1) * width + j - 2] + 0.35)
                }
                d[i * width + j] = cost
                rowMinimum = min(rowMinimum, cost)
            }
            if rowMinimum > limit, previousRowMinimum > limit { return .infinity }
            previousRowMinimum = rowMinimum
        }
        return d[n * width + m]
    }

    // MARK: Learning from your corrections

    private static func wordsKey(_ language: CodeLanguage) -> String { "code.learned.words.\(language.rawValue)" }
    private static func replacementsKey(_ language: CodeLanguage) -> String { "code.learned.replacements.\(language.rawValue)" }

    static func learnedWords(for language: CodeLanguage) -> [String: Int] {
        UserDefaults.standard.dictionary(forKey: wordsKey(language)) as? [String: Int] ?? [:]
    }

    static func learnedReplacements(for language: CodeLanguage) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: replacementsKey(language)) as? [String: String] ?? [:]
    }

    /// Number of names and fixes learned, across all languages.
    static var learnedCount: Int {
        CodeLanguage.allCases.reduce(0) { $0 + learnedWords(for: $1).count + learnedReplacements(for: $1).count }
    }

    static func forgetLearned() {
        for language in CodeLanguage.allCases {
            UserDefaults.standard.removeObject(forKey: wordsKey(language))
            UserDefaults.standard.removeObject(forKey: replacementsKey(language))
        }
    }

    /// Remembers what you changed between the code as it was produced (`original`) and as you
    /// saved it (`final`): names you typed become known words, and a word you corrected to a
    /// similar-looking one is corrected that way next time. Renaming something (`x` → `count`)
    /// isn't a misreading and isn't learned.
    static func learn(final: String, original: String, language: CodeLanguage) {
        guard language != .plainText, final != original else { return }
        let vocabulary = vocabulary(for: language)

        let before = Set(original.components(separatedBy: "\n").flatMap { names(in: CodeLexer.code(of: $0, language: language)) })
        var words = learnedWords(for: language)
        for line in final.components(separatedBy: "\n") {
            for word in names(in: CodeLexer.code(of: line, language: language))
            where word.count >= 3 && !before.contains(word) && !vocabulary.contains(word) {
                words[word, default: 0] += 1
            }
        }
        if words.count > 1500 {
            words = Dictionary(uniqueKeysWithValues: words.sorted { $0.value > $1.value }.prefix(1200).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(words, forKey: wordsKey(language))

        func contentLines(_ text: String) -> [String] {
            text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let oldLines = contentLines(original)
        let newLines = contentLines(final)
        guard oldLines.count == newLines.count else { return }
        var replacements = learnedReplacements(for: language)
        for (old, new) in zip(oldLines, newLines) where old != new {
            let a = old.split(separator: " ").map(String.init)
            let b = new.split(separator: " ").map(String.init)
            guard a.count == b.count else { continue }
            let changed = a.indices.filter { a[$0] != b[$0] }
            guard !changed.isEmpty, changed.count <= 2, changed.count < a.count else { continue }
            for k in changed where a[k].count <= 24 && !vocabulary.contains(a[k]) {
                let cost = distance(Array(a[k]), Array(b[k]), caseInsensitive: !language.isCaseSensitive, limit: 10)
                guard cost <= max(0.8, 0.35 * Double(a[k].count)) else { continue }
                replacements[a[k]] = b[k]
            }
        }
        if replacements.count > 500 {
            replacements = Dictionary(uniqueKeysWithValues: replacements.prefix(400).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(replacements, forKey: replacementsKey(language))
    }

    // MARK: Regex helpers

    struct RegexMatch {
        /// `groups[0]` is the whole match; a group that didn't take part is "".
        let groups: [String]
        let before: String
        let after: String
    }

    private static var regexCache: [String: NSRegularExpression] = [:]
    private static let regexLock = NSLock()

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        regexLock.lock()
        defer { regexLock.unlock() }
        if let cached = regexCache[pattern] { return cached }
        let compiled = try? NSRegularExpression(pattern: pattern)
        regexCache[pattern] = compiled
        return compiled
    }

    private static func matches(_ pattern: String, in text: String) -> [RegexMatch] {
        guard let regex = regex(pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { result in
            let groups = (0..<result.numberOfRanges).map { k -> String in
                let range = result.range(at: k)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            let end = result.range.location + result.range.length
            return RegexMatch(groups: groups, before: ns.substring(to: result.range.location), after: ns.substring(from: end))
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> RegexMatch? {
        matches(pattern, in: text).first
    }

    /// Replaces every match with `transform(match)`. `before` is the text before the match in
    /// the original string.
    private static func replace(_ pattern: String, in text: String, _ transform: (RegexMatch) -> String) -> String {
        guard let regex = regex(pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let groups = (0..<match.numberOfRanges).map { k -> String in
                let range = match.range(at: k)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            let end = match.range.location + match.range.length
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += transform(RegexMatch(groups: groups, before: ns.substring(to: match.range.location),
                                           after: ns.substring(from: end)))
            last = end
        }
        result += ns.substring(from: last)
        return result
    }
}
