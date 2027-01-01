import Foundation

/// A position in a buffer: line index and UTF-16 column within that line.
public struct Pos: Comparable, Hashable {
    public var line: Int
    public var col: Int
    public init(_ line: Int, _ col: Int) { self.line = line; self.col = col }
    public static func < (a: Pos, b: Pos) -> Bool { a.line != b.line ? a.line < b.line : a.col < b.col }
}

/// One selection region (a caret when anchor == head).
public struct Sel: Equatable {
    public var anchor: Pos
    public var head: Pos
    /// Remembered column for vertical movement.
    public var goal: Int? = nil
    public init(_ p: Pos) { anchor = p; head = p }
    public init(anchor: Pos, head: Pos) { self.anchor = anchor; self.head = head }
    public var start: Pos { min(anchor, head) }
    public var end: Pos { max(anchor, head) }
    public var isEmpty: Bool { anchor == head }
}

public typealias Span = (start: Pos, end: Pos)

public struct Edit {
    public var start: Pos
    public var end: Pos
    public var text: String
    public init(_ start: Pos, _ end: Pos, _ text: String) { self.start = start; self.end = end; self.text = text }
}

public extension String {
    var u16: Int { utf16.count }
    /// Substring by UTF-16 offsets, clamped.
    func sub(_ a: Int, _ b: Int) -> String {
        let ns = self as NSString
        let lo = max(0, min(a, ns.length)), hi = max(lo, min(b, ns.length))
        if lo == 0 && hi == ns.length { return self }
        return ns.substring(with: NSRange(location: lo, length: hi - lo))
    }
}

public enum CharClass { case space, word, punct }

private let separatorUnits: Set<UInt16> = Set("./\\()\"'-:,.;<>~!@#$%^&*|+=[]{}`~?".utf16)

public func charClass(_ c: UInt16) -> CharClass {
    if c == 32 || c == 9 { return .space }
    return separatorUnits.contains(c) ? .punct : .word
}
