import Foundation
import Testing
@testable import BurinKernel

private func tags(_ s: Solid) throws -> Set<String> {
    let topo = try s.topology()
    return Set(topo.faces.flatMap { s.faceInfo[$0.faceID]?.tags ?? [] })
}

@Suite struct PrimitiveTests {
    let ctx = KernelContext()

    @Test func boxVolumeAndTags() throws {
        let b = try Primitives.box(Vec3(40, 20, 4), context: ctx)
        #expect(abs(b.volume - 3200) < 1e-9)
        #expect(b.bbox.min == Vec3(-20, -10, 0))
        #expect(try tags(b) == ["top", "bottom", "left", "right", "front", "back"])
        try b.validate()
        let top = try Selection.facesDirection(Vec3(0, 0, 1), tolerance: 0.01, label: "+Z").evaluate(on: b)
        let topo = try b.topology()
        #expect(top.count == 1)
        #expect(b.faceInfo[topo.faces[top[0]].faceID]?.tags == ["top"])
        // Box naming convention: left = -X, front = -Y.
        let left = try Selection.facesTag("left").evaluate(on: b)
        #expect(topo.faces[left[0]].normal.x < -0.99)
        let front = try Selection.facesTag("front").evaluate(on: b)
        #expect(topo.faces[front[0]].normal.y < -0.99)
    }

    @Test(arguments: [1.0, 5.0, 50.0])
    func cylinderIsClosed(r: Double) throws {
        let c = try Primitives.cylinder(r: r, h: 10, context: ctx)
        try c.validate()
        let n = Double(ctx.segments(radius: r))
        let exact = 0.5 * n * r * r * sin(2 * .pi / n) * 10
        #expect(abs(c.volume - exact) < 1e-6 * exact)
        #expect(try tags(c) == ["top", "bottom", "side"])
    }

    @Test func otherPrimitivesAreValid() throws {
        let list: [Solid] = [
            try Primitives.cone(r1: 10, r2: 4, h: 8, context: ctx),
            try Primitives.cone(r1: 10, r2: 0, h: 8, context: ctx),
            try Primitives.cone(r1: 0, r2: 6, h: 8, context: ctx),
            try Primitives.sphere(r: 7, context: ctx),
            try Primitives.torus(majorR: 20, minorR: 4, context: ctx),
            try Primitives.tube(outerR: 10, innerR: 7, h: 5, context: ctx),
            try Primitives.prism(sides: 6, r: 8, h: 3, context: ctx),
            try Primitives.wedge(Vec3(10, 6, 4), context: ctx),
        ]
        for s in list {
            try s.validate()
            #expect(s.volume > 0)
            #expect(abs(s.bbox.min.z) < 1e-12)
        }
        #expect(abs(list[7].volume - 120) < 1e-9)
        #expect(list[5].genus == 1)
        #expect(list[4].genus == 1)
    }

    @Test func facetsMatchForEqualRadii() {
        #expect(ctx.segments(radius: 5) == ctx.segments(radius: 5))
        #expect(ctx.segments(radius: 5) % 4 == 0)
        #expect(ctx.segments(radius: 1000) > ctx.segments(radius: 5))
    }
}

@Suite struct BooleanTests {
    let ctx = KernelContext()

    /// Lot 0 acceptance: box - cylinder under 10 ms, tags survive.
    @Test func boxMinusCylinder() throws {
        let b = try Primitives.box(Vec3(40, 20, 10), context: ctx)
        let c = try Primitives.cylinder(r: 5, h: 20, origin: .center, context: ctx)
        let start = Date()
        let r = try Solid.boolean(b, c, .difference, context: ctx)
        _ = try r.mesh()
        let elapsed = Date().timeIntervalSince(start)
        try r.validate()
        #if !DEBUG
        #expect(elapsed < 0.010, "boolean took \(elapsed * 1000) ms")
        #endif
        #expect(r.genus == 1)
        let t = try tags(r)
        #expect(t.isSuperset(of: ["top", "bottom", "left", "right", "front", "back", "side", "cut"]))
        let cut = try Selection.facesTag("cut").evaluate(on: r)
        let topo = try r.topology()
        #expect(cut.count == 1)
        #expect(r.faceInfo[topo.faces[cut[0]].faceID]?.tags == ["cut", "side"])
    }

    /// K1: double precision survives the backend round trip.
    @Test func doublePrecisionRoundTrip() throws {
        let b = try Primitives.box(Vec3(1, 1, 1), context: ctx).translated(Vec3(1e-9, 123456.789012345, 0))
        let m = try b.mesh()
        let ys = (0..<m.vertexCount).map { m.vertex($0).y }
        #expect(ys.contains { abs($0 - (123456.789012345 - 0.5)) < 1e-9 })
        #expect(ys.contains { abs($0 - (123456.789012345 + 0.5)) < 1e-9 })
    }

    @Test func sameSourceDifference() throws {
        let b = try Primitives.box(Vec3(10, 10, 10), context: ctx)
        let r = try Solid.boolean(b, b.translated(Vec3(5, 0, 0)), .difference, context: ctx)
        #expect(abs(r.volume - 500) < 1e-9)
        #expect(try tags(r).contains("cut"))
    }

    @Test func mirrorKeepsOrientation() throws {
        let w = try Primitives.wedge(Vec3(10, 6, 4), context: ctx)
        let m = try w.transformed(.mirror(normalAxis: 0))
        try m.validate()
        #expect(abs(m.volume - w.volume) < 1e-9)
    }
}

@Suite struct FeatureTests {
    let ctx = KernelContext()

    @Test func roundVerticalEdges() throws {
        let b = try Primitives.box(Vec3(40, 20, 4), context: ctx)
        let r = try Features.treatEdges(b, .edgesAlong(Vec3(0, 0, 1), label: "Z"), .round(2), context: ctx).solid
        try r.validate()
        let expected = 3200 - 4 * (4 - Double.pi) * 4   // exact fillets
        // Chords sit inside the arc: the faceted fillet removes slightly more.
        #expect(r.volume < expected && expected - r.volume < 0.2)
        #expect(try tags(r).contains("round"))
    }

    @Test func roundAllEdgesOfBox() throws {
        let b = try Primitives.box(Vec3(20, 20, 20), context: ctx)
        let r = try Features.treatEdges(b, .edgesAll, .round(2), context: ctx).solid
        try r.validate()
        // Exact rounded cube: inner box + slabs + quarter cylinders + sphere.
        let a = 16.0, rr = 2.0
        let exact = a * a * a + 6 * a * a * rr + 3 * .pi * rr * rr * a + 4.0 / 3.0 * .pi * rr * rr * rr
        #expect(abs(r.volume - exact) / exact < 0.005)
    }

    @Test func roundTooLarge() throws {
        let b = try Primitives.box(Vec3(10, 10, 2), context: ctx)
        #expect(throws: KernelError.self) {
            try Features.treatEdges(b, .edgesAlong(Vec3(0, 0, 1), label: "Z"), .round(11), context: ctx)
        }
    }

    @Test func chamferConcave() throws {
        let base = try Primitives.box(Vec3(20, 20, 2), context: ctx)
        let wall = try Primitives.box(Vec3(20, 2, 10), context: ctx).translated(Vec3(0, 9, 0))
        let l = try Solid.boolean(base, wall, .union, context: ctx)
        let c = try Features.treatEdges(l, .edgesConcave, .chamfer(2), context: ctx).solid
        try c.validate()
        #expect(abs(c.volume - (l.volume + 20 * 2)) < 1e-6)
    }

    @Test func throughHole() throws {
        let b = try Primitives.box(Vec3(40, 20, 4), context: ctx)
        let r = try Features.hole(b, d: 10, depth: nil, from: Vec3(0, 0, 1), at: [Vec2(0, 0)], name: "bore", context: ctx)
        try r.solid.validate()
        #expect(r.solid.genus == 1)
        #expect(r.warnings.isEmpty)
        #expect(try tags(r.solid).contains("bore"))
    }

    @Test func holeOutsideWarns() throws {
        let b = try Primitives.box(Vec3(10, 10, 4), context: ctx)
        let r = try Features.hole(b, d: 2, depth: nil, from: Vec3(0, 0, 1), at: [Vec2(30, 0)], name: "hole", context: ctx)
        #expect(r.warnings.map(\.code) == ["W701"])
    }

    @Test func blindHoleSideways() throws {
        let b = try Primitives.box(Vec3(20, 20, 20), context: ctx)
        let r = try Features.hole(b, d: 4, depth: 5, from: Vec3(1, 0, 0), at: [Vec2(0, 10)], name: "hole", context: ctx)
        let n = Double(ctx.segments(radius: 2))
        let removed = 0.5 * n * 4 * sin(2 * .pi / n) * 5
        #expect(abs(b.volume - r.solid.volume - removed) < 1e-6)
    }

    @Test func pushAndTag() throws {
        let b = try Primitives.box(Vec3(10, 10, 10), context: ctx)
        let up = try Features.push(b, .facesTag("top"), by: 5, context: ctx).solid
        #expect(abs(up.volume - 1500) < 1e-9)
        let down = try Features.push(b, .facesTag("top"), by: -3, context: ctx).solid
        #expect(abs(down.volume - 700) < 1e-9)
        let tagged = try Features.tag(b, .facesDirection(Vec3(1, 0, 0), tolerance: 0.01, label: "+X"), "datum", context: ctx)
        #expect(try Selection.facesTag("datum").evaluate(on: tagged).count == 1)
    }

    @Test func emptySelectionDescribesSolid() throws {
        let b = try Primitives.box(Vec3(10, 10, 10), context: ctx)
        do {
            _ = try Selection.facesTag("nope").require(on: b)
            Issue.record("expected E401")
        } catch let e as KernelError {
            #expect(e.code == .emptySelection)
            #expect(e.notes.first?.contains("top") == true)
        }
    }
}

@Suite struct InvariantTests {
    /// E302: a mesh that is not a closed manifold is refused.
    @Test func openMeshIsRefused() throws {
        let ctx = KernelContext()
        var m = MeshData()
        let a = m.addVertex(Vec3(0, 0, 0)), b = m.addVertex(Vec3(1, 0, 0)), c = m.addVertex(Vec3(0, 1, 0))
        m.addTriangle(a, b, c, face: ctx.newKey())
        #expect {
            _ = try Solid.fromMesh(m, faceInfo: [:])
        } throws: { ($0 as? KernelError)?.code == .invalidResult }
    }

    /// Fuzzing of booleans (§11.3): random transforms of primitive pairs,
    /// including coplanar and tangent placements; every result must keep K2.
    @Test func booleanFuzz() throws {
        var rng = SplitMix(seed: 20261218)
        let ctx = KernelContext()
        let makers: [() throws -> Solid] = [
            { try Primitives.box(Vec3(10, 10, 10), context: ctx) },
            { try Primitives.cylinder(r: 5, h: 10, context: ctx) },
            { try Primitives.sphere(r: 5, context: ctx) },
            { try Primitives.wedge(Vec3(10, 8, 6), context: ctx) },
            { try Primitives.tube(outerR: 5, innerR: 3, h: 8, context: ctx) },
        ]
        let snaps: [Double] = [0, 5, 10, -5, 2.5]
        for i in 0..<120 {
            let a = try makers[Int(rng.next() % 5)]()
            var b = try makers[Int(rng.next() % 5)]()
            // Half of the cases use snapped offsets to create coplanar faces.
            let off = (0..<3).map { _ -> Double in
                rng.next() % 2 == 0 ? snaps[Int(rng.next() % 5)] : Double(rng.next() % 2000) / 100 - 10
            }
            if rng.next() % 3 == 0 { b = try b.transformed(.rotation(axis: Int(rng.next() % 3), angle: Double(rng.next() % 360) * .pi / 180)) }
            b = try b.translated(Vec3(off[0], off[1], off[2]))
            for op in [Solid.BooleanOp.union, .difference, .intersection] {
                let r = try Solid.boolean(a, b, op, context: ctx)
                do {
                    try r.validate()
                } catch {
                    Issue.record("case \(i) \(op) offset \(off): \(error)")
                }
            }
        }
    }
}

/// Small deterministic generator (SplitMix64) so failing cases can be replayed.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
