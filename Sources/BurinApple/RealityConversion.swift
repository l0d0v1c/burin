#if canImport(RealityKit)
import Foundation
import RealityKit
import BurinIO
import BurinKernel

/// Converts exported meshes to RealityKit entities (P1): metres, Y up,
/// one `PhysicallyBasedMaterial` per appearance.
@MainActor
public enum RealityConversion {
    public static func material(_ a: Appearance) -> PhysicallyBasedMaterial {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: .init(red: CGFloat(a.color.x), green: CGFloat(a.color.y), blue: CGFloat(a.color.z), alpha: 1))
        m.metallic = .init(floatLiteral: Float(a.metal))
        m.roughness = .init(floatLiteral: Float(a.rough))
        if a.color.w < 1 { m.blending = .transparent(opacity: .init(floatLiteral: Float(a.color.w))) }
        if let e = a.emissive {
            m.emissiveColor = .init(color: .init(red: CGFloat(e.x), green: CGFloat(e.y), blue: CGFloat(e.z), alpha: 1))
            m.emissiveIntensity = 1
        }
        return m
    }

    public static func meshResource(_ mesh: ExportMesh) throws -> (MeshResource, [any RealityKit.Material]) {
        var descriptors: [MeshDescriptor] = []
        var materials: [any RealityKit.Material] = []
        for (i, g) in mesh.groups.enumerated() {
            var d = MeshDescriptor(name: "\(mesh.name)-\(i)")
            var pos: [SIMD3<Float>] = [], nor: [SIMD3<Float>] = []
            for k in stride(from: 0, to: g.positions.count, by: 3) {
                pos.append(SIMD3(Float(g.positions[k] / 1000), Float(g.positions[k + 2] / 1000), Float(-g.positions[k + 1] / 1000)))
                nor.append(SIMD3(Float(g.normals[k]), Float(g.normals[k + 2]), Float(-g.normals[k + 1])))
            }
            d.positions = MeshBuffers.Positions(pos)
            d.normals = MeshBuffers.Normals(nor)
            d.primitives = .triangles(g.indices)
            d.materials = .allFaces(UInt32(i))
            descriptors.append(d)
            materials.append(material(g.appearance))
        }
        return (try MeshResource.generate(from: descriptors), materials)
    }

    /// Entity tree mirroring the scene hierarchy.
    public static func entity(_ node: ExportNode) throws -> Entity {
        let e: Entity
        if let m = node.mesh, !m.groups.isEmpty {
            let (res, mats) = try meshResource(m)
            e = ModelEntity(mesh: res, materials: mats)
        } else {
            e = Entity()
        }
        e.name = node.name
        for c in node.children { e.addChild(try entity(c)) }
        return e
    }
}
#endif
