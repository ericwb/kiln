import Foundation

@inline(__always) private func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
@inline(__always) private func isAlpha(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 0x80 }
@inline(__always) private func isUpper(_ c: UInt16) -> Bool { c >= 65 && c <= 90 }
@inline(__always) private func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }
private let opUnits: Set<UInt16> = Set("+-*/%=<>!&|^~?:".utf16)
private func U(_ s: String) -> [UInt16] { Array(s.utf16) }
private let yamlConstants: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "~", "True", "False", "Null", "None"]

/// Line-at-a-time tokenizer. `state` carries multi-line constructs between lines.
struct Lexer {
    let u: [UInt16]
    var out: [Token] = []

    init(_ line: String) { u = Array(line.utf16) }

    static func lex(_ lang: Language, _ line: String, _ state: Int) -> ([Token], Int) {
        if lang.mode == .plain { return ([], 0) }
        if line.utf16.count > 4000 { return ([], state) }
        var lx = Lexer(line)
        let n = lx.u.count
        let st: Int
        switch lang.mode {
        case .plain: st = 0
        case .generic: st = lx.generic(lang, 0, n, state)
        case .markup: st = lx.markup(state)
        case .yaml: st = lx.yaml(state)
        case .json: st = lx.json(state)
        case .markdown: st = lx.markdown(state)
        case .diff: st = lx.diff()
        case .css: st = lx.css(0, n, state)
        }
        return (lx.out, st)
    }

    func starts(_ pat: [UInt16], _ at: Int, _ to: Int) -> Bool {
        if at + pat.count > to { return false }
        for k in 0..<pat.count where u[at + k] != pat[k] { return false }
        return true
    }

    func find(_ pat: [UInt16], _ at: Int, _ to: Int) -> Int? {
        var j = at
        while j + pat.count <= to {
            if starts(pat, j, to) { return j }
            j += 1
        }
        return nil
    }

    func findCI(_ pat: [UInt16], _ at: Int, _ to: Int) -> Int? {
        var j = at
        outer: while j + pat.count <= to {
            for k in 0..<pat.count {
                var c = u[j + k]
                if isUpper(c) { c += 32 }
                if c != pat[k] { j += 1; continue outer }
            }
            return j
        }
        return nil
    }

    func scanString(_ close: [UInt16], _ from: Int, _ to: Int) -> (Int, Bool) {
        var j = from
        while j < to {
            if u[j] == 92 { j += 2; continue }
            if starts(close, j, to) { return (j + close.count, true) }
            j += 1
        }
        return (to, false)
    }

    func word(_ a: Int, _ b: Int) -> String { String(utf16CodeUnits: Array(u[a..<b]), count: b - a) }

    mutating func add(_ a: Int, _ b: Int, _ k: TokenKind) { if b > a { out.append(Token(a, b - a, k)) } }

    // MARK: Generic (keyword/string/comment driven)

    mutating func generic(_ lang: Language, _ from: Int, _ to: Int, _ state: Int) -> Int {
        var i = from
        if state == 1, let b = lang.blockU {
            if let j = find(b.1, i, to) { add(i, j + b.1.count, .comment); i = j + b.1.count }
            else { add(i, to, .comment); return 1 }
        } else if state >= 2, state - 2 < lang.stringsU.count {
            let (e, closed) = scanString(lang.stringsU[state - 2].1, i, to)
            add(i, e, .string); i = e
            if !closed { return state }
        }
        var prevWord = ""
        var sawCode = false
        outer: while i < to {
            let c = u[i]
            if isSpace(c) { i += 1; continue }
            for lc in lang.lineCommentsU where starts(lc, i, to) {
                if lang.hashNeedsSpace && i > from && !isSpace(u[i - 1]) { break }
                add(i, to, .comment)
                return 0
            }
            if let b = lang.blockU, starts(b.0, i, to) {
                if let j = find(b.1, i + b.0.count, to) { add(i, j + b.1.count, .comment); i = j + b.1.count; continue }
                add(i, to, .comment)
                return 1
            }
            if lang.preprocessor && c == 35 && !sawCode {
                var j = i + 1
                while j < to, isSpace(u[j]) { j += 1 }
                while j < to, isAlpha(u[j]) { j += 1 }
                add(i, j, .keyword)
                let directive = word(i, j)
                i = j
                if directive.hasSuffix("include") || directive.hasSuffix("import") {
                    while i < to, isSpace(u[i]) { i += 1 }
                    if i < to, u[i] == 60, let e = find([62], i, to) { add(i, e + 1, .string); i = e + 1 }
                }
                sawCode = true
                continue
            }
            sawCode = true
            for (k, r) in lang.stringsU.enumerated() where starts(r.0, i, to) {
                if lang.rustChars && c == 39 {
                    if i + 2 < to && u[i + 1] != 92 && u[i + 2] == 39 { add(i, i + 3, .string); i += 3; continue outer }
                    if i + 1 < to && u[i + 1] == 92, let e = find([39], i + 2, min(to, i + 12)) { add(i, e + 1, .string); i = e + 1; continue outer }
                    var j = i + 1
                    while j < to, isAlpha(u[j]) || isDigit(u[j]) { j += 1 }
                    add(i, j, .keyword); i = max(j, i + 1)
                    continue outer
                }
                let (e, closed) = scanString(r.1, i + r.0.count, to)
                add(i, e, .string); i = e
                if !closed && r.2 { return k + 2 }
                prevWord = ""
                continue outer
            }
            if isDigit(c) || (c == 46 && i + 1 < to && isDigit(u[i + 1])) {
                var j = i + 1
                while j < to, isDigit(u[j]) || isAlpha(u[j]) || (u[j] == 46 && j + 1 < to && isDigit(u[j + 1])) { j += 1 }
                add(i, j, .number); i = j; prevWord = ""
                continue
            }
            if isAlpha(c) || lang.extraIdent.contains(c) {
                var j = i + 1
                while j < to, isAlpha(u[j]) || isDigit(u[j]) || lang.extraIdent.contains(u[j]) { j += 1 }
                let raw = word(i, j)
                let key = lang.caseInsensitive ? raw.lowercased() : raw
                var k = j
                while k < to, isSpace(u[k]) { k += 1 }
                let next: UInt16 = k < to ? u[k] : 0
                if j < to, (u[j] == 34 || u[j] == 39), j - i <= 2, !lang.keywords.contains(key) {
                    add(i, j, .storage)   // string prefix such as f"" or r""
                } else if lang.keywords.contains(key) { add(i, j, .keyword) }
                else if lang.storage.contains(key) { add(i, j, .storage) }
                else if lang.constants.contains(key) { add(i, j, .constant) }
                else if lang.selfWords.contains(key) { add(i, j, .selfVar) }
                else if lang.defWords.contains(prevWord) { add(i, j, .name) }
                else if lang.builtins.contains(key) { add(i, j, .call) }
                else if next == 40 { add(i, j, .call) }
                else if lang.capsTypes && isUpper(c) && j - i > 1 { add(i, j, .type) }
                prevWord = key
                i = j
                continue
            }
            if lang.decorators && c == 64 && i + 1 < to && isAlpha(u[i + 1]) {
                var j = i + 1
                while j < to, isAlpha(u[j]) || isDigit(u[j]) || u[j] == 46 { j += 1 }
                add(i, j, .name); i = j
                continue
            }
            if lang.dollarVars && c == 36 && i + 1 < to {
                var j = i + 1
                if u[j] == 123 || u[j] == 40 {
                    let close: UInt16 = u[j] == 123 ? 125 : 41
                    j = (find([close], j, to) ?? to - 1) + 1
                } else if isAlpha(u[j]) {
                    while j < to, isAlpha(u[j]) || isDigit(u[j]) { j += 1 }
                } else { j += 1 }
                add(i, j, .variable); i = j
                continue
            }
            if opUnits.contains(c) {
                var j = i + 1
                while j < to, opUnits.contains(u[j]) { j += 1 }
                add(i, j, .op); i = j; prevWord = ""
                continue
            }
            if c != 46 && c != 60 && c != 44 { prevWord = "" }
            i += 1
        }
        return 0
    }

    // MARK: Jinja / Django template tags embedded in other syntaxes

    /// If a template tag starts at `i`, lexes it and returns the index after it.
    mutating func template(_ i: Int, _ to: Int) -> Int? {
        guard i + 1 < to, u[i] == 123 else { return nil }
        let n = u[i + 1]
        if n == 35 {
            let e = find(U("#}"), i + 2, to).map { $0 + 2 } ?? to
            add(i, e, .comment)
            return e
        }
        guard n == 37 || n == 123 else { return nil }
        let close: [UInt16] = n == 37 ? U("%}") : U("}}")
        let e = find(close, i + 2, to) ?? to
        add(i, i + 2, .op)
        _ = generic(Languages.jinja, i + 2, e, 0)
        if e < to { add(e, e + 2, .op) }
        return min(to, e + 2)
    }

    // MARK: HTML / XML

    mutating func markup(_ state: Int) -> Int {
        let n = u.count
        var i = 0, st = state
        while i < n {
            if st == 1 {
                if let j = find(U("-->"), i, n) { add(i, j + 3, .comment); i = j + 3; st = 0 }
                else { add(i, n, .comment); return 1 }
            } else if st >= 1000 {
                let script = st < 2000
                let end = findCI(U(script ? "</script" : "</style"), i, n) ?? n
                let inner = st - (script ? 1000 : 2000)
                let ns = script ? generic(Languages.javascript, i, end, inner) : css(i, end, inner)
                i = end
                if end < n { st = 0 } else { return (script ? 1000 : 2000) + ns }
            } else if st >= 2 {
                let c = u[i]
                if c == 62 { i += 1; st = st == 3 ? 1000 : (st == 4 ? 2000 : 0) }
                else if c == 47 && i + 1 < n && u[i + 1] == 62 { i += 2; st = 0 }
                else if c == 34 || c == 39 {
                    let e = find([c], i + 1, n).map { $0 + 1 } ?? n
                    add(i, e, .string); i = e
                } else if isAlpha(c) || c == 64 || c == 58 {
                    var j = i + 1
                    while j < n, isAlpha(u[j]) || isDigit(u[j]) || u[j] == 45 || u[j] == 58 || u[j] == 46 { j += 1 }
                    add(i, j, .attribute); i = j
                } else if let e = template(i, n) { i = e }
                else { i += 1 }
            } else {
                let c = u[i]
                if c == 60 && starts(U("<!--"), i, n) { st = 1 }
                else if c == 60 && i + 1 < n && (isAlpha(u[i + 1]) || u[i + 1] == 47 || u[i + 1] == 33 || u[i + 1] == 63) {
                    var j = i + 1
                    let closing = u[j] == 47
                    if closing { j += 1 }
                    let s = j
                    while j < n, isAlpha(u[j]) || isDigit(u[j]) || u[j] == 45 || u[j] == 58 || u[j] == 46 || u[j] == 33 || u[j] == 63 { j += 1 }
                    add(s, j, .tag)
                    let name = word(s, j).lowercased()
                    st = closing ? 2 : (name == "script" ? 3 : (name == "style" ? 4 : 2))
                    i = j
                } else if c == 38, let e = find([59], i, min(n, i + 12)) { add(i, e + 1, .constant); i = e + 1 }
                else if let e = template(i, n) { i = e }
                else { i += 1 }
            }
        }
        return st
    }

    // MARK: CSS

    /// state = brace depth * 2 + (1 if inside a block comment)
    mutating func css(_ from: Int, _ to: Int, _ state: Int) -> Int {
        var i = from
        var depth = state / 2
        if state % 2 == 1 {
            if let j = find(U("*/"), i, to) { add(i, j + 2, .comment); i = j + 2 }
            else { add(i, to, .comment); return state }
        }
        let hasBrace = find([123], from, to) != nil
        var inValue = false
        while i < to {
            let c = u[i]
            if isSpace(c) { i += 1; continue }
            if starts(U("/*"), i, to) {
                if let j = find(U("*/"), i + 2, to) { add(i, j + 2, .comment); i = j + 2; continue }
                add(i, to, .comment)
                return depth * 2 + 1
            }
            if starts(U("//"), i, to) && !inValue { add(i, to, .comment); break }
            if c == 123 { depth += 1; inValue = false; i += 1; continue }
            if c == 125 { depth = max(0, depth - 1); inValue = false; i += 1; continue }
            if c == 59 { inValue = false; i += 1; continue }
            if c == 34 || c == 39 {
                let (e, _) = scanString([c], i + 1, to)
                add(i, e, .string); i = e
                continue
            }
            if isDigit(c) || (c == 46 && i + 1 < to && isDigit(u[i + 1]) && inValue) {
                var j = i + 1
                while j < to, isDigit(u[j]) || u[j] == 46 || u[j] == 37 || isAlpha(u[j]) { j += 1 }
                add(i, j, .number); i = j
                continue
            }
            if c == 64 || c == 33 {
                var j = i + 1
                while j < to, isAlpha(u[j]) || u[j] == 45 { j += 1 }
                add(i, j, .keyword); i = j
                continue
            }
            if (c == 35 || c == 46) && i + 1 < to && (isAlpha(u[i + 1]) || isDigit(u[i + 1]) || u[i + 1] == 45) {
                var j = i + 1
                while j < to, isAlpha(u[j]) || isDigit(u[j]) || u[j] == 45 { j += 1 }
                add(i, j, inValue ? .number : .name); i = j
                continue
            }
            if isAlpha(c) || c == 45 || c == 36 {
                var j = i + 1
                while j < to, isAlpha(u[j]) || isDigit(u[j]) || u[j] == 45 { j += 1 }
                var k = j
                while k < to, isSpace(u[k]) { k += 1 }
                let next: UInt16 = k < to ? u[k] : 0
                if inValue {
                    if next == 40 { add(i, j, .call) } else if c != 36 { add(i, j, .constant) }
                } else if next == 58 && depth > 0 && !hasBrace {
                    add(i, j, .type)
                    inValue = true
                    i = k + 1
                    continue
                } else if c != 36 {
                    add(i, j, .tag)
                }
                i = j
                continue
            }
            if c == 58 && !inValue {
                var j = i + 1
                while j < to, u[j] == 58 || isAlpha(u[j]) || u[j] == 45 { j += 1 }
                add(i, j, .attribute); i = j
                continue
            }
            i += 1
        }
        return depth * 2
    }

    // MARK: YAML

    /// state >= 100: inside a block scalar whose owner line was indented by (state - 100).
    mutating func yaml(_ state: Int) -> Int {
        let n = u.count
        var i = 0
        while i < n, isSpace(u[i]) { i += 1 }
        let indent = i
        if state >= 100 {
            if i == n { return state }
            if indent > state - 100 { add(indent, n, .string); return state }
        }
        if i == n { return 0 }
        if u[i] == 35 { add(i, n, .comment); return 0 }
        if starts(U("---"), i, n) || starts(U("..."), i, n) { add(i, i + 3, .op); return 0 }
        while i + 1 < n, u[i] == 45, isSpace(u[i + 1]) {
            add(i, i + 1, .op)
            i += 2
            while i < n, isSpace(u[i]) { i += 1 }
        }
        if i < n, u[i] == 45, i + 1 == n { add(i, n, .op); return 0 }
        // Key detection
        var j = i
        var keyEnd = -1
        if j < n, u[j] == 34 || u[j] == 39 {
            let q = u[j]
            if let e = find([q], j + 1, n) {
                var k = e + 1
                while k < n, isSpace(u[k]) { k += 1 }
                if k < n, u[k] == 58, k + 1 == n || isSpace(u[k + 1]) { keyEnd = k }
            }
        } else if j < n, u[j] != 123, u[j] != 91 {
            while j < n {
                if u[j] == 58 && (j + 1 == n || isSpace(u[j + 1])) { keyEnd = j; break }
                if u[j] == 35 && j > 0 && isSpace(u[j - 1]) { break }
                if u[j] == 123 && j + 1 < n && (u[j + 1] == 123 || u[j + 1] == 37) { break }
                j += 1
            }
        }
        if keyEnd >= 0 {
            var e = keyEnd
            while e > i, isSpace(u[e - 1]) { e -= 1 }
            add(i, e, .key)
            i = keyEnd + 1
        }
        // Value
        var runStart = -1
        var blockScalar = false
        func classify(_ a: Int, _ b: Int) -> TokenKind? {
            var s = a, e = b
            while s < e, isSpace(u[s]) { s += 1 }
            while e > s, isSpace(u[e - 1]) { e -= 1 }
            if s == e { return nil }
            let t = word(s, e)
            if yamlConstants.contains(t) { return .constant }
            if Double(t) != nil || (t.hasPrefix("0x") && Int(t.dropFirst(2), radix: 16) != nil) { return .number }
            if t.first == "&" || t.first == "*" { return .variable }
            if t.first == "!" { return .storage }
            if (t.first == "|" || t.first == ">") && t.count <= 3 { blockScalar = true; return .op }
            return .plainScalar
        }
        func flush(_ end: Int) {
            if runStart >= 0 {
                var s = runStart, e = end
                while s < e, isSpace(u[s]) { s += 1 }
                while e > s, isSpace(u[e - 1]) { e -= 1 }
                if let k = classify(s, e) { add(s, e, k) }
                runStart = -1
            }
        }
        while i < n {
            let c = u[i]
            if c == 35 && (i == 0 || isSpace(u[i - 1])) { flush(i); add(i, n, .comment); i = n; break }
            if (c == 34 || c == 39) && runStart < 0 {
                let e: Int
                if c == 34 { e = scanString([34], i + 1, n).0 } else { e = find([39], i + 1, n).map { $0 + 1 } ?? n }
                add(i, e, .string); i = e
                continue
            }
            if c == 123, i + 1 < n, u[i + 1] == 123 || u[i + 1] == 37 || u[i + 1] == 35 {
                flush(i)
                if let e = template(i, n) { i = e; continue }
            }
            if runStart < 0 && !isSpace(c) { runStart = i }
            i += 1
        }
        flush(n)
        return blockScalar ? 100 + indent : 0
    }

    // MARK: JSON

    mutating func json(_ state: Int) -> Int {
        let n = u.count
        var i = 0
        if state == 1 {
            if let j = find(U("*/"), 0, n) { add(0, j + 2, .comment); i = j + 2 } else { add(0, n, .comment); return 1 }
        }
        while i < n {
            let c = u[i]
            if c == 34 {
                let (e, _) = scanString([34], i + 1, n)
                var k = e
                while k < n, isSpace(u[k]) { k += 1 }
                add(i, e, k < n && u[k] == 58 ? .jsonKey : .string)
                i = e
            } else if starts(U("//"), i, n) { add(i, n, .comment); break }
            else if starts(U("/*"), i, n) {
                if let j = find(U("*/"), i + 2, n) { add(i, j + 2, .comment); i = j + 2 } else { add(i, n, .comment); return 1 }
            } else if isDigit(c) || (c == 45 && i + 1 < n && isDigit(u[i + 1])) {
                var j = i + 1
                while j < n, isDigit(u[j]) || u[j] == 46 || u[j] == 101 || u[j] == 69 || u[j] == 43 || u[j] == 45 { j += 1 }
                add(i, j, .number); i = j
            } else if isAlpha(c) {
                var j = i + 1
                while j < n, isAlpha(u[j]) { j += 1 }
                let t = word(i, j)
                if t == "true" || t == "false" || t == "null" { add(i, j, .constant) }
                i = j
            } else { i += 1 }
        }
        return 0
    }

    // MARK: Markdown

    mutating func markdown(_ state: Int) -> Int {
        let n = u.count
        var i = 0
        while i < n, isSpace(u[i]) { i += 1 }
        let fence = starts(U("```"), i, n) || starts(U("~~~"), i, n)
        if state == 1 { add(0, n, .string); return fence ? 0 : 1 }
        if fence { add(0, n, .string); return 1 }
        if i == n { return 0 }
        if u[i] == 35 { add(i, n, .heading); return 0 }
        if u[i] == 62 { add(i, n, .comment); return 0 }
        if (u[i] == 45 || u[i] == 42 || u[i] == 43), i + 1 < n, isSpace(u[i + 1]) { add(i, i + 1, .keyword); i += 2 }
        else if isDigit(u[i]) {
            var j = i
            while j < n, isDigit(u[j]) { j += 1 }
            if j + 1 < n, u[j] == 46, isSpace(u[j + 1]) { add(i, j + 1, .keyword); i = j + 2 }
        }
        while i < n {
            let c = u[i]
            if c == 96 {
                let e = find([96], i + 1, n).map { $0 + 1 } ?? n
                add(i, e, .string); i = e
            } else if c == 91, let close = find([93], i + 1, n), close + 1 < n, u[close + 1] == 40, let e = find([41], close + 2, n) {
                add(i, close + 1, .call)
                add(close + 1, e + 1, .comment)
                i = e + 1
            } else if c == 42 && i + 1 < n && u[i + 1] == 42, let e = find(U("**"), i + 2, n) {
                add(i, e + 2, .selfVar); i = e + 2
            } else if c == 60 && starts(U("<!--"), i, n) {
                let e = find(U("-->"), i, n).map { $0 + 3 } ?? n
                add(i, e, .comment); i = e
            } else { i += 1 }
        }
        return 0
    }

    // MARK: Diff

    mutating func diff() -> Int {
        let n = u.count
        guard n > 0 else { return 0 }
        if starts(U("+++"), 0, n) || starts(U("---"), 0, n) || starts(U("diff "), 0, n) || starts(U("index "), 0, n) { add(0, n, .meta) }
        else if u[0] == 43 { add(0, n, .inserted) }
        else if u[0] == 45 { add(0, n, .deleted) }
        else if u[0] == 64 { add(0, n, .changed) }
        return 0
    }
}

/// Caches tokens and line-start states for a window of lines so that scrolling and editing
/// only re-lex what changed. Far jumps restart the window rather than lexing the whole file.
public final class Highlighter {
    public var language: Language { didSet { reset(0) } }
    private var base = 0
    private var states: [Int] = [0]
    private var cache: [[Token]] = []
    private let maxGap = 50_000

    public init(_ language: Language) { self.language = language }

    private func reset(_ line: Int) {
        base = line
        states = [0]
        cache = []
    }

    public func invalidate(from line: Int) {
        if line <= base { reset(min(base, max(0, line))) ; return }
        let keep = line - base
        if keep < cache.count {
            cache.removeSubrange(keep...)
            states.removeSubrange((keep + 1)...)
        }
    }

    public func tokens(_ line: Int, _ lines: [String]) -> [Token] {
        if language.mode == .plain || line >= lines.count { return [] }
        if line < base { reset(max(0, line - 200)) }
        else if line > base + cache.count + maxGap { reset(line - 200) }
        while base + cache.count <= line {
            let i = base + cache.count
            let (t, s) = Lexer.lex(language, lines[i], states[cache.count])
            cache.append(t)
            states.append(s)
        }
        return cache[line - base]
    }

    /// Lines that define a named symbol (functions, classes, headings).
    public static func symbols(_ language: Language, _ lines: [String], limit: Int = 5000) -> [(line: Int, name: String)] {
        var out: [(Int, String)] = []
        var st = 0
        for (i, line) in lines.enumerated() {
            let (toks, ns) = Lexer.lex(language, line, st)
            st = ns
            if let t = toks.first(where: { $0.kind == .name || $0.kind == .heading }) {
                let text = t.kind == .heading ? line.trimmingCharacters(in: .whitespaces) : line.sub(t.start, t.start + t.length)
                out.append((i, text))
                if out.count >= limit { break }
            }
        }
        return out
    }
}
