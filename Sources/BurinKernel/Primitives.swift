import Foundation

/// Placement of a primitive relative to the origin (§5.7).
public enum Origin: String, Sendable { case base, center, corner }

/// Low-level mesh construction helpers. Every builder assigns one face id per
/// logical face and records its tags.
public struct MeshBuilder {
    public var mesh = MeshData()
    public var info: [UInt64: FaceInfo] = [:]
    let context: KernelContext
    let origin: String

    public init(context: KernelContext, origin: String) {
        self.context = context
        self.origin = origin
    }

    public mutating func face(_ tags: [String]) -> UInt64 {
        let k = context.newKey()
        info[k] = FaceInfo(tags: tags, origin: origin)
        return k
    }

    /// Extrudes a planar polygon (convex, or star-shaped from its first
    /// vertex) along `offset`. Orientation is fixed afterwards globally.
    public mutating func prism(_ base: [Vec3], offset: Vec3, bottom: UInt64, top: UInt64, sides: [UInt64]) {
        let n = base.count
        let b0 = Int32(mesh.vertexCount)
        for p in base { _ = mesh.addVertex(p) }
        for p in base { _ = mesh.addVertex(p + offset) }
        let t0 = b0 + Int32(n)
        for i in 1..<(n - 1) {
            mesh.addTriangle(b0, b0 + Int32(i + 1), b0 + Int32(i), face: bottom)
            mesh.addTriangle(t0, t0 + Int32(i), t0 + Int32(i + 1), face: top)
        }
        for i in 0..<n {
            let j = (i + 1) % n
            let k = sides[i % sides.count]
            mesh.addTriangle(b0 + Int32(i), b0 + Int32(j), t0 + Int32(j), face: k)
            mesh.addTriangle(b0 + Int32(i), t0 + Int32(j), t0 + Int32(i), face: k)
        }
    }

    /// Revolves a closed (r, z) profile, counter-clockwise, around Z. Points
    /// with r == 0 become poles. `faces[i]` is the face of segment i -> i+1.
    /// Each ring uses `fixedSegments` or the K7 count for its own radius, and
    /// neighbouring rings with different counts are zipped by angle.
    public mutating func revolve(_ profile: [Vec2], faces: [UInt64], fixedSegments: Int? = nil) {
        var rings: [[Int32]] = []
        for p in profile {
            if p.x <= 0 {
                rings.append([mesh.addVertex(Vec3(0, 0, p.y))])
            } else {
                let n = fixedSegments ?? context.segments(radius: p.x)
                var ring: [Int32] = []
                for j in 0..<n {
                    let (s, c) = exactSinCos(2 * .pi * Double(j) / Double(n))
                    ring.append(mesh.addVertex(Vec3(p.x * c, p.x * s, p.y)))
                }
                rings.append(ring)
            }
        }
        for i in 0..<profile.count {
            let a = rings[i], b = rings[(i + 1) % profile.count]
            let f = faces[i]
            if a.count == 1 && b.count == 1 { continue }
            if a.count == 1 {
                for j in 0..<b.count { mesh.addTriangle(a[0], b[(j + 1) % b.count], b[j], face: f) }
            } else if b.count == 1 {
                for j in 0..<a.count { mesh.addTriangle(a[j], a[(j + 1) % a.count], b[0], face: f) }
            } else {
                zip(a, b, face: f)
            }
        }
    }

    private mutating func zip(_ a: [Int32], _ b: [Int32], face: UInt64) {
        let na = a.count, nb = b.count
        var i = 0, j = 0
        while i < na || j < nb {
            // Compare the angles of the next vertices (as exact fractions).
            let nextA = (i + 1) * nb, nextB = (j + 1) * na
            if j >= nb || (i < na && nextA <= nextB) {
                mesh.addTriangle(a[i % na], a[(i + 1) % na], b[j % nb], face: face)
                i += 1
            } else {
                mesh.addTriangle(a[i % na], b[(j + 1) % nb], b[j % nb], face: face)
                j += 1
            }
        }
    }

    public func build(placement: Origin) throws -> Solid {
        let s = try Solid.fromMesh(mesh, faceInfo: info)
        return try Primitives.place(s, placement)
    }
}

public enum Primitives {
    static func place(_ s: Solid, _ o: Origin) throws -> Solid {
        let b = s.bbox
        let t: Vec3
        switch o {
        case .base: t = Vec3(-b.center.x, -b.center.y, -b.min.z)
        case .center: t = -b.center
        case .corner: t = -b.min
        }
        return t == .zero ? s : try s.translated(t)
    }

    static func positive(_ name: String, _ v: Double) throws {
        if !(v > 0) || !v.isFinite {
            throw KernelError(.impossible, "\(name) doit être strictement positif (reçu \(formatNumber(v)))")
        }
    }

    public static func box(_ size: Vec3, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("x", size.x); try positive("y", size.y); try positive("z", size.z)
        var m = MeshBuilder(context: context, origin: "box")
        let bottom = m.face(["bottom"]), top = m.face(["top"])
        let front = m.face(["front"]), right = m.face(["right"]), back = m.face(["back"]), left = m.face(["left"])
        let hx = size.x / 2, hy = size.y / 2
        let base = [Vec3(-hx, -hy, 0), Vec3(hx, -hy, 0), Vec3(hx, hy, 0), Vec3(-hx, hy, 0)]
        m.prism(base, offset: Vec3(0, 0, size.z), bottom: bottom, top: top, sides: [front, right, back, left])
        return try m.build(placement: origin)
    }

    public static func cylinder(r: Double, h: Double, sides: Int? = nil, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("r", r); try positive("h", h)
        if let s = sides, s < 3 { throw KernelError(.impossible, "sides doit valoir au moins 3") }
        var m = MeshBuilder(context: context, origin: "cylinder")
        let f = [m.face(["bottom"]), m.face(["side"]), m.face(["top"]), m.face(["top"])]
        m.revolve([Vec2(0, 0), Vec2(r, 0), Vec2(r, h), Vec2(0, h)], faces: f, fixedSegments: sides)
        return try m.build(placement: origin)
    }

    public static func cone(r1: Double, r2: Double, h: Double, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("h", h)
        if r1 < 0 || r2 < 0 || (r1 == 0 && r2 == 0) {
            throw KernelError(.impossible, "les diamètres du cône doivent être positifs et l'un au moins non nul")
        }
        var m = MeshBuilder(context: context, origin: "cone")
        let bottom = m.face(["bottom"]), side = m.face(["side"]), top = m.face(["top"])
        // The closing segment lies on the axis and creates no triangle.
        if r1 > 0 && r2 > 0 {
            m.revolve([Vec2(0, 0), Vec2(r1, 0), Vec2(r2, h), Vec2(0, h)], faces: [bottom, side, top, side])
        } else if r1 > 0 {
            m.revolve([Vec2(0, 0), Vec2(r1, 0), Vec2(0, h)], faces: [bottom, side, side])
        } else {
            m.revolve([Vec2(0, 0), Vec2(r2, h), Vec2(0, h)], faces: [side, top, side])
        }
        return try m.build(placement: origin)
    }

    public static func sphere(r: Double, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("r", r)
        var m = MeshBuilder(context: context, origin: "sphere")
        let s = m.face(["surface"])
        let lat = max(4, context.segments(radius: r) / 2)
        var profile: [Vec2] = []
        for i in 0...lat {
            let (sn, cs) = exactSinCos(.pi * Double(i) / Double(lat))
            profile.append(Vec2(r * sn, -r * cs))
        }
        m.revolve(profile, faces: Array(repeating: s, count: profile.count))
        return try m.build(placement: origin)
    }

    public static func torus(majorR: Double, minorR: Double, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("D", majorR); try positive("d", minorR)
        if minorR >= majorR {
            throw KernelError(.impossible, "le diamètre du tube (d) doit être inférieur au diamètre moyen (D)")
        }
        var m = MeshBuilder(context: context, origin: "torus")
        let s = m.face(["surface"])
        let n = context.segments(radius: minorR)
        var profile: [Vec2] = []
        for i in 0..<n {
            let (sn, cs) = exactSinCos(2 * .pi * Double(i) / Double(n) - .pi / 2)
            profile.append(Vec2(majorR + minorR * cs, minorR + minorR * sn))
        }
        m.revolve(profile, faces: Array(repeating: s, count: n))
        return try m.build(placement: origin)
    }

    public static func tube(outerR: Double, innerR: Double, h: Double, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("od", outerR); try positive("id", innerR); try positive("h", h)
        if innerR >= outerR { throw KernelError(.impossible, "id doit être inférieur à od") }
        var m = MeshBuilder(context: context, origin: "tube")
        let bottom = m.face(["bottom"]), outer = m.face(["outer"]), top = m.face(["top"]), inner = m.face(["inner"])
        m.revolve([Vec2(innerR, 0), Vec2(outerR, 0), Vec2(outerR, h), Vec2(innerR, h)], faces: [bottom, outer, top, inner])
        return try m.build(placement: origin)
    }

    public static func prism(sides: Int, r: Double, h: Double, origin: Origin = .base, context: KernelContext) throws -> Solid {
        if sides < 3 { throw KernelError(.impossible, "un prisme demande au moins 3 côtés") }
        try positive("d", r); try positive("h", h)
        var m = MeshBuilder(context: context, origin: "prism")
        let f = [m.face(["bottom"]), m.face(["side"]), m.face(["top"]), m.face(["top"])]
        m.revolve([Vec2(0, 0), Vec2(r, 0), Vec2(r, h), Vec2(0, h)], faces: f, fixedSegments: sides)
        return try m.build(placement: origin)
    }

    /// Wedge: right-angled triangle in XZ (height z at -X, zero at +X),
    /// extruded along Y. Tags: bottom, slope (also `top`), back (vertical
    /// face at -X), left (-Y), right (+Y).
    public static func wedge(_ size: Vec3, origin: Origin = .base, context: KernelContext) throws -> Solid {
        try positive("x", size.x); try positive("y", size.y); try positive("z", size.z)
        var m = MeshBuilder(context: context, origin: "wedge")
        let left = m.face(["left"]), right = m.face(["right"])
        let bottom = m.face(["bottom"]), slope = m.face(["slope", "top"]), back = m.face(["back"])
        let hx = size.x / 2, hy = size.y / 2
        let base = [Vec3(-hx, -hy, 0), Vec3(hx, -hy, 0), Vec3(-hx, -hy, size.z)]
        m.prism(base, offset: Vec3(0, size.y, 0), bottom: left, top: right, sides: [bottom, slope, back])
        return try m.build(placement: origin)
    }
}
