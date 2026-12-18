import Foundation

public enum Severity: String, Sendable, Codable { case error, warning }

/// Proposed text replacement that tools can apply directly.
public struct Fix: Equatable, Sendable, Codable {
    public var range: SourceRange
    public var replacement: String
    public var title: String
    public init(range: SourceRange, replacement: String, title: String) {
        self.range = range
        self.replacement = replacement
        self.title = title
    }
}

/// A diagnostic (§5.16).
public struct Diagnostic: Error, Equatable, Sendable {
    public var code: String
    public var severity: Severity
    public var range: SourceRange
    public var message: String
    public var notes: [String]
    public var help: String?
    public var fixes: [Fix]
    /// File the range refers to (nil = main file).
    public var file: String?

    public init(_ code: String, _ message: String, at range: SourceRange, notes: [String] = [], help: String? = nil, fixes: [Fix] = [], file: String? = nil) {
        self.code = code
        self.severity = code.hasPrefix("W") ? .warning : .error
        self.range = range
        self.message = message
        self.notes = notes
        self.help = help
        self.fixes = fixes
        self.file = file
    }

    public var isError: Bool { severity == .error }

    /// Text format: `file:line:col: CODE message`, then indented notes.
    public func render(_ source: SourceFile) -> String {
        let (l, c) = source.location(range.start)
        var out = "\(file ?? source.name):\(l):\(c): \(code) \(message)"
        for n in notes { out += "\n  \(n)" }
        if let help { out += "\n  aide : \(help)" }
        for f in fixes { out += "\n  correction : \(f.title)" }
        return out
    }

    public func json(_ source: SourceFile) -> [String: Any] {
        let (l1, c1) = source.location(range.start)
        let (l2, c2) = source.location(range.end)
        var notes = self.notes
        if let help { notes.append("aide : \(help)") }
        return [
            "code": code,
            "severity": severity.rawValue,
            "file": file ?? source.name,
            "range": ["start": ["line": l1, "column": c1, "offset": range.start],
                      "end": ["line": l2, "column": c2, "offset": range.end]],
            "message": message,
            "notes": notes,
            "fixes": fixes.map { f -> [String: Any] in
                ["title": f.title, "replacement": f.replacement, "range": ["start": f.range.start, "end": f.range.end]]
            },
        ]
    }
}

/// Edit distance (Wagner–Fischer dynamic programming).
func editDistance(_ a: String, _ b: String) -> Int {
    let a = Array(a.lowercased()), b = Array(b.lowercased())
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var prev = Array(0...b.count)
    var cur = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        cur[0] = i
        for j in 1...b.count {
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        swap(&prev, &cur)
    }
    return prev[b.count]
}

/// Closest candidate within a reasonable distance.
func closest(_ name: String, in candidates: [String]) -> String? {
    let limit = max(1, name.count / 3 + 1)
    var best: (Int, String)?
    for c in candidates.sorted() {
        let d = editDistance(name, c)
        if d <= limit, best == nil || d < best!.0 { best = (d, c) }
    }
    return best?.1
}
