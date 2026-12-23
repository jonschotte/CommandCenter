import Foundation

/// OpenAI's Codex CLI. On this Mac it ships inside the ChatGPT app rather than on PATH.
enum Codex {
    static let bundledBinary = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"

    /// `CODEX_BIN`, then the copy inside ChatGPT.app, then `codex` on a usual PATH folder.
    static var binary: String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["CODEX_BIN"], !env.isEmpty { candidates.append(env) }
        candidates.append(bundledBinary)
        let home = NSHomeDirectory()
        candidates += ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", home + "/.local/bin/codex", home + "/.npm-global/bin/codex"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    static var installed: Bool { binary != nil }

    struct Model: Hashable { let slug: String; let name: String }

    /// The models Codex offers ("visibility": "list"), from the catalog it caches in ~/.codex/models_cache.json.
    static func models() -> [Model] {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".codex/models_cache.json")
        guard let data = FileManager.default.contents(atPath: path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["models"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard let slug = m["slug"] as? String, (m["visibility"] as? String ?? "list") == "list" else { return nil }
            return Model(slug: slug, name: m["display_name"] as? String ?? slug)
        }
    }

    static func displayName(_ slug: String) -> String {
        models().first { $0.slug == slug }?.name ?? slug
    }

    static let sandboxes: [(String, String)] = [
        ("", "Default (from Codex settings)"), ("read-only", "Read only"),
        ("workspace-write", "Can edit this folder"), ("danger-full-access", "Full access (no sandbox)"),
    ]
    static let approvals: [(String, String)] = [
        ("", "Default (from Codex settings)"), ("on-request", "Ask when needed"), ("never", "Never ask"),
    ]

    /// The command line for an interactive Codex session. Flags verified against `codex --help` and
    /// `codex resume --help` (codex-cli 0.180.0-alpha.5.1).
    static func command(model: String, sandbox: String, approval: String, resume: String?, extra: String) -> String {
        var parts = [shellQuote(binary ?? "codex")]
        if let resume { parts += resume.isEmpty ? ["resume", "--last"] : ["resume", shellQuote(resume)] }
        if !model.isEmpty { parts += ["-m", shellQuote(model)] }
        if !sandbox.isEmpty { parts += ["-s", sandbox] }
        if !approval.isEmpty { parts += ["-a", approval] }
        let x = extra.trimmingCharacters(in: .whitespaces)
        if !x.isEmpty { parts.append(x) }
        return parts.joined(separator: " ")
    }

    /// Codex's plan tool: the step marked in progress.
    static func currentStep(_ input: [String: Any]) -> String? {
        guard let plan = input["plan"] as? [[String: Any]] else { return nil }
        return (plan.first { ($0["status"] as? String) == "in_progress" }?["step"] as? String) ?? ""
    }

    /// Files named in an apply_patch body ("*** Update File: path").
    static func patchFiles(_ patch: String) -> [String] {
        patch.split(whereSeparator: \.isNewline).compactMap { line in
            for p in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where line.hasPrefix(p) {
                return (String(line.dropFirst(p.count)) as NSString).lastPathComponent
            }
            return nil
        }
    }
}
