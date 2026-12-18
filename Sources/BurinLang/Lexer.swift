import Foundation

public enum TokenKind: Equatable, Sendable {
    case number(Double, unit: String?)
    case string(String)
    case color(SIMD4<Double>)
    case ident(String)
    case keyword(String)
    case symbol(String)
    case axis(String)
    case plane(String)
    case op(String)
    case newline
    case eof
}

public struct Token: Equatable, Sendable {
    public var kind: TokenKind
    public var range: SourceRange
}

public enum Lexicon {
    public static let keywords: Set<String> = [
        "units", "facets", "use", "as", "param", "let", "part", "material", "fn", "assembly",
        "check", "warn", "else", "if", "for", "in", "step", "and", "or", "not", "true", "false",
    ]
    public static let symbols: Set<String> = ["through", "all", "min", "max", "center", "base", "corner", "origin", "convex", "concave"]
    public static let axes: Set<String> = ["X", "Y", "Z"]
    public static let planes: Set<String> = ["XY", "YZ", "XZ"]
    /// Unit suffixes, longest first (longest-match rule).
    public static let units: [String] = ["g/cm3", "kg/m3", "turn", "mm2", "cm2", "mm3", "cm3", "deg", "rad",
                                         "um", "µm", "mm", "cm", "m2", "m3", "in", "ft", "m", "L"]
    public static let lengthUnits: [String: Double] = ["um": 0.001, "µm": 0.001, "mm": 1, "cm": 10, "m": 1000, "in": 25.4, "ft": 304.8]
    static let ops: [String] = ["...", "..<", "->", "<=", ">=", "==", "!=", "+", "-", "*", "/", "%", "&", "|",
                                "<", ">", "=", "(", ")", "[", "]", "{", "}", ",", ":", "."]
    /// Tokens after which a line break does not end the statement.
    static let continuing: Set<String> = ["+", "-", "*", "/", "%", "&", "|", "<", ">", "<=", ">=", "==", "!=",
                                          "..<", "...", "=", "->", ",", ":", "and", "or", "not"]
}

/// Tokenizer (§5.3). Produces `newline` tokens only where a line break ends
/// a statement: never inside ( ) or [ ], never after a binary operator or a
/// comma, never before a line starting with `.name`.
public struct Lexer {
    let src: SourceFile
    let s: [Unicode.Scalar]
    var i = 0
    public private(set) var tokens: [Token] = []
    public private(set) var diagnostics: [Diagnostic] = []
    var brackets: [Unicode.Scalar] = []

    public init(_ source: SourceFile) {
        src = source
        s = source.scalars
    }

    public static func tokenize(_ source: SourceFile) -> ([Token], [Diagnostic]) {
        var l = Lexer(source)
        l.run()
        return (l.tokens, l.diagnostics)
    }

    func peek(_ k: Int = 0) -> Unicode.Scalar? { i + k < s.count ? s[i + k] : nil }

    static func isIdentStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c.properties.isAlphabetic }
    static func isIdentChar(_ c: Unicode.Scalar) -> Bool {
        c == "_" || c.properties.isAlphabetic || ("0"..."9").contains(c) || c.properties.generalCategory == .decimalNumber
    }
    static func isDigit(_ c: Unicode.Scalar?) -> Bool { c.map { ("0"..."9").contains($0) } ?? false }

    mutating func error(_ msg: String, _ a: Int, _ b: Int, help: String? = nil) {
        diagnostics.append(Diagnostic("E101", msg, at: SourceRange(a, b), help: help))
    }

    mutating func run() {
        while i < s.count {
            let c = s[i]
            if c == " " || c == "\t" || c == "\r" { i += 1; continue }
            if c == "\n" { newline(); i += 1; continue }
            if c == "/" && peek(1) == "/" {
                while i < s.count && s[i] != "\n" { i += 1 }
                continue
            }
            if c == "/" && peek(1) == "*" {
                let start = i
                i += 2
                while i < s.count && !(s[i] == "*" && peek(1) == "/") { i += 1 }
                if i >= s.count { error("commentaire /* non terminé", start, start + 2); break }
                i += 2
                continue
            }
            if Lexer.isDigit(c) { number(); continue }
            if c == "\"" { string(); continue }
            if c == "#" { color(); continue }
            if Lexer.isIdentStart(c) { word(); continue }
            if let op = Lexicon.ops.first(where: { matches($0) }) {
                let start = i
                i += op.unicodeScalars.count
                switch op {
                case "(", "[": brackets.append(op.unicodeScalars.first!)
                case "{": brackets.append("{")
                case ")", "]", "}": if !brackets.isEmpty { brackets.removeLast() }
                default: break
                }
                emit(.op(op), start)
                continue
            }
            error("caractère inattendu « \(Character(c)) »", i, i + 1)
            i += 1
        }
        if let last = tokens.last, last.kind != .newline { tokens.append(Token(kind: .newline, range: SourceRange(s.count, s.count))) }
        tokens.append(Token(kind: .eof, range: SourceRange(s.count, s.count)))
    }

    func matches(_ op: String) -> Bool {
        var k = 0
        for u in op.unicodeScalars {
            if peek(k) != u { return false }
            k += 1
        }
        return true
    }

    mutating func emit(_ kind: TokenKind, _ start: Int) {
        tokens.append(Token(kind: kind, range: SourceRange(start, i)))
    }

    mutating func newline() {
        if let b = brackets.last, b == "(" || b == "[" { return }
        guard let last = tokens.last else { return }
        switch last.kind {
        case .newline: return
        case .op(let o) where o == "{" || Lexicon.continuing.contains(o): return
        case .keyword(let k) where Lexicon.continuing.contains(k): return
        default: break
        }
        // Look ahead: a line starting with `.name` continues the expression.
        var j = i + 1
        while j < s.count {
            let c = s[j]
            if c == " " || c == "\t" || c == "\r" || c == "\n" { j += 1; continue }
            if c == "/" && j + 1 < s.count && s[j + 1] == "/" {
                while j < s.count && s[j] != "\n" { j += 1 }
                continue
            }
            break
        }
        if j + 1 < s.count && s[j] == "." && Lexer.isIdentStart(s[j + 1]) { return }
        // A line starting with a binary operator also continues (statements
        // never start with an operator). Used by `a\n    + b`.
        if j < s.count, "+-*/%&|<>=!".unicodeScalars.contains(s[j]) {
            let isComment = s[j] == "/" && j + 1 < s.count && s[j + 1] == "*"
            if !isComment { return }
        }
        for w in ["and ", "or ", "else ", "else{"] {
            let ws = Array(w.unicodeScalars)
            if j + ws.count <= s.count && Array(s[j..<(j + ws.count)]) == ws { return }
        }
        tokens.append(Token(kind: .newline, range: SourceRange(i, i + 1)))
    }

    mutating func number() {
        let start = i
        while Lexer.isDigit(peek()) { i += 1 }
        if peek() == "." && Lexer.isDigit(peek(1)) {
            i += 1
            while Lexer.isDigit(peek()) { i += 1 }
        }
        if peek() == "e" || peek() == "E" {
            var k = 1
            if peek(1) == "-" || peek(1) == "+" { k = 2 }
            if Lexer.isDigit(peek(k)) {
                i += k
                while Lexer.isDigit(peek()) { i += 1 }
            }
        }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: s[start..<i])
        let value = Double(String(text)) ?? 0
        var unit: String?
        for u in Lexicon.units where matches(u) {
            let n = u.unicodeScalars.count
            if let next = peek(n), Lexer.isIdentChar(next) { continue }
            unit = u
            i += n
            break
        }
        if unit == nil, let c = peek(), Lexer.isIdentStart(c) {
            let us = i
            while let c = peek(), Lexer.isIdentChar(c) || c == "/" { i += 1 }
            var u = String.UnicodeScalarView()
            u.append(contentsOf: s[us..<i])
            let suffix = String(u)
            let suggestion = closest(suffix, in: Lexicon.units)
            error("suffixe d'unité inconnu « \(suffix) »", us, i,
                  help: suggestion.map { "unités possibles : \($0)… (liste : \(Lexicon.units.joined(separator: " ")))" }
                    ?? "unités possibles : \(Lexicon.units.joined(separator: " "))")
        }
        emit(.number(value, unit: unit), start)
    }

    mutating func string() {
        let start = i
        i += 1
        var out = String.UnicodeScalarView()
        while i < s.count && s[i] != "\"" {
            if s[i] == "\n" { break }
            if s[i] == "\\" {
                switch peek(1) {
                case "\"": out.append("\""); i += 2
                case "\\": out.append("\\"); i += 2
                case "n": out.append("\n"); i += 2
                default:
                    error("échappement inconnu (\\\", \\\\ ou \\n)", i, i + 2)
                    i += 2
                }
                continue
            }
            out.append(s[i])
            i += 1
        }
        if i >= s.count || s[i] != "\"" {
            error("chaîne non terminée", start, i)
        } else {
            i += 1
        }
        emit(.string(String(out)), start)
    }

    mutating func color() {
        let start = i
        i += 1
        var hex = ""
        while let c = peek(), c.properties.isASCIIHexDigit { hex.unicodeScalars.append(c); i += 1 }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else {
            error("couleur invalide : #RRGGBB ou #RRGGBBAA attendu", start, i)
            emit(.color(SIMD4(0, 0, 0, 1)), start)
            return
        }
        let comps: [UInt64] = hex.count == 6 ? [v >> 16 & 255, v >> 8 & 255, v & 255, 255] : [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255]
        emit(.color(SIMD4(Double(comps[0]) / 255, Double(comps[1]) / 255, Double(comps[2]) / 255, Double(comps[3]) / 255)), start)
    }

    mutating func word() {
        let start = i
        while let c = peek(), Lexer.isIdentChar(c) { i += 1 }
        var u = String.UnicodeScalarView()
        u.append(contentsOf: s[start..<i])
        let w = String(u)
        if Lexicon.keywords.contains(w) {
            emit(.keyword(w), start)
        } else if Lexicon.symbols.contains(w) {
            emit(.symbol(w), start)
        } else if Lexicon.axes.contains(w) {
            emit(.axis(w), start)
        } else if Lexicon.planes.contains(w) {
            emit(.plane(w), start)
        } else {
            emit(.ident(w), start)
        }
    }
}
