import Foundation
import BurinKernel

extension Interpreter {
    // MARK: Coercion

    /// Gives a number the expected dimension (§5.4): an untyped literal takes
    /// it, a typed value must already have it (E201).
    func coerceNumber(_ v: Value, _ dim: Dim, _ range: SourceRange) throws -> Quantity {
        guard case .number(let q) = v else {
            throw Diagnostic("E202", "\(dim) attendu, reçu \(v.typeName)", at: range)
        }
        if q.untyped { return try adopt(q, dim, range) }
        guard q.dim == dim else {
            var help: String?
            if q.dim == .scalar && dim == .length {
                help = "une valeur sans dimension ne devient pas une longueur : multipliez par une unité (i * 25mm)"
            } else if q.dim == .scalar && dim == .angle {
                help = "multipliez par une unité d'angle (i * 30deg)"
            }
            throw Diagnostic("E201", "dimensions incompatibles : \(dim) attendu, \(q.dim) reçu", at: range, help: help)
        }
        return q
    }

    /// Converts an untyped literal into a dimension.
    func adopt(_ q: Quantity, _ dim: Dim, _ range: SourceRange) throws -> Quantity {
        if dim == .scalar { return Quantity(q.value, .scalar) }
        if dim == .angle { return Quantity(q.value * .pi / 180, .angle) }
        if dim.angle == 0 && dim.mass == 0 && dim.length != 0 {
            guard let f = unitFactor else {
                throw Diagnostic("E204", "unité de longueur non déclarée", at: range,
                                 help: "ajoutez « units mm » en tête de fichier ou écrivez l'unité (\(formatNumber(q.value))mm)",
                                 fixes: [Fix(range: SourceRange(0, 0), replacement: "units mm\n", title: "ajouter « units mm » en tête")])
            }
            return Quantity(q.value * pow(f, Double(dim.length)), dim)
        }
        throw Diagnostic("E201", "précisez l'unité : \(dim) attendu, nombre sans unité reçu", at: range)
    }

    func coerce(_ v: Value, to t: TypeRef, _ range: SourceRange) throws -> Value {
        switch t {
        case .list(let inner):
            guard case .list(let items) = v else { throw Diagnostic("E202", "\(t) attendu, reçu \(v.typeName)", at: range) }
            return .list(try items.map { try coerce($0, to: inner, range) })
        case .named(let n):
            return try coerce(v, to: PType.named(n), range)
        }
    }

    func coerce(_ v: Value, to t: PType, _ range: SourceRange) throws -> Value {
        func mismatch(_ expected: String) -> Diagnostic {
            Diagnostic("E202", "\(expected) attendu, reçu \(v.typeName)", at: range)
        }
        switch t {
        case .any: return v
        case .number(let d): return .number(try coerceNumber(v, d, range))
        case .count:
            let q = try coerceNumber(v, .scalar, range)
            guard q.value == q.value.rounded(), q.value >= 0 else {
                throw Diagnostic("E202", "un nombre entier positif est attendu, reçu \(formatNumber(q.value))", at: range)
            }
            return .number(q)
        case .bool:
            guard case .bool = v else { throw mismatch("bool") }
            return v
        case .string:
            guard case .string = v else { throw mismatch("string") }
            return v
        case .color:
            guard case .color = v else { throw mismatch("color") }
            return v
        case .vec2, .vec3:
            let n = t == .vec2 ? 2 : 3
            guard case .tuple(let items) = v, items.count == n else {
                throw Diagnostic("E202", "\(n == 2 ? "vec2 (x, y)" : "vec3 (x, y, z)") attendu, reçu \(v.typeName)", at: range)
            }
            return .tuple(try items.map { .number(try coerceNumber($0, .length, range)) })
        case .direction:
            switch v {
            case .direction: return v
            case .axis(let a):
                var d = Vec3.zero
                d[a] = 1
                return .direction(d, "+" + ["X", "Y", "Z"][a])
            default: throw mismatch("direction (+X, -Z, dir(…))")
            }
        case .axis:
            switch v {
            case .axis: return v
            case .direction(let d, let l):
                if let (k, _) = Features.principalAxis(d) { return .axis(k) }
                throw Diagnostic("E202", "axe X, Y ou Z attendu, reçu \(l)", at: range)
            default: throw mismatch("axe (X, Y ou Z)")
            }
        case .plane:
            guard case .plane = v else { throw mismatch("plan (XY, YZ ou XZ)") }
            return v
        case .solid:
            return .solid(try asSolid(v, range, what: "un solide"))
        case .selection(let kind):
            guard case .selection(let s) = v else { throw mismatch("sélection") }
            if let kind, s.kind != kind {
                throw Diagnostic("E202", "sélection \(kind == .faces ? "de faces" : "d'arêtes") attendue, reçu \(s)", at: range,
                                 help: kind == .edges ? "utilisez edges(…), par exemple edges(of: \(s))" : nil)
            }
            return v
        case .material:
            guard case .material = v else { throw mismatch("material") }
            return v
        case .bbox:
            guard case .bbox = v else { throw mismatch("bbox") }
            return v
        case .list(let inner):
            guard case .list(let items) = v else { throw mismatch("list") }
            return .list(try items.map { try coerce($0, to: inner, range) })
        case .symbols(let allowed):
            guard case .symbol(let s) = v, allowed.contains(s) else {
                throw Diagnostic("E202", "\(allowed.sorted().joined(separator: " | ")) attendu, reçu \(v.typeName)", at: range)
            }
            return v
        case .oneOf(let options):
            var first: Diagnostic?
            for o in options {
                do { return try coerce(v, to: o, range) } catch let d as Diagnostic {
                    if first == nil || (d.code == "E201" || d.code == "E204") { first = first ?? d }
                }
            }
            if let first, first.code == "E204" { throw first }
            throw Diagnostic("E202", "\(options.map(\.description).joined(separator: " | ")) attendu, reçu \(v.typeName)", at: range)
        case .unsupported(let what):
            throw Diagnostic("E202", "\(what) n'est pas encore pris en charge", at: range)
        }
    }

    func asSolid(_ v: Value, _ range: SourceRange, what: String) throws -> Solid {
        switch v {
        case .solid(let s): return s
        case .assembly(let a):
            return try Solid.union(a.allParts.compactMap(\.solid), context: context)
        default:
            throw Diagnostic("E202", "solide attendu pour \(what), reçu \(v.typeName)", at: range)
        }
    }

    // MARK: Operators

    func unary(_ op: String, _ v: Value, _ e: Expr) throws -> Value {
        switch (op, v) {
        case ("-", .number(var q)): q.value = -q.value; return .number(q)
        case ("+", .number): return v
        case ("-", .axis(let a)):
            var d = Vec3.zero; d[a] = -1
            return .direction(d, "-" + ["X", "Y", "Z"][a])
        case ("+", .axis(let a)):
            var d = Vec3.zero; d[a] = 1
            return .direction(d, "+" + ["X", "Y", "Z"][a])
        case ("-", .direction(let d, let l)):
            return .direction(-d, l.hasPrefix("-") ? "+" + l.dropFirst() : (l.hasPrefix("+") ? "-" + l.dropFirst() : "-\(l)"))
        case ("+", .direction): return v
        case ("-", .tuple(let items)):
            return .tuple(try items.map { try unary("-", $0, e) })
        case ("not", .bool(let b)): return .bool(!b)
        default:
            throw Diagnostic("E202", "opérateur unaire « \(op) » inapplicable à \(v.typeName)", at: e.range)
        }
    }

    func binary(_ op: String, _ a: Value, _ b: Value, _ e: Expr, _ le: Expr, _ re: Expr) throws -> Value {
        switch (a, b) {
        case (.number(let x), .number(let y)):
            return try numeric(op, x, y, e, le, re)
        case (.solid(let x), .solid(let y)):
            return try solidOp(op, x, y, e)
        case (.assembly, .solid), (.solid, .assembly), (.assembly, .assembly):
            return try solidOp(op, try asSolid(a, le.range, what: op), try asSolid(b, re.range, what: op), e)
        case (.selection(let x), .selection(let y)):
            guard x.kind == y.kind else {
                throw Diagnostic("E202", "on ne combine pas une sélection de faces et une sélection d'arêtes", at: e.range)
            }
            switch op {
            case "|", "+": return .selection(.union(x, y))
            case "&": return .selection(.intersection(x, y))
            case "-": return .selection(.difference(x, y))
            default: break
            }
        case (.tuple(let x), .tuple(let y)) where op == "+" || op == "-":
            guard x.count == y.count else { throw Diagnostic("E202", "vecteurs de tailles différentes", at: e.range) }
            return .tuple(try zip(x, y).map { try binary(op, $0, $1, e, le, re) })
        case (.tuple(let x), .number) where op == "*" || op == "/":
            return .tuple(try x.map { try binary(op, $0, b, e, le, re) })
        case (.number, .tuple(let y)) where op == "*":
            return .tuple(try y.map { try binary(op, a, $0, e, le, re) })
        case (.string(let x), .string(let y)):
            switch op {
            case "+": return .string(x + y)
            case "==": return .bool(x == y)
            case "!=": return .bool(x != y)
            default: break
            }
        case (.bool(let x), .bool(let y)):
            if op == "==" { return .bool(x == y) }
            if op == "!=" { return .bool(x != y) }
        case (.symbol(let x), .symbol(let y)):
            if op == "==" { return .bool(x == y) }
            if op == "!=" { return .bool(x != y) }
        case (.list(let x), .list(let y)) where op == "+":
            return .list(x + y)
        default:
            break
        }
        throw Diagnostic("E202", "opérateur « \(op) » inapplicable à \(a.typeName) et \(b.typeName)", at: e.range)
    }

    func numeric(_ op: String, _ x: Quantity, _ y: Quantity, _ e: Expr, _ le: Expr, _ re: Expr) throws -> Value {
        var x = x, y = y
        // Additive operators and comparisons need equal dimensions; an untyped
        // operand adopts the dimension of the other one.
        if ["+", "-", "%", "<", "<=", ">", ">=", "==", "!=", "..<", "..."].contains(op) {
            if x.untyped && !y.untyped { x = try adopt(x, y.dim, le.range) }
            if y.untyped && !x.untyped { y = try adopt(y, x.dim, re.range) }
            if x.dim != y.dim {
                throw Diagnostic("E201", "dimensions incompatibles : \(x.dim) \(op) \(y.dim)", at: e.range,
                                 help: x.dim == .scalar || y.dim == .scalar ? "une valeur sans dimension se multiplie par une unité (i * 25mm)" : nil)
            }
        }
        let untyped = x.untyped && y.untyped
        let tol = 1e-9 * max(1, abs(x.value), abs(y.value))
        switch op {
        case "+": return .number(Quantity(x.value + y.value, x.dim, untyped: untyped))
        case "-": return .number(Quantity(x.value - y.value, x.dim, untyped: untyped))
        case "*": return .number(Quantity(x.value * y.value, x.dim + y.dim, untyped: untyped))
        case "/":
            guard y.value != 0 else { throw Diagnostic("E301", "division par zéro", at: re.range) }
            return .number(Quantity(x.value / y.value, x.dim - y.dim, untyped: untyped))
        case "%":
            guard y.value != 0 else { throw Diagnostic("E301", "modulo par zéro", at: re.range) }
            let r = x.value - y.value * (x.value / y.value).rounded(.down)
            return .number(Quantity(r, x.dim, untyped: untyped))
        case "<": return .bool(x.value < y.value - tol)
        case "<=": return .bool(x.value <= y.value + tol)
        case ">": return .bool(x.value > y.value + tol)
        case ">=": return .bool(x.value >= y.value - tol)
        case "==": return .bool(abs(x.value - y.value) <= tol)
        case "!=": return .bool(abs(x.value - y.value) > tol)
        case "..<", "...":
            return .range(x, y, closed: op == "...")
        case "&":
            throw Diagnostic("E202", "« & » s'applique aux solides et aux sélections, pas aux nombres", at: e.range)
        default:
            throw Diagnostic("E202", "opérateur « \(op) » inapplicable à des nombres", at: e.range)
        }
    }

    func solidOp(_ op: String, _ a: Solid, _ b: Solid, _ e: Expr) throws -> Value {
        do {
            switch op {
            case "+":
                let r = try Solid.boolean(a, b, .union, context: context)
                if !a.isEmpty && !b.isEmpty && r.componentCount == a.componentCount + b.componentCount {
                    report(Diagnostic("W702", "union de solides disjoints", at: e.range,
                                      notes: ["les deux opérandes ne se touchent pas : le résultat compte \(r.componentCount) morceaux"],
                                      help: "rapprochez les pièces (on(), align()) ou déclarez-les comme pièces séparées"))
                }
                return .solid(r)
            case "-":
                let r = try Solid.boolean(a, b, .difference, context: context)
                if let w = try Features.noEffectWarning(before: a, after: r, tool: b, what: "cette soustraction") {
                    report(Diagnostic(w.code, w.message, at: e.range, notes: w.notes))
                }
                return .solid(r)
            case "&":
                let r = try Solid.boolean(a, b, .intersection, context: context)
                if abs(r.volume - a.volume) <= max(1e-9, 1e-9 * a.volume) {
                    report(Diagnostic("W701", "cette intersection n'enlève aucune matière", at: e.range,
                                      notes: ["le second opérande contient entièrement le premier"]))
                }
                return .solid(r)
            default:
                throw Diagnostic("E202", "opérateur « \(op) » inapplicable à des solides (+ union, - différence, & intersection)", at: e.range)
            }
        } catch let k as KernelError {
            throw Diagnostic(k.code.rawValue, k.message, at: e.range, notes: k.notes)
        }
    }

    // MARK: Display

    /// Human-readable value, lengths in the document unit.
    public func display(_ v: Value) -> String {
        switch v {
        case .number(let q):
            if q.untyped { return formatNumber(q.value) }
            return formatQuantity(q, lengthUnit: unitName)
        case .bool(let b): return b ? "true" : "false"
        case .string(let s): return "\"\(s)\""
        case .color(let c):
            let comps = [c.x, c.y, c.z] + (c.w < 1 ? [c.w] : [])
            return "#" + comps.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        case .tuple(let t): return "(" + t.map(display).joined(separator: ", ") + ")"
        case .direction(_, let l): return l
        case .axis(let a): return ["X", "Y", "Z"][a]
        case .plane(let p): return ["YZ", "XZ", "XY"][p]
        case .symbol(let s): return s
        case .list(let l): return "[" + l.map(display).joined(separator: ", ") + "]"
        case .range(let a, let b, let c):
            return display(.number(a)) + (c ? "..." : "..<") + display(.number(b))
        case .solid(let s): return "solid(\(s.triangleCount) triangles)"
        case .selection(let s): return s.description
        case .material(let m): return "material \(m.name)"
        case .bbox(let b):
            return "bbox(min: \(display(vec(b.min))), max: \(display(vec(b.max))))"
        case .assembly(let a): return "assembly \(a.name)"
        case .module(let m): return "module \(m.name)"
        case .function(let f): return "fn \(f)"
        }
    }

    func vec(_ v: Vec3) -> Value { .tuple([.number(.length(v.x)), .number(.length(v.y)), .number(.length(v.z))]) }
}

/// Formats a quantity in display units (lengths in the document unit).
public func formatQuantity(_ q: Quantity, lengthUnit: String?) -> String {
    let lu = lengthUnit ?? "mm"
    let f = Lexicon.lengthUnits[lu] ?? 1
    switch q.dim {
    case .scalar: return formatNumber(q.value)
    case .length: return formatNumber(q.value / f) + lu
    case .area: return formatNumber(q.value / (f * f)) + (["mm", "cm", "m"].contains(lu) ? lu + "2" : "mm2")
    case .volume:
        if ["mm", "cm", "m"].contains(lu) { return formatNumber(q.value / (f * f * f)) + lu + "3" }
        return formatNumber(q.value) + "mm3"
    case .angle: return formatNumber(q.value * 180 / .pi) + "deg"
    case .density: return formatNumber(q.value * 1e3) + "g/cm3"
    default: return formatNumber(q.value) + " (\(q.dim))"
    }
}
