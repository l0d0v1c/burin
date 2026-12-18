import Foundation
import Testing
@testable import BurinLang
@testable import BurinKernel
import BurinSession

/// One conformance case: source text and expectations.
struct ConformanceCase: CustomTestStringConvertible, Sendable {
    var file: String
    var name: String
    var source: String
    var expectations: [String]
    var line: Int
    var testDescription: String { "\(file):\(line) \(name)" }
}

enum Conformance {
    static var directory: URL {
        Bundle.module.url(forResource: "Conformance", withExtension: nil)!
    }

    /// Parses `=== name` / source / `---` / expectations blocks.
    static func load() -> [ConformanceCase] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var cases: [ConformanceCase] = []
        for f in files.sorted() where f.hasSuffix(".burintest") {
            let text = (try? String(contentsOf: directory.appendingPathComponent(f), encoding: .utf8)) ?? ""
            var current: ConformanceCase?
            var inExpect = false
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                if line.hasPrefix("=== ") {
                    if let c = current { cases.append(c) }
                    current = ConformanceCase(file: f, name: String(line.dropFirst(4)), source: "", expectations: [], line: n + 1)
                    inExpect = false
                } else if line == "---" {
                    inExpect = true
                } else if current != nil {
                    if inExpect {
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty && !t.hasPrefix("#") { current!.expectations.append(t) }
                    } else {
                        current!.source += line + "\n"
                    }
                }
            }
            if let c = current { cases.append(c) }
        }
        return cases
    }

    static let cases = load()
}

@Suite struct ConformanceTests {
    @Test func suiteIsLargeEnough() {
        #expect(Conformance.cases.count >= 150, "only \(Conformance.cases.count) cases")
    }

    @Test(arguments: Conformance.cases)
    func run(_ c: ConformanceCase) throws {
        let session = BurinSession(projectRoot: Conformance.directory)
        let result = session.evaluate(c.source, name: Conformance.directory.appendingPathComponent("case.burin").path)
        let src = session.source!
        let rendered = result.diagnostics.map { $0.render(src) }.joined(separator: "\n")
        let interp = Interpreter(source: src, shared: EvalShared(context: KernelContext(), options: EvalOptions(), loader: nil))
        interp.unitName = result.lengthUnit
        func part(_ n: String) throws -> Solid {
            guard let p = result.part(named: n) else { throw Fail("unknown part \(n)\n\(rendered)") }
            guard let s = p.solid else { throw Fail("part \(n) is invalid\n\(rendered)") }
            return s
        }
        func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }
        for e in c.expectations {
            let w = e.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            switch w[0] {
            case "ok":
                #expect(result.diagnostics.isEmpty, "expected no diagnostic, got:\n\(rendered)")
            case "noerror":
                #expect(result.errors.isEmpty, "expected no error, got:\n\(rendered)")
            case "error", "warning":
                let matching = result.diagnostics.filter { $0.code == w[1] }
                #expect(!matching.isEmpty, "expected \(w[1]), got:\n\(rendered.isEmpty ? "(none)" : rendered)")
                if w.count > 2, let first = matching.first {
                    let (l, col) = src.location(first.range.start)
                    #expect("\(l):\(col)" == w[2], "\(w[1]) at \(l):\(col), expected \(w[2])")
                }
            case "only":
                let codes = Set(result.diagnostics.map(\.code))
                #expect(codes == Set(w.dropFirst()), "diagnostics \(codes.sorted()), expected \(w.dropFirst())\n\(rendered)")
            case "message":
                let text = w.dropFirst().joined(separator: " ")
                #expect(rendered.contains(text), "expected text « \(text) » in:\n\(rendered)")
            case "fix":
                let text = w.dropFirst().joined(separator: " ")
                #expect(result.diagnostics.contains { $0.fixes.contains { $0.replacement.trimmingCharacters(in: .whitespacesAndNewlines) == text } }, "expected fix « \(text) »\n\(rendered)")
            case "value":
                guard let v = result.globals[w[1]] else {
                    Issue.record("no value \(w[1])\n\(rendered)")
                    continue
                }
                let got = interp.display(v)
                #expect(got == w.dropFirst(2).joined(separator: " "), "\(w[1]) = \(got)")
            case "volume", "area":
                let s = try part(w[1])
                let got = w[0] == "volume" ? s.volume : s.area
                let want = Double(w[2])!, tol = w.count > 3 ? Double(w[3])! : max(1e-6, 1e-9 * abs(want))
                #expect(near(got, want, tol), "\(w[0]) \(w[1]) = \(got), expected \(want) ± \(tol)")
            case "genus":
                let g = try part(w[1]).genus
                #expect(g == Int(w[2])!, "genus = \(g)")
            case "tris":
                let n = try part(w[1]).triangleCount
                #expect(n == Int(w[2])!, "tris = \(n)")
            case "size", "min", "max":
                let b = try part(w[1]).bbox
                let v = w[0] == "size" ? b.size : (w[0] == "min" ? b.min : b.max)
                let want = Vec3(Double(w[2])!, Double(w[3])!, Double(w[4])!)
                #expect(length(v - want) < 1e-6, "\(w[0]) \(w[1]) = \(v), expected \(want)")
            case "tags":
                let s = try part(w[1])
                let topo = try s.topology()
                let tags = Set(topo.faces.flatMap { s.faceInfo[$0.faceID]?.tags ?? [] })
                let want = Set(w.count > 2 ? w[2].split(separator: ",").map(String.init) : [])
                #expect(tags == want, "tags \(tags.sorted())")
            case "hastag":
                let s = try part(w[1])
                let topo = try s.topology()
                #expect(topo.faces.contains { s.faceInfo[$0.faceID]?.tags.contains(w[2]) ?? false }, "no tag \(w[2])")
            case "faces":
                let n = try part(w[1]).topology().faces.count
                #expect(n == Int(w[2])!, "faces = \(n)")
            case "components":
                let n = try part(w[1]).componentCount
                #expect(n == Int(w[2])!, "components = \(n)")
            case "parts":
                #expect(result.allParts.filter { $0.solid != nil }.count == Int(w[1])!)
            case "invalid":
                #expect(result.part(named: w[1])?.solid == nil, "part \(w[1]) should be invalid")
            case "checks":
                #expect(result.checks.count == Int(w[1])!)
                #expect(result.checks.filter { !$0.passed }.count == Int(w[2])!)
            case "param":
                guard let p = result.params.first(where: { $0.name == w[1] }) else {
                    Issue.record("no param \(w[1])")
                    continue
                }
                #expect(interp.display(p.value) == w.dropFirst(2).joined(separator: " "))
            case "color":
                let s = try part(w[1])
                let looks = Set(s.faceInfo.values.compactMap(\.appearance?.name))
                #expect(looks.contains(w[2]), "appearances \(looks)")
            default:
                Issue.record("unknown expectation \(e)")
            }
        }
    }
}

struct Fail: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}
