import Foundation
import BurinKernel

/// Triangles sharing one appearance, with per-vertex normals (model units, Z up).
public struct ExportGroup: Sendable {
    public var appearance: Appearance
    public var positions: [Double]
    public var normals: [Double]
    public var indices: [UInt32]
}

public struct ExportMesh: Sendable {
    public var name: String
    public var groups: [ExportGroup]
    /// Flat triangles of the whole mesh (for STL): 9 doubles per triangle.
    public var triangles: [Double]
}

/// Scene tree handed to the writers. Lengths are in millimetres.
public final class ExportNode: @unchecked Sendable {
    public let name: String
    public let mesh: ExportMesh?
    public let children: [ExportNode]

    public init(name: String, mesh: ExportMesh?, children: [ExportNode] = []) {
        self.name = name
        self.mesh = mesh
        self.children = children
    }

    public var allMeshes: [ExportMesh] { (mesh.map { [$0] } ?? []) + children.flatMap(\.allMeshes) }
}

public enum ExportError: Error, CustomStringConvertible {
    case unsupportedFormat(String)
    case io(String)

    public var description: String {
        switch self {
        case .unsupportedFormat(let f): return "format d'export non pris en charge : \(f)"
        case .io(let m): return m
        }
    }
}

public enum MeshExport {
    /// Smoothing threshold between triangles of the same logical face.
    public static let creaseAngle = 40.0 * Double.pi / 180

    /// Converts a solid: one group per appearance, normals averaged inside a
    /// logical face across angles below the crease angle.
    public static func mesh(name: String, solid: Solid) throws -> ExportMesh {
        let topo = try solid.topology()
        let m = topo.mesh
        let nt = m.triangleCount
        // Triangles incident to each vertex.
        var incident = [[Int]](repeating: [], count: m.vertexCount)
        for t in 0..<nt {
            let (a, b, c) = m.corners(t)
            incident[a].append(t); incident[b].append(t); incident[c].append(t)
        }
        let cosCrease = cos(creaseAngle)
        var groupIndex: [Appearance: Int] = [:]
        var groups: [ExportGroup] = []
        var vertexMaps: [[VertexKey: UInt32]] = []
        var flat: [Double] = []
        flat.reserveCapacity(9 * nt)
        for t in 0..<nt {
            let look = solid.faceInfo[m.faceIDs[t]]?.appearance ?? .default
            let g: Int
            if let x = groupIndex[look] {
                g = x
            } else {
                g = groups.count
                groupIndex[look] = g
                groups.append(ExportGroup(appearance: look, positions: [], normals: [], indices: []))
                vertexMaps.append([:])
            }
            let (a, b, c) = m.corners(t)
            let nT = topo.triNormals[t]
            for v in [a, b, c] {
                var n = Vec3.zero
                for o in incident[v] where m.faceIDs[o] == m.faceIDs[t] && dot(topo.triNormals[o], nT) >= cosCrease {
                    n += topo.triNormals[o] * topo.triAreas[o]
                }
                n = length(n) > 0 ? normalize(n) : nT
                let key = VertexKey(vertex: v, normal: SIMD3<Int64>(Int64((n.x * 1e6).rounded()), Int64((n.y * 1e6).rounded()), Int64((n.z * 1e6).rounded())))
                if let idx = vertexMaps[g][key] {
                    groups[g].indices.append(idx)
                } else {
                    let idx = UInt32(groups[g].positions.count / 3)
                    let p = m.vertex(v)
                    groups[g].positions += [p.x, p.y, p.z]
                    groups[g].normals += [n.x, n.y, n.z]
                    groups[g].indices.append(idx)
                    vertexMaps[g][key] = idx
                }
                let p = m.vertex(v)
                flat += [p.x, p.y, p.z]
            }
        }
        return ExportMesh(name: name, groups: groups, triangles: flat)
    }

    struct VertexKey: Hashable {
        var vertex: Int
        var normal: SIMD3<Int64>
    }
}

/// Appends little-endian binary values.
struct BinaryWriter {
    var data = [UInt8]()
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func pad(to multiple: Int, with byte: UInt8 = 0) {
        while data.count % multiple != 0 { data.append(byte) }
    }
}
