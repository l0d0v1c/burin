import Foundation
import BurinKernel

/// Loads `use`d files. Implemented by the session (sandboxing, E501).
public protocol ModuleLoader: AnyObject {
    /// Resolves and reads `path` as written in a `use` statement of `from`.
    func load(_ path: String, from: String) throws -> SourceFile
}

public struct EvalOptions: Sendable {
    /// Parameter overrides, as source text (`--set name=5mm`).
    public var overrides: [String: String] = [:]
    public var timeLimit: Double = 30
    public var triangleLimit = 5_000_000
    public init() {}
}

public struct ParamInfo: Sendable {
    public var name: String
    public var type: TypeRef
    public var value: Value
    public var min: Value?
    public var max: Value?
    public var step: Value?
    public var label: String?
    public var range: SourceRange
}

public struct CheckResult: Sendable {
    public var passed: Bool
    public var warnOnly: Bool
    public var message: String
    public var range: SourceRange
}

/// Outcome of evaluating a program.
public final class EvalResult: @unchecked Sendable {
    public internal(set) var diagnostics: [Diagnostic] = []
    public internal(set) var scene: [SceneItem] = []
    public internal(set) var params: [ParamInfo] = []
    public internal(set) var checks: [CheckResult] = []
    public internal(set) var lengthUnit: String?
    public internal(set) var globals: [String: Value] = [:]
    public internal(set) var duration: Double = 0

    public var errors: [Diagnostic] { diagnostics.filter(\.isError) }
    public var warnings: [Diagnostic] { diagnostics.filter { !$0.isError } }

    /// All parts in declaration order, assemblies flattened.
    public var allParts: [PartItem] {
        scene.flatMap { item -> [PartItem] in
            switch item {
            case .part(let p): return [p]
            case .assembly(let a): return a.allParts
            }
        }
    }

    public func part(named name: String) -> PartItem? {
        allParts.first { $0.fullName == name || $0.name == name }
    }
}

final class Scope {
    var vars: [String: Value?] = [:]
    let parent: Scope?
    init(parent: Scope?) { self.parent = parent }

    func lookup(_ n: String) -> Value?? {
        if let v = vars[n] { return .some(v) }
        return parent?.lookup(n)
    }

    var allNames: [String] { Array(vars.keys) + (parent?.allNames ?? []) }
}

struct UserFunction {
    let decl: FnDecl
    unowned let owner: Interpreter
}

/// Shared state between a program and the modules it loads.
final class EvalShared {
    let context: KernelContext
    let deadline: Date
    let options: EvalOptions
    weak var loader: ModuleLoader?
    var modules: [String: Module] = [:]
    var loading: Set<String> = []
    var interpreters: [Interpreter] = []   // keeps module interpreters alive

    init(context: KernelContext, options: EvalOptions, loader: ModuleLoader?) {
        self.context = context
        self.options = options
        self.loader = loader
        deadline = Date().addingTimeInterval(options.timeLimit)
    }
}

public final class Interpreter {
    let source: SourceFile
    let shared: EvalShared
    var unitName: String?
    var unitFactor: Double?
    var globals = Scope(parent: nil)
    var functions: [String: UserFunction] = [:]
    var diagnostics: [Diagnostic] = []
    var result = EvalResult()
    var depth = 0
    var sawGeometryStatement = false
    var assemblyStack: [AssemblyNode] = []

    var context: KernelContext { shared.context }

    init(source: SourceFile, shared: EvalShared) {
        self.source = source
        self.shared = shared
    }

    /// Parses and evaluates a source file. Runs on a thread with a large
    /// stack so that deep (but bounded) recursion never crashes the caller.
    public static func evaluate(_ source: SourceFile, options: EvalOptions = EvalOptions(), loader: ModuleLoader? = nil,
                                context: KernelContext = KernelContext()) -> EvalResult {
        final class Box: @unchecked Sendable { var result: EvalResult? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let loaderRef = loader
        let thread = Thread {
            box.result = evaluateOnCurrentThread(source, options: options, loader: loaderRef, context: context)
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        done.wait()
        return box.result!
    }

    static func evaluateOnCurrentThread(_ source: SourceFile, options: EvalOptions, loader: ModuleLoader?,
                                        context: KernelContext) -> EvalResult {
        let start = Date()
        let (program, parseDiags) = Parser.parse(source)
        let shared = EvalShared(context: context, options: options, loader: loader)
        let interp = Interpreter(source: source, shared: shared)
        interp.diagnostics = parseDiags
        interp.run(program, isMain: true)
        interp.result.diagnostics = interp.diagnostics
        interp.result.duration = Date().timeIntervalSince(start)
        return interp.result
    }

    // MARK: Statements

    func run(_ program: Program, isMain: Bool) {
        // Functions are hoisted.
        for st in program.statements {
            if case .fn(let f) = st {
                if functions[f.name] != nil || Builtins.table[f.name] != nil {
                    report(Diagnostic("E103", "la fonction « \(f.name) » est déjà définie", at: f.nameRange))
                } else {
                    functions[f.name] = UserFunction(decl: f, owner: self)
                }
            }
        }
        for (i, st) in program.statements.enumerated() {
            if case .units(let u, let r) = st {
                if unitName != nil {
                    report(Diagnostic("E101", "units ne peut apparaître qu'une fois", at: r))
                } else if i != 0 && program.statements[..<i].contains(where: { if case .fn = $0 { return false }; return true }) {
                    report(Diagnostic("E101", "units doit être la première instruction du fichier", at: r))
                }
                unitName = u
                unitFactor = Lexicon.lengthUnits[u]
                if isMain { result.lengthUnit = u }
                continue
            }
            execute(st, scope: globals, isMain: isMain)
        }
        if isMain {
            for (k, v) in globals.vars { if let v { result.globals[k] = v } }
        }
    }

    func report(_ d: Diagnostic) { diagnostics.append(d) }

    func bind(_ name: String, _ range: SourceRange, _ value: Value?, in scope: Scope) throws {
        if scope.vars[name] != nil || (scope === globals && functions[name] != nil) {
            throw Diagnostic("E103", "« \(name) » est déjà défini ; les liaisons sont immuables", at: range,
                             help: "choisissez un autre nom, par exemple « \(name)_2 »")
        }
        if Builtins.table[name] != nil {
            throw Diagnostic("E103", "« \(name) » est le nom d'une fonction prédéfinie", at: range)
        }
        scope.vars[name] = .some(value)
    }

    /// Executes one statement atomically (E3).
    func execute(_ st: Stmt, scope: Scope, isMain: Bool) {
        do {
            try executeThrowing(st, scope: scope, isMain: isMain)
        } catch let d as Diagnostic {
            report(d)
            markFailed(st, scope: scope)
        } catch let e as KernelError {
            report(Diagnostic(e.code.rawValue, e.message, at: st.range, notes: e.notes))
            markFailed(st, scope: scope)
        } catch is SkippedDependency {
            markFailed(st, scope: scope)
        } catch {
            report(Diagnostic("E302", "erreur interne : \(error)", at: st.range))
            markFailed(st, scope: scope)
        }
    }

    func markFailed(_ st: Stmt, scope: Scope) {
        guard let name = st.boundName, scope.vars[name] == nil else { return }
        if case .fn = st { return }
        scope.vars[name] = .some(nil)
        if case .part(let n, _, _, let r) = st {
            let item = PartItem(name: n, path: assemblyStack.map(\.name) + [n], solid: nil, range: r)
            if let a = assemblyStack.last { a.add(n, .part(item)) } else { result.scene.append(.part(item)) }
        }
    }

    func executeThrowing(_ st: Stmt, scope: Scope, isMain: Bool) throws {
        try checkDeadline(st.range)
        switch st {
        case .units:
            break
        case .fn:
            break
        case .facets(let args, let r):
            for a in args {
                let v = try eval(a.value, scope)
                switch a.label {
                case "chord": context.chord = try coerceNumber(v, .length, a.value.range).value
                case "angle": context.maxAngle = try coerceNumber(v, .angle, a.value.range).value
                default:
                    throw Diagnostic("E203", "argument inconnu « \(a.label ?? "positionnel") » pour facets", at: a.range,
                                     notes: ["arguments valides : chord, angle"])
                }
            }
            if !(context.chord > 0) || !(context.maxAngle > 0) {
                throw Diagnostic("E301", "les réglages de facets doivent être strictement positifs", at: r)
            }
        case .use(let path, let alias, let r):
            try use(path, alias: alias, range: r, scope: scope)
        case .param(let p):
            try param(p, scope: scope, isMain: isMain)
        case .let(let l):
            var v = try eval(l.value, scope)
            if let t = l.type { v = try coerce(v, to: t, l.value.range) }
            try bind(l.name, l.nameRange, v, in: scope)
        case .part(let name, let nr, let value, let r):
            if !isMain && assemblyStack.isEmpty {
                throw Diagnostic("E101", "une bibliothèque ne peut pas déclarer de pièce", at: r)
            }
            let v = try eval(value, scope)
            let solid = try asSolid(v, value.range, what: "une pièce")
            try checkLimits(solid, r)
            try solid.validate()
            try coarseFacetWarning(name, solid, r)
            try bind(name, nr, .solid(solid), in: scope)
            let item = PartItem(name: name, path: assemblyStack.map(\.name) + [name], solid: solid, range: r)
            if let a = assemblyStack.last { a.add(name, .part(item)) } else { result.scene.append(.part(item)) }
        case .material(let name, let nr, let fields, _):
            let m = try material(name, fields, scope)
            try bind(name, nr, .material(m), in: scope)
        case .assembly(let name, let nr, let body, _):
            let node = AssemblyNode(name: name, path: assemblyStack.map(\.name) + [name])
            try bind(name, nr, .assembly(node), in: scope)
            if let a = assemblyStack.last { a.add(name, .assembly(node)) } else { result.scene.append(.assembly(node)) }
            assemblyStack.append(node)
            defer { assemblyStack.removeLast() }
            let inner = Scope(parent: scope)
            for s in body { execute(s, scope: inner, isMain: isMain) }
            if assemblyStack.count == 1 { try assemblyInterpenetration(node, st.range) }
        case .check(let warn, let cond, let message, let r):
            let v = try eval(cond, scope)
            guard case .bool(let ok) = v else {
                throw Diagnostic("E202", "une vérification attend une condition booléenne, reçu \(v.typeName)", at: cond.range)
            }
            let msg = message ?? "vérification échouée : \(source.slice(cond.range))"
            result.checks.append(CheckResult(passed: ok, warnOnly: warn, message: msg, range: r))
            if !ok {
                report(Diagnostic(warn ? "W601" : "E601", msg, at: r, notes: checkNotes(cond, scope)))
            }
        }
    }

    /// Values of the comparison operands, to explain a failed check.
    func checkNotes(_ cond: Expr, _ scope: Scope) -> [String] {
        guard case .binary(let op, let l, let r) = cond.kind, ["<", "<=", ">", ">=", "==", "!="].contains(op),
              let lv = try? eval(l, scope), let rv = try? eval(r, scope) else { return [] }
        return ["\(source.slice(l.range)) = \(display(lv)) ; \(source.slice(r.range)) = \(display(rv))"]
    }

    /// W705: chord deviation above 1 % of the part size on a curved part.
    func coarseFacetWarning(_ name: String, _ solid: Solid, _ range: SourceRange) throws {
        let size = solid.bbox.diagonal
        guard size > 0, context.chord > 0.01 * size else { return }
        let topo = try solid.topology()
        guard topo.faces.contains(where: { !$0.planar }) else { return }
        report(Diagnostic("W705", "facettisation grossière visible sur « \(name) »", at: range,
                          notes: ["écart de corde \(formatQuantity(.length(context.chord), lengthUnit: unitName)) pour une pièce de \(formatQuantity(.length(size), lengthUnit: unitName))"],
                          help: "réduisez facets chord: (par exemple \(formatQuantity(.length(0.002 * size), lengthUnit: unitName)))"))
    }

    /// W704: parts of the same assembly that overlap.
    func assemblyInterpenetration(_ node: AssemblyNode, _ range: SourceRange) throws {
        let parts = node.allParts.compactMap { p in p.solid.map { (p, $0) } }
        guard parts.count >= 2, parts.count <= 64 else { return }
        for i in 0..<parts.count {
            for j in (i + 1)..<parts.count {
                let (pa, a) = parts[i], (pb, b) = parts[j]
                let ba = a.bbox, bb = b.bbox
                let overlap = (0..<3).allSatisfy { ba.min[$0] < bb.max[$0] && bb.min[$0] < ba.max[$0] }
                guard overlap else { continue }
                let inter = try Solid.boolean(a, b, .intersection, context: context)
                if inter.volume > max(1e-9, 1e-9 * min(a.volume, b.volume)) {
                    report(Diagnostic("W704", "les pièces « \(pa.fullName) » et « \(pb.fullName) » s'interpénètrent",
                                      at: pb.range, notes: ["volume commun : \(display(.number(Quantity(inter.volume, .volume))))"]))
                }
            }
        }
    }

    func param(_ p: ParamDecl, scope: Scope, isMain: Bool) throws {
        var v: Value
        if isMain, let text = shared.options.overrides[p.name] {
            let src = SourceFile(name: "--set \(p.name)", text: text)
            let (e, diags) = Parser.parseExpression(src)
            guard let e, diags.isEmpty else {
                throw Diagnostic("E101", "valeur de --set \(p.name) illisible : « \(text) »", at: p.nameRange)
            }
            let sub = Interpreter(source: src, shared: shared)
            sub.unitName = unitName
            sub.unitFactor = unitFactor
            do {
                v = try coerce(try sub.eval(e, sub.globals), to: p.type, p.nameRange)
            } catch let d as Diagnostic {
                throw Diagnostic(d.code, "--set \(p.name)=\(text) : \(d.message)", at: p.nameRange, notes: d.notes, help: d.help)
            }
        } else {
            v = try coerce(try eval(p.defaultValue, scope), to: p.type, p.defaultValue.range)
        }
        var lo: Value?, hi: Value?, step: Value?
        if let b = p.bounds {
            guard case .range(let a, let z, _) = try eval(b, scope) else {
                throw Diagnostic("E202", "la plage d'un paramètre s'écrit min...max", at: b.range)
            }
            lo = try coerce(.number(a), to: p.type, b.range)
            hi = try coerce(.number(z), to: p.type, b.range)
            if case .number(let q) = v, case .number(let l)? = lo, case .number(let h)? = hi,
               q.value < l.value - 1e-12 || q.value > h.value + 1e-12 {
                throw Diagnostic("E202", "la valeur \(display(v)) du paramètre « \(p.name) » sort de sa plage \(display(lo!))...\(display(hi!))", at: p.nameRange)
            }
        }
        if let s = p.step { step = try coerce(try eval(s, scope), to: p.type, s.range) }
        try bind(p.name, p.nameRange, v, in: scope)
        if isMain {
            result.params.append(ParamInfo(name: p.name, type: p.type, value: v, min: lo, max: hi, step: step, label: p.label, range: p.range))
        }
    }

    func material(_ name: String, _ fields: [Arg], _ scope: Scope) throws -> Appearance {
        var m = Appearance(name: name, color: SIMD4(0.8, 0.8, 0.8, 1), metal: 0, rough: 0.5)
        var seen = Set<String>()
        for f in fields {
            let label = f.label ?? ""
            if !seen.insert(label).inserted {
                throw Diagnostic("E203", "champ « \(label) » en double", at: f.range)
            }
            let v = try eval(f.value, scope)
            func unit() throws -> Double {
                let x = try coerceNumber(v, .scalar, f.value.range).value
                guard (0...1).contains(x) else {
                    throw Diagnostic("E202", "\(label) doit être compris entre 0 et 1", at: f.value.range)
                }
                return x
            }
            switch label {
            case "color":
                guard case .color(let c) = v else { throw Diagnostic("E202", "color attend une couleur #RRGGBB", at: f.value.range) }
                m.color = SIMD4(c.x, c.y, c.z, m.color.w * c.w)
            case "metal": m.metal = try unit()
            case "rough": m.rough = try unit()
            case "opacity": m.color.w = try unit()
            case "emissive":
                guard case .color(let c) = v else { throw Diagnostic("E202", "emissive attend une couleur", at: f.value.range) }
                m.emissive = SIMD3(c.x, c.y, c.z)
            default:
                let valid = ["color", "metal", "rough", "opacity", "emissive"]
                let s = closest(label, in: valid)
                throw Diagnostic("E203", "champ de matériau inconnu « \(label) »", at: f.labelRange ?? f.range,
                                 notes: ["champs valides : \(valid.joined(separator: ", "))"],
                                 fixes: s.map { [Fix(range: f.labelRange ?? f.range, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
            }
        }
        return m
    }

    func use(_ path: String, alias: String?, range: SourceRange, scope: Scope) throws {
        guard let loader = shared.loader else {
            throw Diagnostic("E501", "import impossible : aucun accès aux fichiers dans ce contexte", at: range)
        }
        let file: SourceFile
        do {
            file = try loader.load(path, from: source.name)
        } catch let d as Diagnostic {
            throw Diagnostic(d.code, d.message, at: range, notes: d.notes)
        } catch {
            throw Diagnostic("E501", "fichier illisible « \(path) » : \(error)", at: range)
        }
        let module: Module
        if let m = shared.modules[file.name] {
            module = m
        } else {
            guard !shared.loading.contains(file.name) else {
                throw Diagnostic("E501", "import circulaire de « \(path) »", at: range)
            }
            shared.loading.insert(file.name)
            defer { shared.loading.remove(file.name) }
            let (program, diags) = Parser.parse(file)
            let sub = Interpreter(source: file, shared: shared)
            shared.interpreters.append(sub)
            sub.diagnostics = diags
            sub.run(program, isMain: false)
            if let first = sub.diagnostics.first(where: \.isError) {
                let (l, c) = file.location(first.range.start)
                throw Diagnostic("E501", "la bibliothèque « \(path) » contient des erreurs", at: range,
                                 notes: ["\(file.name):\(l):\(c): \(first.code) \(first.message)"])
            }
            let m = Module(name: alias ?? path)
            for (k, v) in sub.globals.vars { if let v { m.values[k] = v } }
            for (k, f) in sub.functions { m.functions[k] = f.decl }
            module = m
            shared.modules[file.name] = m
        }
        let owner = shared.interpreters.first { $0.source.name == file.name }
        if let alias {
            try bind(alias, range, .module(module), in: scope)
            moduleOwners[ObjectIdentifier(module)] = owner
        } else {
            for (k, v) in module.values.sorted(by: { $0.key < $1.key }) { try bind(k, range, v, in: scope) }
            for (k, f) in module.functions {
                if functions[k] != nil { throw Diagnostic("E103", "la fonction importée « \(k) » existe déjà", at: range) }
                if let owner { functions[k] = UserFunction(decl: f, owner: owner) }
            }
        }
    }

    var moduleOwners: [ObjectIdentifier: Interpreter] = [:]

    // MARK: Limits

    func checkDeadline(_ range: SourceRange) throws {
        if Date() > shared.deadline {
            throw Diagnostic("E801", "temps d'évaluation maximal atteint (\(formatNumber(shared.options.timeLimit)) s)", at: range)
        }
    }

    func checkLimits(_ s: Solid, _ range: SourceRange) throws {
        if s.triangleCount > shared.options.triangleLimit {
            throw Diagnostic("E801", "limite de taille atteinte : \(s.triangleCount) triangles (maximum \(shared.options.triangleLimit))", at: range)
        }
    }

    // MARK: Expressions

    func eval(_ e: Expr, _ scope: Scope) throws -> Value {
        switch e.kind {
        case .number(let v, let unit):
            if let unit {
                let (f, d) = Units.suffix(unit)!
                return .number(Quantity(v * f, d))
            }
            return .number(Quantity(v, .scalar, untyped: true))
        case .string(let s): return .string(s)
        case .color(let c): return .color(c)
        case .bool(let b): return .bool(b)
        case .symbol(let s): return .symbol(s)
        case .axis(let a): return .axis(["X", "Y", "Z"].firstIndex(of: a)!)
        case .plane(let p): return .plane(["YZ", "XZ", "XY"].firstIndex(of: p)!)
        case .ident(let n):
            return try lookup(n, e.range, scope)
        case .unary(let op, let x):
            return try unary(op, try eval(x, scope), e)
        case .binary(let op, let l, let r):
            if op == "and" || op == "or" {
                let lv = try eval(l, scope)
                guard case .bool(let a) = lv else { throw Diagnostic("E202", "« \(op) » attend des booléens, reçu \(lv.typeName)", at: l.range) }
                if op == "and" && !a { return .bool(false) }
                if op == "or" && a { return .bool(true) }
                let rv = try eval(r, scope)
                guard case .bool(let b) = rv else { throw Diagnostic("E202", "« \(op) » attend des booléens, reçu \(rv.typeName)", at: r.range) }
                return .bool(b)
            }
            return try binary(op, try eval(l, scope), try eval(r, scope), e, l, r)
        case .call(let name, let nr, let args):
            return try call(name, nameRange: nr, receiver: nil, args: args, range: e.range, scope: scope)
        case .member(let recvExpr, let name, let nr, let args):
            let recv = try eval(recvExpr, scope)
            return try member(recv, recvExpr, name, nr, args, e.range, scope)
        case .index(let base, let idx):
            let b = try eval(base, scope)
            let i = try coerceNumber(try eval(idx, scope), .scalar, idx.range).value
            let items: [Value]
            switch b {
            case .list(let l), .tuple(let l): items = l
            default: throw Diagnostic("E202", "indexation d'une valeur de type \(b.typeName)", at: base.range)
            }
            guard i == i.rounded(), i >= 0, Int(i) < items.count else {
                throw Diagnostic("E202", "indice \(formatNumber(i)) hors limites (0..<\(items.count))", at: idx.range)
            }
            return items[Int(i)]
        case .tuple(let items):
            return .tuple(try items.map { try eval($0, scope) })
        case .list(let items):
            return .list(try items.map { try eval($0, scope) })
        case .comprehension(let gens, let body):
            var out: [Value] = []
            try comprehension(gens[...], body, Scope(parent: scope), &out)
            return .list(out)
        case .ifElse(let cond, let then, let other):
            let c = try eval(cond, scope)
            guard case .bool(let b) = c else { throw Diagnostic("E202", "if attend une condition booléenne, reçu \(c.typeName)", at: cond.range) }
            return b ? try block(then, scope) : try eval(other, scope)
        case .block(let b):
            return try block(b, scope)
        }
    }

    func block(_ b: Block, _ scope: Scope) throws -> Value {
        let inner = Scope(parent: scope)
        for l in b.lets {
            var v = try eval(l.value, inner)
            if let t = l.type { v = try coerce(v, to: t, l.value.range) }
            try bind(l.name, l.nameRange, v, in: inner)
        }
        return try eval(b.result, inner)
    }

    func comprehension(_ gens: ArraySlice<Generator>, _ body: Expr, _ scope: Scope, _ out: inout [Value]) throws {
        guard let g = gens.first else {
            out.append(try eval(body, scope))
            if out.count > 100_000 { throw Diagnostic("E801", "liste trop longue (plus de 100 000 éléments)", at: body.range) }
            return
        }
        let items = try iterate(try eval(g.source, scope), g.source.range)
        for v in items {
            try checkDeadline(body.range)
            let s = Scope(parent: scope)
            try bind(g.name, g.nameRange, v, in: s)
            try comprehension(gens.dropFirst(), body, s, &out)
        }
    }

    func iterate(_ v: Value, _ range: SourceRange) throws -> [Value] {
        switch v {
        case .list(let l): return l
        case .range(let a, let b, let closed):
            guard a.dim == b.dim else { throw Diagnostic("E201", "bornes d'intervalle de dimensions différentes", at: range) }
            guard a.dim == .scalar else {
                throw Diagnostic("E201", "on ne parcourt que des intervalles d'entiers sans unité", at: range,
                                 help: "parcourez des entiers puis multipliez : [for i in 0..<n: i * 10mm]")
            }
            guard a.value == a.value.rounded(), b.value == b.value.rounded() else {
                throw Diagnostic("E202", "les bornes d'un intervalle parcouru doivent être entières", at: range)
            }
            let lo = Int(a.value), hi = Int(b.value) + (closed ? 1 : 0)
            if hi - lo > 100_000 { throw Diagnostic("E801", "intervalle trop long", at: range) }
            return hi > lo ? (lo..<hi).map { .number(.scalar(Double($0))) } : []
        default:
            throw Diagnostic("E202", "on ne peut pas parcourir une valeur de type \(v.typeName)", at: range)
        }
    }

    func lookup(_ n: String, _ range: SourceRange, _ scope: Scope) throws -> Value {
        if let v = scope.lookup(n) {
            guard let v else { throw SkippedDependency(name: n) }
            return v
        }
        if functions[n] != nil || Builtins.table[n] != nil { return .function(n) }
        let candidates = scope.allNames + Array(functions.keys) + Array(Builtins.table.keys)
        let s = closest(n, in: candidates)
        throw Diagnostic("E102", "nom inconnu « \(n) »", at: range, help: s.map { "vouliez-vous dire « \($0) » ?" },
                         fixes: s.map { [Fix(range: range, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
    }

    func member(_ recv: Value, _ recvExpr: Expr, _ name: String, _ nr: SourceRange, _ args: [Arg]?, _ range: SourceRange, _ scope: Scope) throws -> Value {
        switch recv {
        case .module(let m):
            if let args {
                guard let f = m.functions[name], let owner = moduleOwners[ObjectIdentifier(m)] else {
                    throw unknownMember(name, nr, Array(m.functions.keys), in: m.name)
                }
                return try callUser(UserFunction(decl: f, owner: owner), receiver: nil, args: args, range: range, scope: scope)
            }
            guard let v = m.values[name] else { throw unknownMember(name, nr, Array(m.values.keys), in: m.name) }
            return v
        case .assembly(let a):
            guard args == nil else { break }
            guard let c = a.child(name) else { throw unknownMember(name, nr, a.children.map(\.name), in: a.name) }
            switch c {
            case .part(let p):
                guard let s = p.solid else { throw SkippedDependency(name: p.fullName) }
                return .solid(s)
            case .assembly(let n): return .assembly(n)
            }
        case .bbox(let b) where args == nil:
            func v3(_ v: Vec3) -> Value { .tuple([.number(.length(v.x)), .number(.length(v.y)), .number(.length(v.z))]) }
            switch name {
            case "min": return v3(b.min)
            case "max": return v3(b.max)
            case "size": return v3(b.size)
            case "center": return v3(b.center)
            default: throw unknownMember(name, nr, ["min", "max", "size", "center"], in: "bbox")
            }
        case .tuple(let t) where args == nil:
            let fields = ["x", "y", "z"]
            guard let i = fields.firstIndex(of: name), i < t.count else {
                throw unknownMember(name, nr, Array(fields.prefix(t.count)), in: recv.typeName)
            }
            return t[i]
        default:
            break
        }
        guard let args else {
            throw Diagnostic("E102", "la valeur de type \(recv.typeName) n'a pas de champ « \(name) »", at: nr,
                             help: Builtins.table[name] != nil || functions[name] != nil ? "pour appeler la fonction, écrivez .\(name)()" : nil)
        }
        return try call(name, nameRange: nr, receiver: (recv, recvExpr.range), args: args, range: range, scope: scope)
    }

    func unknownMember(_ name: String, _ r: SourceRange, _ valid: [String], in owner: String) -> Diagnostic {
        let s = closest(name, in: valid)
        return Diagnostic("E102", "« \(owner) » n'a pas de membre « \(name) »", at: r,
                          notes: ["membres : \(valid.sorted().joined(separator: ", "))"],
                          help: s.map { "vouliez-vous dire « \($0) » ?" },
                          fixes: s.map { [Fix(range: r, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
    }

    // MARK: Calls

    func call(_ name: String, nameRange: SourceRange, receiver: (Value, SourceRange)?, args: [Arg], range: SourceRange, scope: Scope) throws -> Value {
        try checkDeadline(range)
        if let f = functions[name] {
            return try callUser(f, receiver: receiver, args: args, range: range, scope: scope)
        }
        if let b = Builtins.table[name] {
            var evaluated: [(String?, SourceRange?, Value, SourceRange)] = []
            if let (v, r) = receiver { evaluated.append((nil, nil, v, r)) }
            for a in args { evaluated.append((a.label, a.labelRange, try eval(a.value, scope), a.value.range)) }
            let bound = try bindBuiltin(b, evaluated, range)
            do {
                let v = try b.impl(self, bound)
                if case .solid(let s) = v { try checkLimits(s, range) }
                return v
            } catch let e as KernelError {
                throw Diagnostic(e.code.rawValue, e.message, at: range, notes: e.notes)
            }
        }
        if let v = scope.lookup(name), v != nil {
            throw Diagnostic("E202", "« \(name) » n'est pas une fonction", at: nameRange)
        }
        let s = closest(name, in: Array(functions.keys) + Array(Builtins.table.keys))
        throw Diagnostic("E102", "fonction inconnue « \(name) »", at: nameRange, help: s.map { "vouliez-vous dire « \($0) » ?" },
                         fixes: s.map { [Fix(range: nameRange, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
    }

    func bindBuiltin(_ b: Builtin, _ args: [(String?, SourceRange?, Value, SourceRange)], _ range: SourceRange) throws -> Args {
        var out = Args(call: range)
        let positional = b.params.filter(\.positional)
        var pi = 0
        let valid = b.params.map { $0.name + ":" }.joined(separator: ", ")
        for (label, lr, v, vr) in args {
            let spec: ParamSpec
            if let label {
                guard let s = b.params.first(where: { $0.name == label }) else {
                    let s = closest(label, in: b.params.map(\.name))
                    throw Diagnostic("E203", "argument inconnu « \(label): » pour \(b.name)", at: lr ?? vr,
                                     notes: ["arguments valides : \(valid)"], help: s.map { "vouliez-vous dire « \($0): » ?" },
                                     fixes: s.map { [Fix(range: lr ?? vr, replacement: $0, title: "remplacer par « \($0) »")] } ?? [])
                }
                spec = s
            } else {
                while pi < positional.count && out.values[positional[pi].name] != nil { pi += 1 }
                guard pi < positional.count else {
                    throw Diagnostic("E203", "trop d'arguments positionnels pour \(b.name)", at: vr,
                                     notes: ["signature : \(b.signature)"])
                }
                spec = positional[pi]
                pi += 1
            }
            if out.values[spec.name] != nil {
                throw Diagnostic("E203", "argument « \(spec.name) » en double pour \(b.name)", at: lr ?? vr, notes: ["signature : \(b.signature)"])
            }
            out.values[spec.name] = try coerce(v, to: spec.type, vr)
            out.ranges[spec.name] = vr
        }
        for s in b.params where out.values[s.name] == nil {
            if let d = s.defaultValue {
                out.values[s.name] = d
            } else if s.required {
                throw Diagnostic("E203", "argument manquant « \(s.name)\(s.positional ? "" : ":") » pour \(b.name)", at: range,
                                 notes: ["signature : \(b.signature)"])
            }
        }
        return out
    }

    func callUser(_ f: UserFunction, receiver: (Value, SourceRange)?, args: [Arg], range: SourceRange, scope: Scope) throws -> Value {
        let decl = f.decl
        var provided: [String: (Value, SourceRange)] = [:]
        var pi = 0
        var all: [(String?, SourceRange?, Value, SourceRange)] = []
        if let (v, r) = receiver { all.append((nil, nil, v, r)) }
        for a in args { all.append((a.label, a.labelRange, try eval(a.value, scope), a.value.range)) }
        let sig = "\(decl.name)(\(decl.params.map { "\($0.name): \($0.type)" }.joined(separator: ", ")))"
        for (label, lr, v, vr) in all {
            let p: FnParam
            if let label {
                guard let x = decl.params.first(where: { $0.name == label }) else {
                    throw Diagnostic("E203", "argument inconnu « \(label): » pour \(decl.name)", at: lr ?? vr, notes: ["signature : \(sig)"])
                }
                p = x
            } else {
                while pi < decl.params.count && provided[decl.params[pi].name] != nil { pi += 1 }
                guard pi < decl.params.count else {
                    throw Diagnostic("E203", "trop d'arguments pour \(decl.name)", at: vr, notes: ["signature : \(sig)"])
                }
                p = decl.params[pi]
                pi += 1
            }
            if provided[p.name] != nil {
                throw Diagnostic("E203", "argument « \(p.name) » en double", at: lr ?? vr, notes: ["signature : \(sig)"])
            }
            provided[p.name] = (try coerce(v, to: p.type, vr), vr)
        }
        let owner = f.owner
        guard owner.depth < 64 else { throw Diagnostic("E801", "récursion trop profonde (64 niveaux)", at: range) }
        owner.depth += 1
        defer { owner.depth -= 1 }
        do {
            let s = Scope(parent: owner.globals)
            for p in decl.params {
                if let (v, _) = provided[p.name] {
                    s.vars[p.name] = .some(v)
                } else if let d = p.defaultValue {
                    s.vars[p.name] = .some(try owner.coerce(try owner.eval(d, owner.globals), to: p.type, d.range))
                } else {
                    throw Diagnostic("E203", "argument manquant « \(p.name) » pour \(decl.name)", at: range, notes: ["signature : \(sig)"])
                }
            }
            var v = try owner.block(decl.body, s)
            if let t = decl.returnType { v = try owner.coerce(v, to: t, decl.body.result.range) }
            return v
        } catch var d as Diagnostic where owner !== self {
            let (l, c) = owner.source.location(d.range.start)
            d.notes.insert("dans \(decl.name) (\(owner.source.name):\(l):\(c))", at: 0)
            d.range = range
            throw d
        } catch let e as KernelError {
            throw Diagnostic(e.code.rawValue, e.message, at: range, notes: e.notes)
        }
    }
}
