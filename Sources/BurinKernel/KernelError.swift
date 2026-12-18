/// Error raised by a geometric operation. The language layer turns it into a
/// diagnostic with a source range.
public struct KernelError: Error, Equatable, Sendable {
    public enum Code: String, Sendable {
        case impossible = "E301"      // geometrically impossible operation
        case invalidResult = "E302"   // invariant violation (engine anomaly)
        case invalidProfile = "E303"
        case emptySelection = "E401"
        case limit = "E801"
    }

    public var code: Code
    public var message: String
    public var notes: [String]

    public init(_ code: Code, _ message: String, notes: [String] = []) {
        self.code = code
        self.message = message
        self.notes = notes
    }
}

/// Non-fatal observation made by the kernel while building a solid.
public struct KernelWarning: Equatable, Sendable {
    public var code: String
    public var message: String
    public var notes: [String]
    public init(code: String, message: String, notes: [String] = []) {
        self.code = code
        self.message = message
        self.notes = notes
    }
}
