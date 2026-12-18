import Foundation

/// Half-open range of Unicode scalar offsets in a source file.
public struct SourceRange: Equatable, Hashable, Sendable, Codable {
    public var start: Int
    public var end: Int
    public init(_ start: Int, _ end: Int) { self.start = start; self.end = end }
    public static let none = SourceRange(0, 0)
    public func to(_ other: SourceRange) -> SourceRange { SourceRange(min(start, other.start), max(end, other.end)) }
}

/// A source text with line lookup.
public final class SourceFile: @unchecked Sendable {
    public let name: String
    public let text: String
    public let scalars: [Unicode.Scalar]
    let lineStarts: [Int]

    public init(name: String, text: String) {
        self.name = name
        self.text = text
        self.scalars = Array(text.unicodeScalars)
        var starts = [0]
        for (i, s) in scalars.enumerated() where s == "\n" { starts.append(i + 1) }
        self.lineStarts = starts
    }

    /// 1-based line and column of an offset.
    public func location(_ offset: Int) -> (line: Int, column: Int) {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return (lo + 1, offset - lineStarts[lo] + 1)
    }

    public func slice(_ r: SourceRange) -> String {
        let a = max(0, min(r.start, scalars.count)), b = max(a, min(r.end, scalars.count))
        var s = String.UnicodeScalarView()
        s.append(contentsOf: scalars[a..<b])
        return String(s)
    }

    /// Offset of the start of a 1-based line.
    public func offset(line: Int) -> Int { lineStarts[max(0, min(line - 1, lineStarts.count - 1))] }
}
