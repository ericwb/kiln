import Foundation

/// Subsequence fuzzy matcher in the style of "Goto Anything".
public enum Fuzzy {
    /// Returns a score (higher is better) and matched UTF-16 offsets, or nil if `pattern`
    /// is not a subsequence of `candidate`. `pattern` must be lowercased.
    public static func match(_ pattern: [UInt16], _ candidate: String) -> (score: Int, positions: [Int])? {
        if pattern.isEmpty { return (0, []) }
        let c = Array(candidate.utf16)
        if pattern.count > c.count { return nil }
        // Prefer a match that lies entirely in the last path component.
        var baseStart = 0
        for i in stride(from: c.count - 1, through: 0, by: -1) where c[i] == 47 { baseStart = i + 1; break }
        if baseStart > 0, let r = scan(pattern, c, from: baseStart) { return (r.score + 40, r.positions) }
        return scan(pattern, c, from: 0)
    }

    @inline(__always) private static func lower(_ u: UInt16) -> UInt16 { (u >= 65 && u <= 90) ? u + 32 : u }

    private static func scan(_ p: [UInt16], _ c: [UInt16], from: Int) -> (score: Int, positions: [Int])? {
        var positions: [Int] = []
        positions.reserveCapacity(p.count)
        var score = 0
        var pi = 0
        var last = -2
        var i = from
        while i < c.count && pi < p.count {
            if lower(c[i]) == p[pi] {
                var bonus = 1
                if i == last + 1 { bonus += 6 }
                if i == from { bonus += 8 } else {
                    let prev = c[i - 1]
                    if prev == 47 || prev == 95 || prev == 45 || prev == 46 || prev == 32 { bonus += 7 }
                    else if c[i] >= 65 && c[i] <= 90 && prev >= 97 && prev <= 122 { bonus += 5 }
                }
                score += bonus
                positions.append(i)
                last = i
                pi += 1
            }
            i += 1
        }
        if pi < p.count { return nil }
        score -= (c.count - from) / 8
        score -= (positions.last! - positions.first! - p.count + 1) / 2
        return (score, positions)
    }
}
