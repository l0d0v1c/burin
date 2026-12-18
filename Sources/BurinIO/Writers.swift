import Foundation
import BurinKernel

/// STL binary: all meshes merged, millimetres.
public enum STLWriter {
    public static func write(_ meshes: [ExportMesh], header: String = "Burin") -> [UInt8] {
        var w = BinaryWriter()
        var h = Array(header.utf8.prefix(80))
        h += [UInt8](repeating: 0x20, count: 80 - h.count)
        w.bytes(h)
        let count = meshes.reduce(0) { $0 + $1.triangles.count / 9 }
        w.u32(UInt32(count))
        for m in meshes {
            let t = m.triangles
            for i in stride(from: 0, to: t.count, by: 9) {
                let a = Vec3(t[i], t[i + 1], t[i + 2]), b = Vec3(t[i + 3], t[i + 4], t[i + 5]), c = Vec3(t[i + 6], t[i + 7], t[i + 8])
                let n = normalize(cross(b - a, c - a))
                for v in [n, a, b, c] { w.f32(Float(v.x)); w.f32(Float(v.y)); w.f32(Float(v.z)) }
                w.u16(0)
            }
        }
        return w.data
    }
}

/// Wavefront OBJ + MTL, millimetres, Z up.
public enum OBJWriter {
    public static func write(_ meshes: [ExportMesh], mtlName: String) -> (obj: String, mtl: String) {
        var obj = "# Burin\nmtllib \(mtlName)\n"
        var mtl = "# Burin\n"
        var materials: [String: Appearance] = [:]
        var base = 1
        for m in meshes {
            obj += "o \(sanitize(m.name))\n"
            for g in m.groups {
                let matName = sanitize(g.appearance.name)
                materials[matName] = g.appearance
                for i in stride(from: 0, to: g.positions.count, by: 3) {
                    obj += "v \(num(g.positions[i])) \(num(g.positions[i + 1])) \(num(g.positions[i + 2]))\n"
                }
                for i in stride(from: 0, to: g.normals.count, by: 3) {
                    obj += "vn \(num(g.normals[i])) \(num(g.normals[i + 1])) \(num(g.normals[i + 2]))\n"
                }
                obj += "usemtl \(matName)\n"
                for i in stride(from: 0, to: g.indices.count, by: 3) {
                    let a = Int(g.indices[i]) + base, b = Int(g.indices[i + 1]) + base, c = Int(g.indices[i + 2]) + base
                    obj += "f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n"
                }
                base += g.positions.count / 3
            }
        }
        for name in materials.keys.sorted() {
            let a = materials[name]!
            mtl += "newmtl \(name)\n"
            mtl += "Kd \(num(a.color.x)) \(num(a.color.y)) \(num(a.color.z))\n"
            mtl += "d \(num(a.color.w))\n"
            mtl += "Ns \(num((1 - a.rough) * 1000))\n"
            mtl += "Pr \(num(a.rough))\nPm \(num(a.metal))\n"
            if let e = a.emissive { mtl += "Ke \(num(e.x)) \(num(e.y)) \(num(e.z))\n" }
            mtl += "illum 2\n"
        }
        return (obj, mtl)
    }

    static func sanitize(_ s: String) -> String {
        String(s.map { $0.isWhitespace || $0 == "#" ? "_" : $0 })
    }

    static func num(_ x: Double) -> String {
        let s = String(format: "%.9g", x)
        return s == "-0" ? "0" : s
    }
}

/// glTF 2.0 binary (GLB): metres, Y up, hierarchy and PBR materials.
public enum GLBWriter {
    public static func write(_ root: [ExportNode]) throws -> [UInt8] {
        var bin = BinaryWriter()
        var accessors: [[String: Any]] = []
        var bufferViews: [[String: Any]] = []
        var meshes: [[String: Any]] = []
        var materials: [[String: Any]] = []
        var materialIndex: [Appearance: Int] = [:]
        var nodes: [[String: Any]] = []

        func addView(_ bytes: [UInt8], target: Int) -> Int {
            bin.pad(to: 4)
            let offset = bin.data.count
            bin.bytes(bytes)
            bufferViews.append(["buffer": 0, "byteOffset": offset, "byteLength": bytes.count, "target": target])
            return bufferViews.count - 1
        }

        func material(_ a: Appearance) -> Int {
            if let i = materialIndex[a] { return i }
            var pbr: [String: Any] = [
                "baseColorFactor": [a.color.x, a.color.y, a.color.z, a.color.w],
                "metallicFactor": a.metal,
                "roughnessFactor": a.rough,
            ]
            var m: [String: Any] = ["name": a.name, "pbrMetallicRoughness": pbr, "doubleSided": false]
            if a.color.w < 1 { m["alphaMode"] = "BLEND" }
            if let e = a.emissive { m["emissiveFactor"] = [e.x, e.y, e.z] }
            materials.append(m)
            materialIndex[a] = materials.count - 1
            return materials.count - 1
        }

        func addMesh(_ mesh: ExportMesh) -> Int {
            var primitives: [[String: Any]] = []
            for g in mesh.groups {
                var pos = BinaryWriter(), nor = BinaryWriter(), idx = BinaryWriter()
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                for i in stride(from: 0, to: g.positions.count, by: 3) {
                    // Z up (mm) -> Y up (m): (x, y, z) -> (x, z, -y).
                    let p = SIMD3<Float>(Float(g.positions[i] / 1000), Float(g.positions[i + 2] / 1000), Float(-g.positions[i + 1] / 1000))
                    lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
                    pos.f32(p.x); pos.f32(p.y); pos.f32(p.z)
                    nor.f32(Float(g.normals[i])); nor.f32(Float(g.normals[i + 2])); nor.f32(Float(-g.normals[i + 1]))
                }
                for v in g.indices { idx.u32(v) }
                let count = g.positions.count / 3
                let pv = addView(pos.data, target: 34962)
                accessors.append(["bufferView": pv, "componentType": 5126, "count": count, "type": "VEC3",
                                  "min": [lo.x, lo.y, lo.z], "max": [hi.x, hi.y, hi.z]])
                let pa = accessors.count - 1
                let nv = addView(nor.data, target: 34962)
                accessors.append(["bufferView": nv, "componentType": 5126, "count": count, "type": "VEC3"])
                let na = accessors.count - 1
                let iv = addView(idx.data, target: 34963)
                accessors.append(["bufferView": iv, "componentType": 5125, "count": g.indices.count, "type": "SCALAR"])
                let ia = accessors.count - 1
                primitives.append(["attributes": ["POSITION": pa, "NORMAL": na], "indices": ia, "material": material(g.appearance), "mode": 4])
            }
            meshes.append(["name": mesh.name, "primitives": primitives])
            return meshes.count - 1
        }

        func addNode(_ n: ExportNode) -> Int {
            let index = nodes.count
            nodes.append([:])
            var node: [String: Any] = ["name": n.name]
            if let m = n.mesh, !m.groups.isEmpty { node["mesh"] = addMesh(m) }
            let kids = n.children.map(addNode)
            if !kids.isEmpty { node["children"] = kids }
            nodes[index] = node
            return index
        }

        let roots = root.map(addNode)
        bin.pad(to: 4)
        var json: [String: Any] = [
            "asset": ["version": "2.0", "generator": "Burin"],
            "scene": 0,
            "scenes": [["nodes": roots]],
            "nodes": nodes,
        ]
        if !meshes.isEmpty {
            json["meshes"] = meshes
            json["accessors"] = accessors
            json["bufferViews"] = bufferViews
            json["materials"] = materials
            json["buffers"] = [["byteLength": bin.data.count]]
        }
        var jsonBytes = Array(try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
        while jsonBytes.count % 4 != 0 { jsonBytes.append(0x20) }

        var out = BinaryWriter()
        out.u32(0x4654_6C67)   // "glTF"
        out.u32(2)
        let total = 12 + 8 + jsonBytes.count + (meshes.isEmpty ? 0 : 8 + bin.data.count)
        out.u32(UInt32(total))
        out.u32(UInt32(jsonBytes.count))
        out.u32(0x4E4F_534A)   // "JSON"
        out.bytes(jsonBytes)
        if !meshes.isEmpty {
            out.u32(UInt32(bin.data.count))
            out.u32(0x004E_4942)   // "BIN\0"
            out.bytes(bin.data)
        }
        return out.data
    }
}
