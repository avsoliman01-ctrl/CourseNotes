import CoreGraphics
import Foundation

/// One line of code before formatting.
struct CodeLine: Equatable {
    var text: String
    /// Indentation level (0 = leftmost), read from the handwriting or the typed text.
    var level: Int
    /// The line is inside a `/* … */` comment opened on an earlier line: formatting leaves it alone.
    var isComment = false
}

enum CodeSegmentKind {
    case code, string, comment
}

struct CodeSegment {
    var kind: CodeSegmentKind
    var text: String
}

/// Splits a line into code, string literals and comments, so fixes never touch the inside of a
/// string or a comment.
enum CodeLexer {
    static func segments(of line: String, language: CodeLanguage) -> [CodeSegment] {
        let chars = Array(line)
        var segments: [CodeSegment] = []
        var current = ""
        var i = 0

        func flush() {
            guard !current.isEmpty else { return }
            segments.append(CodeSegment(kind: .code, text: current))
            current = ""
        }
        func starts(with marker: String, at index: Int) -> Bool {
            let m = Array(marker)
            guard !m.isEmpty, index + m.count <= chars.count else { return false }
            return Array(chars[index..<(index + m.count)]) == m
        }
        /// `a'`, `4'b0`, `clk'event`: a quote right after a name or number isn't a string.
        func followsWord(_ index: Int) -> Bool {
            guard index > 0 else { return false }
            let p = chars[index - 1]
            return p.isLetter || p.isNumber || p == "_" || p == ")" || p == "]" || p == "'"
        }

        while i < chars.count {
            if language.lineComments.contains(where: { starts(with: $0, at: i) }) {
                flush()
                segments.append(CodeSegment(kind: .comment, text: String(chars[i...])))
                return segments
            }
            if let block = language.blockComment, starts(with: block.open, at: i) {
                flush()
                var j = i + block.open.count
                while j < chars.count, !starts(with: block.close, at: j) { j += 1 }
                j = min(chars.count, j + block.close.count)
                segments.append(CodeSegment(kind: .comment, text: String(chars[i..<j])))
                i = j
                continue
            }
            let c = chars[i]
            if c == "'", language == .vhdl || language == .rust, i + 2 < chars.count, chars[i + 2] == "'", !followsWord(i) {
                flush()
                segments.append(CodeSegment(kind: .string, text: String(chars[i...(i + 2)])))
                i += 3
                continue
            }
            if language.stringDelimiters.contains(c), !(c == "'" && followsWord(i)) {
                flush()
                var j = i + 1
                while j < chars.count {
                    if chars[j] == "\\" { j += 2; continue }
                    if chars[j] == c { j += 1; break }
                    j += 1
                }
                j = min(j, chars.count)
                segments.append(CodeSegment(kind: .string, text: String(chars[i..<j])))
                i = j
                continue
            }
            current.append(c)
            i += 1
        }
        flush()
        return segments
    }

    /// The line without its string literals and comments.
    static func code(of line: String, language: CodeLanguage) -> String {
        segments(of: line, language: language).filter { $0.kind == .code }.map(\.text).joined()
    }

    /// For each line, whether it starts inside a `/* … */` comment opened on an earlier line.
    static func blockCommentFlags(_ lines: [String], language: CodeLanguage) -> [Bool] {
        guard let block = language.blockComment else { return lines.map { _ in false } }
        var inComment = false
        return lines.map { line in
            let starts = inComment
            if inComment {
                if line.contains(block.close) { inComment = false }
            } else if let last = segments(of: line, language: language).last, last.kind == .comment,
                      last.text.hasPrefix(block.open),
                      !(last.text.count >= block.open.count + block.close.count && last.text.hasSuffix(block.close)) {
                inComment = true
            }
            return starts
        }
    }
}

/// Turns recognized (or typed) lines into tidy code:
///
/// 1. Characters handwriting recognition gets wrong in code are put right: smart quotes, dashes,
///    letters read in numbers (`1O` → `10`), misread keywords (`whiIe` → `while`), registers
///    (`r1G` → `r16`), Verilog literals (`4'blOlO` → `4'b1010`).
/// 2. Braces: a `{` read as `E`, `€` or `ε` (or a `}` read as `3`, `J` or `)`) is restored where
///    the code needs one, and closing braces recognition dropped are added back where the
///    handwritten indentation shows a block ends.
/// 3. Lines are re-indented: by brace depth, `begin`/`end` depth, columns for assembly, or the
///    handwritten indentation for Python, VHDL and MATLAB.
enum CodeFormatter {
    /// What a handwritten `{` is often read as.
    static let openLookalikes: Set<Character> = ["{", "E", "e", "€", "£", "ε", "Ɛ", "Σ", "ξ", "(", "[", "f", "t"]
    /// What a handwritten `}` is often read as.
    static let closeLookalikes: Set<Character> = ["}", "3", ")", "]", "J", "j", "y", "Y", "?", "S", "Z", "z", "2", "7", ">", "ʒ", "Ʒ", "з"]
    static let braceLookalikes = openLookalikes.union(closeLookalikes)

    // MARK: Entry points

    static func format(_ input: [CodeLine], language: CodeLanguage, indentWidth: Int = 4) -> String {
        let width = max(1, indentWidth)
        let inComment = CodeLexer.blockCommentFlags(input.map(\.text), language: language)
        var lines = zip(input, inComment).map { line, isComment in
            isComment
                ? CodeLine(text: line.text.trimmingCharacters(in: .whitespaces), level: max(0, line.level), isComment: true)
                : CodeLine(text: clean(line.text, language: language), level: max(0, line.level))
        }
        while lines.first?.text.isEmpty == true { lines.removeFirst() }
        while lines.last?.text.isEmpty == true { lines.removeLast() }

        let output: [String]
        switch language.blockStyle {
        case .braces:
            lines = fixBraceGlyphs(lines, language: language)
            lines = repairBraces(lines, language: language)
            output = indentBraces(lines, language: language, width: width)
        case .indentation:
            output = fixPythonColons(lines).map { indented($0, width: width) }
        case .beginEnd:
            output = indentBeginEnd(lines, language: language, width: width)
        case .keywords, .plain:
            output = lines.map { indented($0, width: width) }
        case .assembly:
            output = formatAssembly(lines, language: language)
        }
        return output.joined(separator: "\n")
    }

    /// Re-formats typed code (or recognized code after editing), reading indentation from spaces.
    static func format(text: String, language: CodeLanguage, indentWidth: Int = 4) -> String {
        let width = max(1, indentWidth)
        let raw = normalizeTyped(text)
            .replacingOccurrences(of: "\t", with: String(repeating: " ", count: width))
            .components(separatedBy: "\n")
        let trimmed = raw.map { $0.trimmingCharacters(in: .whitespaces) }
        let contentIndices = raw.indices.filter { !trimmed[$0].isEmpty }
        let positions = contentIndices.map { CGFloat(raw[$0].prefix { $0 == " " }.count) }
        let levels = indentLevels(for: positions, step: 2)

        var lines = trimmed.map { CodeLine(text: $0, level: 0) }
        for (k, index) in contentIndices.enumerated() {
            lines[index].level = levels[k]
        }
        return format(lines, language: language, indentWidth: width)
    }

    /// Undoes the iPad keyboard's smart punctuation, which breaks code.
    static func normalizeTyped(_ text: String) -> String {
        var t = text
        for (from, to) in [("“", "\""), ("”", "\""), ("„", "\""), ("‘", "'"), ("’", "'"), ("—", "--"), ("…", "...")] {
            t = t.replacingOccurrences(of: from, with: to)
        }
        return t
    }

    /// Groups left edges into indentation levels: edges closer than `step` share a level.
    static func indentLevels(for positions: [CGFloat], step: CGFloat) -> [Int] {
        guard step > 0 else { return positions.map { _ in 0 } }
        var starts: [CGFloat] = []
        for x in positions.sorted() where starts.last.map({ x - $0 >= step }) ?? true {
            starts.append(x)
        }
        return positions.map { x in starts.lastIndex { $0 <= x + 0.001 } ?? 0 }
    }

    private static func indented(_ line: CodeLine, width: Int) -> String {
        line.text.isEmpty ? "" : String(repeating: " ", count: line.level * width) + line.text
    }

    private static func nextContent(after index: Int, in lines: [CodeLine]) -> Int? {
        lines.indices.first { $0 > index && !lines[$0].text.isEmpty }
    }

    private static func previousContent(before index: Int, in lines: [CodeLine]) -> Int? {
        lines.indices.last { $0 < index && !lines[$0].text.isEmpty }
    }

    // MARK: Character and word fixes

    /// Words that start a line and are often capitalized by hand (`If`, `Return`).
    private static let capitalizedStarters: Set<String> = [
        "if", "else", "elif", "for", "while", "do", "switch", "case", "default", "return", "break", "continue",
        "int", "char", "float", "double", "void", "bool", "long", "short", "unsigned", "signed", "struct",
        "class", "enum", "public", "private", "protected", "static", "const", "def", "import", "from", "print",
        "module", "endmodule", "begin", "end", "assign", "always", "initial", "wire", "reg", "input", "output",
        "inout", "func", "fn", "let", "var", "try", "catch", "goto", "function", "include", "define"
    ]

    static func clean(_ text: String, language: CodeLanguage) -> String {
        let normalized = normalizeCharacters(text, language: language)
        var result = CodeLexer.segments(of: normalized, language: language).map { segment -> String in
            switch segment.kind {
            case .code: fixCode(segment.text, language: language)
            case .string: fixString(segment.text, language: language)
            case .comment: segment.text
            }
        }.joined().trimmingCharacters(in: .whitespaces)

        guard language.isCaseSensitive, language.blockStyle != .plain else { return result }
        // `1f (` / `lf (` → `if (`
        if language.keywords.contains("if") {
            result = sub(result, "^[1l|I]f(?=\\s*\\()", "if")
        }
        if let range = result.range(of: "^[A-Z][a-z]+\\b", options: .regularExpression) {
            let word = String(result[range])
            let lower = word.lowercased()
            if capitalizedStarters.contains(lower),
               language.keywords.contains(lower) || language.types.contains(lower),
               !language.keywords.contains(word), !language.types.contains(word) {
                result.replaceSubrange(range, with: lower)
            }
        }
        return result
    }

    static func normalizeCharacters(_ text: String, language: CodeLanguage) -> String {
        var t = text
        let notEqual = language == .vhdl ? "/=" : (language == .matlab ? "~=" : "!=")
        let replacements: [(String, String)] = [
            ("“", "\""), ("”", "\""), ("„", "\""), ("‘", "'"), ("’", "'"), ("‚", ","),
            ("×", "*"), ("÷", "/"), ("−", "-"), ("–", "-"), ("…", "..."), ("·", "."),
            ("≤", "<="), ("≥", ">="), ("≠", notEqual), ("→", "->"), ("⇒", "=>"),
            ("«", "<<"), ("»", ">>"), ("\u{00A0}", " "),
            // A zero written with a slash through it.
            ("Ø", "0"), ("ø", "0"), ("∅", "0"), ("⌀", "0")
        ]
        for (from, to) in replacements {
            t = t.replacingOccurrences(of: from, with: to)
        }
        // VHDL comments start with --, which a long dash usually is.
        t = t.replacingOccurrences(of: "—", with: language == .vhdl ? "--" : "-")
        if language != .vhdl {
            t = t.replacingOccurrences(of: "¬", with: "!")
        }
        if language == .verilog || language == .systemVerilog {
            t = t.replacingOccurrences(of: "©", with: "@")
        }
        return t
    }

    private static func fixCode(_ segment: String, language: CodeLanguage) -> String {
        var s = sub(segment, "\\s+", " ")
        if language.blockStyle != .assembly {
            s = sub(s, "([(\\[])\\s+", "$1")
            s = sub(s, "\\s+([)\\],;])", "$1")
        } else {
            s = sub(s, "\\s+,", ",")
        }
        s = sub(s, ",(?=\\S)", ", ")

        if language == .verilog || language == .systemVerilog {
            s = fixVerilogLiterals(s)
        }
        s = replaceMatches(in: s, pattern: "[A-Za-z0-9_]+") { fixWord($0, language: language) }

        switch language {
        case .vhdl:
            s = sub(s, " <- ", " <= ")
            s = sub(s, ":\\s?-(?=\\s)", ":=")
            s = sub(s, "=\\s?[7)](?=\\s|$)", "=>")
            s = sub(s, "= >", "=>")
        case .verilog, .systemVerilog:
            s = sub(s, " <- ", " <= ")
            s = sub(s, "\\balways\\s*[aQ]\\s*(?=\\()", "always @")
        case .avrAssembly, .armAssembly:
            s = fixRegisters(s, language: language)
        default:
            break
        }

        if language.blockStyle == .braces || language.blockStyle == .beginEnd {
            // `if(` → `if (`, `printf (` → `printf(`
            s = sub(s, "\\b(if|for|while|switch|catch|foreach|using|lock)\\(", "$1 (")
            s = replaceMatches(in: s, pattern: "\\b[A-Za-z_][A-Za-z0-9_]* \\(") { match in
                let word = String(match.dropLast(2))
                return language.keywords.contains(word) || language.types.contains(word) ? match : word + "("
            }
        }
        if language.blockStyle == .braces {
            s = sub(s, "\\)\\{", ") {")
            s = sub(s, "\\b(else|do|try|finally)\\{", "$1 {")
            s = sub(s, "\\}(else|while|catch|finally)\\b", "} $1")
            s = spaceOperators(s, language: language)
        }
        return s
    }

    /// One space around assignments, comparisons, `&&`, `||`, `|` and shifts, however recognition
    /// spaced them: `DMA.CTRL= DMA_ENABLE_bm` → `DMA.CTRL = DMA_ENABLE_bm`, `|DMA_CH_SINGLE_bm` →
    /// `| DMA_CH_SINGLE_bm`. `<`, `>`, `*`, `&` and `-` are left alone (templates, pointers, signs),
    /// and Rust, whose closures are written `|x|`, isn't touched.
    private static func spaceOperators(_ segment: String, language: CodeLanguage) -> String {
        guard language != .rust else { return segment }
        var s = sub(segment, "\\s*(===|!==|<<=|>>=|\\?\\?=|:=|=>|==|!=|<=|>=|[-+*/%&|^]=|=)\\s*", " $1 ")
        s = sub(s, "\\s*(&&|\\|\\|)\\s*", " $1 ")
        s = sub(s, "(?<![|\\s])\\s*\\|(?![|=])\\s*|(?<=\\s)\\|(?![|=])\\s*", " | ")
        s = sub(s, "(?<![<\\s])\\s*<<(?![<=])\\s*|(?<=\\s)<<(?![<=])\\s*", " << ")
        if language == .c || language == .javascript || language == .go {
            s = sub(s, "(?<![>\\s])\\s*>>(?![>=])\\s*|(?<=\\s)>>(?![>=])\\s*", " >> ")
        }
        // `[=]` (a C++ lambda capturing everything) keeps its brackets tight.
        s = sub(s, "([(\\[]) +", "$1")
        s = sub(s, " +([)\\]])", "$1")
        if [.c, .cpp, .java, .csharp].contains(language) {
            // A cast: `(uint8_t) (value)` → `(uint8_t)(value)`; `if (ready) (…)` keeps its space.
            s = sub(s, "(?<![A-Za-z0-9_\\])])(?<!if )(?<!while )(?<!for )(?<!switch )(\\([A-Za-z_][A-Za-z0-9_]*\\s*\\**\\)) (?=\\()", "$1")
        }
        return sub(s, " {2,}", " ")
    }

    private static func fixWord(_ word: String, language: CodeLanguage) -> String {
        guard let first = word.first else { return word }
        if first.isNumber { return fixNumber(word) }
        if word.count > 2, word.hasPrefix("Ox") || word.hasPrefix("OX") || word.hasPrefix("ox"),
           word.dropFirst(2).allSatisfy(\.isHexDigit) {
            return "0x" + word.dropFirst(2)
        }
        let known = language.keywords.union(language.types).union(language.directives)
        if known.contains(word) { return word }
        if !language.isCaseSensitive, known.contains(word.lowercased()) { return word }
        // Short words are too easy to mistake for a keyword, unless a digit shows they were misread.
        guard word.count >= 3 || word.contains(where: \.isNumber) else { return word }
        guard let keyword = foldIndex[language]?[fold(word)], keyword != word else { return word }
        if !language.isCaseSensitive, word == word.uppercased() { return keyword.uppercased() }
        return keyword
    }

    /// Letters and digits handwriting recognition mixes up, folded together, so `whiIe`, `retum`
    /// and `vvire` all fold the same as `while`, `return` and `wire`.
    static func fold(_ word: String) -> String {
        var w = word.lowercased()
        for (from, to) in [("rn", "m"), ("vv", "w"), ("cl", "d")] {
            w = w.replacingOccurrences(of: from, with: to)
        }
        return String(w.map { c -> Character in
            switch c {
            case "1", "i", "|", "!", "l": "l"
            case "0", "o": "o"
            case "5", "s": "s"
            case "9", "q", "g": "g"
            case "v", "u": "u"
            case "2", "z": "z"
            default: c
            }
        })
    }

    /// Folded keyword → keyword, per language. Folds two keywords share are left out.
    private static let foldIndex: [CodeLanguage: [String: String]] = {
        var result: [CodeLanguage: [String: String]] = [:]
        for language in CodeLanguage.allCases {
            var index: [String: String] = [:]
            var ambiguous = Set<String>()
            for word in language.keywords.union(language.types).union(language.directives) where word.count >= 2 {
                let key = fold(word)
                if let existing = index[key], existing != word {
                    ambiguous.insert(key)
                } else {
                    index[key] = word
                }
            }
            ambiguous.forEach { index.removeValue(forKey: $0) }
            result[language] = index
        }
        return result
    }()

    private static func digit(_ c: Character) -> Character {
        switch c {
        case "o", "O": "0"
        case "l", "I", "|": "1"
        default: c
        }
    }

    /// `1O` → `10`, `0xlF` → `0x1F`; a trailing `L`/`u`/`f` type suffix is kept.
    private static func fixNumber(_ word: String) -> String {
        let chars = Array(word)
        if chars.count > 2, chars[0] == "0", "xXbB".contains(chars[1]) {
            return String(chars[0...1]) + String(chars[2...].map(digit))
        }
        let suffixLength = chars.count > 1 && "uUlLfF".contains(chars[chars.count - 1]) ? 1 : 0
        let body = chars.dropLast(suffixLength)
        guard body.allSatisfy({ $0.isNumber || "oOlI".contains($0) }),
              body.contains(where: { !$0.isNumber }) else { return word }
        return String(body.map(digit)) + String(chars.suffix(suffixLength))
    }

    /// `4'blOlO` → `4'b1010`, `8 'h FO` → `8'hF0`.
    private static func fixVerilogLiterals(_ s: String) -> String {
        replaceMatches(in: s, pattern: "\\d*\\s*'\\s*[sS]?[bBoOdDhH]\\s*[0-9a-fA-FxXzZ_?lIoO]+") { match in
            let parts = match.components(separatedBy: "'")
            guard parts.count == 2 else { return match }
            let size = parts[0].trimmingCharacters(in: .whitespaces)
            var rest = Array(parts[1].replacingOccurrences(of: " ", with: ""))
            guard !rest.isEmpty else { return match }
            var base = String(rest.removeFirst())
            if base.lowercased() == "s", !rest.isEmpty {
                base += String(rest.removeFirst())
            }
            return size + "'" + base + String(rest.map(digit))
        }
    }

    /// VHDL bit strings and characters: `"1O1l"` → `"1010"`, `'l'` → `'1'`.
    private static func fixString(_ s: String, language: CodeLanguage) -> String {
        guard language == .vhdl || language == .verilog || language == .systemVerilog,
              s.count >= 3, let quote = s.first, s.last == quote else { return s }
        let inner = s.dropFirst().dropLast()
        if language == .vhdl, quote == "'", inner.count == 1, let c = inner.first {
            if "lI|".contains(c) { return "'1'" }
            if "oO".contains(c) { return "'0'" }
            return s
        }
        guard quote == "\"",
              inner.allSatisfy({ "01oOlI_-UXZWLH".contains($0) }),
              inner.contains(where: { "01".contains($0) }) else { return s }
        return "\"" + String(inner.map(digit)) + "\""
    }

    /// `r1G` → `r16`, `RlO` → `R10` (never a mnemonic like `rol`).
    private static func fixRegisters(_ s: String, language: CodeLanguage) -> String {
        let limit = language == .avrAssembly ? 31 : 15
        return replaceMatches(in: s, pattern: "\\b[rR][0-9oOlIsSzZbG]{1,2}\\b") { match in
            guard !language.keywords.contains(match.lowercased()), let prefix = match.first else { return match }
            let digits = String(match.dropFirst().map { c -> Character in
                switch c {
                case "o", "O": "0"
                case "l", "I": "1"
                case "s", "S": "5"
                case "z", "Z": "2"
                case "b", "G": "6"
                default: c
                }
            })
            guard let number = Int(digits), number <= limit else { return match }
            return String(prefix) + digits
        }
    }

    // MARK: Braces

    /// Restores braces read as other characters, using the line's context.
    private static func fixBraceGlyphs(_ input: [CodeLine], language: CodeLanguage) -> [CodeLine] {
        var lines = input
        var parenDepth = 0
        var bracketDepth = 0
        for i in lines.indices where !lines[i].text.isEmpty && !lines[i].isComment {
            var t = lines[i].text
            let level = lines[i].level
            let next = nextContent(after: i, in: lines)
            let previous = previousContent(before: i, in: lines)
            let nextDeeper = next.map { lines[$0].level > level } ?? false
            let previousDeeper = previous.map { lines[$0].level > level } ?? false

            func canClose(with c: Character) -> Bool {
                // A `)` or `]` that ends a multi-line call or list is real.
                !(c == ")" && parenDepth > 0) && !(c == "]" && bracketDepth > 0)
            }

            if t.count == 1, let c = t.first, c != "{", c != "}" {
                if openLookalikes.contains(c), nextDeeper {
                    t = "{"
                } else if closeLookalikes.contains(c), previousDeeper || (next == nil && previous != nil), canClose(with: c) {
                    t = "}"
                }
            } else if t.count >= 2 {
                // `if (x > 0) E` → `if (x > 0) {`
                if let last = t.last, last != "{", openLookalikes.contains(last) {
                    let body = String(t.dropLast())
                    let trimmed = body.trimmingCharacters(in: .whitespaces)
                    if body.hasSuffix(" ") || trimmed.hasSuffix(")"), opensBlock(trimmed, nextDeeper: nextDeeper) {
                        t = trimmed + " {"
                    }
                }
                // `3 else {` → `} else {`, `3;` → `};`
                if let first = t.first, first != "}", closeLookalikes.contains(first), previousDeeper, canClose(with: first) {
                    let rest = t.dropFirst().trimmingCharacters(in: .whitespaces)
                    let continues = ["else", "while", "catch", "finally"].contains { rest.hasPrefix($0) }
                    if rest == ";" {
                        t = "};"
                    } else if continues {
                        t = "} " + rest
                    }
                }
            }
            lines[i].text = t

            let code = CodeLexer.code(of: t, language: language)
            parenDepth = max(0, parenDepth + code.filter { $0 == "(" }.count - code.filter { $0 == ")" }.count)
            bracketDepth = max(0, bracketDepth + code.filter { $0 == "[" }.count - code.filter { $0 == "]" }.count)
        }
        return lines
    }

    /// Whether a line ending where a `{` was misread starts a block.
    private static func opensBlock(_ text: String, nextDeeper: Bool) -> Bool {
        if text.hasSuffix(")") { return true }
        let words = text.split(separator: " ").map(String.init)
        if let last = words.last, ["else", "do", "try", "finally"].contains(last) { return true }
        if text.hasSuffix("=") { return nextDeeper }
        return nextDeeper && words.count >= 2 && isBlockHeader(text)
    }

    private static let headerWords: Set<String> = [
        "if", "else", "for", "while", "do", "switch", "try", "catch", "finally", "foreach", "struct", "class",
        "enum", "union", "namespace", "interface", "func", "fn", "impl", "match", "loop", "guard", "unsafe",
        "extension", "protocol", "record", "public", "private", "protected", "internal", "static", "abstract",
        "sealed", "final", "export", "async", "override", "virtual", "inline", "trait", "mod", "select"
    ]

    /// A line that introduces a block: `if (…)`, `else`, `int main()`, `func f() -> Int`, `struct S`.
    static func isBlockHeader(_ text: String) -> Bool {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("}") {
            t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        guard !t.isEmpty, !t.hasSuffix(";"), !t.hasSuffix("{"), !t.hasSuffix(","), !t.hasSuffix("}") else { return false }
        let first = String(t.prefix { $0.isLetter || $0 == "_" })
        if headerWords.contains(first) { return true }
        return t.hasSuffix(")") && t.contains("(") && first != "return" && !first.isEmpty
    }

    /// Adds braces recognition missed entirely, using the handwritten indentation:
    /// a header with an indented block and no `{` gets one, and a block the indentation
    /// has left without a `}` is closed.
    private static func repairBraces(_ input: [CodeLine], language: CodeLanguage) -> [CodeLine] {
        var lines = input

        for i in lines.indices where !lines[i].text.isEmpty && !lines[i].isComment && isBlockHeader(lines[i].text) {
            let level = lines[i].level
            var j = i + 1
            var bodyLines = 0
            while j < lines.count, lines[j].text.isEmpty || lines[j].level > level {
                if !lines[j].text.isEmpty { bodyLines += 1 }
                j += 1
            }
            guard bodyLines > 0 else { continue }
            if let first = nextContent(after: i, in: lines), lines[first].text.hasPrefix("{") { continue }
            let closedLater = j < lines.count && lines[j].level == level && lines[j].text.hasPrefix("}")
            // A single indented statement is a valid brace-less body in C-like languages.
            if language.requiresBraces || bodyLines >= 2 || closedLater {
                lines[i].text += " {"
            }
        }

        struct OpenBlock {
            let level: Int
            /// The block's contents were written indented, so its end can be read from the indentation.
            let isIndented: Bool
        }
        var result: [CodeLine] = []
        var open: [OpenBlock] = []
        // Comments are written wherever there's room, so their indentation says nothing about blocks.
        let isCode = lines.map { line in
            !line.isComment && !CodeLexer.code(of: line.text, language: language).trimmingCharacters(in: .whitespaces).isEmpty
        }
        for index in lines.indices {
            var line = lines[index]
            if !isCode[index] {
                result.append(line)
                continue
            }
            let startsWithClose = line.text.hasPrefix("}")
            while let top = open.last, top.isIndented,
                  line.level < top.level || (line.level == top.level && !startsWithClose) {
                if line.level == top.level,
                   ["else", "catch", "finally", "while"].contains(where: { line.text.hasPrefix($0) }) {
                    // `else` where `} else` was meant; the `}` is counted below.
                    line.text = "} " + line.text
                    break
                }
                result.append(CodeLine(text: "}", level: top.level))
                open.removeLast()
            }

            let nextLevel = lines.indices.first { $0 > index && isCode[$0] }.map { lines[$0].level }
            for c in CodeLexer.code(of: line.text, language: language) {
                if c == "{" {
                    open.append(OpenBlock(level: line.level, isIndented: (nextLevel ?? line.level) > line.level))
                } else if c == "}" {
                    _ = open.popLast()
                }
            }
            result.append(line)
        }
        while let top = open.popLast() {
            result.append(CodeLine(text: "}", level: top.level))
        }
        return result
    }

    /// Operators that start a line continuing the statement above (`| DMA_CH_SRCDIR_INC_gc`).
    /// `*` and `&` are left out: at the start of a line they are usually a pointer.
    private static let continuationOperators = ["||", "|", "&&", "+", "-", "?", "<<", ">>", "==", "!=", ".", "->", "^", "%"]

    /// Indents by brace depth. `case` bodies, single-statement bodies and the continuation lines
    /// of a statement split over several lines get one extra level.
    private static func indentBraces(_ lines: [CodeLine], language: CodeLanguage, width: Int) -> [String] {
        var depth = 0
        var caseLevel: Int?
        var hanging = false
        // The statement above isn't finished: it doesn't end in `;`, `{`, `}` or a label's `:`.
        var unfinished = false
        var endsWithOperator = false
        var openParentheses = 0
        var output: [String] = []
        for line in lines {
            let t = line.text
            guard !t.isEmpty else {
                output.append("")
                continue
            }
            if line.isComment {
                output.append(commentLine(t, level: depth, width: width))
                continue
            }
            let code = CodeLexer.code(of: t, language: language)
            let leadingCloses = code.prefix { $0 == "}" || $0 == " " }.filter { $0 == "}" }.count
            let opens = code.filter { $0 == "{" }.count
            let closes = code.filter { $0 == "}" }.count

            var level = max(0, depth - leadingCloses)
            if let cl = caseLevel, level < cl { caseLevel = nil }
            let isCaseLabel = (t.hasPrefix("case ") || t.hasPrefix("default")) && t.hasSuffix(":")
            if let cl = caseLevel, level == cl, !isCaseLabel, leadingCloses == 0 { level += 1 }
            if hanging, !t.hasPrefix("{") { level += 1 }

            let statement = code.trimmingCharacters(in: .whitespaces)
            let startsWithOperator = continuationOperators.contains { statement.hasPrefix($0) }
                && !statement.hasPrefix("//") && !statement.hasPrefix("--") && !statement.hasPrefix("++")
            if unfinished, !hanging, leadingCloses == 0, !statement.hasPrefix("{"),
               startsWithOperator || endsWithOperator || openParentheses > 0 {
                level += 1
            }

            output.append(String(repeating: " ", count: level * width) + t)
            depth = max(0, depth + opens - closes)
            if isCaseLabel { caseLevel = level }
            hanging = opens == 0 && isBlockHeader(t)
            if !statement.isEmpty {
                let last = statement.last ?? ";"
                let ended = ";{}:".contains(last) || statement.hasPrefix("#")
                unfinished = !ended && !hanging
                openParentheses = ended ? 0 : max(0, openParentheses + statement.filter { $0 == "(" }.count
                    - statement.filter { $0 == ")" }.count)
                // Not `<` or `>`: `template <class T>` and `#include <io.h>` end lines too.
                endsWithOperator = !ended && ["|", "&", "+", "-", "*", "/", "=", "?", ",", "^", "%"].contains(String(last))
                    && !statement.hasSuffix("++") && !statement.hasSuffix("--") && (last != "," || openParentheses > 0)
            }
        }
        return output
    }

    /// A line in the middle of a block comment: at the block's indentation, with the ` * ` of
    /// a comment block lined up under the `/*`.
    private static func commentLine(_ text: String, level: Int, width: Int) -> String {
        String(repeating: " ", count: level * width) + (text.hasPrefix("*") ? " " : "") + text
    }

    // MARK: Python

    private static let pythonBlockWords: Set<String> = [
        "if", "elif", "else", "for", "while", "def", "class", "try", "except", "finally", "with", "match", "case", "async"
    ]

    /// Puts back the colon that ends a block header, often read as `;` or `.` or dropped.
    private static func fixPythonColons(_ input: [CodeLine]) -> [CodeLine] {
        var lines = input
        for i in lines.indices where !lines[i].text.isEmpty {
            let t = lines[i].text
            let first = String(t.prefix { $0.isLetter || $0 == "_" })
            guard pythonBlockWords.contains(first), !t.hasSuffix(":") else { continue }
            let nextDeeper = nextContent(after: i, in: lines).map { lines[$0].level > lines[i].level } ?? false
            let standalone = ["else", "try", "finally"].contains(t) || t.hasPrefix("except")
            if let last = t.last, ";.,".contains(last) {
                lines[i].text = String(t.dropLast()) + ":"
            } else if nextDeeper || standalone {
                lines[i].text = t + ":"
            }
        }
        return lines
    }

    // MARK: Verilog and SystemVerilog

    private static let blockOpeners: Set<String> = [
        "begin", "case", "casex", "casez", "module", "macromodule", "function", "task", "fork", "generate",
        "specify", "table", "primitive", "class", "interface", "package", "program", "covergroup", "property",
        "sequence", "clocking", "randcase"
    ]
    private static let blockClosers: Set<String> = [
        "end", "endcase", "endmodule", "endfunction", "endtask", "join", "join_any", "join_none", "endgenerate",
        "endspecify", "endtable", "endprimitive", "endclass", "endinterface", "endpackage", "endprogram",
        "endgroup", "endproperty", "endsequence", "endclocking"
    ]
    private static let hangingHeaders: Set<String> = [
        "if", "else", "for", "while", "always", "always_ff", "always_comb", "always_latch", "initial",
        "forever", "repeat", "foreach"
    ]

    private static func indentBeginEnd(_ lines: [CodeLine], language: CodeLanguage, width: Int) -> [String] {
        var depth = 0
        var hanging = false
        var output: [String] = []
        for line in lines {
            let t = line.text
            guard !t.isEmpty else {
                output.append("")
                continue
            }
            if line.isComment {
                output.append(commentLine(t, level: depth, width: width))
                continue
            }
            let code = CodeLexer.code(of: t, language: language)
            let words = code.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)
            let first = words.first ?? ""
            var level = max(0, depth - (blockClosers.contains(first) ? 1 : 0))
            if hanging, first != "begin" { level += 1 }
            output.append(String(repeating: " ", count: level * width) + t)

            let opens = words.filter(blockOpeners.contains).count
            let closes = words.filter(blockClosers.contains).count
            depth = max(0, depth + opens - closes)
            let trimmedCode = code.trimmingCharacters(in: .whitespaces)
            hanging = opens == 0 && words.contains(where: hangingHeaders.contains)
                && !trimmedCode.hasSuffix(";") && !blockClosers.contains(words.last ?? "")
        }
        return output
    }

    // MARK: Assembly

    /// Labels at the left, instructions in a column, operands after the mnemonic, comments aligned.
    private static func formatAssembly(_ lines: [CodeLine], language: CodeLanguage) -> [String] {
        let instructionColumn = 8
        let commentColumn = 32
        return lines.map { line in
            guard !line.text.isEmpty else { return "" }
            if line.isComment { return commentLine(line.text, level: 0, width: 0) }
            let segments = CodeLexer.segments(of: line.text, language: language)
            let comment = segments.last { $0.kind == .comment }?.text
            let code = segments.filter { $0.kind != .comment }.map(\.text).joined().trimmingCharacters(in: .whitespaces)

            var label: String?
            var body = code
            if let range = code.range(of: "^[A-Za-z_.$][A-Za-z0-9_.$]*:", options: .regularExpression) {
                label = String(code[range])
                body = String(code[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }

            var formatted = label ?? ""
            if !body.isEmpty {
                let parts = body.split(separator: " ", maxSplits: 1).map(String.init)
                var mnemonic = parts[0]
                if mnemonic != mnemonic.uppercased() { mnemonic = mnemonic.lowercased() }
                let operands = parts.count > 1
                    ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
                    : ""
                let instruction = operands.isEmpty ? mnemonic : pad(mnemonic, to: 6) + " " + operands
                let isDirective = mnemonic.hasPrefix(".") || mnemonic.hasPrefix("#")
                if let label {
                    formatted = label.count >= instructionColumn ? label + " " + instruction : pad(label, to: instructionColumn) + instruction
                } else if isDirective, line.level == 0 {
                    formatted = instruction
                } else {
                    formatted = String(repeating: " ", count: instructionColumn) + instruction
                }
            }

            guard let comment else { return formatted }
            if formatted.isEmpty {
                return line.level > 0 ? String(repeating: " ", count: instructionColumn) + comment : comment
            }
            return formatted.count < commentColumn ? pad(formatted, to: commentColumn) + comment : formatted + "  " + comment
        }
    }

    private static func pad(_ text: String, to length: Int) -> String {
        text.count >= length ? text : text + String(repeating: " ", count: length - text.count)
    }

    // MARK: Regex helpers

    static func sub(_ text: String, _ pattern: String, _ template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    static func replaceMatches(in text: String, pattern: String, transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += transform(ns.substring(with: match.range))
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
