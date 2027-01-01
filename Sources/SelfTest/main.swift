import Foundation
import KilnCore

var failures = 0
func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if !cond() { failures += 1; print("FAIL line \(line): \(msg)") }
}
func buf(_ s: String) -> TextBuffer { let b = TextBuffer(s); b.useSpaces = true; b.tabSize = 4; return b }

// Insert, undo, redo
do {
    let b = buf("hello\nworld")
    b.setSelections([Sel(Pos(0, 5))])
    b.type(","); b.type(" "); b.type("x")
    check(b.text == "hello, x\nworld", "typing: \(b.text)")
    check(b.isDirty, "dirty after typing")
    b.undo()
    check(b.text == "hello\nworld", "coalesced undo: \(b.text)")
    check(!b.isDirty, "clean after undo")
    b.redo()
    check(b.text == "hello, x\nworld", "redo")
}
// Multi-cursor typing and newline
do {
    let b = buf("a\nb\nc")
    b.setSelections([Sel(Pos(0, 1)), Sel(Pos(1, 1)), Sel(Pos(2, 1))])
    b.type("!")
    check(b.text == "a!\nb!\nc!", "multi insert: \(b.text)")
    b.newline()
    check(b.text == "a!\n\nb!\n\nc!\n", "multi newline: \(b.text)")
    check(b.selections.map { $0.head } == [Pos(1, 0), Pos(3, 0), Pos(5, 0)], "cursors after newline")
    b.undo(); b.undo()
    check(b.text == "a\nb\nc", "multi undo: \(b.text)")
}
// Two cursors on one line
do {
    let b = buf("abcdef")
    b.setSelections([Sel(Pos(0, 2)), Sel(Pos(0, 4))])
    b.type("XY")
    check(b.text == "abXYcdXYef", "same-line insert: \(b.text)")
    check(b.selections.map { $0.head.col } == [4, 8], "same-line cursors \(b.selections.map { $0.head.col })")
    b.delete(.backward); b.delete(.backward)
    check(b.text == "abcdef", "same-line backspace: \(b.text)")
}
// Auto indent and pairing
do {
    let b = buf("    if x {")
    b.setSelections([Sel(Pos(0, 10))])
    b.newline()
    check(b.text == "    if x {\n        ", "indent after brace: \(b.text.debugDescription)")
    let c = buf("")
    c.type("(")
    check(c.text == "()" && c.selections[0].head == Pos(0, 1), "auto pair")
    c.type(")")
    check(c.text == "()" && c.selections[0].head == Pos(0, 2), "skip closer")
    let d = buf("f()")
    d.setSelections([Sel(Pos(0, 2))]); d.delete(.backward)
    check(d.text == "f", "pair backspace: \(d.text)")
    let e = buf("{}")
    e.setSelections([Sel(Pos(0, 1))]); e.newline()
    check(e.text == "{\n    \n}" && e.selections[0].head == Pos(1, 4), "brace split: \(e.text.debugDescription)")
    let f = buf("word")
    f.setSelections([Sel(anchor: Pos(0, 0), head: Pos(0, 4))]); f.type("\"")
    check(f.text == "\"word\"", "wrap selection")
    let g = buf("        x")
    g.setSelections([Sel(Pos(0, 8))]); g.delete(.backward)
    check(g.text == "    x", "soft-tab backspace: \(g.text.debugDescription)")
}
// Cmd+D
do {
    let b = buf("foo bar foo\nfoobar foo")
    b.setSelections([Sel(Pos(0, 1))])
    b.selectNextOccurrence()
    check(b.selections.count == 1 && b.text(b.selections[0].start, b.selections[0].end) == "foo", "expand word")
    b.selectNextOccurrence(); b.selectNextOccurrence()
    check(b.selections.count == 3, "three occurrences (whole word): \(b.selections.count)")
    check(b.selections[2].start == Pos(1, 7), "skips foobar")
    b.selectNextOccurrence()
    check(b.selections.count == 3, "no more occurrences")
    b.type("x")
    check(b.text == "x bar x\nfoobar x", "replace occurrences: \(b.text)")
    let c = buf("ab ab ab")
    c.setSelections([Sel(Pos(0, 0))])
    c.selectAllOccurrences()
    check(c.selections.count == 3, "select all occurrences")
}
// Line operations
do {
    let b = buf("one\ntwo\nthree")
    b.setSelections([Sel(Pos(1, 1))])
    b.moveLines(up: true)
    check(b.text == "two\none\nthree" && b.selections[0].head == Pos(0, 1), "move up: \(b.text)")
    b.moveLines(up: false); b.moveLines(up: false)
    check(b.text == "one\nthree\ntwo", "move down: \(b.text)")
    b.duplicate()
    check(b.text == "one\nthree\ntwo\ntwo" && b.selections[0].head == Pos(3, 1), "duplicate: \(b.text)")
    b.deleteLines()
    check(b.text == "one\nthree\ntwo", "delete line: \(b.text)")
    b.setSelections([Sel(anchor: Pos(0, 0), head: Pos(2, 3))])
    b.toggleComment(line: "#", block: nil)
    check(b.text == "# one\n# three\n# two", "comment: \(b.text)")
    b.toggleComment(line: "#", block: nil)
    check(b.text == "one\nthree\ntwo", "uncomment: \(b.text)")
    b.indent()
    check(b.text == "    one\n    three\n    two", "indent")
    b.outdent()
    check(b.text == "one\nthree\ntwo", "outdent")
    b.sortLines()
    check(b.text == "one\nthree\ntwo", "sort")
    b.setSelections([Sel(Pos(0, 0))]); b.joinLines()
    check(b.text == "one three\ntwo", "join: \(b.text)")
    let h = buf("<p>x</p>")
    h.toggleComment(line: nil, block: ("<!--", "-->"))
    check(h.text == "<!-- <p>x</p> -->", "block comment: \(h.text)")
    h.toggleComment(line: nil, block: ("<!--", "-->"))
    check(h.text == "<p>x</p>", "block uncomment: \(h.text)")
}
// Split into lines, paste distribution, cut line
do {
    let b = buf("a\nb\nc")
    b.selectAll(); b.splitIntoLines()
    check(b.selections.count == 3, "split into lines")
    b.paste("1\n2\n3")
    check(b.text == "1\n2\n3", "distributed paste: \(b.text)")
    b.setSelections([Sel(Pos(1, 0))])
    let cut = b.cut()
    check(cut.text == "2\n" && cut.isLines && b.text == "1\n3", "cut line")
    b.paste(cut.text, asLines: true)
    check(b.text == "1\n2\n3", "paste line: \(b.text)")
}
// Find and replace
do {
    let b = buf("Cat cat\nconcat CAT")
    let re = TextBuffer.makeQuery("cat", FindOptions())!
    check(b.findAll(re).count == 4, "find all ci")
    let ww = TextBuffer.makeQuery("cat", FindOptions(wholeWord: true))!
    check(b.findAll(ww).count == 3, "whole word")
    let m = b.findNext(re, from: Pos(1, 8))
    check(m?.start == Pos(0, 0), "find wraps")
    let p = b.findNext(re, from: Pos(0, 0), backward: true)
    check(p?.start == Pos(1, 7), "find prev wraps: \(String(describing: p))")
    let rx = TextBuffer.makeQuery("(c)(at)", FindOptions(caseSensitive: true, regex: true))!
    check(b.replaceAll(rx, with: "$2$1", regexMode: true) == 2, "replace count")
    check(b.text == "Cat atc\nconatc CAT", "regex replace: \(b.text)")
    b.undo()
    check(b.text == "Cat cat\nconcat CAT", "replace undo")
}
// Loading
do {
    let b = TextBuffer()
    b.load(Data("a\r\nb\r\n".utf8))
    check(b.lines == ["a", "b", ""] && b.lineEnding == "\r\n", "crlf load")
    check(String(decoding: b.dataForSave(), as: UTF8.self) == "a\r\nb\r\n", "crlf roundtrip")
    b.load(Data([0x61, 0xE9, 0x0A, 0x62]))
    check(b.encoding == .latin1 && b.lines == ["aé", "b"], "latin1 fallback")
    b.load(Data())
    check(b.lines == [""], "empty")
    let t = buf("    a\n    b\n        c\n")
    check(t.detectIndentation()?.size == 4, "detect indent")
    let w = buf("x  \ny\t\nz")
    w.trimTrailingWhitespace()
    check(w.text == "x\ny\nz", "trim")
}
// Brackets, unicode
do {
    let b = buf("f(a[1], {b})")
    check(b.matchingBracket(near: Pos(0, 1))?.1 == Pos(0, 11), "bracket match")
    check(b.matchingBracket(near: Pos(0, 12))?.1 == Pos(0, 1), "bracket match back")
    let e = buf("a😀b")
    e.setSelections([Sel(Pos(0, 3))]); e.delete(.backward)
    check(e.text == "ab", "emoji backspace")
}
// Lexer
do {
    let py = Languages.named("Python")!
    let hl = Highlighter(py)
    let lines = ["def foo(x):", "    \"\"\"doc", "    more\"\"\"", "    return x + 1  # hi"]
    let t0 = hl.tokens(0, lines)
    check(t0.first?.kind == .storage && t0.dropFirst().first?.kind == .name, "python def")
    check(hl.tokens(2, lines).first?.kind == .string, "multiline string")
    let t3 = hl.tokens(3, lines)
    check(t3.first?.kind == .keyword && t3.last?.kind == .comment, "python line 3")
    let y = Highlighter(Languages.named("YAML")!)
    let yl = ["key: value # c", "list:", "  - {{ pillar['x'] }}", "run: |", "  echo hi", "n: 42"]
    check(y.tokens(0, yl).map { $0.kind } == [.key, .plainScalar, .comment], "yaml: \(y.tokens(0, yl).map { $0.kind })")
    check(y.tokens(4, yl).first?.kind == .string, "yaml block scalar")
    check(y.tokens(5, yl).last?.kind == .number, "yaml number")
    let h = Highlighter(Languages.named("HTML")!)
    let hlines = ["<div class=\"a\">{% if x %}</div>", "<script>", "var a = 1;", "</script>"]
    check(h.tokens(0, hlines).prefix(3).map { $0.kind } == [.tag, .attribute, .string], "html")
    check(h.tokens(2, hlines).first?.kind == .storage, "embedded js")
    check(Languages.detect(filename: "a.sls", overrides: ["sls": "YAML"]).name == "YAML", "override")
    check(Languages.detect(filename: "x", firstLine: "#!/usr/bin/env python3").name == "Python", "shebang")
    check(Highlighter.symbols(py, lines).first?.name == "foo", "symbols")
}
// Fuzzy, theme, settings
do {
    let a = Fuzzy.match(Array("bufsw".utf16), "Sources/KilnCore/Buffer.swift")
    let b = Fuzzy.match(Array("bufsw".utf16), "Sources/Kiln/build_utils_for_sw.txt")
    check(a != nil && b != nil && a!.score > b!.score, "fuzzy ranking")
    check(Fuzzy.match(Array("zzz".utf16), "abc") == nil, "fuzzy miss")
    let m = ColorScheme.monokai()
    check(m.style(.keyword).fg == 0xF92672FF && m.style(.storage).italic, "monokai")
    check(m.style(.jsonKey).fg == 0xCFCFC2FF, "json key style")
    let s = Settings(Settings.parse(Data("{\"font_size\": 14, // c\n \"rulers\": [80],}".utf8)) ?? [:])
    check(s.int("font_size") == 14 && s.ints("rulers") == [80] && s.int("tab_size") == 4, "settings")
}
// Large file performance
do {
    var big = ""
    big.reserveCapacity(60_000_000)
    for i in 0..<1_000_000 { big += "    let value\(i) = compute(\(i), \"string\") // comment\n" }
    let data = Data(big.utf8)
    var t = Date()
    let b = TextBuffer()
    b.load(data)
    let loadMs = Date().timeIntervalSince(t) * 1000
    t = Date()
    b.setSelections([Sel(Pos(500_000, 4))])
    for _ in 0..<100 { b.type("x") }
    b.newline()
    let editMs = Date().timeIntervalSince(t) * 1000 / 101
    t = Date()
    let hl = Highlighter(Languages.named("Swift")!)
    for l in 999_900..<1_000_000 { _ = hl.tokens(l, b.lines) }
    let hlMs = Date().timeIntervalSince(t) * 1000
    t = Date()
    let miss = b.findNext(TextBuffer.makeQuery("no_such_token_anywhere", FindOptions())!, from: Pos(0, 0))
    let findMs = Date().timeIntervalSince(t) * 1000
    check(miss == nil, "unexpected match")
    print(String(format: "perf: full-buffer search with no match: %.0f ms", findMs))
    print(String(format: "perf: %d MB / %d lines loaded in %.0f ms; %.3f ms per edit; jump-to-end highlight %.1f ms", data.count / 1_000_000, b.lines.count, loadMs, editMs, hlMs))
    check(loadMs < 1500, "load too slow")
    check(editMs < 20, "edit too slow")
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
