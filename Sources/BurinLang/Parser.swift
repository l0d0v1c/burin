import Foundation

/// Recursive-descent parser for the grammar of §5.17.
public struct Parser {
    var tokens: [Token]
    var p = 0
    let source: SourceFile
    public private(set) var diagnostics: [Diagnostic] = []

    public init(_ source: SourceFile) {
        let (toks, diags) = Lexer.tokenize(source)
        tokens = toks
        diagnostics = diags
        self.source = source
    }

    public static func parse(_ source: SourceFile) -> (Program, [Diagnostic]) {
        var parser = Parser(source)
        let prog = parser.program()
        return (prog, parser.diagnostics)
    }

    /// Parses a standalone expression (used for `--set name=value`).
    public static func parseExpression(_ source: SourceFile) -> (Expr?, [Diagnostic]) {
        var parser = Parser(source)
        do {
            parser.skipNewlines()
            let e = try parser.expr()
            parser.skipNewlines()
            if parser.peek.kind != .eof { throw parser.unexpected("fin de l'expression") }
            return (e, parser.diagnostics)
        } catch let d as Diagnostic {
            return (nil, parser.diagnostics + [d])
        } catch {
            return (nil, parser.diagnostics)
        }
    }

    // MARK: Token helpers

    var peek: Token { tokens[p] }
    func peekAt(_ k: Int) -> Token { tokens[min(p + k, tokens.count - 1)] }

    mutating func advance() -> Token {
        let t = tokens[p]
        if p < tokens.count - 1 { p += 1 }
        return t
    }

    func isOp(_ o: String) -> Bool { peek.kind == .op(o) }
    func isKeyword(_ k: String) -> Bool { peek.kind == .keyword(k) }

    mutating func skipNewlines() { while peek.kind == .newline { p += 1 } }

    func describe(_ t: Token) -> String {
        switch t.kind {
        case .newline: return "fin de ligne"
        case .eof: return "fin du fichier"
        default: return "« \(source.slice(t.range)) »"
        }
    }

    func unexpected(_ expected: String) -> Diagnostic {
        Diagnostic("E101", "syntaxe inattendue : \(describe(peek)), \(expected) attendu", at: peek.range)
    }

    mutating func expectOp(_ o: String, _ what: String? = nil) throws -> Token {
        guard isOp(o) else { throw unexpected(what ?? "« \(o) »") }
        return advance()
    }

    mutating func ident(_ what: String = "un nom") throws -> (String, SourceRange) {
        if case .ident(let n) = peek.kind {
            let t = advance()
            return (n, t.range)
        }
        if case .keyword(let k) = peek.kind {
            throw Diagnostic("E101", "« \(k) » est un mot-clé réservé, \(what) attendu", at: peek.range)
        }
        if case .symbol(let k) = peek.kind {
            throw Diagnostic("E101", "« \(k) » est une valeur réservée, \(what) attendu", at: peek.range)
        }
        throw unexpected(what)
    }

    /// Any word usable as an argument label or a member name.
    func wordAt(_ t: Token) -> String? {
        switch t.kind {
        case .ident(let n), .keyword(let n), .symbol(let n), .axis(let n), .plane(let n): return n
        default: return nil
        }
    }

    // MARK: Statements

    mutating func program() -> Program {
        var stmts: [Stmt] = []
        skipNewlines()
        while peek.kind != .eof {
            do {
                stmts.append(try statement())
                if peek.kind != .eof {
                    guard peek.kind == .newline else { throw unexpected("fin de ligne") }
                }
            } catch let d as Diagnostic {
                diagnostics.append(d)
                recover()
            } catch {}
            skipNewlines()
        }
        return Program(statements: stmts)
    }

    /// Skips to the next statement boundary at bracket depth 0.
    mutating func recover() {
        var depth = 0
        while peek.kind != .eof {
            switch peek.kind {
            case .op("{"), .op("("), .op("["): depth += 1
            case .op("}"), .op(")"), .op("]"): depth = max(0, depth - 1)
            case .newline where depth == 0:
                return
            default: break
            }
            _ = advance()
        }
    }

    mutating func statement() throws -> Stmt {
        let start = peek.range
        guard case .keyword(let k) = peek.kind else {
            if case .ident = peek.kind, peekAt(1).kind == .op("=") {
                throw Diagnostic("E101", "une déclaration commence par let, part ou param", at: peek.range,
                                 fixes: [Fix(range: SourceRange(peek.range.start, peek.range.start), replacement: "let ", title: "ajouter « let »")])
            }
            throw unexpected("une instruction (units, let, part, param, fn, material, assembly, check, use, facets)")
        }
        _ = advance()
        switch k {
        case "units":
            let t = advance()
            guard let w = wordAt(t), Lexicon.lengthUnits[w] != nil else {
                throw Diagnostic("E101", "unité de longueur attendue après units (\(Lexicon.lengthUnits.keys.sorted().joined(separator: ", ")))", at: t.range)
            }
            return .units(w, start.to(t.range))
        case "facets":
            var args: [Arg] = []
            repeat {
                if !args.isEmpty { _ = advance() }
                args.append(try arg())
            } while isOp(",")
            return .facets(args, start.to(args.last!.range))
        case "use":
            guard case .string(let path) = peek.kind else { throw unexpected("un chemin entre guillemets") }
            var end = advance().range
            var alias: String?
            if isKeyword("as") {
                _ = advance()
                let (n, r) = try ident("un alias")
                alias = n
                end = r
            }
            return .use(path: path, alias: alias, start.to(end))
        case "param":
            let (name, nr) = try ident("le nom du paramètre")
            _ = try expectOp(":", "« : » suivi du type")
            let type = try typeRef()
            _ = try expectOp("=", "« = » suivi de la valeur par défaut")
            let value = try expr()
            var end = value.range
            var bounds: Expr?, step: Expr?, label: String?
            if isKeyword("in") { _ = advance(); bounds = try expr(); end = bounds!.range }
            if isKeyword("step") { _ = advance(); step = try expr(); end = step!.range }
            if case .string(let s) = peek.kind { label = s; end = advance().range }
            return .param(ParamDecl(name: name, nameRange: nr, type: type, defaultValue: value, bounds: bounds, step: step, label: label, range: start.to(end)))
        case "let":
            return .let(try letBody(start))
        case "part":
            let (name, nr) = try ident("le nom de la pièce")
            _ = try expectOp("=")
            let value = try expr()
            return .part(name: name, nameRange: nr, value: value, range: start.to(value.range))
        case "material":
            let (name, nr) = try ident("le nom du matériau")
            _ = try expectOp("{")
            var fields: [Arg] = []
            skipNewlines()
            while !isOp("}") {
                let a = try arg()
                guard a.label != nil else { throw Diagnostic("E101", "champ de matériau attendu (color:, metal:, rough:, opacity:, emissive:)", at: a.range) }
                fields.append(a)
                skipNewlines()
                if isOp(",") { _ = advance(); skipNewlines() } else { break }
            }
            skipNewlines()
            let end = try expectOp("}").range
            return .material(name: name, nameRange: nr, fields: fields, range: start.to(end))
        case "fn":
            let (name, nr) = try ident("le nom de la fonction")
            _ = try expectOp("(")
            var params: [FnParam] = []
            while !isOp(")") {
                let (pn, pr) = try ident("un paramètre")
                _ = try expectOp(":", "« : » suivi du type du paramètre")
                let t = try typeRef()
                var def: Expr?
                if isOp("=") { _ = advance(); def = try expr() }
                params.append(FnParam(name: pn, nameRange: pr, type: t, defaultValue: def))
                if isOp(",") { _ = advance() } else { break }
            }
            _ = try expectOp(")")
            var ret: TypeRef?
            if isOp("->") { _ = advance(); ret = try typeRef() }
            guard isOp("{") else { throw unexpected("« { » (corps de la fonction)") }
            let (body, br) = try block()
            return .fn(FnDecl(name: name, nameRange: nr, params: params, returnType: ret, body: body, range: start.to(br)))
        case "assembly":
            let (name, nr) = try ident("le nom de l'assemblage")
            _ = try expectOp("{")
            var body: [Stmt] = []
            skipNewlines()
            while !isOp("}") && peek.kind != .eof {
                let st = try statement()
                switch st {
                case .part, .let, .assembly: body.append(st)
                default: throw Diagnostic("E101", "seules les instructions part, let et assembly sont permises dans un assemblage", at: st.range)
                }
                guard peek.kind == .newline || isOp("}") else { throw unexpected("fin de ligne") }
                skipNewlines()
            }
            let end = try expectOp("}").range
            return .assembly(name: name, nameRange: nr, body: body, range: start.to(end))
        case "check":
            var warn = false
            if isKeyword("warn") { _ = advance(); warn = true }
            let cond = try expr()
            var end = cond.range
            var message: String?
            if isKeyword("else") {
                _ = advance()
                guard case .string(let m) = peek.kind else { throw unexpected("un message entre guillemets") }
                message = m
                end = advance().range
            }
            return .check(warn: warn, condition: cond, message: message, range: start.to(end))
        default:
            p -= 1
            throw unexpected("une instruction")
        }
    }

    mutating func letBody(_ start: SourceRange) throws -> LetDecl {
        let (name, nr) = try ident("le nom de la valeur")
        var type: TypeRef?
        if isOp(":") { _ = advance(); type = try typeRef() }
        _ = try expectOp("=")
        let value = try expr()
        return LetDecl(name: name, nameRange: nr, type: type, value: value, range: start.to(value.range))
    }

    mutating func typeRef() throws -> TypeRef {
        let t = peek
        guard case .ident(let n) = t.kind else { throw unexpected("un type") }
        _ = advance()
        if n == "list" {
            _ = try expectOp("<")
            let inner = try typeRef()
            _ = try expectOp(">")
            return .list(inner)
        }
        guard TypeRef.names.contains(n) else {
            let s = closest(n, in: Array(TypeRef.names) + ["list"])
            throw Diagnostic("E102", "type inconnu « \(n) »", at: t.range, help: s.map { "vouliez-vous dire « \($0) » ?" },
                             fixes: s.map { [Fix(range: t.range, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
        }
        return .named(n)
    }

    mutating func block() throws -> (Block, SourceRange) {
        let start = try expectOp("{").range
        skipNewlines()
        var lets: [LetDecl] = []
        while isKeyword("let") {
            let s = advance().range
            lets.append(try letBody(s))
            guard peek.kind == .newline else { throw unexpected("fin de ligne après let") }
            skipNewlines()
        }
        let result = try expr()
        skipNewlines()
        let end = try expectOp("}", "« } » (la dernière expression du bloc donne sa valeur)").range
        return (Block(lets: lets, result: result), start.to(end))
    }

    // MARK: Expressions

    var nesting = 0

    mutating func expr() throws -> Expr {
        nesting += 1
        defer { nesting -= 1 }
        if nesting > 200 { throw Diagnostic("E101", "expression trop profondément imbriquée (200 niveaux)", at: peek.range) }
        return try orExpr()
    }

    mutating func orExpr() throws -> Expr {
        var l = try andExpr()
        while isKeyword("or") {
            _ = advance()
            let r = try andExpr()
            l = Expr(.binary("or", l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func andExpr() throws -> Expr {
        var l = try cmpExpr()
        while isKeyword("and") {
            _ = advance()
            let r = try cmpExpr()
            l = Expr(.binary("and", l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func cmpExpr() throws -> Expr {
        let l = try rangeExpr()
        for o in ["<", "<=", ">", ">=", "==", "!="] where isOp(o) {
            _ = advance()
            let r = try rangeExpr()
            return Expr(.binary(o, l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func rangeExpr() throws -> Expr {
        let l = try selExpr()
        for o in ["..<", "..."] where isOp(o) {
            _ = advance()
            let r = try selExpr()
            return Expr(.binary(o, l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func selExpr() throws -> Expr {
        var l = try addExpr()
        while isOp("|") {
            _ = advance()
            let r = try addExpr()
            l = Expr(.binary("|", l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func addExpr() throws -> Expr {
        var l = try mulExpr()
        while isOp("+") || isOp("-") {
            guard case .op(let o) = advance().kind else { break }
            let r = try mulExpr()
            l = Expr(.binary(o, l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func mulExpr() throws -> Expr {
        var l = try unary()
        while isOp("*") || isOp("/") || isOp("%") || isOp("&") {
            guard case .op(let o) = advance().kind else { break }
            let r = try unary()
            l = Expr(.binary(o, l, r), l.range.to(r.range))
        }
        return l
    }

    mutating func unary() throws -> Expr {
        if isOp("-") || isOp("+") || isKeyword("not") {
            let t = advance()
            let o: String
            switch t.kind {
            case .op(let x): o = x
            default: o = "not"
            }
            let e = try postfix()
            return Expr(.unary(o, e), t.range.to(e.range))
        }
        return try postfix()
    }

    mutating func postfix() throws -> Expr {
        var e = try primary()
        while true {
            if isOp(".") {
                _ = advance()
                let t = advance()
                guard let name = wordAt(t) else {
                    p -= 1
                    throw unexpected("un nom après « . »")
                }
                if isOp("(") {
                    let (args, end) = try callArgs()
                    e = Expr(.member(e, name: name, nameRange: t.range, args: args), e.range.to(end))
                } else {
                    e = Expr(.member(e, name: name, nameRange: t.range, args: nil), e.range.to(t.range))
                }
            } else if isOp("[") {
                _ = advance()
                let i = try expr()
                let end = try expectOp("]").range
                e = Expr(.index(e, i), e.range.to(end))
            } else {
                return e
            }
        }
    }

    mutating func arg() throws -> Arg {
        if let w = wordAt(peek), peekAt(1).kind == .op(":") {
            let lr = advance().range
            _ = advance()
            return Arg(label: w, labelRange: lr, value: try expr())
        }
        return Arg(label: nil, labelRange: nil, value: try expr())
    }

    mutating func callArgs() throws -> ([Arg], SourceRange) {
        _ = try expectOp("(")
        var args: [Arg] = []
        while !isOp(")") {
            args.append(try arg())
            if isOp(",") { _ = advance() } else { break }
        }
        let end = try expectOp(")", "« , » ou « ) »").range
        return (args, end)
    }

    mutating func primary() throws -> Expr {
        let t = peek
        switch t.kind {
        case .number(let v, let u):
            _ = advance()
            return Expr(.number(v, unit: u), t.range)
        case .string(let s):
            _ = advance()
            return Expr(.string(s), t.range)
        case .color(let c):
            _ = advance()
            return Expr(.color(c), t.range)
        case .keyword("true"), .keyword("false"):
            _ = advance()
            return Expr(.bool(t.kind == .keyword("true")), t.range)
        case .symbol(let s):
            _ = advance()
            return Expr(.symbol(s), t.range)
        case .axis(let a):
            _ = advance()
            return Expr(.axis(a), t.range)
        case .plane(let a):
            _ = advance()
            return Expr(.plane(a), t.range)
        case .ident(let n):
            _ = advance()
            if isOp("(") {
                let (args, end) = try callArgs()
                return Expr(.call(name: n, nameRange: t.range, args: args), t.range.to(end))
            }
            return Expr(.ident(n), t.range)
        case .op("("):
            _ = advance()
            var items = [try expr()]
            while isOp(",") {
                _ = advance()
                if isOp(")") { break }
                items.append(try expr())
            }
            let end = try expectOp(")", "« , » ou « ) »").range
            if items.count == 1 {
                return Expr(items[0].kind, t.range.to(end))
            }
            return Expr(.tuple(items), t.range.to(end))
        case .op("["):
            _ = advance()
            if isKeyword("for") {
                _ = advance()
                var gens: [Generator] = []
                repeat {
                    if !gens.isEmpty { _ = advance() }
                    let (n, r) = try ident("une variable de boucle")
                    guard isKeyword("in") else { throw unexpected("« in »") }
                    _ = advance()
                    gens.append(Generator(name: n, nameRange: r, source: try expr()))
                } while isOp(",")
                _ = try expectOp(":", "« : » suivi de l'expression produite")
                let body = try expr()
                let end = try expectOp("]").range
                return Expr(.comprehension(gens, body), t.range.to(end))
            }
            var items: [Expr] = []
            while !isOp("]") {
                items.append(try expr())
                if isOp(",") { _ = advance() } else { break }
            }
            let end = try expectOp("]", "« , » ou « ] »").range
            return Expr(.list(items), t.range.to(end))
        case .keyword("if"):
            return try ifExpr()
        case .op("{"):
            let (b, r) = try block()
            return Expr(.block(b), r)
        default:
            throw unexpected("une expression")
        }
    }

    mutating func ifExpr() throws -> Expr {
        let start = advance().range
        let cond = try expr()
        guard isOp("{") else { throw unexpected("« { »") }
        let (then, _) = try block()
        guard isKeyword("else") else {
            throw Diagnostic("E101", "« if » doit avoir une branche « else » (c'est une expression)", at: peek.range)
        }
        _ = advance()
        let other: Expr
        if isKeyword("if") {
            other = try ifExpr()
        } else {
            guard isOp("{") else { throw unexpected("« { » ou « if »") }
            let (b, r) = try block()
            other = Expr(.block(b), r)
        }
        return Expr(.ifElse(cond, then, other), start.to(other.range))
    }
}
