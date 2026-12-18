import Foundation
import BurinKernel
import BurinLang
import BurinIO

/// Resolves `use` paths: `std/…` from the bundled library, anything else
/// relative to the importing file, always inside the project folder (E501).
public final class FileModuleLoader: ModuleLoader {
    public let projectRoot: URL
    public let libraryRoots: [URL]

    public init(projectRoot: URL, libraryRoots: [URL] = []) {
        self.projectRoot = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        self.libraryRoots = libraryRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
    }

    func inside(_ url: URL, _ root: URL) -> Bool {
        let p = url.path, r = root.path
        return p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    public func load(_ path: String, from: String) throws -> SourceFile {
        var candidates: [URL] = []
        if path.hasPrefix("std/") {
            for root in libraryRoots { candidates.append(root.appendingPathComponent(String(path.dropFirst(4)))) }
        }
        let base = URL(fileURLWithPath: from).deletingLastPathComponent()
        let local = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path))
            .standardizedFileURL.resolvingSymlinksInPath()
        for c in candidates where FileManager.default.fileExists(atPath: c.path) {
            return try read(c)
        }
        guard inside(local, projectRoot) else {
            throw Diagnostic("E501", "import refusé : « \(path) » est hors du dossier du projet", at: .none,
                             notes: ["dossier du projet : \(projectRoot.path)"])
        }
        return try read(local)
    }

    func read(_ url: URL) throws -> SourceFile {
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8) else {
            throw Diagnostic("E501", "fichier illisible « \(url.lastPathComponent) »", at: .none)
        }
        return SourceFile(name: url.path, text: text)
    }
}

/// Facade shared by the CLI and the MCP server (A4).
public final class BurinSession {
    public let loader: FileModuleLoader?
    public var options = EvalOptions()
    public private(set) var source: SourceFile?
    public private(set) var result: EvalResult?

    public init(projectRoot: URL? = nil) {
        loader = projectRoot.map { FileModuleLoader(projectRoot: $0, libraryRoots: BurinSession.standardLibraryRoots) }
    }

    /// Bundled standard library folder.
    public static var standardLibraryRoots: [URL] {
        if let url = Bundle.module.url(forResource: "std", withExtension: nil) { return [url] }
        return []
    }

    @discardableResult
    public func evaluate(_ text: String, name: String) -> EvalResult {
        let src = SourceFile(name: name, text: text)
        let r = Interpreter.evaluate(src, options: options, loader: loader)
        source = src
        result = r
        return r
    }

    @discardableResult
    public func evaluateFile(_ url: URL) throws -> EvalResult {
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8) else {
            throw ExportError.io("lecture impossible : \(url.path)")
        }
        return evaluate(text, name: url.path)
    }

    // MARK: Reports

    public func renderDiagnostics() -> String {
        guard let source, let result else { return "" }
        return result.diagnostics.map { $0.render(source) }.joined(separator: "\n")
    }

    /// One line per part (K8).
    public func summaryLines() -> [String] {
        guard let result else { return [] }
        let unit = result.lengthUnit
        var lines: [String] = []
        for p in result.allParts {
            guard let s = p.solid else {
                lines.append("\(p.fullName): invalide")
                continue
            }
            let b = s.bbox
            let size = b.isEmpty ? "vide" : [b.size.x, b.size.y, b.size.z].map { formatQuantity(.length($0), lengthUnit: unit) }.joined(separator: " × ")
            let tags = (try? tagCounts(s)) ?? [:]
            let tagText = tags.keys.sorted().map { "\($0):\(tags[$0]!)" }.joined(separator: ",")
            let warn = result.warnings.filter { p.range.start <= $0.range.start && $0.range.end <= p.range.end }.count
            lines.append("\(p.fullName): \(s.triangleCount) tri, V=\(formatQuantity(Quantity(s.volume, .volume), lengthUnit: unit)), " +
                         "A=\(formatQuantity(Quantity(s.area, .area), lengthUnit: unit)), bbox=\(size), genus=\(s.genus), tags=\(tagText), warn=\(warn)")
        }
        return lines
    }

    public func tagCounts(_ s: Solid) throws -> [String: Int] {
        let topo = try s.topology()
        var counts: [String: Int] = [:]
        for f in topo.faces { for t in s.faceInfo[f.faceID]?.tags ?? [] { counts[t, default: 0] += 1 } }
        return counts
    }

    public func summaryJSON() -> [[String: Any]] {
        guard let result else { return [] }
        return result.allParts.map { p in
            guard let s = p.solid else { return ["name": p.fullName, "valid": false] }
            let b = s.bbox
            return ["name": p.fullName, "valid": true, "triangles": s.triangleCount, "volume_mm3": s.volume, "area_mm2": s.area,
                    "bbox_mm": ["min": [b.min.x, b.min.y, b.min.z], "max": [b.max.x, b.max.y, b.max.z]],
                    "genus": s.genus, "tags": (try? tagCounts(s)) ?? [:]]
        }
    }

    public func diagnosticsJSON() -> [[String: Any]] {
        guard let source, let result else { return [] }
        return result.diagnostics.map { $0.json(source) }
    }

    // MARK: Export

    /// Builds the export tree from the evaluated scene.
    public func exportNodes(part: String? = nil) throws -> [ExportNode] {
        guard let result else { return [] }
        if let part {
            guard let p = result.part(named: part), let s = p.solid else { throw ExportError.io("pièce inconnue ou invalide : \(part)") }
            return [ExportNode(name: p.name, mesh: try MeshExport.mesh(name: p.fullName, solid: s))]
        }
        func node(_ item: SceneItem) throws -> ExportNode? {
            switch item {
            case .part(let p):
                guard let s = p.solid else { return nil }
                return ExportNode(name: p.name, mesh: try MeshExport.mesh(name: p.fullName, solid: s))
            case .assembly(let a):
                return ExportNode(name: a.name, mesh: nil, children: try a.children.compactMap { try node($0.item) })
            }
        }
        return try result.scene.compactMap(node)
    }

    /// Extra writers registered by platform layers (e.g. USDZ in BurinApple).
    nonisolated(unsafe) public static var platformWriters: [String: ([ExportNode], URL) throws -> Void] = [:]

    public func export(to url: URL, part: String? = nil) throws {
        let nodes = try exportNodes(part: part)
        let ext = url.pathExtension.lowercased()
        let meshes = nodes.flatMap(\.allMeshes)
        switch ext {
        case "glb":
            try Data(try GLBWriter.write(nodes)).write(to: url)
        case "stl":
            try Data(STLWriter.write(meshes)).write(to: url)
        case "obj":
            let mtlURL = url.deletingPathExtension().appendingPathExtension("mtl")
            let (obj, mtl) = OBJWriter.write(meshes, mtlName: mtlURL.lastPathComponent)
            try obj.write(to: url, atomically: true, encoding: .utf8)
            try mtl.write(to: mtlURL, atomically: true, encoding: .utf8)
        default:
            if let w = BurinSession.platformWriters[ext] {
                try w(nodes, url)
            } else {
                throw ExportError.unsupportedFormat(ext)
            }
        }
    }
}
