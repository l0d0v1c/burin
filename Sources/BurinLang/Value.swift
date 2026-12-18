import Foundation
import BurinKernel

/// Physical dimension as exponents of length, angle and mass.
public struct Dim: Hashable, Sendable, CustomStringConvertible {
    public var length: Int8
    public var angle: Int8
    public var mass: Int8

    public init(_ l: Int8 = 0, _ a: Int8 = 0, _ m: Int8 = 0) { length = l; angle = a; mass = m }

    public static let scalar = Dim()
    public static let length = Dim(1)
    public static let area = Dim(2)
    public static let volume = Dim(3)
    public static let angle = Dim(0, 1)
    public static let density = Dim(-3, 0, 1)

    static func + (a: Dim, b: Dim) -> Dim { Dim(a.length + b.length, a.angle + b.angle, a.mass + b.mass) }
    static func - (a: Dim, b: Dim) -> Dim { Dim(a.length - b.length, a.angle - b.angle, a.mass - b.mass) }

    public var description: String {
        switch self {
        case .scalar: return "scalar"
        case .length: return "length"
        case .area: return "area"
        case .volume: return "volume"
        case .angle: return "angle"
        case .density: return "density"
        default:
            var parts: [String] = []
            if length != 0 { parts.append("length^\(length)") }
            if angle != 0 { parts.append("angle^\(angle)") }
            if mass != 0 { parts.append("mass^\(mass)") }
            return parts.joined(separator: "·")
        }
    }

    public static func named(_ n: String) -> Dim? {
        switch n {
        case "scalar": return .scalar
        case "length": return .length
        case "angle": return .angle
        case "area": return .area
        case "volume": return .volume
        case "density": return .density
        default: return nil
        }
    }
}

/// A number with a dimension. Internal units: mm, rad, g. An untyped
/// literal keeps the number as written until the context gives it a
/// dimension (§5.4).
public struct Quantity: Equatable, Sendable {
    public var value: Double
    public var dim: Dim
    public var untyped: Bool

    public init(_ value: Double, _ dim: Dim, untyped: Bool = false) {
        self.value = value
        self.dim = dim
        self.untyped = untyped
    }

    public static func scalar(_ v: Double) -> Quantity { Quantity(v, .scalar) }
    public static func length(_ v: Double) -> Quantity { Quantity(v, .length) }
}

/// Conversion factors for unit suffixes (to mm, rad, g).
public enum Units {
    public static func suffix(_ u: String) -> (Double, Dim)? {
        if let f = Lexicon.lengthUnits[u] { return (f, .length) }
        switch u {
        case "deg": return (.pi / 180, .angle)
        case "rad": return (1, .angle)
        case "turn": return (2 * .pi, .angle)
        case "mm2": return (1, .area)
        case "cm2": return (100, .area)
        case "m2": return (1e6, .area)
        case "mm3": return (1, .volume)
        case "cm3": return (1e3, .volume)
        case "m3": return (1e9, .volume)
        case "L": return (1e6, .volume)
        case "g/cm3": return (1e-3, .density)
        case "kg/m3": return (1e-6, .density)
        default: return nil
        }
    }
}

/// A node of an assembly (§5.12).
public final class AssemblyNode: @unchecked Sendable {
    public let name: String
    public let path: [String]
    public private(set) var children: [(name: String, item: SceneItem)] = []

    init(name: String, path: [String]) {
        self.name = name
        self.path = path
    }

    func add(_ name: String, _ item: SceneItem) { children.append((name, item)) }

    public func child(_ name: String) -> SceneItem? { children.first { $0.name == name }?.item }

    /// All parts below this node, depth first.
    public var allParts: [PartItem] {
        children.flatMap { c -> [PartItem] in
            switch c.item {
            case .part(let p): return [p]
            case .assembly(let a): return a.allParts
            }
        }
    }
}

public final class PartItem: @unchecked Sendable {
    public let name: String
    public let path: [String]
    public let solid: Solid?    // nil when the statement failed
    public let range: SourceRange
    init(name: String, path: [String], solid: Solid?, range: SourceRange) {
        self.name = name
        self.path = path
        self.solid = solid
        self.range = range
    }
    public var fullName: String { path.joined(separator: ".") }
}

public enum SceneItem: Sendable {
    case part(PartItem)
    case assembly(AssemblyNode)
}

/// Namespace created by `use "…" as name`.
public final class Module: @unchecked Sendable {
    public let name: String
    var values: [String: Value] = [:]
    var functions: [String: FnDecl] = [:]
    init(name: String) { self.name = name }
}

public enum Value: @unchecked Sendable {
    case number(Quantity)
    case bool(Bool)
    case string(String)
    case color(SIMD4<Double>)
    case tuple([Value])
    case direction(Vec3, String)
    case axis(Int)
    case plane(Int)          // index of the normal axis: YZ = 0, XZ = 1, XY = 2
    case symbol(String)
    case list([Value])
    case range(Quantity, Quantity, closed: Bool)
    case solid(Solid)
    case selection(Selection)
    case material(Appearance)
    case bbox(BBox)
    case assembly(AssemblyNode)
    case module(Module)
    case function(String)

    public var typeName: String {
        switch self {
        case .number(let q): return q.untyped ? "nombre sans unité" : q.dim.description
        case .bool: return "bool"
        case .string: return "string"
        case .color: return "color"
        case .tuple(let t): return t.count == 2 ? "vec2" : (t.count == 3 ? "vec3" : "tuple(\(t.count))")
        case .direction: return "direction"
        case .axis: return "axe"
        case .plane: return "plan"
        case .symbol(let s): return "symbole \(s)"
        case .list: return "list"
        case .range: return "intervalle"
        case .solid: return "solid"
        case .selection(let s): return s.kind == .faces ? "selection (faces)" : "selection (arêtes)"
        case .material: return "material"
        case .bbox: return "bbox"
        case .assembly: return "assembly"
        case .module: return "module"
        case .function: return "fonction"
        }
    }
}

/// Signals that a statement depends on a failed one (E3): not reported.
struct SkippedDependency: Error {
    var name: String
}
