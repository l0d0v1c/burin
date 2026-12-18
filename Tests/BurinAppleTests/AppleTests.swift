import Foundation
import Testing
import ModelIO
import RealityKit
@testable import BurinApple
import BurinSession

private func session() -> BurinSession {
    let s = BurinSession()
    s.evaluate("""
    units mm
    material acier { color: #8CA0B8, metal: 0.9, rough: 0.25 }
    assembly a {
        part x = box(40, 20, 4).hole(d: 10).paint(acier)
        part y = cylinder(d: 6, h: 10).on(x)
    }
    """, name: "apple.burin")
    return s
}

@Suite struct AppleTests {
    @Test func usdzRoundTrip() throws {
        AppleExport.register()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burin-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("scene.usdz")
        try session().export(to: url)
        let asset = MDLAsset(url: url)
        var meshes: [MDLMesh] = []
        func walk(_ o: MDLObject) {
            if let m = o as? MDLMesh { meshes.append(m) }
            for c in o.children.objects { walk(c) }
        }
        for i in 0..<asset.count { walk(asset.object(at: i)) }
        #expect(meshes.count == 2)
        #expect(meshes.allSatisfy { $0.vertexCount > 0 })
    }

    @MainActor
    @Test func realityKitEntity() throws {
        let nodes = try session().exportNodes()
        let root = try RealityConversion.entity(nodes[0])
        #expect(root.name == "a")
        #expect(root.children.count == 2)
        let x = try #require(root.children.first as? ModelEntity)
        let bounds = x.model!.mesh.bounds
        // 40 mm wide, converted to metres.
        #expect(abs(bounds.extents.x - 0.04) < 1e-5)
    }
}
