import Foundation

/// A logical face: connected triangles sharing one face id.
public struct FaceElement: Sendable {
    public var id: Int
    public var faceID: UInt64
    public var triangles: [Int]
    public var area: Double
    /// Area-weighted mean normal (unit).
    public var normal: Vec3
    public var centroid: Vec3
    /// True when every triangle has the same normal.
    public var planar: Bool
    /// Smallest cosine between a triangle normal and `normal`.
    public var minNormalCos: Double
}

/// One mesh edge lying on a boundary between two logical faces.
public struct EdgeSegment: Sendable {
    public var a: Int, b: Int          // vertex indices; a->b is CCW in `leftTri`
    public var leftTri: Int, rightTri: Int
}

/// A logical edge: connected chain of mesh edges between two logical faces.
public struct EdgeElement: Sendable {
    public var id: Int
    public var faces: (Int, Int)
    public var segments: [EdgeSegment]
    public var length: Double
    /// Largest angle between the normals on both sides (radians).
    public var dihedral: Double
    public var convex: Bool
    public var concave: Bool
    public var straight: Bool
    /// Unit direction when straight.
    public var direction: Vec3
    public var start: Vec3
    public var end: Vec3
    public var midpoint: Vec3
}

/// Derived adjacency information for a mesh.
public final class Topology: @unchecked Sendable {
    public let mesh: MeshData
    public let triNormals: [Vec3]
    public let triAreas: [Double]
    public let faces: [FaceElement]
    public let edges: [EdgeElement]
    /// Face element of each triangle.
    public let triFace: [Int]
    public let isClosed: Bool

    /// Edges whose dihedral angle is below this are ignored (coplanar seams).
    public static let flatEdgeAngle = 0.01 * Double.pi / 180

    public init(mesh: MeshData) {
        self.mesh = mesh
        let nt = mesh.triangleCount
        var normals = [Vec3](repeating: .zero, count: nt)
        var areas = [Double](repeating: 0, count: nt)
        for t in 0..<nt {
            let (a, b, c) = mesh.corners(t)
            let n = cross(mesh.vertex(b) - mesh.vertex(a), mesh.vertex(c) - mesh.vertex(a))
            let l = length(n)
            areas[t] = l / 2
            normals[t] = l > 0 ? n / l : .zero
        }
        triNormals = normals
        triAreas = areas

        // Half-edge pairing.
        var halfedges: [UInt64: Int] = [:]   // directed edge -> triangle
        halfedges.reserveCapacity(3 * nt)
        var closed = true
        @inline(__always) func key(_ a: Int, _ b: Int) -> UInt64 { UInt64(a) << 32 | UInt64(b) }
        for t in 0..<nt {
            let (a, b, c) = mesh.corners(t)
            for (u, v) in [(a, b), (b, c), (c, a)] {
                if halfedges[key(u, v)] != nil { closed = false }
                halfedges[key(u, v)] = t
            }
        }

        // Union-find of triangles with equal face id.
        var parent = Array(0..<nt)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        var pairs: [(Int, Int, Int, Int)] = []   // a, b, leftTri, rightTri (a<b canonical)
        pairs.reserveCapacity(3 * nt / 2)
        for t in 0..<nt {
            let (a, b, c) = mesh.corners(t)
            for (u, v) in [(a, b), (b, c), (c, a)] where u < v {
                guard let other = halfedges[key(v, u)] else { closed = false; continue }
                pairs.append((u, v, t, other))
                if mesh.faceIDs[t] == mesh.faceIDs[other] {
                    let ra = find(t), rb = find(other)
                    if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
                }
            }
        }
        isClosed = closed && pairs.count * 2 == 3 * nt

        // Face elements, numbered by (face id, first triangle) for determinism.
        var groups: [Int: [Int]] = [:]
        for t in 0..<nt { groups[find(t), default: []].append(t) }
        let roots = groups.keys.sorted { (mesh.faceIDs[$0], $0) < (mesh.faceIDs[$1], $1) }
        var triFace = [Int](repeating: 0, count: nt)
        var faces: [FaceElement] = []
        for (i, r) in roots.enumerated() {
            let tris = groups[r]!
            var area = 0.0, n = Vec3.zero, c = Vec3.zero
            for t in tris {
                triFace[t] = i
                area += areas[t]
                n += normals[t] * areas[t]
                let (a, b, cc) = mesh.corners(t)
                c += (mesh.vertex(a) + mesh.vertex(b) + mesh.vertex(cc)) / 3 * areas[t]
            }
            let nn = normalize(n)
            var minCos = 1.0
            for t in tris where areas[t] > 0 { minCos = min(minCos, dot(normals[t], nn)) }
            faces.append(FaceElement(id: i, faceID: mesh.faceIDs[r], triangles: tris, area: area, normal: nn,
                                     centroid: area > 0 ? c / area : c, planar: minCos > 1 - 1e-9, minNormalCos: minCos))
        }
        self.triFace = triFace
        self.faces = faces

        // Edge elements: boundaries between face elements, grouped by face
        // pair, split into vertex-connected chains.
        var byPair: [UInt64: [EdgeSegment]] = [:]
        for (a, b, t1, t2) in pairs {
            let f1 = triFace[t1], f2 = triFace[t2]
            if f1 == f2 { continue }
            if angleBetween(normals[t1], normals[t2]) < Topology.flatEdgeAngle { continue }
            // Orient so that the left triangle belongs to the smaller face index.
            let seg: EdgeSegment
            if f1 < f2 {
                seg = EdgeSegment(a: a, b: b, leftTri: t1, rightTri: t2)
            } else {
                seg = EdgeSegment(a: b, b: a, leftTri: t2, rightTri: t1)
            }
            byPair[UInt64(min(f1, f2)) << 32 | UInt64(max(f1, f2)), default: []].append(seg)
        }
        var edges: [EdgeElement] = []
        for pk in byPair.keys.sorted() {
            let segs = byPair[pk]!
            // Connected components over shared vertices.
            var vparent: [Int: Int] = [:]
            func vfind(_ x: Int) -> Int {
                var x = x
                while let p = vparent[x], p != x { x = p }
                return x
            }
            for s in segs {
                if vparent[s.a] == nil { vparent[s.a] = s.a }
                if vparent[s.b] == nil { vparent[s.b] = s.b }
                let ra = vfind(s.a), rb = vfind(s.b)
                if ra != rb { vparent[max(ra, rb)] = min(ra, rb) }
            }
            var comps: [Int: [EdgeSegment]] = [:]
            for s in segs { comps[vfind(s.a), default: []].append(s) }
            for root in comps.keys.sorted() {
                let cs = comps[root]!
                edges.append(Topology.makeEdge(id: edges.count, faces: (Int(pk >> 32), Int(pk & 0xffff_ffff)),
                                               segments: cs, mesh: mesh, normals: normals))
            }
        }
        self.edges = edges
    }

    private static func makeEdge(id: Int, faces: (Int, Int), segments: [EdgeSegment], mesh: MeshData, normals: [Vec3]) -> EdgeElement {
        var len = 0.0, dihedral = 0.0
        var allConvex = true, allConcave = true
        var longest = (0.0, Vec3.zero, Vec3.zero)
        for s in segments {
            let pa = mesh.vertex(s.a), pb = mesh.vertex(s.b)
            let l = length(pb - pa)
            len += l
            if l > longest.0 { longest = (l, pa, pb) }
            let n1 = normals[s.leftTri], n2 = normals[s.rightTri]
            dihedral = max(dihedral, angleBetween(n1, n2))
            // Third vertex of the right triangle relative to the left plane.
            let (x, y, z) = mesh.corners(s.rightTri)
            let third = [x, y, z].first { $0 != s.a && $0 != s.b } ?? x
            let side = dot(n1, mesh.vertex(third) - pa)
            if side < 0 { allConcave = false } else { allConvex = false }
        }
        let dir = normalize(longest.2 - longest.1)
        var straight = true
        var tmin = Double.infinity, tmax = -Double.infinity
        let origin = longest.1
        let tol = max(1e-9, 1e-7 * len)
        for s in segments {
            for v in [s.a, s.b] {
                let p = mesh.vertex(v)
                let t = dot(p - origin, dir)
                tmin = min(tmin, t); tmax = max(tmax, t)
                if length(p - origin - dir * t) > tol { straight = false }
            }
        }
        let start = origin + dir * tmin, end = origin + dir * tmax
        var mid = Vec3.zero
        for s in segments { mid += (mesh.vertex(s.a) + mesh.vertex(s.b)) / 2 * length(mesh.vertex(s.b) - mesh.vertex(s.a)) }
        mid = len > 0 ? mid / len : origin
        return EdgeElement(id: id, faces: faces, segments: segments, length: len, dihedral: dihedral,
                           convex: allConvex, concave: allConcave, straight: straight, direction: dir,
                           start: straight ? start : origin, end: straight ? end : origin, midpoint: straight ? (start + end) / 2 : mid)
    }

    /// Vertices of a face element.
    public func vertices(ofFace f: Int) -> [Vec3] {
        var seen = Set<Int>()
        var out: [Vec3] = []
        for t in faces[f].triangles {
            let (a, b, c) = mesh.corners(t)
            for v in [a, b, c] where seen.insert(v).inserted { out.append(mesh.vertex(v)) }
        }
        return out
    }
}
