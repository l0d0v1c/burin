import ArgumentParser
import Foundation
import BurinLang
import BurinSession
#if canImport(BurinApple)
import BurinApple
#endif

/// Exit codes (§9).
enum Code: Int32 {
    case ok = 0, language = 1, check = 2, io = 3, limit = 4
}

func resultCode(_ r: EvalResult) -> Code {
    let errors = r.errors
    if errors.isEmpty { return .ok }
    if errors.contains(where: { $0.code == "E801" }) { return .limit }
    if errors.contains(where: { $0.code == "E501" }) { return .io }
    if errors.allSatisfy({ $0.code == "E601" }) { return .check }
    return .language
}

func printErr(_ s: String) {
    if !s.isEmpty { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
}

func printJSON(_ obj: Any) {
    if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .prettyPrinted]),
       let s = String(data: d, encoding: .utf8) {
        print(s)
    }
}

struct Common: ParsableArguments {
    @Argument(help: "Fichier .burin") var file: String
    @Option(name: .customLong("set"), help: "Surcharge d'un paramètre : nom=valeur (ex. épaisseur=5mm)") var sets: [String] = []
    @Flag(help: "Sortie JSON") var json = false
    @Option(help: "Temps maximal d'évaluation (s)") var timeout: Double = 30

    func session() throws -> (BurinSession, EvalResult) {
        let url = URL(fileURLWithPath: file)
        let s = BurinSession(projectRoot: url.deletingLastPathComponent())
        var opts = EvalOptions()
        opts.timeLimit = timeout
        for kv in sets {
            guard let eq = kv.firstIndex(of: "=") else {
                throw ValidationError("--set attend nom=valeur, reçu « \(kv) »")
            }
            opts.overrides[String(kv[..<eq])] = String(kv[kv.index(after: eq)...])
        }
        s.options = opts
        do {
            return (s, try s.evaluateFile(url))
        } catch {
            printErr("burin: \(error)")
            throw ExitCode(Code.io.rawValue)
        }
    }
}

struct Build: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Évalue un fichier et exporte (GLB, STL, OBJ, USDZ).")
    @OptionGroup var common: Common
    @Option(name: .short, help: "Fichier de sortie (répétable)") var output: [String] = []
    @Option(help: "N'exporter que cette pièce") var part: String?
    @Flag(help: "Toute erreur fait échouer la construction (défaut)") var strict = false
    @Flag(help: "Exporte les pièces valides malgré les erreurs") var lenient = false

    func run() throws {
        #if canImport(BurinApple)
        AppleExport.register()
        #endif
        let (s, r) = try common.session()
        var code = resultCode(r)
        var written: [String] = []
        var ioError: String?
        // Refuse unknown formats before writing anything.
        let known = ["glb", "stl", "obj"] + BurinSession.platformWriters.keys
        if let bad = output.first(where: { !known.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }) {
            printErr("burin: format d'export non pris en charge : \(bad) (formats : \(known.sorted().joined(separator: ", ")))")
            throw ExitCode(Code.io.rawValue)
        }
        if code == .ok || lenient {
            for o in output {
                do {
                    try s.export(to: URL(fileURLWithPath: o), part: part)
                    written.append(o)
                } catch {
                    ioError = "\(o) : \(error)"
                    code = .io
                    break
                }
            }
        }
        if common.json {
            var obj: [String: Any] = ["parts": s.summaryJSON(), "diagnostics": s.diagnosticsJSON(), "outputs": written,
                                      "duration_ms": r.duration * 1000]
            if let ioError { obj["io_error"] = ioError }
            printJSON(obj)
        } else {
            printErr(s.renderDiagnostics())
            if let ioError { printErr("burin: écriture impossible : \(ioError)") }
            for l in s.summaryLines() { print(l) }
            for w in written { print("écrit : \(w)") }
            if code != .ok && written.isEmpty && !output.isEmpty { printErr("burin: aucun fichier écrit") }
        }
        if code != .ok { throw ExitCode(code.rawValue) }
    }
}

struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Évalue et lance les vérifications, sans export.")
    @OptionGroup var common: Common

    func run() throws {
        let (s, r) = try common.session()
        if common.json {
            printJSON(["parts": s.summaryJSON(), "diagnostics": s.diagnosticsJSON(),
                       "checks": r.checks.map { ["passed": $0.passed, "warn": $0.warnOnly, "message": $0.message] }])
        } else {
            printErr(s.renderDiagnostics())
            let failed = r.checks.filter { !$0.passed }.count
            print("\(r.checks.count) vérification(s), \(failed) en échec ; \(r.errors.count) erreur(s), \(r.warnings.count) avertissement(s)")
        }
        let code = resultCode(r)
        if code != .ok { throw ExitCode(code.rawValue) }
    }
}

struct Inspect: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Résumé, tags et paramètres d'une pièce.")
    @OptionGroup var common: Common
    @Option(help: "Pièce à inspecter (toutes par défaut)") var part: String?

    func run() throws {
        let (s, r) = try common.session()
        var parts = s.summaryJSON()
        if let part { parts = parts.filter { ($0["name"] as? String) == part || (($0["name"] as? String)?.hasSuffix("." + part) ?? false) } }
        if common.json {
            let params = r.params.map { p -> [String: Any] in
                var d: [String: Any] = ["name": p.name, "type": p.type.description, "value": describe(p.value, r)]
                if let lo = p.min { d["min"] = describe(lo, r) }
                if let hi = p.max { d["max"] = describe(hi, r) }
                if let st = p.step { d["step"] = describe(st, r) }
                if let l = p.label { d["label"] = l }
                return d
            }
            printJSON(["parts": parts, "params": params, "diagnostics": s.diagnosticsJSON()])
        } else {
            printErr(s.renderDiagnostics())
            for p in r.params {
                print("param \(p.name): \(p.type) = \(describe(p.value, r))\(p.label.map { "  \"\($0)\"" } ?? "")")
            }
            for l in s.summaryLines() where part == nil || l.hasPrefix(part! + ":") || l.contains("." + part! + ":") { print(l) }
        }
        let code = resultCode(r)
        if code != .ok { throw ExitCode(code.rawValue) }
    }

    func describe(_ v: Value, _ r: EvalResult) -> String {
        if case .number(let q) = v { return formatQuantity(q, lengthUnit: r.lengthUnit) }
        return "\(v.typeName)"
    }
}

struct Ref: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Référence compacte du langage.")
    func run() { print(Reference.compact) }
}

struct Grammar: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Grammaire du langage (EBNF).")
    @Flag(help: "Grammaire GBNF pour le décodage contraint (prévue au lot 3)") var gbnf = false
    func run() throws {
        if gbnf {
            printErr("burin: la grammaire GBNF est prévue au lot 3 ; voici l'EBNF")
        }
        print(Reference.ebnf)
    }
}

struct Burin: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "burin",
        abstract: "Moteur de modélisation 3D déclaratif.",
        subcommands: [Build.self, Check.self, Inspect.self, Ref.self, Grammar.self]
    )
}

Burin.main()
