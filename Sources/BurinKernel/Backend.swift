import CManifold

/// Owns one backend solid. This type stays internal (requirement A3): the rest
/// of the engine only manipulates `Solid`.
final class BackendHandle: @unchecked Sendable {
    let ptr: OpaquePointer

    init(_ ptr: OpaquePointer) { self.ptr = ptr }
    deinit { bm_free(ptr) }

    static func make(_ ptr: OpaquePointer?) throws -> BackendHandle {
        guard let ptr else { throw KernelError(.invalidResult, "le moteur géométrique a échoué") }
        let h = BackendHandle(ptr)
        let st = bm_status(ptr)
        if st != 0 { throw KernelError(.invalidResult, "résultat géométrique invalide (statut \(st))") }
        return h
    }

    static func empty() -> BackendHandle { BackendHandle(bm_empty()) }

    static func fromMesh(_ mesh: MeshData) throws -> BackendHandle {
        var status: Int32 = 0
        let tris = mesh.triangles.map { UInt64($0) }
        let ptr = mesh.positions.withUnsafeBufferPointer { pos in
            tris.withUnsafeBufferPointer { t in
                mesh.faceIDs.withUnsafeBufferPointer { f in
                    bm_from_mesh(pos.baseAddress, mesh.vertexCount, t.baseAddress, mesh.triangleCount, f.baseAddress, &status)
                }
            }
        }
        guard let ptr else {
            throw KernelError(.invalidResult, "maillage refusé par le moteur (statut \(status))")
        }
        return BackendHandle(ptr)
    }

    enum Op: Int32 { case add = 0, subtract = 1, intersect = 2 }

    func boolean(_ other: BackendHandle, _ op: Op) throws -> BackendHandle {
        try .make(bm_boolean(ptr, other.ptr, op.rawValue))
    }

    static func batch(_ list: [BackendHandle], _ op: Op) throws -> BackendHandle {
        let ptrs: [OpaquePointer?] = list.map { $0.ptr }
        let r = ptrs.withUnsafeBufferPointer { bm_batch($0.baseAddress, list.count, op.rawValue) }
        let h = try make(r)
        withExtendedLifetime(list) {}
        return h
    }

    func transform(_ a: Affine) throws -> BackendHandle {
        let m = a.columnMajor
        return try .make(m.withUnsafeBufferPointer { bm_transform(ptr, $0.baseAddress) })
    }

    func split(normal: Vec3, offset: Double) throws -> (below: BackendHandle, above: BackendHandle) {
        var below: OpaquePointer?
        var above: OpaquePointer?
        let n = [normal.x, normal.y, normal.z]
        n.withUnsafeBufferPointer { bm_split_plane(ptr, $0.baseAddress, offset, &below, &above) }
        return (try .make(below), try .make(above))
    }

    func hull() throws -> BackendHandle { try .make(bm_hull(ptr)) }

    var isEmpty: Bool { bm_is_empty(ptr) != 0 }
    var triangleCount: Int { bm_num_tri(ptr) }
    var volume: Double { bm_volume(ptr) }
    var area: Double { bm_area(ptr) }
    var genus: Int { Int(bm_genus(ptr)) }
    var componentCount: Int { bm_num_components(ptr) }
    var tolerance: Double { bm_tolerance(ptr) }

    var bbox: BBox {
        if isEmpty { return .empty }
        var b = [Double](repeating: 0, count: 6)
        b.withUnsafeMutableBufferPointer { bm_bbox(ptr, $0.baseAddress) }
        return BBox(min: Vec3(b[0], b[1], b[2]), max: Vec3(b[3], b[4], b[5]))
    }

    func minGap(_ other: BackendHandle, search: Double) -> Double {
        bm_min_gap(ptr, other.ptr, search)
    }

    func mesh() throws -> MeshData {
        guard let m = bm_get_mesh(ptr) else { throw KernelError(.invalidResult, "lecture du maillage impossible") }
        defer { bm_mesh_free(m) }
        let nv = bm_mesh_vert_count(m), nt = bm_mesh_tri_count(m)
        var pos = [Double](repeating: 0, count: 3 * nv)
        var tris = [UInt64](repeating: 0, count: 3 * nt)
        var ids = [UInt64](repeating: 0, count: nt)
        pos.withUnsafeMutableBufferPointer { p in
            tris.withUnsafeMutableBufferPointer { t in
                ids.withUnsafeMutableBufferPointer { f in
                    bm_mesh_copy(m, p.baseAddress, t.baseAddress, f.baseAddress)
                }
            }
        }
        return MeshData(positions: pos, triangles: tris.map { Int32(truncatingIfNeeded: $0) }, faceIDs: ids)
    }
}
