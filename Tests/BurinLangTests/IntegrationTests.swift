import Foundation
import Testing
@testable import BurinLang
@testable import BurinKernel
@testable import BurinIO
import BurinSession

private func example(_ name: String) -> URL {
    Bundle.module.url(forResource: "Examples", withExtension: nil)!.appendingPathComponent(name)
}

private func evaluate(_ name: String, overrides: [String: String] = [:]) throws -> (BurinSession, EvalResult) {
    let url = example(name)
    let s = BurinSession(projectRoot: url.deletingLastPathComponent())
    s.options.overrides = overrides
    return (s, try s.evaluateFile(url))
}

/// Fingerprint of a mesh (FNV-1a over the raw bits), for determinism checks.
private func fingerprint(_ m: MeshData) -> UInt64 {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    func mix(_ x: UInt64) { h = (h ^ x) &* 0x100_0000_01b3 }
    for p in m.positions { mix(p.bitPattern) }
    for t in m.triangles { mix(UInt64(UInt32(bitPattern: t))) }
    return h
}

@Suite struct ReferenceExamples {
    @Test func bride() throws {
        let (s, r) = try evaluate("bride.burin")
        #expect(r.diagnostics.isEmpty, "\(s.renderDiagnostics())")
        let p = try #require(r.part(named: "bride")?.solid)
        #expect(p.genus == 5)
        #expect(abs(p.volume - 2559) < 1)
        #expect(r.checks.count == 1 && r.checks[0].passed)
        #expect(s.summaryLines().count == 1)
    }

    @Test func grille() throws {
        let (s, r) = try evaluate("grille.burin")
        #expect(r.diagnostics.isEmpty, "\(s.renderDiagnostics())")
        let p = try #require(r.part(named: "plaque")?.solid)
        #expect(p.componentCount == 1)
        #expect(p.bbox.size == Vec3(56, 40, 11))
    }

    /// E4: same source and parameters give a bit-identical mesh.
    @Test(arguments: ["bride.burin", "grille.burin"])
    func determinism(_ name: String) throws {
        let (_, a) = try evaluate(name)
        let (_, b) = try evaluate(name)
        let ma = try a.allParts.map { try fingerprint($0.solid!.mesh()) }
        let mb = try b.allParts.map { try fingerprint($0.solid!.mesh()) }
        #expect(ma == mb)
    }

    /// S1: sweeping every parameter over its range keeps selections stable.
    @Test func brideParameterSweep() throws {
        var e = 2.0
        while e <= 10 {
            let (s, r) = try evaluate("bride.burin", overrides: ["épaisseur": "\(e)mm"])
            // Only the example's own check may fail (thin flanges are too light).
            #expect(r.errors.allSatisfy { $0.code == "E601" }, "épaisseur=\(e): \(s.renderDiagnostics())")
            let p = try #require(r.part(named: "bride")?.solid)
            #expect(r.checks[0].passed == (p.volume > 2000))
            #expect(p.genus == 5)
            #expect(try Selection.facesTag("alésage").evaluate(on: p).count == 1)
            #expect(try Selection.facesTag("round").evaluate(on: p).count == 4)
            #expect(try Selection.facesTag("hole").evaluate(on: p).count == 4)
            #expect(abs(p.bbox.size.z - e) < 1e-9)
            e += 0.5
        }
    }

    @Test func grilleParameterSweep() throws {
        for n in 2...8 {
            let (s, r) = try evaluate("grille.burin", overrides: ["n": "\(n)"])
            #expect(r.errors.isEmpty, "n=\(n): \(s.renderDiagnostics())")
            let p = try #require(r.part(named: "plaque")?.solid)
            #expect(p.componentCount == 1)
            #expect(try Selection.facesTag("side").evaluate(on: p).count == 3 * n)
        }
    }

    @Test func overrideOutOfRange() throws {
        let (_, r) = try evaluate("bride.burin", overrides: ["épaisseur": "20mm"])
        #expect(r.errors.contains { $0.code == "E202" })
    }

    @Test func overrideWrongDimension() throws {
        let (_, r) = try evaluate("bride.burin", overrides: ["épaisseur": "5deg"])
        #expect(r.errors.contains { $0.code == "E201" })
    }
}

@Suite struct DiagnosticFormat {
    @Test func textFormat() {
        let s = BurinSession()
        s.evaluate("units mm\npart p = box(10, 10, 10) - box(1, 1, 1).move(z: 50)\n", name: "bride.burin")
        let text = s.renderDiagnostics()
        #expect(text.hasPrefix("bride.burin:2:10: W701 cette soustraction n'enlève aucune matière"))
        #expect(text.contains("\n  l'outil est à "))
    }

    @Test func jsonFormat() throws {
        let s = BurinSession()
        s.evaluate("let longueur = 3\nlet b = longeur\n", name: "x.burin")
        let d = try #require(s.diagnosticsJSON().first)
        #expect(d["code"] as? String == "E102")
        #expect(d["severity"] as? String == "error")
        let range = try #require(d["range"] as? [String: Any])
        let start = try #require(range["start"] as? [String: Any])
        #expect(start["line"] as? Int == 2 && start["column"] as? Int == 9)
        let fixes = try #require(d["fixes"] as? [[String: Any]])
        #expect(fixes.first?["replacement"] as? String == "longueur")
        #expect(JSONSerialization.isValidJSONObject(d))
    }

    @Test func summaryIsOneLinePerPart() {
        let s = BurinSession()
        s.evaluate("units mm\npart a = box(10, 10, 10)\npart b = cylinder(d: 5, h: 2)\n", name: "x.burin")
        let lines = s.summaryLines()
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("a: 12 tri, V=1000mm3"))
        #expect(lines[0].contains("genus=0"))
    }

    /// Robustness: arbitrary inputs never crash and always end in diagnostics.
    @Test func garbageInputs() {
        let samples = ["", "(((((", "]]]", "let", "part p = ", "units", "fn f(", "assembly a {", "check",
                       "let a = [for i in : ]", "\"", "#", "/*", "let a = 1e", "let a = 3..", "let a = ..<3",
                       String(repeating: "(", count: 5000), "let a = " + String(repeating: "-", count: 3000) + "1",
                       "material m {", "use", "param p: length =", "let a = 1.2.3", "let 3 = 4", "part p = box(1,2,3).",
                       "units mm\npart p = box(1e300, 1e300, 1e300)", "units mm\npart p = sphere(d: 1e-300)"]
        for src in samples {
            let s = BurinSession()
            let r = s.evaluate(src, name: "fuzz.burin")
            _ = r.diagnostics
        }
    }
}

@Suite struct WriterTests {
    func scene() throws -> BurinSession {
        let s = BurinSession()
        s.evaluate("""
        units mm
        material rouge { color: #FF0000, rough: 0.3 }
        assembly a {
            part x = box(10, 10, 10).paint(rouge)
            part y = cylinder(d: 4, h: 5).on(x)
        }
        """, name: "w.burin")
        return s
    }

    @Test func stl() throws {
        let s = try scene()
        let data = STLWriter.write(try s.exportNodes().flatMap(\.allMeshes))
        let count = data[80..<84].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let parts = s.result!.allParts.map { $0.solid!.triangleCount }.reduce(0, +)
        #expect(Int(count) == parts)
        #expect(data.count == 84 + 50 * Int(count))
    }

    @Test func glbStructure() throws {
        let s = try scene()
        let data = try GLBWriter.write(try s.exportNodes())
        #expect(Array(data[0..<4]) == Array("glTF".utf8))
        let total = data[8..<12].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        #expect(Int(total) == data.count)
        let jsonLength = Int(data[12..<16].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        let json = try JSONSerialization.jsonObject(with: Data(data[20..<(20 + jsonLength)])) as! [String: Any]
        let nodes = json["nodes"] as! [[String: Any]]
        #expect(nodes.map { $0["name"] as! String } == ["a", "x", "y"])
        #expect((nodes[0]["children"] as! [Int]) == [1, 2])
        let materials = json["materials"] as! [[String: Any]]
        #expect(materials.contains { $0["name"] as? String == "rouge" })
        // Y up, metres: the cylinder sits 10 mm above the box.
        let accessors = json["accessors"] as! [[String: Any]]
        let maxY = accessors.compactMap { ($0["max"] as? [Double])?[1] }.max()!
        #expect(abs(maxY - 0.015) < 1e-6)
    }

    @Test func objAndMtl() throws {
        let s = try scene()
        let (obj, mtl) = OBJWriter.write(try s.exportNodes().flatMap(\.allMeshes), mtlName: "w.mtl")
        #expect(obj.contains("mtllib w.mtl"))
        #expect(obj.contains("o a.x"))
        #expect(obj.contains("usemtl rouge"))
        #expect(mtl.contains("newmtl rouge\nKd 1 0 0"))
    }

    @Test func zipAndCRC() {
        #expect(CRC32.checksum(Array("123456789".utf8)) == 0xCBF4_3926)
        var z = ZipWriter(alignment: 64)
        z.add("a.usdc", [1, 2, 3])
        z.add("b.png", [UInt8](repeating: 7, count: 100))
        let bytes = z.finish()
        // Data of each entry starts on a 64-byte boundary.
        #expect(bytes[64..<67] == [1, 2, 3])
        #expect(Array(bytes[(bytes.count - 22)..<(bytes.count - 18)]) == [0x50, 0x4B, 0x05, 0x06])
    }

    @Test func exportIsDeterministic() throws {
        let a = try GLBWriter.write(try scene().exportNodes())
        let b = try GLBWriter.write(try scene().exportNodes())
        #expect(a == b)
    }
}
