#if canImport(ModelIO)
import Foundation
import ModelIO
import BurinIO
import BurinKernel
import BurinSession

/// USDZ export through Model I/O (lot 1), registered as a platform writer.
public enum AppleExport {
    public static func register() {
        BurinSession.platformWriters["usdz"] = { nodes, url in try writeUSDZ(nodes, to: url) }
        BurinSession.platformWriters["usda"] = { nodes, url in try writeUSDZ(nodes, to: url) }
        BurinSession.platformWriters["usdc"] = { nodes, url in try writeUSDZ(nodes, to: url) }
    }

    static func mdlMaterial(_ a: Appearance) -> MDLMaterial {
        let m = MDLMaterial(name: a.name, scatteringFunction: MDLPhysicallyPlausibleScatteringFunction())
        m.setProperty(MDLMaterialProperty(name: "baseColor", semantic: .baseColor,
                                          float4: SIMD4<Float>(Float(a.color.x), Float(a.color.y), Float(a.color.z), Float(a.color.w))))
        m.setProperty(MDLMaterialProperty(name: "metallic", semantic: .metallic, float: Float(a.metal)))
        m.setProperty(MDLMaterialProperty(name: "roughness", semantic: .roughness, float: Float(a.rough)))
        if a.color.w < 1 { m.setProperty(MDLMaterialProperty(name: "opacity", semantic: .opacity, float: Float(a.color.w))) }
        if let e = a.emissive {
            m.setProperty(MDLMaterialProperty(name: "emission", semantic: .emission, float3: SIMD3<Float>(Float(e.x), Float(e.y), Float(e.z))))
        }
        return m
    }

    /// Model I/O mesh in metres, Y up.
    static func mdlMesh(_ mesh: ExportMesh, allocator: MDLMeshBufferDataAllocator) -> MDLMesh {
        var vertices: [Float] = []
        var submeshes: [MDLSubmesh] = []
        var base: UInt32 = 0
        for g in mesh.groups {
            for i in stride(from: 0, to: g.positions.count, by: 3) {
                vertices += [Float(g.positions[i] / 1000), Float(g.positions[i + 2] / 1000), Float(-g.positions[i + 1] / 1000),
                             Float(g.normals[i]), Float(g.normals[i + 2]), Float(-g.normals[i + 1])]
            }
            let idx = g.indices.map { $0 + base }
            let data = idx.withUnsafeBufferPointer { Data(buffer: $0) }
            let buffer = allocator.newBuffer(with: data, type: .index)
            submeshes.append(MDLSubmesh(indexBuffer: buffer, indexCount: idx.count, indexType: .uInt32, geometryType: .triangles,
                                        material: mdlMaterial(g.appearance)))
            base += UInt32(g.positions.count / 3)
        }
        let vdata = vertices.withUnsafeBufferPointer { Data(buffer: $0) }
        let vbuf = allocator.newBuffer(with: vdata, type: .vertex)
        let desc = MDLVertexDescriptor()
        desc.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        desc.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        desc.layouts[0] = MDLVertexBufferLayout(stride: 24)
        let m = MDLMesh(vertexBuffer: vbuf, vertexCount: Int(base), descriptor: desc, submeshes: submeshes)
        m.name = mesh.name
        return m
    }

    /// USDZ: the scene is written as USDC by Model I/O, then packaged in a
    /// stored ZIP with 64-byte alignment.
    public static func writeUSDZ(_ nodes: [ExportNode], to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        if ext == "usdz" {
            // The root prim takes the file name: keep the target's base name.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burin-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let tmp = dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent).appendingPathExtension("usdc")
            try writeUSDZ(nodes, to: tmp)
            guard let data = FileManager.default.contents(atPath: tmp.path) else {
                throw ExportError.io("export usdz impossible : fichier intermédiaire illisible")
            }
            var zip = ZipWriter(alignment: 64)
            zip.add(url.deletingPathExtension().lastPathComponent + ".usdc", Array(data))
            try Data(zip.finish()).write(to: url)
            return
        }
        guard MDLAsset.canExportFileExtension(ext) else {
            throw ExportError.unsupportedFormat("\(ext) (Model I/O ne sait pas l'écrire sur ce système)")
        }
        let allocator = MDLMeshBufferDataAllocator()
        let asset = MDLAsset(bufferAllocator: allocator)
        func object(_ n: ExportNode) -> MDLObject {
            let o: MDLObject = n.mesh.map { mdlMesh($0, allocator: allocator) } ?? MDLObject()
            o.name = n.name
            for c in n.children { o.addChild(object(c)) }
            return o
        }
        for n in nodes { asset.add(object(n)) }
        do {
            try asset.export(to: url)
        } catch {
            throw ExportError.io("export \(ext) impossible : \(error.localizedDescription)")
        }
    }
}
#endif
