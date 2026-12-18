import Foundation
import CManifold

/// Result of an operation that may also produce warnings.
public struct OpResult: Sendable {
    public var solid: Solid
    public var warnings: [KernelWarning]
    public init(_ solid: Solid, _ warnings: [KernelWarning] = []) {
        self.solid = solid
        self.warnings = warnings
    }
}

public enum Features {
    // MARK: Hole

    /// Axis index and sign of a principal direction, or nil.
    public static func principalAxis(_ d: Vec3) -> (axis: Int, sign: Double)? {
        let n = normalize(d)
        for k in 0..<3 where abs(abs(n[k]) - 1) < 1e-9 { return (k, n[k] > 0 ? 1 : -1) }
        return nil
    }

    /// The two axes in which `at:` points are expressed for a hole along `axis`.
    public static func planeAxes(_ axis: Int) -> (Int, Int) {
        switch axis {
        case 0: return (1, 2)
        case 1: return (0, 2)
        default: return (0, 1)
        }
    }

    /// Drills cylindrical holes starting on the extreme face in direction
    /// `from`. `depth == nil` means through.
    public static func hole(_ s: Solid, d: Double, depth: Double?, from: Vec3, at points: [Vec2], name: String,
                            context: KernelContext) throws -> OpResult {
        guard d > 0 else { throw KernelError(.impossible, "le diamètre du trou doit être positif") }
        guard let (k, sign) = principalAxis(from) else {
            throw KernelError(.impossible, "from: doit être une direction d'axe (+X, -Y, +Z…)")
        }
        if let depth, !(depth > 0) { throw KernelError(.impossible, "la profondeur du trou doit être positive") }
        let b = s.bbox
        guard !b.isEmpty else { throw KernelError(.impossible, "perçage d'un solide vide") }
        let extreme = sign > 0 ? b.max[k] : b.min[k]
        let extent = b.size[k]
        let ext = max(extent * 0.05, d * 0.1, 1e-3)
        let depthIn = depth ?? (extent + ext)
        let len = depthIn + ext

        // Tool: cylinder along +Z from 0 (deep end) to len, then oriented.
        var m = MeshBuilder(context: context, origin: "hole")
        let wall = m.face([name]), bottom = m.face([name]), top = m.face([name])
        m.revolve([Vec2(0, 0), Vec2(d / 2, 0), Vec2(d / 2, len), Vec2(0, len)], faces: [bottom, wall, top, top])
        var tool = try Solid.fromMesh(m.mesh, faceInfo: m.info)
        let rot: Affine
        switch (k, sign > 0) {
        case (2, true): rot = .identity
        case (2, false): rot = .rotation(axis: 0, angle: .pi)
        case (0, true): rot = .rotation(axis: 1, angle: .pi / 2)
        case (0, false): rot = .rotation(axis: 1, angle: -.pi / 2)
        case (1, true): rot = .rotation(axis: 0, angle: -.pi / 2)
        default: rot = .rotation(axis: 0, angle: .pi / 2)
        }
        tool = try tool.transformed(rot)
        let (u, v) = planeAxes(k)
        var tools: [Solid] = []
        for p in points {
            var c = Vec3.zero
            c[u] = p.x; c[v] = p.y; c[k] = extreme - sign * depthIn
            tools.append(try tool.translated(c))
        }
        let allTools = try Solid.union(tools, context: context)
        let result = try Solid.boolean(s, allTools, .difference, context: context)
        var warnings: [KernelWarning] = []
        if let w = try noEffectWarning(before: s, after: result, tool: allTools, what: "le perçage « \(name) »") {
            warnings.append(w)
        }
        return OpResult(result, warnings)
    }

    /// W701 when a subtraction or intersection removed nothing.
    public static func noEffectWarning(before: Solid, after: Solid, tool: Solid, what: String) throws -> KernelWarning? {
        let dv = abs(before.volume - after.volume)
        let tol = max(1e-9, 1e-9 * abs(before.volume))
        guard dv <= tol else { return nil }
        let gap = before.backend.minGap(tool.backend, search: before.bbox.union(tool.bbox).diagonal)
        var notes: [String] = []
        if gap > 0 {
            notes.append("l'outil est à \(formatNumber(gap)) mm de la pièce")
        } else {
            notes.append("l'outil touche la pièce sans la pénétrer")
        }
        return KernelWarning(code: "W701", message: "\(what) n'enlève aucune matière", notes: notes)
    }

    // MARK: Edge treatments

    public enum EdgeTreatment: Sendable {
        case round(Double)
        case chamfer(Double)
    }

    struct EdgeFrame {
        var start: Vec3, end: Vec3, e: Vec3
        var n1: Vec3, n2: Vec3   // outward normals
        var u1: Vec3, u2: Vec3   // in-face directions away from the edge
        var alpha: Double        // angle between u1 and u2
        var convex: Bool
        var reach1: Double, reach2: Double  // face extents along u1, u2
    }

    static func frame(_ edge: EdgeElement, _ topo: Topology) throws -> EdgeFrame {
        let fa = topo.faces[edge.faces.0], fb = topo.faces[edge.faces.1]
        guard edge.straight, fa.planar, fb.planar else {
            throw KernelError(.impossible, "congés et chanfreins ne sont pris en charge que sur des arêtes rectilignes entre deux faces planes",
                              notes: ["arête de longueur \(formatNumber(edge.length)) mm entre des faces \(fa.planar ? "plane" : "courbe") et \(fb.planar ? "plane" : "courbe")"])
        }
        guard edge.convex || edge.concave else {
            throw KernelError(.impossible, "arête à la fois convexe et concave : traitement impossible")
        }
        let e = edge.direction
        let seg = edge.segments[0]
        let mesh = topo.mesh
        func inFace(_ n: Vec3, _ tri: Int) -> Vec3 {
            var u = normalize(cross(e, n))
            let (x, y, z) = mesh.corners(tri)
            let third = [x, y, z].first { $0 != seg.a && $0 != seg.b } ?? x
            if dot(u, mesh.vertex(third) - mesh.vertex(seg.a)) < 0 { u = -u }
            return u
        }
        let u1 = inFace(fa.normal, seg.leftTri), u2 = inFace(fb.normal, seg.rightTri)
        func reach(_ f: Int, _ u: Vec3) -> Double {
            topo.vertices(ofFace: f).map { dot($0 - edge.start, u) }.max() ?? 0
        }
        return EdgeFrame(start: edge.start, end: edge.end, e: e, n1: fa.normal, n2: fb.normal, u1: u1, u2: u2,
                         alpha: angleBetween(u1, u2), convex: edge.convex,
                         reach1: reach(edge.faces.0, u1), reach2: reach(edge.faces.1, u2))
    }

    /// Rounds or chamfers the selected edges (K5).
    public static func treatEdges(_ s: Solid, _ selection: Selection, _ treatment: EdgeTreatment, context: KernelContext) throws -> OpResult {
        guard selection.kind == .edges else {
            throw KernelError(.impossible, "une sélection d'arêtes est attendue (edges(…)), reçu \(selection)")
        }
        let ids = try selection.require(on: s)
        let topo = try s.topology()
        let size: Double
        let tagName: String
        switch treatment {
        case .round(let r): size = r; tagName = "round"
        case .chamfer(let d): size = d; tagName = "chamfer"
        }
        guard size > 0 else { throw KernelError(.impossible, "la taille doit être strictement positive") }

        var convexTools: [Solid] = [], concaveTools: [Solid] = []
        var frames: [(Int, EdgeFrame)] = []
        for id in ids {
            let f = try frame(topo.edges[id], topo)
            frames.append((id, f))
            let half = f.alpha / 2
            guard f.alpha > 1e-6, f.alpha < .pi - 1e-6 else {
                throw KernelError(.impossible, "arête presque plate : traitement impossible")
            }
            // Distance from the edge to the tangent / chamfer points.
            let t: Double
            switch treatment {
            case .round(let r): t = r / tan(half)
            case .chamfer(let d): t = d
            }
            let tol = s.tolerance * 10
            if t > f.reach1 + tol || t > f.reach2 + tol {
                let maxT = min(f.reach1, f.reach2)
                let maxSize: Double
                if case .round = treatment { maxSize = maxT * tan(half) } else { maxSize = maxT }
                throw KernelError(.impossible, "\(tagName == "round" ? "rayon" : "chanfrein") trop grand pour l'arête",
                                  notes: ["taille maximale possible ≈ \(formatNumber(maxSize)) mm sur l'arête allant de \(point(f.start)) à \(point(f.end))"])
            }
            let sgn: Double = f.convex ? 1 : -1
            let delta = 0.05 * max(t, size)
            let pp = f.start + (f.n1 + f.n2) * (sgn * delta)
            let t1 = f.start + f.u1 * t, t2 = f.start + f.u2 * t
            var poly: [Vec3] = [pp, t1 + f.n1 * (sgn * delta), t1]
            var faceKinds: [Bool] = [false, false]   // true = treated surface
            switch treatment {
            case .chamfer:
                poly.append(t2); faceKinds.append(true)
            case .round(let r):
                let c = f.start + normalize(f.u1 + f.u2) * (r / sin(half))
                let a = t1 - c, b = t2 - c
                let phi = angleBetween(a, b)
                let n = context.segments(radius: r, sweep: phi)
                for i in 1...n {
                    let s = Double(i) / Double(n)
                    poly.append(c + (a * sin((1 - s) * phi) + b * sin(s * phi)) / sin(phi))
                    faceKinds.append(true)
                }
            }
            poly.append(t2 + f.n2 * (sgn * delta)); faceKinds.append(false)
            faceKinds.append(false)
            var m = MeshBuilder(context: context, origin: tagName)
            let treated = m.face([tagName]), other = m.face([])
            m.prism(poly, offset: f.end - f.start, bottom: other, top: other, sides: faceKinds.map { $0 ? treated : other })
            let tool = try Solid.fromMesh(m.mesh, faceInfo: m.info)
            if f.convex { convexTools.append(tool) } else { concaveTools.append(tool) }
        }

        // Spherical caps where three rounded convex edges meet.
        if case .round(let r) = treatment {
            convexTools += try cornerTools(frames: frames, r: r, tolerance: s.tolerance * 100, context: context)
        }

        var result = s
        if !convexTools.isEmpty {
            let tools = try Solid.union(convexTools, context: context)
            result = try Solid.boolean(result, tools, .difference, context: context, toolTag: nil)
        }
        if !concaveTools.isEmpty {
            let tools = try Solid.union(concaveTools, context: context)
            result = try Solid.boolean(result, tools, .union, context: context)
        }
        return OpResult(result)
    }

    static func point(_ p: Vec3) -> String { "(\(formatNumber(p.x)), \(formatNumber(p.y)), \(formatNumber(p.z)))" }

    /// Corner tools: (corner region bounded by the three faces and the three
    /// planes through the sphere centre) minus the sphere.
    static func cornerTools(frames: [(Int, EdgeFrame)], r: Double, tolerance: Double, context: KernelContext) throws -> [Solid] {
        let convex = frames.filter { $0.1.convex }
        // Group edge endpoints that coincide.
        var corners: [(Vec3, [(EdgeFrame, Vec3)])] = []   // vertex, (frame, direction from vertex along edge)
        for (_, f) in convex {
            for (p, w) in [(f.start, f.e), (f.end, -f.e)] {
                if let i = corners.firstIndex(where: { length($0.0 - p) <= tolerance }) {
                    corners[i].1.append((f, w))
                } else {
                    corners.append((p, [(f, w)]))
                }
            }
        }
        var tools: [Solid] = []
        for (v, list) in corners where list.count == 3 {
            // The three distinct face planes.
            var normals: [Vec3] = []
            for (f, _) in list {
                for n in [f.n1, f.n2] where !normals.contains(where: { dot($0, n) > 1 - 1e-9 }) { normals.append(n) }
            }
            guard normals.count == 3 else { continue }
            // Centre: distance r inside each plane.
            let rhs = normals.map { dot($0, v) - r }
            guard let c = solve3(normals, rhs) else { continue }
            let delta = 0.05 * r
            var planes: [(Vec3, Double)] = normals.map { ($0, dot($0, v) + delta) }
            for (_, w) in list { planes.append((w, dot(w, c))) }
            var pts: [Vec3] = []
            for i in 0..<planes.count {
                for j in (i + 1)..<planes.count {
                    for k in (j + 1)..<planes.count {
                        guard let p = solve3([planes[i].0, planes[j].0, planes[k].0], [planes[i].1, planes[j].1, planes[k].1]) else { continue }
                        if planes.allSatisfy({ dot($0.0, p) <= $0.1 + 1e-9 * max(1, r) }) { pts.append(p) }
                    }
                }
            }
            guard pts.count >= 4 else { continue }
            let region = try hull(pts, tags: [], context: context, origin: "round")
            var sphere = try Primitives.sphere(r: r, origin: .center, context: context)
            sphere = try sphere.translated(c).mapFaceInfo { FaceInfo(tags: ["round"], origin: "round", appearance: $0.appearance) }
            tools.append(try Solid.boolean(region, sphere, .difference, context: context, toolTag: nil))
        }
        return tools
    }

    static func solve3(_ n: [Vec3], _ d: [Double]) -> Vec3? {
        let det = dot(n[0], cross(n[1], n[2]))
        guard abs(det) > 1e-12 else { return nil }
        return (cross(n[1], n[2]) * d[0] + cross(n[2], n[0]) * d[1] + cross(n[0], n[1]) * d[2]) / det
    }

    /// Convex hull of points, with one face id for every triangle.
    public static func hull(_ pts: [Vec3], tags: [String], context: KernelContext, origin: String) throws -> Solid {
        let flat = pts.flatMap { [$0.x, $0.y, $0.z] }
        let raw = try BackendHandle.make(flat.withUnsafeBufferPointer { bm_hull_points($0.baseAddress, pts.count) })
        var mesh = try raw.mesh()
        let key = context.newKey()
        mesh.faceIDs = Array(repeating: key, count: mesh.triangleCount)
        return try Solid.fromMesh(mesh, faceInfo: [key: FaceInfo(tags: tags, origin: origin)])
    }

    // MARK: Push

    /// Moves planar faces along their normal, creating flanks (§5.9 push).
    public static func push(_ s: Solid, _ selection: Selection, by distance: Double, context: KernelContext) throws -> OpResult {
        guard selection.kind == .faces else { throw KernelError(.impossible, "push attend une sélection de faces") }
        guard distance != 0 else { return OpResult(s) }
        let ids = try selection.require(on: s)
        let topo = try s.topology()
        var tools: [Solid] = []
        for id in ids {
            let face = topo.faces[id]
            guard face.planar else { throw KernelError(.impossible, "push ne s'applique qu'à des faces planes") }
            let n = face.normal
            let pad = 0.05 * abs(distance)
            // Extrusion interval along n, relative to the face.
            let (lo, hi) = distance > 0 ? (-pad, distance) : (distance, pad)
            let info = s.faceInfo[face.faceID] ?? FaceInfo(tags: [], origin: "push")
            var m = MeshBuilder(context: context, origin: "push")
            let farKey = m.face(info.tags), nearKey = m.face(info.tags), flank = m.face(["push"])
            let far = distance > 0 ? hi : lo
            let near = distance > 0 ? lo : hi
            var map: [Int: (Int32, Int32)] = [:]
            func verts(_ v: Int) -> (Int32, Int32) {
                if let x = map[v] { return x }
                let p = topo.mesh.vertex(v)
                let x = (m.mesh.addVertex(p + n * near), m.mesh.addVertex(p + n * far))
                map[v] = x
                return x
            }
            var directed = Set<UInt64>()
            for t in face.triangles {
                let (a, b, c) = topo.mesh.corners(t)
                for (u, v) in [(a, b), (b, c), (c, a)] { directed.insert(UInt64(u) << 32 | UInt64(v)) }
            }
            for t in face.triangles {
                let (a, b, c) = topo.mesh.corners(t)
                let (a0, a1) = verts(a), (b0, b1) = verts(b), (c0, c1) = verts(c)
                m.mesh.addTriangle(a0, c0, b0, face: nearKey)
                m.mesh.addTriangle(a1, b1, c1, face: farKey)
                for (u, v) in [(a, b), (b, c), (c, a)] where !directed.contains(UInt64(v) << 32 | UInt64(u)) {
                    let (u0, u1) = verts(u), (v0, v1) = verts(v)
                    m.mesh.addTriangle(u0, v0, v1, face: flank)
                    m.mesh.addTriangle(u0, v1, u1, face: flank)
                }
            }
            tools.append(try Solid.fromMesh(m.mesh, faceInfo: m.info))
        }
        let tool = try Solid.union(tools, context: context)
        let result = try Solid.boolean(s, tool, distance > 0 ? .union : .difference, context: context)
        return OpResult(result)
    }

    // MARK: Tags

    /// Adds a tag to the selected faces (new face ids for them).
    public static func tag(_ s: Solid, _ selection: Selection, _ name: String, context: KernelContext) throws -> Solid {
        guard selection.kind == .faces else { throw KernelError(.impossible, "tag attend une sélection de faces") }
        let ids = try selection.require(on: s)
        let topo = try s.topology()
        var newIDs = topo.mesh.faceIDs
        var added: [UInt64: FaceInfo] = [:]
        for id in ids {
            let face = topo.faces[id]
            let k = context.newKey()
            added[k] = (s.faceInfo[face.faceID] ?? FaceInfo(tags: [], origin: "tag")).adding(name)
            for t in face.triangles { newIDs[t] = k }
        }
        return try s.withTriangleFaces(newIDs, info: added)
    }
}
