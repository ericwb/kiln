import Foundation

public enum Motion {
    case left, right, up, down, wordLeft, wordRight
    case lineStart, lineEnd, hardLineStart, docStart, docEnd
    case pageUp(Int), pageDown(Int)
}

public enum DeleteKind { case backward, forward, wordBackward, wordForward, toLineStart, toLineEnd }

public struct FindOptions: Equatable {
    public var caseSensitive = false
    public var regex = false
    public var wholeWord = false
    public init(caseSensitive: Bool = false, regex: Bool = false, wholeWord: Bool = false) {
        self.caseSensitive = caseSensitive; self.regex = regex; self.wholeWord = wholeWord
    }
}

private let pairClose: [UInt16: UInt16] = [40: 41, 91: 93, 123: 125, 34: 34, 39: 39, 96: 96]
private let bracketClose: [UInt16: UInt16] = [40: 41, 91: 93, 123: 125]
private let bracketOpen: [UInt16: UInt16] = [41: 40, 93: 91, 125: 123]

extension TextBuffer {
    var indentUnit: String { useSpaces ? String(repeating: " ", count: tabSize) : "\t" }

    func units(_ l: Int) -> [UInt16] { Array(lines[l].utf16) }

    public func leadingWS(_ l: Int) -> Int {
        var n = 0
        for c in lines[l].utf16 { if c == 32 || c == 9 { n += 1 } else { break } }
        return n
    }

    public func unit(_ p: Pos) -> UInt16? {
        guard p.line >= 0, p.line < lines.count, p.col >= 0, p.col < lineLen(p.line) else { return nil }
        return (lines[p.line] as NSString).character(at: p.col)
    }

    func prevPos(_ p: Pos) -> Pos {
        if p.col > 0 {
            return Pos(p.line, (lines[p.line] as NSString).rangeOfComposedCharacterSequence(at: p.col - 1).location)
        }
        return p.line > 0 ? Pos(p.line - 1, lineLen(p.line - 1)) : p
    }

    func nextPos(_ p: Pos) -> Pos {
        if p.col < lineLen(p.line) {
            let r = (lines[p.line] as NSString).rangeOfComposedCharacterSequence(at: p.col)
            return Pos(p.line, r.location + r.length)
        }
        return p.line < lines.count - 1 ? Pos(p.line + 1, 0) : p
    }

    func wordRight(_ p: Pos) -> Pos {
        let u = units(p.line)
        var i = p.col
        if i >= u.count { return p.line < lines.count - 1 ? Pos(p.line + 1, 0) : p }
        while i < u.count, charClass(u[i]) == .space { i += 1 }
        if i < u.count {
            let c = charClass(u[i])
            while i < u.count, charClass(u[i]) == c { i += 1 }
        }
        return Pos(p.line, i)
    }

    func wordLeft(_ p: Pos) -> Pos {
        let u = units(p.line)
        var i = min(p.col, u.count)
        if i == 0 { return p.line > 0 ? Pos(p.line - 1, lineLen(p.line - 1)) : p }
        while i > 0, charClass(u[i - 1]) == .space { i -= 1 }
        if i > 0 {
            let c = charClass(u[i - 1])
            while i > 0, charClass(u[i - 1]) == c { i -= 1 }
        }
        return Pos(p.line, i)
    }

    // MARK: Movement

    public func move(_ m: Motion, extend: Bool) {
        var out: [Sel] = []
        var towardStart = false
        for s in selections {
            var goal: Int? = nil
            let p: Pos
            switch m {
            case .left:
                towardStart = true
                p = (!extend && !s.isEmpty) ? s.start : prevPos(s.head)
            case .right:
                p = (!extend && !s.isEmpty) ? s.end : nextPos(s.head)
            case .up, .down, .pageUp, .pageDown:
                var n = 0
                switch m {
                case .up: n = -1
                case .down: n = 1
                case .pageUp(let k): n = -k
                case .pageDown(let k): n = k
                default: break
                }
                towardStart = n < 0
                let from = (extend || s.isEmpty) ? s.head : (n < 0 ? s.start : s.end)
                let g = s.goal ?? from.col
                let l = from.line + n
                if l < 0 {
                    p = Pos(0, 0)
                } else if l >= lines.count {
                    p = lastPos
                } else {
                    p = Pos(l, min(g, lineLen(l))); goal = g
                }
            case .wordLeft: towardStart = true; p = wordLeft(s.head)
            case .wordRight: p = wordRight(s.head)
            case .lineStart:
                towardStart = true
                let w = leadingWS(s.head.line)
                p = Pos(s.head.line, s.head.col == w ? 0 : w)
            case .hardLineStart: towardStart = true; p = Pos(s.head.line, 0)
            case .lineEnd: p = Pos(s.head.line, lineLen(s.head.line))
            case .docStart: towardStart = true; p = Pos(0, 0)
            case .docEnd: p = lastPos
            }
            var ns = extend ? Sel(anchor: s.anchor, head: p) : Sel(p)
            ns.goal = goal
            out.append(ns)
        }
        setSelections(out)
        revealHint = towardStart ? selections.first!.head : selections.last!.head
    }

    // MARK: Insertion

    public func insert(_ text: String, coalesce: Bool = false) {
        let edits = selections.map { Edit($0.start, $0.end, text) }
        transact(edits, coalesce: coalesce) { $0.map { Sel($0.end) } }
    }

    /// Keyboard text entry: handles auto-indent and bracket pairing.
    public func type(_ text: String) {
        if text == "\n" || text == "\r" { newline(); return }
        if autoPair, text.utf16.count == 1, let cu = text.utf16.first {
            let allEmpty = selections.allSatisfy { $0.isEmpty }
            let isCloser = cu == 41 || cu == 93 || cu == 125 || cu == 34 || cu == 39 || cu == 96
            if allEmpty, isCloser, selections.allSatisfy({ unit($0.head) == cu }) {
                selections = normalized(selections.map { Sel(Pos($0.head.line, $0.head.col + 1)) })
                return
            }
            if let close = pairClose[cu] {
                let closeStr = String(utf16CodeUnits: [close], count: 1)
                if selections.allSatisfy({ !$0.isEmpty }) {
                    let edits = selections.map { Edit($0.start, $0.end, text + self.text($0.start, $0.end) + closeStr) }
                    transact(edits) { spans in
                        spans.map { Sel(anchor: Pos($0.start.line, $0.start.col + 1), head: Pos($0.end.line, $0.end.col - 1)) }
                    }
                    return
                }
                if allEmpty, selections.allSatisfy({ canPair($0.head, quote: close == cu) }) {
                    let edits = selections.map { Edit($0.start, $0.end, text + closeStr) }
                    transact(edits, coalesce: true) { $0.map { Sel(Pos($0.end.line, $0.end.col - 1)) } }
                    return
                }
            }
        }
        insert(text, coalesce: !text.utf16.contains(10))
    }

    private func canPair(_ p: Pos, quote: Bool) -> Bool {
        if let n = unit(p), !(n == 32 || n == 9 || n == 41 || n == 93 || n == 125 || n == 44 || n == 59 || n == 58) { return false }
        if quote, p.col > 0, let prev = unit(Pos(p.line, p.col - 1)) {
            if charClass(prev) == .word || prev == 34 || prev == 39 || prev == 96 { return false }
        }
        return true
    }

    public func newline() {
        var middle: [Int?] = []
        let edits = selections.map { s -> Edit in
            guard autoIndent else { middle.append(nil); return Edit(s.start, s.end, "\n") }
            let u = units(s.start.line)
            let lw = min(leadingWS(s.start.line), s.start.col)
            var indent = String(utf16CodeUnits: Array(u[0..<lw]), count: lw)
            var i = s.start.col - 1
            while i >= 0, u[i] == 32 || u[i] == 9 { i -= 1 }
            let prev: UInt16? = i >= 0 ? u[i] : nil
            if let pv = prev, let close = bracketClose[pv] {
                if s.isEmpty, unit(s.end) == close {
                    let inner = indent + indentUnit
                    middle.append(inner.utf16.count)
                    return Edit(s.start, s.end, "\n" + inner + "\n" + indent)
                }
                indent += indentUnit
            } else if colonIndent, prev == 58 {
                indent += indentUnit
            }
            middle.append(nil)
            return Edit(s.start, s.end, "\n" + indent)
        }
        transact(edits) { spans in
            spans.enumerated().map { i, sp in
                if let col = middle[i] { return Sel(Pos(sp.start.line + 1, col)) }
                return Sel(sp.end)
            }
        }
    }

    public func tab() {
        if selections.contains(where: { $0.start.line != $0.end.line }) { indent(); return }
        let edits = selections.map { s in
            Edit(s.start, s.end, useSpaces ? String(repeating: " ", count: tabSize - (s.start.col % tabSize)) : "\t")
        }
        transact(edits) { $0.map { Sel($0.end) } }
    }

    // MARK: Deletion

    public func delete(_ k: DeleteKind) {
        var ranges: [Span] = []
        for s in selections {
            if !s.isEmpty { ranges.append((s.start, s.end)); continue }
            let p = s.head
            let len = lineLen(p.line)
            switch k {
            case .backward:
                if p.col == 0 { ranges.append((prevPos(p), p)); break }
                let u = units(p.line)
                if useSpaces, p.col <= leadingWS(p.line), u[..<p.col].allSatisfy({ $0 == 32 }) {
                    ranges.append((Pos(p.line, p.col - ((p.col - 1) % tabSize + 1)), p))
                } else if autoPair, p.col < u.count, let close = pairClose[u[p.col - 1]], close == u[p.col] {
                    ranges.append((Pos(p.line, p.col - 1), Pos(p.line, p.col + 1)))
                } else {
                    ranges.append((prevPos(p), p))
                }
            case .forward: ranges.append((p, nextPos(p)))
            case .wordBackward: ranges.append((wordLeft(p), p))
            case .wordForward: ranges.append((p, wordRight(p)))
            case .toLineStart: ranges.append(p.col == 0 ? (prevPos(p), p) : (Pos(p.line, 0), p))
            case .toLineEnd: ranges.append(p.col == len ? (p, nextPos(p)) : (p, Pos(p.line, len)))
            }
        }
        deleteRanges(ranges, coalesce: k == .backward || k == .forward)
    }

    func deleteRanges(_ ranges: [Span], coalesce: Bool = false) {
        let sorted = ranges.filter { $0.start < $0.end }.sorted { $0.start < $1.start }
        var merged: [Span] = []
        for r in sorted {
            if let last = merged.last, r.start <= last.end {
                merged[merged.count - 1].end = max(last.end, r.end)
            } else {
                merged.append(r)
            }
        }
        if merged.isEmpty { return }
        let edits = merged.map { Edit($0.start, $0.end, "") }
        let old = selections
        transact(edits, coalesce: coalesce) { spans in
            let m = mapper(edits, spans)
            return old.map { Sel(m($0.start)) }
        }
    }

    // MARK: Selection commands

    public func selectAll() {
        setSelections([Sel(anchor: Pos(0, 0), head: lastPos)])
    }

    public func selectLines() {
        setSelections(selections.map { s in
            let l = s.end.line
            let head = l < lines.count - 1 ? Pos(l + 1, 0) : Pos(l, lineLen(l))
            return Sel(anchor: Pos(s.start.line, 0), head: head)
        })
        revealHint = selections.last!.head
    }

    public func wordRange(at p: Pos) -> Span {
        let u = units(p.line)
        var a = p.col, b = p.col
        func isW(_ i: Int) -> Bool { i >= 0 && i < u.count && charClass(u[i]) == .word }
        if isW(p.col) || isW(p.col - 1) {
            while isW(a - 1) { a -= 1 }
            while isW(b) { b += 1 }
        } else if p.col < u.count {
            let c = charClass(u[p.col])
            while a > 0 && charClass(u[a - 1]) == c { a -= 1 }
            while b < u.count && charClass(u[b]) == c { b += 1 }
        }
        return (Pos(p.line, a), Pos(p.line, b))
    }

    private func isWholeWord(_ line: NSString, _ r: NSRange) -> Bool {
        if r.location > 0, charClass(line.character(at: r.location - 1)) == .word { return false }
        let e = r.location + r.length
        if e < line.length, charClass(line.character(at: e)) == .word { return false }
        return true
    }

    /// Literal, case-sensitive single-line search that wraps around the buffer.
    func findLiteral(_ needle: String, from: Pos, wholeWord: Bool) -> Span? {
        let n = lines.count
        for step in 0...n {
            let l = (from.line + step) % n
            let ns = lines[l] as NSString
            var loc = step == 0 ? from.col : 0
            while loc <= ns.length {
                let r = ns.range(of: needle, options: [.literal], range: NSRange(location: loc, length: ns.length - loc))
                if r.location == NSNotFound { break }
                if !wholeWord || isWholeWord(ns, r) {
                    return (Pos(l, r.location), Pos(l, r.location + r.length))
                }
                loc = r.location + 1
            }
        }
        return nil
    }

    private func expandEmptiesToWords() -> Bool {
        guard selections.contains(where: { $0.isEmpty }) else { return false }
        selections = normalized(selections.map { s in
            guard s.isEmpty else { return s }
            let r = wordRange(at: s.head)
            return Sel(anchor: r.start, head: r.end)
        })
        occurrenceWholeWord = true
        lastAdded = nil
        return true
    }

    /// Cmd+D: select word, then add the next occurrence each time.
    public func selectNextOccurrence(skip: Bool = false) {
        if expandEmptiesToWords() { return }
        let ref = selections.first(where: { $0.start == lastAdded }) ?? selections.last!
        let needle = text(ref.start, ref.end)
        guard !needle.isEmpty, !needle.utf16.contains(10) else { return }
        var from = ref.end
        for _ in 0...selections.count {
            guard let m = findLiteral(needle, from: from, wholeWord: occurrenceWholeWord) else { return }
            if selections.contains(where: { $0.start == m.start && $0.end == m.end }) {
                from = m.end
                continue
            }
            var sels = selections
            if skip { sels.removeAll { $0.start == ref.start && $0.end == ref.end } }
            sels.append(Sel(anchor: m.start, head: m.end))
            selections = normalized(sels)
            lastAdded = m.start
            revealHint = m.end
            return
        }
    }

    public func selectAllOccurrences() {
        _ = expandEmptiesToWords()
        guard let ref = selections.first, !ref.isEmpty else { return }
        let needle = text(ref.start, ref.end)
        guard !needle.utf16.contains(10) else { return }
        var out: [Sel] = []
        for (l, line) in lines.enumerated() {
            let ns = line as NSString
            var loc = 0
            while loc < ns.length {
                let r = ns.range(of: needle, options: [.literal], range: NSRange(location: loc, length: ns.length - loc))
                if r.location == NSNotFound { break }
                if !occurrenceWholeWord || isWholeWord(ns, r) {
                    out.append(Sel(anchor: Pos(l, r.location), head: Pos(l, r.location + r.length)))
                }
                loc = r.location + max(1, r.length)
            }
        }
        if !out.isEmpty { selections = normalized(out) }
    }

    public func splitIntoLines() {
        var out: [Sel] = []
        for s in selections {
            if s.start.line == s.end.line { out.append(s); continue }
            for l in s.start.line...s.end.line {
                if l == s.end.line && s.end.col == 0 { continue }
                let a = l == s.start.line ? s.start.col : 0
                let b = l == s.end.line ? s.end.col : lineLen(l)
                out.append(Sel(anchor: Pos(l, a), head: Pos(l, b)))
            }
        }
        setSelections(out)
    }

    public func addCursor(below: Bool) {
        let ref = below ? selections.last! : selections.first!
        let l = ref.head.line + (below ? 1 : -1)
        guard l >= 0, l < lines.count else { return }
        let g = ref.goal ?? ref.head.col
        var s = Sel(Pos(l, min(g, lineLen(l))))
        s.goal = g
        selections = normalized(selections + [s])
        revealHint = s.head
    }

    public func singleSelection() {
        if selections.count > 1 { setSelections([selections[0]]) }
        else if !selections[0].isEmpty { setSelections([Sel(selections[0].head)]) }
    }

    /// Option-drag rectangular selection.
    public func columnSelect(from a: Pos, to b: Pos) {
        var out: [Sel] = []
        let lo = min(a.col, b.col)
        for l in min(a.line, b.line)...max(a.line, b.line) where l < lines.count {
            let len = lineLen(l)
            if len < lo && a.col != b.col { continue }
            out.append(Sel(anchor: Pos(l, min(a.col, len)), head: Pos(l, min(b.col, len))))
        }
        setSelections(out.isEmpty ? [Sel(b)] : out)
    }

    // MARK: Brackets

    public func matchingBracket(near p: Pos) -> (Pos, Pos)? {
        for col in [p.col, p.col - 1] where col >= 0 {
            let q = Pos(p.line, col)
            if let c = unit(q), let m = matchFor(q, c) { return (q, m) }
        }
        return nil
    }

    private func matchFor(_ p: Pos, _ c: UInt16) -> Pos? {
        var depth = 0
        if let close = bracketClose[c] {
            var l = p.line, start = p.col + 1
            while l < lines.count && l < p.line + 3000 {
                let u = units(l)
                var i = start
                while i < u.count {
                    if u[i] == c { depth += 1 } else if u[i] == close {
                        if depth == 0 { return Pos(l, i) }
                        depth -= 1
                    }
                    i += 1
                }
                l += 1; start = 0
            }
        } else if let open = bracketOpen[c] {
            var l = p.line
            var start = p.col - 1
            while l >= 0 && l > p.line - 3000 {
                let u = units(l)
                var i = min(start, u.count - 1)
                while i >= 0 {
                    if u[i] == c { depth += 1 } else if u[i] == open {
                        if depth == 0 { return Pos(l, i) }
                        depth -= 1
                    }
                    i -= 1
                }
                l -= 1; start = Int.max
            }
        }
        return nil
    }

    public func jumpToBracket() {
        guard let (a, b) = matchingBracket(near: selections[0].head) else { return }
        _ = a
        setSelections([Sel(b)])
        revealHint = b
    }

    // MARK: Line operations

    /// Inclusive line ranges touched by selections, merged when adjacent.
    func lineSpans() -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for s in selections {
            let a = s.start.line
            var b = s.end.line
            if b > a && s.end.col == 0 { b -= 1 }
            if let last = out.last, a <= last.1 + 1 {
                out[out.count - 1].1 = max(last.1, b)
            } else {
                out.append((a, b))
            }
        }
        return out
    }

    private func spanLines() -> [Int] { lineSpans().flatMap { Array($0.0...$0.1) } }

    public func indent() {
        let edits = spanLines().filter { lineLen($0) > 0 }.map { Edit(Pos($0, 0), Pos($0, 0), indentUnit) }
        transactMapped(edits)
    }

    public func outdent() {
        var edits: [Edit] = []
        for l in spanLines() {
            let u = units(l)
            var n = 0
            if u.first == 9 { n = 1 } else { while n < tabSize, n < u.count, u[n] == 32 { n += 1 } }
            if n > 0 { edits.append(Edit(Pos(l, 0), Pos(l, n), "")) }
        }
        transactMapped(edits)
    }

    public func toggleComment(line tok: String?, block: (String, String)?) {
        var edits: [Edit] = []
        if let tok = tok {
            let all = spanLines()
            let nonBlank = all.filter { leadingWS($0) < lineLen($0) }
            let targets = nonBlank.isEmpty ? all : nonBlank
            let tl = tok.utf16.count
            let commented = !nonBlank.isEmpty && targets.allSatisfy { lines[$0].sub(leadingWS($0), leadingWS($0) + tl) == tok }
            if commented {
                for l in targets {
                    let w = leadingWS(l)
                    let n = lines[l].sub(w + tl, w + tl + 1) == " " ? tl + 1 : tl
                    edits.append(Edit(Pos(l, w), Pos(l, w + n), ""))
                }
            } else {
                let col = targets.map { leadingWS($0) }.min() ?? 0
                for l in targets { edits.append(Edit(Pos(l, col), Pos(l, col), tok + " ")) }
            }
        } else if let (open, close) = block {
            let ol = open.utf16.count, cl = close.utf16.count
            for (a, b) in lineSpans() {
                let w = leadingWS(a)
                var endLen = lineLen(b)
                let lastUnits = units(b)
                while endLen > 0, lastUnits[endLen - 1] == 32 || lastUnits[endLen - 1] == 9 { endLen -= 1 }
                let hasOpen = lines[a].sub(w, w + ol) == open
                let hasClose = endLen >= cl && lines[b].sub(endLen - cl, endLen) == close
                if hasOpen && hasClose && (a != b || endLen - cl >= w + ol) {
                    var openEnd = w + ol
                    var closeStart = endLen - cl
                    if lines[a].sub(openEnd, openEnd + 1) == " " && (a != b || openEnd + 1 <= closeStart) { openEnd += 1 }
                    if closeStart > 0, lines[b].sub(closeStart - 1, closeStart) == " ", a != b || closeStart - 1 >= openEnd { closeStart -= 1 }
                    edits.append(Edit(Pos(a, w), Pos(a, openEnd), ""))
                    edits.append(Edit(Pos(b, closeStart), Pos(b, endLen), ""))
                } else {
                    edits.append(Edit(Pos(a, w), Pos(a, w), open + " "))
                    edits.append(Edit(Pos(b, endLen), Pos(b, endLen), " " + close))
                }
            }
        }
        transactMapped(edits)
    }

    public func duplicate() {
        var items: [(edit: Edit, sels: [Int], isLine: Bool)] = []
        for (i, s) in selections.enumerated() {
            if s.isEmpty {
                let l = s.head.line
                if let k = items.firstIndex(where: { $0.isLine && $0.edit.start.line == l }) {
                    items[k].sels.append(i)
                } else {
                    let p = Pos(l, lineLen(l))
                    items.append((Edit(p, p, "\n" + lines[l]), [i], true))
                }
            } else {
                items.append((Edit(s.end, s.end, text(s.start, s.end)), [i], false))
            }
        }
        items.sort { $0.edit.start < $1.edit.start }
        let old = selections
        transact(items.map { $0.edit }) { spans in
            var out: [Sel] = []
            for (k, item) in items.enumerated() {
                for i in item.sels {
                    out.append(item.isLine ? Sel(Pos(spans[k].end.line, old[i].head.col)) : Sel(anchor: spans[k].start, head: spans[k].end))
                }
            }
            return out
        }
    }

    public func deleteLines() {
        let ranges: [Span] = lineSpans().map { (a, b) in
            if b < lines.count - 1 { return (Pos(a, 0), Pos(b + 1, 0)) }
            if a > 0 { return (Pos(a - 1, lineLen(a - 1)), Pos(b, lineLen(b))) }
            return (Pos(0, 0), Pos(b, lineLen(b)))
        }
        deleteRanges(ranges)
    }

    public func moveLines(up: Bool) {
        let spans = lineSpans()
        if up ? spans.first!.0 == 0 : spans.last!.1 == lines.count - 1 { return }
        let edits = spans.map { (a, b) -> Edit in
            let block = lines[a...b].joined(separator: "\n")
            if up { return Edit(Pos(a - 1, 0), Pos(b, lineLen(b)), block + "\n" + lines[a - 1]) }
            return Edit(Pos(a, 0), Pos(b + 1, lineLen(b + 1)), lines[b + 1] + "\n" + block)
        }
        let d = up ? -1 : 1
        let old = selections
        transact(edits) { _ in
            old.map { Sel(anchor: Pos($0.anchor.line + d, $0.anchor.col), head: Pos($0.head.line + d, $0.head.col)) }
        }
        revealHint = up ? selections.first!.head : selections.last!.head
    }

    public func joinLines() {
        var ls = Set<Int>()
        for s in selections {
            let a = s.start.line
            for l in a..<max(s.end.line, a + 1) where l < lines.count - 1 { ls.insert(l) }
        }
        let edits = ls.sorted().map { l -> Edit in
            let w = leadingWS(l + 1)
            return Edit(Pos(l, lineLen(l)), Pos(l + 1, w), w == lineLen(l + 1) ? "" : " ")
        }
        transactMapped(edits)
    }

    public func insertLineAfter() {
        setSelections(selections.map { Sel(Pos($0.end.line, lineLen($0.end.line))) })
        newline()
    }

    public func insertLineBefore() {
        let ls = Array(Set(selections.map { $0.start.line })).sorted()
        var widths: [Int] = []
        let edits = ls.map { l -> Edit in
            let w = leadingWS(l)
            widths.append(w)
            return Edit(Pos(l, 0), Pos(l, 0), lines[l].sub(0, w) + "\n")
        }
        transact(edits) { spans in spans.enumerated().map { Sel(Pos($1.start.line, widths[$0])) } }
    }

    public func transformCase(upper: Bool) {
        let targets = selections.filter { !$0.isEmpty }
        let edits = targets.map { s -> Edit in
            let t = text(s.start, s.end)
            return Edit(s.start, s.end, upper ? t.uppercased() : t.lowercased())
        }
        if edits.isEmpty { return }
        transact(edits) { $0.map { Sel(anchor: $0.start, head: $0.end) } }
    }

    public func sortLines() {
        var spans = lineSpans().filter { $0.1 > $0.0 }
        if spans.isEmpty { spans = [(0, lines.count - 1)] }
        let edits = spans.map { (a, b) in
            Edit(Pos(a, 0), Pos(b, lineLen(b)), lines[a...b].sorted().joined(separator: "\n"))
        }
        let old = selections
        transact(edits) { _ in old }
    }

    public func trimTrailingWhitespace() {
        var edits: [Edit] = []
        for (l, line) in lines.enumerated() {
            guard let last = line.utf16.last, last == 32 || last == 9 else { continue }
            let u = Array(line.utf16)
            var n = u.count
            while n > 0, u[n - 1] == 32 || u[n - 1] == 9 { n -= 1 }
            edits.append(Edit(Pos(l, n), Pos(l, u.count), ""))
        }
        transactMapped(edits)
    }

    public func ensureFinalNewline() {
        if let last = lines.last, !last.isEmpty {
            let p = lastPos
            let old = selections
            transact([Edit(p, p, "\n")]) { _ in old }
        }
    }

    // MARK: Clipboard

    public func copyText() -> (text: String, isLines: Bool) {
        if selections.allSatisfy({ $0.isEmpty }) {
            var seen = Set<Int>()
            let ls = selections.map { $0.head.line }.filter { seen.insert($0).inserted }
            return (ls.map { lines[$0] + "\n" }.joined(), true)
        }
        return (selections.filter { !$0.isEmpty }.map { text($0.start, $0.end) }.joined(separator: "\n"), false)
    }

    public func cut() -> (text: String, isLines: Bool) {
        let r = copyText()
        if r.isLines { deleteLines() } else { deleteRanges(selections.map { ($0.start, $0.end) }) }
        return r
    }

    public func paste(_ raw: String, asLines: Bool = false) {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if asLines, selections.allSatisfy({ $0.isEmpty }) {
            let ls = Array(Set(selections.map { $0.head.line })).sorted()
            transactMapped(ls.map { Edit(Pos($0, 0), Pos($0, 0), text) })
            return
        }
        if selections.count > 1 {
            var parts = text.components(separatedBy: "\n")
            if parts.last == "" { parts.removeLast() }
            if parts.count == selections.count {
                let edits = selections.enumerated().map { Edit($1.start, $1.end, parts[$0]) }
                transact(edits) { $0.map { Sel($0.end) } }
                return
            }
        }
        insert(text)
    }

    // MARK: Find

    public static func makeQuery(_ q: String, _ o: FindOptions) -> Query? {
        if q.isEmpty { return nil }
        var pat = o.regex ? q : NSRegularExpression.escapedPattern(for: q)
        if o.wholeWord { pat = "\\b(?:" + pat + ")\\b" }
        guard let re = try? NSRegularExpression(pattern: pat, options: o.caseSensitive ? [] : [.caseInsensitive]) else { return nil }
        return Query(re, o.regex ? nil : LiteralFilter(q, caseSensitive: o.caseSensitive))
    }

    /// Matches within one line, as UTF-16 column ranges.
    public func matches(_ q: Query, line l: Int) -> [NSRange] {
        let s = lines[l]
        if let f = q.filter, !f.matches(s) { return [] }
        return q.regex.matches(in: s, range: NSRange(location: 0, length: s.utf16.count)).map { $0.range }.filter { $0.length > 0 }
    }

    /// Next (or previous) match from a position, scanning lazily and wrapping.
    public func findNext(_ q: Query, from: Pos, backward: Bool = false) -> Span? {
        let n = lines.count
        for step in 0...n {
            let l = backward ? ((from.line - step) % n + n) % n : (from.line + step) % n
            let ms = matches(q, line: l)
            if ms.isEmpty { continue }
            if backward {
                if let m = ms.last(where: { step > 0 || $0.location + $0.length <= from.col }) {
                    return (Pos(l, m.location), Pos(l, m.location + m.length))
                }
            } else if let m = ms.first(where: { step > 0 || $0.location >= from.col }) {
                return (Pos(l, m.location), Pos(l, m.location + m.length))
            }
        }
        return nil
    }

    public func findAll(_ q: Query, limit: Int = 100_000) -> [Span] {
        var out: [Span] = []
        for l in 0..<lines.count {
            for m in matches(q, line: l) {
                out.append((Pos(l, m.location), Pos(l, m.location + m.length)))
                if out.count >= limit { return out }
            }
        }
        return out
    }

    private func replacement(_ re: NSRegularExpression, _ m: NSTextCheckingResult, _ line: String, _ template: String, _ regexMode: Bool) -> String {
        regexMode ? re.replacementString(for: m, in: line, offset: 0, template: template) : template
    }

    /// Replaces the match exactly covered by the first selection, if any.
    @discardableResult
    public func replaceSelection(_ q: Query, with template: String, regexMode: Bool) -> Bool {
        let s = selections[0]
        guard s.start.line == s.end.line, !s.isEmpty else { return false }
        let line = lines[s.start.line]
        let r = NSRange(location: s.start.col, length: s.end.col - s.start.col)
        guard let m = q.regex.firstMatch(in: line, options: [.anchored], range: NSRange(location: r.location, length: line.utf16.count - r.location)),
              m.range == r else { return false }
        let edit = Edit(s.start, s.end, replacement(q.regex, m, line, template, regexMode))
        transact([edit]) { [Sel($0[0].end)] }
        return true
    }

    @discardableResult
    public func replaceAll(_ q: Query, with template: String, regexMode: Bool) -> Int {
        var edits: [Edit] = []
        for (l, line) in lines.enumerated() {
            if let f = q.filter, !f.matches(line) { continue }
            for m in q.regex.matches(in: line, range: NSRange(location: 0, length: line.utf16.count)) where m.range.length > 0 {
                edits.append(Edit(Pos(l, m.range.location), Pos(l, m.range.location + m.range.length), replacement(q.regex, m, line, template, regexMode)))
            }
        }
        transactMapped(edits)
        return edits.count
    }
}

/// A compiled search: the regex plus, for plain-text searches, a fast byte-level prefilter
/// that rejects lines that cannot match without invoking the regex engine.
public final class Query {
    public let regex: NSRegularExpression
    let filter: LiteralFilter?
    init(_ regex: NSRegularExpression, _ filter: LiteralFilter?) { self.regex = regex; self.filter = filter }
}

struct LiteralFilter {
    let lower: [UInt8]
    let upper: [UInt8]

    init?(_ q: String, caseSensitive: Bool) {
        guard !q.isEmpty, q.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
        lower = Array((caseSensitive ? q : q.lowercased()).utf8)
        upper = Array((caseSensitive ? q : q.uppercased()).utf8)
    }

    func matches(_ line: String) -> Bool {
        var s = line
        return s.withUTF8 { buf in
            let n = buf.count, m = lower.count
            if m > n { return false }
            let l0 = lower[0], u0 = upper[0]
            var i = 0
            let end = n - m
            while i <= end {
                let c = buf[i]
                if c == l0 || c == u0 {
                    var k = 1
                    while k < m, buf[i + k] == lower[k] || buf[i + k] == upper[k] { k += 1 }
                    if k == m { return true }
                }
                i += 1
            }
            return false
        }
    }
}
