import Foundation

public typealias Vec3 = SIMD3<Double>
public typealias Vec2 = SIMD2<Double>

@inlinable public func dot(_ a: Vec3, _ b: Vec3) -> Double { (a * b).sum() }
@inlinable public func dot(_ a: Vec2, _ b: Vec2) -> Double { (a * b).sum() }
@inlinable public func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inlinable public func length(_ a: Vec3) -> Double { dot(a, a).squareRoot() }
@inlinable public func length(_ a: Vec2) -> Double { dot(a, a).squareRoot() }
@inlinable public func normalize(_ a: Vec3) -> Vec3 {
    let l = length(a)
    return l > 0 ? a / l : a
}

/// Angle in radians between two vectors.
public func angleBetween(_ a: Vec3, _ b: Vec3) -> Double {
    let la = length(a), lb = length(b)
    guard la > 0, lb > 0 else { return .pi }
    return acos(max(-1, min(1, dot(a, b) / (la * lb))))
}

/// Affine transform `p -> M p + t`, stored as three columns plus translation.
public struct Affine: Equatable, Sendable {
    public var c0: Vec3, c1: Vec3, c2: Vec3, t: Vec3

    public init(c0: Vec3, c1: Vec3, c2: Vec3, t: Vec3) {
        self.c0 = c0; self.c1 = c1; self.c2 = c2; self.t = t
    }

    public static let identity = Affine(c0: Vec3(1, 0, 0), c1: Vec3(0, 1, 0), c2: Vec3(0, 0, 1), t: .zero)

    public static func translation(_ v: Vec3) -> Affine {
        var a = identity; a.t = v; return a
    }

    public static func scale(_ s: Vec3) -> Affine {
        Affine(c0: Vec3(s.x, 0, 0), c1: Vec3(0, s.y, 0), c2: Vec3(0, 0, s.z), t: .zero)
    }

    /// Rotation about a principal axis (0 = X, 1 = Y, 2 = Z), angle in radians.
    /// Multiples of a quarter turn are snapped to exact values so that
    /// axis-aligned rotations stay exact.
    public static func rotation(axis: Int, angle: Double) -> Affine {
        let (s, c) = exactSinCos(angle)
        switch axis {
        case 0: return Affine(c0: Vec3(1, 0, 0), c1: Vec3(0, c, s), c2: Vec3(0, -s, c), t: .zero)
        case 1: return Affine(c0: Vec3(c, 0, -s), c1: Vec3(0, 1, 0), c2: Vec3(s, 0, c), t: .zero)
        default: return Affine(c0: Vec3(c, s, 0), c1: Vec3(-s, c, 0), c2: Vec3(0, 0, 1), t: .zero)
        }
    }

    /// Reflection through the plane whose normal is the given axis.
    public static func mirror(normalAxis: Int) -> Affine {
        var s = Vec3(1, 1, 1)
        s[normalAxis] = -1
        return scale(s)
    }

    @inlinable public func apply(_ p: Vec3) -> Vec3 { c0 * p.x + c1 * p.y + c2 * p.z + t }
    @inlinable public func applyVector(_ v: Vec3) -> Vec3 { c0 * v.x + c1 * v.y + c2 * v.z }

    /// `self ∘ other`: applies `other` first.
    public func compose(_ other: Affine) -> Affine {
        Affine(c0: applyVector(other.c0), c1: applyVector(other.c1), c2: applyVector(other.c2), t: apply(other.t))
    }

    public var determinant: Double { dot(c0, cross(c1, c2)) }

    /// Column-major 3x4 matrix, the layout expected by the geometry backend.
    public var columnMajor: [Double] { [c0.x, c0.y, c0.z, c1.x, c1.y, c1.z, c2.x, c2.y, c2.z, t.x, t.y, t.z] }
}

/// sin/cos with exact results on multiples of 90 degrees.
public func exactSinCos(_ angle: Double) -> (Double, Double) {
    let quarter = angle / (.pi / 2)
    let r = quarter.rounded()
    if abs(quarter - r) < 1e-12 {
        switch ((Int(r) % 4) + 4) % 4 {
        case 0: return (0, 1)
        case 1: return (1, 0)
        case 2: return (0, -1)
        default: return (-1, 0)
        }
    }
    return (sin(angle), cos(angle))
}

/// Axis-aligned bounding box.
public struct BBox: Equatable, Sendable {
    public var min: Vec3
    public var max: Vec3
    public init(min: Vec3, max: Vec3) { self.min = min; self.max = max }
    public var size: Vec3 { max - min }
    public var center: Vec3 { (min + max) / 2 }
    public var diagonal: Double { length(size) }
    public var isEmpty: Bool { min.x > max.x }
    public static let empty = BBox(min: Vec3(repeating: .infinity), max: Vec3(repeating: -.infinity))

    public func union(_ o: BBox) -> BBox {
        BBox(min: pointwiseMin(min, o.min), max: pointwiseMax(max, o.max))
    }
}
