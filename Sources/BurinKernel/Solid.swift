import Foundation

/// Indexed triangle mesh with one face id per triangle (K1).
public struct MeshData: Sendable, Equatable {
    public var positions: [Double]   // xyz per vertex
    public var triangles: [Int32]    // 3 indices per triangle, CCW from outside
    public var faceIDs: [UInt64]     // one per triangle

    public init(positions: [Double] = [], triangles: [Int32] = [], faceIDs: [UInt64] = []) {
        self.positions = positions
        self.triangles = triangles
        self.faceIDs = faceIDs
    }

    public var vertexCount: Int { positions.count / 3 }
    public var triangleCount: Int { triangles.count / 3 }

    @inlinable public func vertex(_ i: Int) -> Vec3 {
        Vec3(positions[3 * i], positions[3 * i + 1], positions[3 * i + 2])
    }

    @inlinable public func corners(_ t: Int) -> (Int, Int, Int) {
        (Int(triangles[3 * t]), Int(triangles[3 * t + 1]), Int(triangles[3 * t + 2]))
    }

    public mutating func addVertex(_ p: Vec3) -> Int32 {
        positions.append(p.x); positions.append(p.y); positions.append(p.z)
        return Int32(positions.count / 3 - 1)
    }

    public mutating func addTriangle(_ a: Int32, _ b: Int32, _ c: Int32, face: UInt64) {
        triangles.append(a); triangles.append(b); triangles.append(c)
        faceIDs.append(face)
    }

    /// Signed volume (divergence theorem); positive for outward orientation.
    public var signedVolume: Double {
        var v = 0.0
        for t in 0..<triangleCount {
            let (a, b, c) = corners(t)
            v += dot(vertex(a), cross(vertex(b), vertex(c)))
        }
        return v / 6
    }

    public mutating func flip() {
        for t in 0..<triangleCount { triangles.swapAt(3 * t + 1, 3 * t + 2) }
    }
}

/// PBR appearance attached to faces.
public struct Appearance: Hashable, Sendable {
    public var name: String
    public var color: SIMD4<Double>
    public var metal: Double
    public var rough: Double
    public var emissive: SIMD3<Double>?

    public init(name: String, color: SIMD4<Double>, metal: Double = 0, rough: Double = 0.5, emissive: SIMD3<Double>? = nil) {
        self.name = name
        self.color = color
        self.metal = metal
        self.rough = rough
        self.emissive = emissive
    }

    public static let `default` = Appearance(name: "default", color: SIMD4(0.75, 0.75, 0.78, 1), metal: 0, rough: 0.5)
}

/// Metadata of one logical face (all triangles sharing a face id).
public struct FaceInfo: Hashable, Sendable {
    /// Sorted, without duplicates.
    public private(set) var tags: [String]
    /// Primitive or operation that created the face (provenance).
    public var origin: String
    public var appearance: Appearance?

    public init(tags: [String], origin: String, appearance: Appearance? = nil) {
        self.tags = Array(Set(tags)).sorted()
        self.origin = origin
        self.appearance = appearance
    }

    public func adding(_ tag: String) -> FaceInfo {
        var f = self
        if !f.tags.contains(tag) { f.tags = (f.tags + [tag]).sorted() }
        return f
    }
}

/// Evaluation-wide settings and deterministic face-id allocator.
public final class KernelContext: @unchecked Sendable {
    public var chord: Double        // max chord deviation, model units (mm)
    public var maxAngle: Double     // max angle between facets, radians
    // Ids start high so they never collide with ids the backend assigns itself,
    // and stay below 2^31 because the backend stores them as 32-bit ints.
    private var nextKey: UInt64 = 1 << 30

    public init(chord: Double = 0.1, maxAngle: Double = 6 * .pi / 180) {
        self.chord = chord
        self.maxAngle = maxAngle
    }

    public func newKey() -> UInt64 {
        defer { nextKey += 1 }
        return nextKey
    }

    /// Number of segments for a full circle of radius r (K7): depends only on
    /// r and the settings, rounded up to a multiple of 4 so that circles keep
    /// points on both principal axes.
    public func segments(radius r: Double) -> Int {
        guard r > 0 else { return 4 }
        var step = maxAngle
        if chord < r { step = min(step, 2 * acos(1 - chord / r)) }
        let n = Int((2 * .pi / step - 1e-9).rounded(.up))
        return max(8, ((n + 3) / 4) * 4)
    }

    /// Segments for an arc of the given sweep.
    public func segments(radius r: Double, sweep: Double) -> Int {
        let full = segments(radius: r)
        return max(1, Int((Double(full) * abs(sweep) / (2 * .pi) - 1e-9).rounded(.up)))
    }
}

/// An immutable solid: a closed oriented 2-manifold plus per-face metadata.
public final class Solid: @unchecked Sendable {
    let backend: BackendHandle
    /// Metadata keyed by face id. May contain ids no longer present in the mesh.
    public let faceInfo: [UInt64: FaceInfo]

    private let lock = NSLock()
    private var cachedMesh: MeshData?
    private var cachedTopology: Topology?

    init(backend: BackendHandle, faceInfo: [UInt64: FaceInfo]) {
        self.backend = backend
        self.faceInfo = faceInfo
    }

    /// Builds a solid from a mesh whose face ids all have metadata.
    public static func fromMesh(_ mesh: MeshData, faceInfo: [UInt64: FaceInfo]) throws -> Solid {
        var m = mesh
        if m.signedVolume < 0 { m.flip() }
        return Solid(backend: try BackendHandle.fromMesh(m), faceInfo: faceInfo)
    }

    public static let empty = Solid(backend: .empty(), faceInfo: [:])

    // MARK: Measures

    public var isEmpty: Bool { backend.isEmpty }
    public var triangleCount: Int { backend.triangleCount }
    public var volume: Double { backend.volume }
    public var area: Double { backend.area }
    /// Number of through holes, summed over components: c − χ/2 (the
    /// backend returns 1 − χ/2 for the whole mesh).
    public var genus: Int { isEmpty ? 0 : backend.genus + componentCount - 1 }
    public var componentCount: Int { backend.componentCount }
    public var bbox: BBox { backend.bbox }

    /// Global geometric tolerance (E5): relative to the part size.
    public var tolerance: Double { max(backend.tolerance, 1e-9 * max(1, bbox.diagonal)) }

    /// Minimal distance between two solids; negative when they overlap, with
    /// the depth estimated from the overlap's bounding box.
    public func clearance(to other: Solid) throws -> Double {
        let inter = try backend.boolean(other.backend, .intersect)
        if !inter.isEmpty && inter.volume > 1e-12 {
            let s = inter.bbox.size
            return -min(s.x, s.y, s.z)
        }
        let search = bbox.union(other.bbox).diagonal
        return backend.minGap(other.backend, search: search)
    }

    public func mesh() throws -> MeshData {
        lock.lock(); defer { lock.unlock() }
        if let m = cachedMesh { return m }
        let m = try backend.mesh()
        cachedMesh = m
        return m
    }

    public func topology() throws -> Topology {
        let m = try mesh()
        lock.lock(); defer { lock.unlock() }
        if let t = cachedTopology { return t }
        let t = Topology(mesh: m)
        cachedTopology = t
        return t
    }

    /// Face ids present in the mesh, sorted.
    public func presentFaceIDs() throws -> [UInt64] {
        Array(Set(try mesh().faceIDs)).sorted()
    }

    // MARK: Transformations

    public func transformed(_ a: Affine) throws -> Solid {
        Solid(backend: try backend.transform(a), faceInfo: faceInfo)
    }

    public func translated(_ v: Vec3) throws -> Solid { try transformed(.translation(v)) }

    // MARK: Booleans

    public enum BooleanOp: Sendable { case union, difference, intersection }

    /// Boolean with tag propagation: tags of both operands survive; faces
    /// brought by the tool of a difference get the extra tag `cut`.
    public static func boolean(_ a: Solid, _ b: Solid, _ op: BooleanOp, context: KernelContext, toolTag: String? = "cut") throws -> Solid {
        var b = b
        let shared = Set(a.faceInfo.keys).intersection(b.faceInfo.keys)
        let conflicting = shared.contains { a.faceInfo[$0] != b.faceInfo[$0] }
        if (op == .difference && !shared.isEmpty) || conflicting {
            b = try b.rekeyed(context: context)
        }
        var info = a.faceInfo
        for (k, v) in b.faceInfo {
            info[k] = (op == .difference && toolTag != nil) ? v.adding(toolTag!) : v
        }
        let backendOp: BackendHandle.Op = op == .union ? .add : (op == .difference ? .subtract : .intersect)
        return Solid(backend: try a.backend.boolean(b.backend, backendOp), faceInfo: info)
    }

    /// N-ary union (single backend batch).
    public static func union(_ list: [Solid], context: KernelContext) throws -> Solid {
        if list.isEmpty { return .empty }
        if list.count == 1 { return list[0] }
        var seen: [UInt64: FaceInfo] = [:]
        var parts: [Solid] = []
        for s in list {
            var s = s
            if s.faceInfo.contains(where: { k, v in seen[k].map { $0 != v } ?? false }) {
                s = try s.rekeyed(context: context)
            }
            seen.merge(s.faceInfo) { a, _ in a }
            parts.append(s)
        }
        return Solid(backend: try BackendHandle.batch(parts.map { $0.backend }, .add), faceInfo: seen)
    }

    /// Same geometry, fresh face ids (metadata copied).
    public func rekeyed(context: KernelContext) throws -> Solid {
        var mapping: [UInt64: UInt64] = [:]
        for k in faceInfo.keys.sorted() { mapping[k] = context.newKey() }
        return try remapped(mapping)
    }

    /// Rebuilds the solid with face ids replaced per triangle.
    func remapped(_ mapping: [UInt64: UInt64], info overrides: [UInt64: FaceInfo] = [:]) throws -> Solid {
        var m = try mesh()
        m.faceIDs = m.faceIDs.map { mapping[$0] ?? $0 }
        var info: [UInt64: FaceInfo] = [:]
        for (old, v) in faceInfo { info[mapping[old] ?? old] = v }
        for (k, v) in overrides { info[k] = v }
        return Solid(backend: try BackendHandle.fromMesh(m), faceInfo: info)
    }

    /// Rebuilds with new face ids for some triangles.
    public func withTriangleFaces(_ newIDs: [UInt64], info added: [UInt64: FaceInfo]) throws -> Solid {
        var m = try mesh()
        m.faceIDs = newIDs
        let present = Set(newIDs)
        var info = faceInfo.filter { present.contains($0.key) }
        for (k, v) in added { info[k] = v }
        return Solid(backend: try BackendHandle.fromMesh(m), faceInfo: info)
    }

    /// Returns a copy with face metadata changed (geometry shared).
    public func mapFaceInfo(_ f: (FaceInfo) -> FaceInfo) -> Solid {
        Solid(backend: backend, faceInfo: faceInfo.mapValues(f))
    }

    public func split(normal: Vec3, offset: Double) throws -> (below: Solid, above: Solid) {
        let (b, a) = try backend.split(normal: normal, offset: offset)
        return (Solid(backend: b, faceInfo: faceInfo), Solid(backend: a, faceInfo: faceInfo))
    }

    /// Checks invariant K2 (closed, oriented, positive volume).
    public func validate() throws {
        if isEmpty { return }
        if !(volume > 0) {
            throw KernelError(.invalidResult, "volume non positif (\(volume))")
        }
        let topo = try topology()
        if !topo.isClosed {
            throw KernelError(.invalidResult, "maillage non fermé ou non variété")
        }
    }
}
