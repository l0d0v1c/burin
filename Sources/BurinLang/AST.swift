import Foundation

public final class Expr: @unchecked Sendable {
    public indirect enum Kind {
        case number(Double, unit: String?)
        case string(String)
        case color(SIMD4<Double>)
        case bool(Bool)
        case symbol(String)
        case axis(String)
        case plane(String)
        case ident(String)
        case unary(String, Expr)
        case binary(String, Expr, Expr)
        /// `f(args)`.
        case call(name: String, nameRange: SourceRange, args: [Arg])
        /// `a.name(args)` when args != nil, `a.name` otherwise.
        case member(Expr, name: String, nameRange: SourceRange, args: [Arg]?)
        case index(Expr, Expr)
        case tuple([Expr])
        case list([Expr])
        case comprehension([Generator], Expr)
        case ifElse(Expr, Block, Expr)
        case block(Block)
    }

    public let kind: Kind
    public let range: SourceRange

    public init(_ kind: Kind, _ range: SourceRange) {
        self.kind = kind
        self.range = range
    }
}

public struct Arg {
    public var label: String?
    public var labelRange: SourceRange?
    public var value: Expr
    public var range: SourceRange { labelRange.map { $0.to(value.range) } ?? value.range }
}

public struct Generator {
    public var name: String
    public var nameRange: SourceRange
    public var source: Expr
}

public struct Block {
    public var lets: [LetDecl]
    public var result: Expr
}

public struct LetDecl {
    public var name: String
    public var nameRange: SourceRange
    public var type: TypeRef?
    public var value: Expr
    public var range: SourceRange
}

public indirect enum TypeRef: Equatable, CustomStringConvertible, Sendable {
    case named(String)
    case list(TypeRef)
    public var description: String {
        switch self {
        case .named(let n): return n
        case .list(let t): return "list<\(t)>"
        }
    }
    public static let names: Set<String> = ["scalar", "length", "angle", "area", "volume", "density", "bool", "string", "color",
                                            "vec2", "vec3", "direction", "profile", "path", "solid", "selection", "material", "bbox"]
}

public struct FnParam {
    public var name: String
    public var nameRange: SourceRange
    public var type: TypeRef
    public var defaultValue: Expr?
}

public final class FnDecl: @unchecked Sendable {
    public let name: String
    public let nameRange: SourceRange
    public let params: [FnParam]
    public let returnType: TypeRef?
    public let body: Block
    public let range: SourceRange
    /// File the declaration comes from (for diagnostics in libraries).
    public var file: String?

    init(name: String, nameRange: SourceRange, params: [FnParam], returnType: TypeRef?, body: Block, range: SourceRange) {
        self.name = name
        self.nameRange = nameRange
        self.params = params
        self.returnType = returnType
        self.body = body
        self.range = range
    }
}

public indirect enum Stmt {
    case units(String, SourceRange)
    case facets([Arg], SourceRange)
    case use(path: String, alias: String?, SourceRange)
    case param(ParamDecl)
    case `let`(LetDecl)
    case part(name: String, nameRange: SourceRange, value: Expr, range: SourceRange)
    case material(name: String, nameRange: SourceRange, fields: [Arg], range: SourceRange)
    case fn(FnDecl)
    case assembly(name: String, nameRange: SourceRange, body: [Stmt], range: SourceRange)
    case check(warn: Bool, condition: Expr, message: String?, range: SourceRange)

    public var range: SourceRange {
        switch self {
        case .units(_, let r), .facets(_, let r), .use(_, _, let r): return r
        case .param(let p): return p.range
        case .let(let l): return l.range
        case .part(_, _, _, let r), .material(_, _, _, let r), .assembly(_, _, _, let r), .check(_, _, _, let r): return r
        case .fn(let f): return f.range
        }
    }

    /// Name bound by the statement, if any.
    public var boundName: String? {
        switch self {
        case .param(let p): return p.name
        case .let(let l): return l.name
        case .part(let n, _, _, _), .material(let n, _, _, _), .assembly(let n, _, _, _): return n
        case .fn(let f): return f.name
        default: return nil
        }
    }
}

public struct ParamDecl {
    public var name: String
    public var nameRange: SourceRange
    public var type: TypeRef
    public var defaultValue: Expr
    public var bounds: Expr?
    public var step: Expr?
    public var label: String?
    public var range: SourceRange
}

public struct Program {
    public var statements: [Stmt]
}
