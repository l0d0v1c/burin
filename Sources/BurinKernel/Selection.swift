import Foundation

/// Lazy predicate over the faces or edges of a solid (§5.10). It is
/// evaluated against the solid that receives the operation.
public indirect enum Selection: Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable { case faces, edges }

    case facesDirection(Vec3, tolerance: Double, label: String)
    case facesTag(String)
    case facesAll
    case edgesAlong(Vec3, label: String)
    case edgesOf(Selection)
    case edgesBetween(Selection, Selection)
    case edgesConvex
    case edgesConcave
    case edgesSharp(Double)
    case edgesAll
    case union(Selection, Selection)
    case intersection(Selection, Selection)
    case difference(Selection, Selection)
    case largest(Selection, Int)
    case smallest(Selection, Int)
    case extreme(Selection, Vec3, label: String)
    case nearest(Selection, Vec3)

    public var kind: Kind {
        switch self {
        case .facesDirection, .facesTag, .facesAll: return .faces
        case .edgesAlong, .edgesOf, .edgesBetween, .edgesConvex, .edgesConcave, .edgesSharp, .edgesAll: return .edges
        case .union(let a, _), .intersection(let a, _), .difference(let a, _): return a.kind
        case .largest(let s, _), .smallest(let s, _), .extreme(let s, _, _), .nearest(let s, _): return s.kind
        }
    }

    public var description: String {
        switch self {
        case .facesDirection(_, let tol, let l): return tol == 5 * .pi / 180 ? "faces(\(l))" : "faces(\(l), tol: \(fmt(tol * 180 / .pi))deg)"
        case .facesTag(let t): return "faces(\"\(t)\")"
        case .facesAll: return "faces(all)"
        case .edgesAlong(_, let l): return "edges(along: \(l))"
        case .edgesOf(let s): return "edges(of: \(s))"
        case .edgesBetween(let a, let b): return "edges(between: \(a), \(b))"
        case .edgesConvex: return "edges(convex)"
        case .edgesConcave: return "edges(concave)"
        case .edgesSharp(let a): return "edges(sharp: \(fmt(a * 180 / .pi))deg)"
        case .edgesAll: return "edges(all)"
        case .union(let a, let b): return "(\(a) | \(b))"
        case .intersection(let a, let b): return "(\(a) & \(b))"
        case .difference(let a, let b): return "(\(a) - \(b))"
        case .largest(let s, let n): return n == 1 ? "\(s).largest()" : "\(s).largest(n: \(n))"
        case .smallest(let s, let n): return n == 1 ? "\(s).smallest()" : "\(s).smallest(n: \(n))"
        case .extreme(let s, _, let l): return "\(s).extreme(\(l))"
        case .nearest(let s, let p): return "\(s).nearest((\(fmt(p.x)), \(fmt(p.y)), \(fmt(p.z))))"
        }
    }

    /// Evaluates to sorted element ids (faces or edges depending on `kind`).
    public func evaluate(on solid: Solid) throws -> [Int] {
        let topo = try solid.topology()
        return Array(try eval(topo, solid)).sorted()
    }

    private func eval(_ topo: Topology, _ solid: Solid) throws -> Set<Int> {
        switch self {
        case .facesDirection(let d, let tol, _):
            let cosTol = cos(tol)
            let dir = normalize(d)
            return Set(topo.faces.filter { f in
                f.triangles.allSatisfy { topo.triAreas[$0] == 0 || dot(topo.triNormals[$0], dir) >= cosTol - 1e-12 }
            }.map(\.id))
        case .facesTag(let tag):
            return Set(topo.faces.filter { solid.faceInfo[$0.faceID]?.tags.contains(tag) ?? false }.map(\.id))
        case .facesAll:
            return Set(topo.faces.map(\.id))
        case .edgesAlong(let axis, _):
            let a = normalize(axis)
            let cosTol = cos(0.5 * .pi / 180)
            return Set(topo.edges.filter { $0.straight && abs(dot($0.direction, a)) >= cosTol }.map(\.id))
        case .edgesOf(let fs):
            guard fs.kind == .faces else { throw KernelError(.emptySelection, "edges(of:) attend une sélection de faces") }
            let set = try fs.eval(topo, solid)
            return Set(topo.edges.filter { set.contains($0.faces.0) || set.contains($0.faces.1) }.map(\.id))
        case .edgesBetween(let a, let b):
            let sa = try a.eval(topo, solid), sb = try b.eval(topo, solid)
            return Set(topo.edges.filter {
                (sa.contains($0.faces.0) && sb.contains($0.faces.1)) || (sb.contains($0.faces.0) && sa.contains($0.faces.1))
            }.map(\.id))
        case .edgesConvex:
            return Set(topo.edges.filter(\.convex).map(\.id))
        case .edgesConcave:
            return Set(topo.edges.filter(\.concave).map(\.id))
        case .edgesSharp(let angle):
            return Set(topo.edges.filter { $0.dihedral >= angle - 1e-9 }.map(\.id))
        case .edgesAll:
            return Set(topo.edges.map(\.id))
        case .union(let a, let b):
            return try a.eval(topo, solid).union(b.eval(topo, solid))
        case .intersection(let a, let b):
            return try a.eval(topo, solid).intersection(b.eval(topo, solid))
        case .difference(let a, let b):
            return try a.eval(topo, solid).subtracting(b.eval(topo, solid))
        case .largest(let s, let n), .smallest(let s, let n):
            let ids = try s.eval(topo, solid)
            let measure: (Int) -> Double = s.kind == .faces ? { topo.faces[$0].area } : { topo.edges[$0].length }
            var sorted = ids.sorted { (measure($0), -$0) > (measure($1), -$1) }
            if case .smallest = self { sorted = ids.sorted { (measure($0), $0) < (measure($1), $1) } }
            return Set(sorted.prefix(n))
        case .extreme(let s, let d, _):
            let ids = try s.eval(topo, solid)
            let dir = normalize(d)
            let pos: (Int) -> Double = s.kind == .faces ? { dot(topo.faces[$0].centroid, dir) } : { dot(topo.edges[$0].midpoint, dir) }
            guard let best = ids.map(pos).max() else { return [] }
            let tol = solid.tolerance * 10 + 1e-9 * max(1, abs(best))
            return Set(ids.filter { pos($0) >= best - tol })
        case .nearest(let s, let p):
            let ids = try s.eval(topo, solid)
            let pos: (Int) -> Vec3 = s.kind == .faces ? { topo.faces[$0].centroid } : { topo.edges[$0].midpoint }
            guard let best = ids.min(by: { (length(pos($0) - p), $0) < (length(pos($1) - p), $1) }) else { return [] }
            return [best]
        }
    }

    /// Evaluates and raises E401 with a description of the solid when empty.
    public func require(on solid: Solid) throws -> [Int] {
        let ids = try evaluate(on: solid)
        if ids.isEmpty {
            throw KernelError(.emptySelection, "la sélection \(self) est vide", notes: try Selection.describe(solid))
        }
        return ids
    }

    /// Short description used by E401: tags present and main face orientations.
    public static func describe(_ solid: Solid) throws -> [String] {
        let topo = try solid.topology()
        var tagCount: [String: Int] = [:]
        for f in topo.faces {
            for t in solid.faceInfo[f.faceID]?.tags ?? [] { tagCount[t, default: 0] += 1 }
        }
        let tags = tagCount.keys.sorted().map { "\($0) (\(tagCount[$0]!))" }.joined(separator: ", ")
        var dirs: [String: Double] = [:]
        let named: [(String, Vec3)] = [("+X", Vec3(1, 0, 0)), ("-X", Vec3(-1, 0, 0)), ("+Y", Vec3(0, 1, 0)),
                                       ("-Y", Vec3(0, -1, 0)), ("+Z", Vec3(0, 0, 1)), ("-Z", Vec3(0, 0, -1))]
        for f in topo.faces where f.planar {
            if let n = named.first(where: { dot($0.1, f.normal) > cos(5 * .pi / 180) }) {
                dirs[n.0, default: 0] += f.area
            } else {
                dirs["autres", default: 0] += f.area
            }
        }
        let orient = dirs.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map { $0.key }.joined(separator: ", ")
        return ["tags présents : \(tags.isEmpty ? "aucun" : tags)",
                "orientations des faces planes : \(orient.isEmpty ? "aucune" : orient)",
                "\(topo.faces.count) faces, \(topo.edges.count) arêtes"]
    }
}

func fmt(_ x: Double) -> String { formatNumber(x) }

/// Compact decimal formatting: at most 6 significant digits, no trailing zeros.
public func formatNumber(_ x: Double) -> String {
    if x == x.rounded() && abs(x) < 1e15 { return String(Int(x)) }
    var s = String(format: "%.6g", x)
    if s.contains("e") { return s }
    if s.contains(".") {
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
    }
    return s == "-0" ? "0" : s
}
