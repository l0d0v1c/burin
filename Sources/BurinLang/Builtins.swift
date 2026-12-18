import Foundation
import BurinKernel

/// Expected type of a builtin argument.
public indirect enum PType: Equatable, CustomStringConvertible, Sendable {
    case any
    case number(Dim)
    case count
    case bool, string, color, vec2, vec3, direction, axis, plane, solid, material, bbox
    case selection(Selection.Kind?)
    case list(PType)
    case symbols(Set<String>)
    case oneOf([PType])
    case unsupported(String)

    static func named(_ n: String) -> PType {
        if let d = Dim.named(n) { return .number(d) }
        switch n {
        case "bool": return .bool
        case "string": return .string
        case "color": return .color
        case "vec2": return .vec2
        case "vec3": return .vec3
        case "direction": return .direction
        case "solid": return .solid
        case "selection": return .selection(nil)
        case "material": return .material
        case "bbox": return .bbox
        default: return .unsupported("le type \(n)")
        }
    }

    public var description: String {
        switch self {
        case .any: return "valeur"
        case .number(let d): return d.description
        case .count: return "entier"
        case .bool: return "bool"
        case .string: return "string"
        case .color: return "color"
        case .vec2: return "vec2"
        case .vec3: return "vec3"
        case .direction: return "direction"
        case .axis: return "axe"
        case .plane: return "plan"
        case .solid: return "solid"
        case .material: return "material"
        case .bbox: return "bbox"
        case .selection(let k): return k == .faces ? "faces(…)" : (k == .edges ? "edges(…)" : "selection")
        case .list(let t): return "list<\(t)>"
        case .symbols(let s): return s.sorted().joined(separator: "|")
        case .oneOf(let o): return o.map(\.description).joined(separator: " | ")
        case .unsupported(let w): return w
        }
    }
}

public struct ParamSpec: Sendable {
    public var name: String
    public var type: PType
    public var positional: Bool
    public var required: Bool
    public var defaultValue: Value?
}

public struct Builtin: Sendable {
    public var name: String
    public var params: [ParamSpec]
    var impl: @Sendable (Interpreter, Args) throws -> Value

    public var signature: String {
        "\(name)(" + params.map { p in
            (p.positional ? p.name : p.name + ":") + (p.required ? "" : "?")
        }.joined(separator: ", ") + ")"
    }
}

struct Args {
    var values: [String: Value] = [:]
    var ranges: [String: SourceRange] = [:]
    let call: SourceRange

    init(call: SourceRange) { self.call = call }

    func has(_ n: String) -> Bool { values[n] != nil }
    func range(_ n: String) -> SourceRange { ranges[n] ?? call }

    func num(_ n: String) -> Double? {
        if case .number(let q)? = values[n] { return q.value }
        return nil
    }
    func int(_ n: String) -> Int? { num(n).map { Int($0) } }
    func solid(_ n: String) -> Solid {
        if case .solid(let s)? = values[n] { return s }
        return .empty
    }
    func vec3(_ n: String) -> Vec3? {
        guard case .tuple(let t)? = values[n] else { return nil }
        return Vec3(t.map { v -> Double in if case .number(let q) = v { return q.value }; return 0 })
    }
    func vec2(_ n: String) -> Vec2? {
        guard case .tuple(let t)? = values[n], t.count == 2 else { return nil }
        return Vec2(t.map { v -> Double in if case .number(let q) = v { return q.value }; return 0 })
    }
    func selection(_ n: String) -> Selection? {
        if case .selection(let s)? = values[n] { return s }
        return nil
    }
    func symbol(_ n: String) -> String? {
        if case .symbol(let s)? = values[n] { return s }
        return nil
    }
    func string(_ n: String) -> String? {
        if case .string(let s)? = values[n] { return s }
        return nil
    }
    func axis(_ n: String) -> Int? {
        if case .axis(let a)? = values[n] { return a }
        return nil
    }
    func plane(_ n: String) -> Int? {
        if case .plane(let a)? = values[n] { return a }
        return nil
    }
    func direction(_ n: String) -> (Vec3, String)? {
        if case .direction(let d, let l)? = values[n] { return (d, l) }
        return nil
    }
}

private func P(_ name: String, _ type: PType, positional: Bool = false, required: Bool = false, _ def: Value? = nil) -> ParamSpec {
    ParamSpec(name: name, type: type, positional: positional, required: required && def == nil, defaultValue: def)
}

private let L = PType.number(.length)
private let A = PType.number(.angle)
private let S = PType.number(.scalar)
private let originParam = P("origin", .symbols(["base", "center", "corner"]), .symbol("base"))
private let solidParam = P("s", .solid, positional: true, required: true)

private func origin(_ a: Args) -> Origin { Origin(rawValue: a.symbol("origin") ?? "base") ?? .base }

private func q(_ v: Double, _ d: Dim) -> Value { .number(Quantity(v, d)) }

/// Diameter or radius (exactly one).
private func radius(_ a: Args, _ name: String) throws -> Double {
    switch (a.num("d"), a.num("r")) {
    case (let d?, nil): return d / 2
    case (nil, let r?): return r
    case (.some, .some): throw Diagnostic("E203", "\(name) : indiquez d: ou r:, pas les deux", at: a.call)
    default: throw Diagnostic("E203", "\(name) : argument manquant d: (diamètre) ou r: (rayon)", at: a.call)
    }
}

private func notYet(_ name: String, _ lot: String) -> Builtin {
    let names = ["size", "depth", "font", "align", "angle", "twist", "scale", "along", "ruled", "of", "at", "rotate", "t", "open", "plane"]
    let params = (0..<6).map { P("arg\($0)", .any, positional: true) } + names.map { P($0, .any) }
    return Builtin(name: name, params: params) { _, a in
        throw Diagnostic("E202", "\(name)() n'est pas encore disponible dans cette version (prévu au \(lot))", at: a.call)
    }
}

enum Builtins {
    static let table: [String: Builtin] = {
        var t: [String: Builtin] = [:]
        for b in all { t[b.name] = b }
        return t
    }()

    static let all: [Builtin] = primitives + booleans + transforms + features + selections + measures + math

    // MARK: Primitives

    static let primitives: [Builtin] = [
        Builtin(name: "box", params: [P("x", L, positional: true, required: true), P("y", L, positional: true, required: true),
                                      P("z", L, positional: true, required: true), originParam]) { i, a in
            .solid(try Primitives.box(Vec3(a.num("x")!, a.num("y")!, a.num("z")!), origin: origin(a), context: i.context))
        },
        Builtin(name: "cylinder", params: [P("d", L), P("r", L), P("h", L, required: true), P("sides", .count), originParam]) { i, a in
            .solid(try Primitives.cylinder(r: try radius(a, "cylinder"), h: a.num("h")!, sides: a.int("sides"), origin: origin(a), context: i.context))
        },
        Builtin(name: "cone", params: [P("d1", L, required: true), P("d2", L, required: true), P("h", L, required: true), originParam]) { i, a in
            .solid(try Primitives.cone(r1: a.num("d1")! / 2, r2: a.num("d2")! / 2, h: a.num("h")!, origin: origin(a), context: i.context))
        },
        Builtin(name: "sphere", params: [P("d", L), P("r", L), originParam]) { i, a in
            .solid(try Primitives.sphere(r: try radius(a, "sphere"), origin: origin(a), context: i.context))
        },
        Builtin(name: "torus", params: [P("D", L, required: true), P("d", L, required: true), originParam]) { i, a in
            .solid(try Primitives.torus(majorR: a.num("D")! / 2, minorR: a.num("d")! / 2, origin: origin(a), context: i.context))
        },
        Builtin(name: "tube", params: [P("od", L, required: true), P("id", L, required: true), P("h", L, required: true), originParam]) { i, a in
            .solid(try Primitives.tube(outerR: a.num("od")! / 2, innerR: a.num("id")! / 2, h: a.num("h")!, origin: origin(a), context: i.context))
        },
        Builtin(name: "prism", params: [P("sides", .count, required: true), P("d", L, required: true), P("h", L, required: true), originParam]) { i, a in
            .solid(try Primitives.prism(sides: a.int("sides")!, r: a.num("d")! / 2, h: a.num("h")!, origin: origin(a), context: i.context))
        },
        Builtin(name: "wedge", params: [P("x", L, positional: true, required: true), P("y", L, positional: true, required: true),
                                        P("z", L, positional: true, required: true), originParam]) { i, a in
            .solid(try Primitives.wedge(Vec3(a.num("x")!, a.num("y")!, a.num("z")!), origin: origin(a), context: i.context))
        },
        notYet("text", "lot 2"),
        notYet("import", "lot 3"),
        notYet("extrude", "lot 2"),
        notYet("revolve", "lot 2"),
        notYet("loft", "lot 2"),
        notYet("sweep", "lot 2"),
        notYet("shell", "lot 2"),
        notYet("section", "lot 2"),
        notYet("instance", "lot 2"),
    ]

    // MARK: Booleans

    static let booleans: [Builtin] = [
        Builtin(name: "union", params: [P("list", .list(.solid), positional: true, required: true)]) { i, a in
            guard case .list(let l)? = a.values["list"] else { return .solid(.empty) }
            return .solid(try Solid.union(l.compactMap { if case .solid(let s) = $0 { return s }; return nil }, context: i.context))
        },
        Builtin(name: "difference", params: [solidParam, P("list", .list(.solid), positional: true, required: true)]) { i, a in
            guard case .list(let l)? = a.values["list"] else { return .solid(a.solid("s")) }
            let tools = l.compactMap { v -> Solid? in if case .solid(let s) = v { return s }; return nil }
            let tool = try Solid.union(tools, context: i.context)
            let r = try Solid.boolean(a.solid("s"), tool, .difference, context: i.context)
            if !tools.isEmpty, let w = try Features.noEffectWarning(before: a.solid("s"), after: r, tool: tool, what: "cette différence") {
                i.report(Diagnostic(w.code, w.message, at: a.call, notes: w.notes))
            }
            return .solid(r)
        },
        Builtin(name: "intersection", params: [P("list", .list(.solid), positional: true, required: true)]) { i, a in
            guard case .list(let l)? = a.values["list"], case .solid(var r)? = l.first else {
                throw Diagnostic("E203", "intersection attend une liste non vide de solides", at: a.call)
            }
            for v in l.dropFirst() {
                if case .solid(let s) = v { r = try Solid.boolean(r, s, .intersection, context: i.context) }
            }
            return .solid(r)
        },
    ]

    // MARK: Transformations

    static func pivot(_ a: Args, _ s: Solid) -> Vec3 {
        if a.symbol("about") == "center" { return s.bbox.center }
        return a.vec3("about") ?? .zero
    }

    static func rotation(_ a: Args) -> Affine {
        var r = Affine.identity
        for (k, n) in ["x", "y", "z"].enumerated() {
            if let ang = a.num(n), ang != 0 { r = Affine.rotation(axis: k, angle: ang).compose(r) }
        }
        return r
    }

    static func around(_ r: Affine, _ p: Vec3) -> Affine {
        Affine.translation(p).compose(r).compose(.translation(-p))
    }

    static let transforms: [Builtin] = [
        Builtin(name: "move", params: [solidParam, P("v", .vec3, positional: true), P("x", L), P("y", L), P("z", L)]) { _, a in
            if a.has("v") && (a.has("x") || a.has("y") || a.has("z")) {
                throw Diagnostic("E203", "move : donnez un vecteur (x, y, z) ou des arguments x:, y:, z:, pas les deux", at: a.call)
            }
            let v = a.vec3("v") ?? Vec3(a.num("x") ?? 0, a.num("y") ?? 0, a.num("z") ?? 0)
            return .solid(try a.solid("s").translated(v))
        },
        Builtin(name: "rotate", params: [solidParam, P("x", A), P("y", A), P("z", A),
                                         P("about", .oneOf([.symbols(["origin", "center"]), .vec3]), .symbol("origin"))]) { _, a in
            let s = a.solid("s")
            return .solid(try s.transformed(around(rotation(a), pivot(a, s))))
        },
        Builtin(name: "scale", params: [solidParam, P("f", S, positional: true), P("x", S), P("y", S), P("z", S)]) { _, a in
            let f = a.num("f")
            let v = f.map { Vec3(repeating: $0) } ?? Vec3(a.num("x") ?? 1, a.num("y") ?? 1, a.num("z") ?? 1)
            guard v.x != 0, v.y != 0, v.z != 0 else { throw Diagnostic("E301", "facteur d'échelle nul", at: a.call) }
            return .solid(try a.solid("s").transformed(.scale(v)))
        },
        Builtin(name: "mirror", params: [solidParam, P("plane", .plane, positional: true, required: true)]) { _, a in
            .solid(try a.solid("s").transformed(.mirror(normalAxis: a.plane("plane")!)))
        },
        Builtin(name: "symmetric", params: [solidParam, P("plane", .plane, positional: true, required: true)]) { i, a in
            let s = a.solid("s")
            return .solid(try Solid.union([s, try s.transformed(.mirror(normalAxis: a.plane("plane")!))], context: i.context))
        },
        Builtin(name: "on", params: [solidParam, P("ref", .solid, positional: true, required: true), P("center", .bool, .bool(true)),
                                     P("gap", L, q(0, .length))]) { _, a in
            let s = a.solid("s"), ref = a.solid("ref")
            let b = s.bbox, r = ref.bbox
            var t = Vec3(0, 0, r.max.z + (a.num("gap") ?? 0) - b.min.z)
            if case .bool(true)? = a.values["center"] {
                t.x = r.center.x - b.center.x
                t.y = r.center.y - b.center.y
            }
            return .solid(try s.translated(t))
        },
        Builtin(name: "align", params: [solidParam, P("x", .symbols(["min", "center", "max"])), P("y", .symbols(["min", "center", "max"])),
                                        P("z", .symbols(["min", "center", "max"])),
                                        P("to", .oneOf([.solid, .vec3, L]), required: true)]) { _, a in
            let s = a.solid("s")
            let b = s.bbox
            var t = Vec3.zero
            var any = false
            for (k, n) in ["x", "y", "z"].enumerated() {
                guard let mode = a.symbol(n) else { continue }
                any = true
                func bound(_ bb: BBox) -> Double { mode == "min" ? bb.min[k] : (mode == "max" ? bb.max[k] : bb.center[k]) }
                let target: Double
                switch a.values["to"] {
                case .solid(let r)?: target = bound(r.bbox)
                case .tuple?: target = a.vec3("to")![k]
                case .number(let q)?: target = q.value
                default: target = 0
                }
                t[k] = target - bound(b)
            }
            if !any { throw Diagnostic("E203", "align : indiquez au moins un axe (x:, y: ou z:)", at: a.call) }
            return .solid(try s.translated(t))
        },
        Builtin(name: "repeat", params: [solidParam, P("n", .count, positional: true, required: true), P("step", .vec3), P("around", .axis),
                                         P("angle", A, q(2 * .pi, .angle)),
                                         P("about", .oneOf([.symbols(["origin", "center"]), .vec3]), .symbol("origin"))]) { i, a in
            let s = a.solid("s"), n = a.int("n")!
            guard n >= 1 else { throw Diagnostic("E301", "repeat demande au moins 1 exemplaire", at: a.range("n")) }
            var copies: [Solid] = []
            if let step = a.vec3("step") {
                if a.has("around") { throw Diagnostic("E203", "repeat : step: et around: s'excluent", at: a.call) }
                for k in 0..<n { copies.append(try s.translated(step * Double(k))) }
            } else if let axis = a.axis("around") {
                let total = a.num("angle")!
                let full = abs(abs(total) - 2 * .pi) < 1e-12
                let inc = full ? total / Double(n) : (n > 1 ? total / Double(n - 1) : 0)
                let p = pivot(a, s)
                for k in 0..<n { copies.append(try s.transformed(around(.rotation(axis: axis, angle: inc * Double(k)), p))) }
            } else {
                throw Diagnostic("E203", "repeat : indiquez step: (motif linéaire) ou around: (motif circulaire)", at: a.call)
            }
            return .solid(try Solid.union(copies, context: i.context))
        },
        Builtin(name: "grid", params: [solidParam, P("nx", .count, positional: true, required: true), P("ny", .count, positional: true, required: true),
                                       P("step", .vec2, required: true)]) { i, a in
            let s = a.solid("s"), st = a.vec2("step")!
            let nx = a.int("nx")!, ny = a.int("ny")!
            guard nx >= 1, ny >= 1 else { throw Diagnostic("E301", "grid demande au moins 1 × 1 exemplaire", at: a.call) }
            var copies: [Solid] = []
            for x in 0..<nx { for y in 0..<ny { copies.append(try s.translated(Vec3(st.x * Double(x), st.y * Double(y), 0))) } }
            return .solid(try Solid.union(copies, context: i.context))
        },
        Builtin(name: "split", params: [solidParam, P("plane", .plane, positional: true, required: true), P("at", L, q(0, .length))]) { _, a in
            var n = Vec3.zero
            n[a.plane("plane")!] = 1
            let (below, above) = try a.solid("s").split(normal: n, offset: a.num("at")!)
            return .list([.solid(below), .solid(above)])
        },
        Builtin(name: "paint", params: [solidParam, P("look", .oneOf([.material, .color]), positional: true, required: true)]) { i, a in
            let look: Appearance
            switch a.values["look"] {
            case .material(let m)?: look = m
            case .color(let c)?: look = Appearance(name: i.display(.color(c)), color: c, metal: 0, rough: 0.5)
            default: look = .default
            }
            return .solid(a.solid("s").mapFaceInfo { f in var g = f; g.appearance = look; return g })
        },
    ]

    // MARK: Features

    static let features: [Builtin] = [
        Builtin(name: "round", params: [solidParam, P("sel", .selection(.edges), positional: true, required: true), P("r", L, required: true)]) { i, a in
            .solid(try Features.treatEdges(a.solid("s"), a.selection("sel")!, .round(a.num("r")!), context: i.context).solid)
        },
        Builtin(name: "chamfer", params: [solidParam, P("sel", .selection(.edges), positional: true, required: true), P("d", L, required: true)]) { i, a in
            .solid(try Features.treatEdges(a.solid("s"), a.selection("sel")!, .chamfer(a.num("d")!), context: i.context).solid)
        },
        Builtin(name: "hole", params: [solidParam, P("d", L, required: true), P("depth", .oneOf([.symbols(["through"]), L]), .symbol("through")),
                                       P("from", .direction, .direction(Vec3(0, 0, 1), "+Z")),
                                       P("at", .list(.vec2), .list([.tuple([q(0, .length), q(0, .length)])])),
                                       P("name", .string, .string("hole"))]) { i, a in
            guard case .list(let pts)? = a.values["at"] else { return .solid(a.solid("s")) }
            let points = pts.map { v -> Vec2 in
                guard case .tuple(let t) = v, case .number(let x) = t[0], case .number(let y) = t[1] else { return .zero }
                return Vec2(x.value, y.value)
            }
            let r = try Features.hole(a.solid("s"), d: a.num("d")!, depth: a.num("depth"), from: a.direction("from")!.0,
                                      at: points, name: a.string("name")!, context: i.context)
            for w in r.warnings { i.report(Diagnostic(w.code, w.message, at: a.call, notes: w.notes, help: "vérifiez from: et les positions at:")) }
            return .solid(r.solid)
        },
        Builtin(name: "push", params: [solidParam, P("sel", .selection(.faces), positional: true, required: true), P("by", L, required: true)]) { i, a in
            .solid(try Features.push(a.solid("s"), a.selection("sel")!, by: a.num("by")!, context: i.context).solid)
        },
        Builtin(name: "tag", params: [solidParam, P("sel", .selection(.faces), positional: true, required: true),
                                      P("name", .string, positional: true, required: true)]) { i, a in
            .solid(try Features.tag(a.solid("s"), a.selection("sel")!, a.string("name")!, context: i.context))
        },
    ]

    // MARK: Selections

    static let selections: [Builtin] = [
        Builtin(name: "faces", params: [P("what", .oneOf([.direction, .string, .symbols(["all"])]), positional: true, required: true),
                                        P("tol", A, q(5 * .pi / 180, .angle))]) { _, a in
            switch a.values["what"] {
            case .direction(let d, let l)?: return .selection(.facesDirection(d, tolerance: a.num("tol")!, label: l))
            case .string(let t)?: return .selection(.facesTag(t))
            default: return .selection(.facesAll)
            }
        },
        Builtin(name: "edges", params: [P("what", .oneOf([.symbols(["convex", "concave", "all"]), .selection(nil)]), positional: true),
                                        P("along", .oneOf([.axis, .direction])), P("of", .selection(.faces)),
                                        P("between", .selection(.faces)), P("sharp", A)]) { _, a in
            let given = ["along", "of", "between", "sharp"].filter { a.has($0) }
            if given.count > 1 { throw Diagnostic("E203", "edges : un seul critère à la fois (\(given.joined(separator: ", ")))", at: a.call) }
            if let between = a.selection("between") {
                guard let other = a.selection("what"), other.kind == .faces else {
                    throw Diagnostic("E203", "edges(between: a, b) attend deux sélections de faces", at: a.call)
                }
                return .selection(.edgesBetween(between, other))
            }
            if a.has("what") && !given.isEmpty { throw Diagnostic("E203", "edges : critère en trop", at: a.call) }
            if case .axis(let k)? = a.values["along"] {
                var d = Vec3.zero; d[k] = 1
                return .selection(.edgesAlong(d, label: ["X", "Y", "Z"][k]))
            }
            if let (d, l) = a.direction("along") { return .selection(.edgesAlong(d, label: l)) }
            if let f = a.selection("of") { return .selection(.edgesOf(f)) }
            if let s = a.num("sharp") { return .selection(.edgesSharp(s)) }
            switch a.symbol("what") {
            case "convex": return .selection(.edgesConvex)
            case "concave": return .selection(.edgesConcave)
            case "all": return .selection(.edgesAll)
            default: throw Diagnostic("E203", "edges : critère manquant (along:, of:, between:, sharp:, convex, concave ou all)", at: a.call)
            }
        },
        Builtin(name: "largest", params: [P("sel", .selection(nil), positional: true, required: true), P("n", .count, q(1, .scalar))]) { _, a in
            .selection(.largest(a.selection("sel")!, a.int("n")!))
        },
        Builtin(name: "smallest", params: [P("sel", .selection(nil), positional: true, required: true), P("n", .count, q(1, .scalar))]) { _, a in
            .selection(.smallest(a.selection("sel")!, a.int("n")!))
        },
        Builtin(name: "extreme", params: [P("sel", .selection(nil), positional: true, required: true), P("dir", .direction, positional: true, required: true)]) { _, a in
            let (d, l) = a.direction("dir")!
            return .selection(.extreme(a.selection("sel")!, d, label: l))
        },
        Builtin(name: "nearest", params: [P("sel", .selection(nil), positional: true, required: true), P("p", .vec3, positional: true, required: true)]) { _, a in
            .selection(.nearest(a.selection("sel")!, a.vec3("p")!))
        },
    ]

    // MARK: Measures

    static let measures: [Builtin] = [
        Builtin(name: "volume", params: [solidParam]) { _, a in q(a.solid("s").volume, .volume) },
        Builtin(name: "area", params: [solidParam]) { _, a in q(a.solid("s").area, .area) },
        Builtin(name: "mass", params: [solidParam, P("density", .number(.density), required: true)]) { _, a in
            q(a.solid("s").volume * a.num("density")!, .scalar)
        },
        Builtin(name: "bbox", params: [solidParam]) { _, a in .bbox(a.solid("s").bbox) },
        Builtin(name: "clearance", params: [P("a", .solid, positional: true, required: true), P("b", .solid, positional: true, required: true)]) { _, a in
            q(try a.solid("a").clearance(to: a.solid("b")), .length)
        },
        Builtin(name: "count", params: [P("sel", .selection(nil), positional: true, required: true), P("in", .solid, required: true)]) { _, a in
            q(Double(try a.selection("sel")!.evaluate(on: a.solid("in")).count), .scalar)
        },
        Builtin(name: "genus", params: [solidParam]) { _, a in q(Double(a.solid("s").genus), .scalar) },
        Builtin(name: "len", params: [P("list", .any, positional: true, required: true)]) { _, a in
            switch a.values["list"] {
            case .list(let l)?, .tuple(let l)?: return q(Double(l.count), .scalar)
            default: throw Diagnostic("E202", "len attend une liste", at: a.call)
            }
        },
    ]

    // MARK: Math

    static func unaryMath(_ name: String, _ input: Dim, _ output: Dim, _ f: @escaping @Sendable (Double) -> Double) -> Builtin {
        Builtin(name: name, params: [P("x", .number(input), positional: true, required: true)]) { _, a in
            let r = f(a.num("x")!)
            guard r.isFinite else { throw Diagnostic("E301", "\(name) : valeur hors du domaine de définition", at: a.call) }
            return q(r, output)
        }
    }

    static let math: [Builtin] = [
        unaryMath("sin", .angle, .scalar) { sin($0) },
        unaryMath("cos", .angle, .scalar) { cos($0) },
        unaryMath("tan", .angle, .scalar) { tan($0) },
        unaryMath("asin", .scalar, .angle) { asin($0) },
        unaryMath("acos", .scalar, .angle) { acos($0) },
        unaryMath("atan", .scalar, .angle) { atan($0) },
        unaryMath("floor", .scalar, .scalar) { $0.rounded(.down) },
        unaryMath("ceil", .scalar, .scalar) { $0.rounded(.up) },
        Builtin(name: "atan2", params: [P("y", .any, positional: true, required: true), P("x", .any, positional: true, required: true)]) { i, a in
            guard case .number(var y)? = a.values["y"], case .number(var x)? = a.values["x"] else {
                throw Diagnostic("E202", "atan2 attend deux nombres", at: a.call)
            }
            if y.untyped && !x.untyped { y = try i.adopt(y, x.dim, a.range("y")) }
            if x.untyped && !y.untyped { x = try i.adopt(x, y.dim, a.range("x")) }
            guard x.dim == y.dim else { throw Diagnostic("E201", "atan2 : dimensions différentes (\(y.dim), \(x.dim))", at: a.call) }
            return q(atan2(y.value, x.value), .angle)
        },
        Builtin(name: "sqrt", params: [P("x", .any, positional: true, required: true)]) { _, a in
            guard case .number(let x)? = a.values["x"] else { throw Diagnostic("E202", "sqrt attend un nombre", at: a.call) }
            guard x.dim.length % 2 == 0, x.dim.angle % 2 == 0, x.dim.mass % 2 == 0 else {
                throw Diagnostic("E201", "racine carrée d'une grandeur de dimension \(x.dim)", at: a.call)
            }
            guard x.value >= 0 else { throw Diagnostic("E301", "racine carrée d'un nombre négatif", at: a.call) }
            return .number(Quantity(x.value.squareRoot(), Dim(x.dim.length / 2, x.dim.angle / 2, x.dim.mass / 2), untyped: x.untyped))
        },
        Builtin(name: "abs", params: [P("x", .any, positional: true, required: true)]) { _, a in
            guard case .number(var x)? = a.values["x"] else { throw Diagnostic("E202", "abs attend un nombre", at: a.call) }
            x.value = abs(x.value)
            return .number(x)
        },
        Builtin(name: "dir", params: [P("x", S, positional: true, required: true), P("y", S, positional: true, required: true),
                                      P("z", S, positional: true, required: true)]) { _, a in
            let v = Vec3(a.num("x")!, a.num("y")!, a.num("z")!)
            guard length(v) > 0 else { throw Diagnostic("E301", "direction nulle", at: a.call) }
            return .direction(normalize(v), "dir(\(formatNumber(v.x)), \(formatNumber(v.y)), \(formatNumber(v.z)))")
        },
    ]
}
