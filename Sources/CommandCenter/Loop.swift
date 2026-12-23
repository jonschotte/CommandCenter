import SwiftUI
import AppKit
import Darwin
import UserNotifications

// Loop mode: an always-on improve → test → review cycle per project.
// The engine is `cc-loop` (Loop/cc-loop.mjs, bundled in Resources/loop). It is the only writer of the loop's
// files; this app reads its JSON output, runs it for every change, and keeps one runner terminal per enabled
// project alive. Runner and preview terminals are plumbing: hidden from the sidebar, reached from the panel.
// Master Chief drives it through the control socket (`loop.*`), except reviewing (keep / undo / discard) and
// pushing / opening PRs, which only Jonathan's click here can do.

struct LoopProject: Identifiable, Equatable {
    let id: String
    let name: String
    let folder: String
    let enabled: Bool
    let running: Bool
    let paused: Bool
    let pausedReason: String?
    let phase: String
    let currentTitle: String?
    let waitingReason: String?
    let cycle: Int
    let spendToday: Double
    let lastResult: String?
    let attention: Int
    let ready: Int
    let needsYou: Int
    let proposed: Int
    let kept: Int
    let nextCycleAt: Date?
    /// Engines the last step chose (Chief's model policy, or a loop.json pin): "claude-code" | "codex"; nil before the first step.
    let buildEngine: String?
    let reviewEngine: String?
    let buildModel: String?
    let reviewModel: String?
    let codexRunsToday: Int
    let codexTokensToday: Int

    init(_ j: CCJSON) {
        id = j["id"] as? String ?? ""
        name = j["name"] as? String ?? id
        folder = j["folder"] as? String ?? ""
        enabled = j["enabled"] as? Bool ?? false
        running = j["running"] as? Bool ?? false
        paused = j["paused"] as? Bool ?? false
        pausedReason = j["pausedReason"] as? String
        phase = j["phase"] as? String ?? "idle"
        currentTitle = j["currentTitle"] as? String
        waitingReason = j["waitingReason"] as? String
        cycle = (j["cycle"] as? NSNumber)?.intValue ?? 0
        spendToday = (j["spendToday"] as? NSNumber)?.doubleValue ?? 0
        lastResult = j["lastResult"] as? String
        attention = (j["attention"] as? NSNumber)?.intValue ?? 0
        let c = j["counts"] as? CCJSON ?? [:]
        ready = (c["ready"] as? NSNumber)?.intValue ?? 0
        needsYou = (c["needsYou"] as? NSNumber)?.intValue ?? 0
        proposed = (c["proposed"] as? NSNumber)?.intValue ?? 0
        kept = (c["kept"] as? NSNumber)?.intValue ?? 0
        nextCycleAt = (j["nextCycleAt"] as? String).flatMap { ISO8601DateFormatter.loop.date(from: $0) }
        let e = j["engines"] as? CCJSON ?? [:]
        buildEngine = e["build"] as? String
        reviewEngine = e["review"] as? String
        buildModel = e["buildModel"] as? String
        reviewModel = e["reviewModel"] as? String
        codexRunsToday = (j["codexRunsToday"] as? NSNumber)?.intValue ?? 0
        codexTokensToday = (j["codexTokensToday"] as? NSNumber)?.intValue ?? 0
    }

    static func engineName(_ e: String?) -> String { e == "codex" ? "Codex" : e == "claude-code" ? "Claude Code" : (e ?? "") }
    /// "Built by Codex (gpt-…) · reviewed by Claude Code", or nil before the loop has picked.
    var enginesLine: String? {
        guard let b = buildEngine else { return nil }
        func label(_ e: String, _ m: String?) -> String { Self.engineName(e) + (m.map { " (\($0))" } ?? "") }
        let r = reviewEngine ?? b
        return r == b && reviewModel == buildModel ? "Engine: \(label(b, buildModel))" : "Builds with \(label(b, buildModel)) · reviews with \(label(r, reviewModel))"
    }
    var usesCodex: Bool { buildEngine == "codex" || reviewEngine == "codex" }

    /// Things worth a look (none of them block the loop except questions it asked).
    var toLookAt: Int { ready + needsYou + proposed + kept }

    var activity: SessionActivity {
        if !enabled { return .exited }
        if needsYou > 0 || ready > 0 { return .needsYou }
        if paused || !running { return .idle }
        return ["building", "scouting"].contains(phase) ? .working : .yourTurn
    }

    var statusLine: String {
        if !enabled { return "Off" }
        if paused { return "Paused: \(pausedReason ?? "")" }
        if !running { return "Starting runner…" }
        switch phase {
        case "building": return "Working on: \(currentTitle ?? "")"
        case "scouting": return "Looking for new ideas"
        case "retro": return "Checking how it's going"
        case "waiting": return waitingReason ?? "Waiting"
        default:
            if let w = waitingReason { return w }
            if let n = nextCycleAt, n > Date() { return "Resting · next step at \(n.formatted(date: .omitted, time: .shortened))" }
            return "Between steps"
        }
    }
}

extension ISO8601DateFormatter {
    static let loop: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
}

struct LoopItem: Identifiable {
    let id: String
    let why: String
    let keptAt: Date?
    let reviewBy: Date?
    let acceptedBy: String?
    let checks: String?
    let fixRounds: Int?
    let updatedAt: Date?
    let undoQueued: String?
    let reviewVerdict: String?
    let title: String
    let detail: String
    let kind: String
    let size: String
    let risk: String
    let status: String
    let source: String
    let priority: Int
    let attempts: Int
    let branch: String?
    let prUrl: String?
    let blocker: String?
    let summary: String?
    let notes: [String]
    let reviewFindings: [String]
    let worktree: String?

    init(_ j: CCJSON) {
        worktree = j["worktree"] as? String
        why = j["why"] as? String ?? ""
        let d = { (k: String) in (j[k] as? String).flatMap { ISO8601DateFormatter.loop.date(from: $0) } }
        keptAt = d("keptAt"); reviewBy = d("reviewBy"); updatedAt = d("updatedAt")
        acceptedBy = j["acceptedBy"] as? String
        checks = j["checks"] as? String
        fixRounds = (j["fixRounds"] as? NSNumber)?.intValue
        undoQueued = j["undoQueued"] as? String
        reviewVerdict = (j["review"] as? CCJSON)?["verdict"] as? String
        id = j["id"] as? String ?? ""
        title = j["title"] as? String ?? ""
        detail = j["detail"] as? String ?? ""
        kind = j["kind"] as? String ?? ""
        size = j["size"] as? String ?? ""
        risk = j["risk"] as? String ?? ""
        status = j["status"] as? String ?? ""
        source = j["source"] as? String ?? ""
        priority = (j["priority"] as? NSNumber)?.intValue ?? 50
        attempts = (j["attempts"] as? NSNumber)?.intValue ?? 0
        branch = j["branch"] as? String
        prUrl = j["prUrl"] as? String
        blocker = j["blocker"] as? String
        summary = j["summary"] as? String
        notes = j["notes"] as? [String] ?? []
        let review = j["review"] as? CCJSON
        reviewFindings = (review?["findings"] as? [CCJSON] ?? []).map { "\($0["severity"] as? String ?? ""): \($0["issue"] as? String ?? "")" }
    }
}

final class LoopStore: ObservableObject {
    static let shared = LoopStore()
    @Published var projects: [LoopProject] = []
    @Published var status: [String: CCJSON] = [:]
    @Published var message: String?
    @Published var engineProblem: String?

    private let queue = DispatchQueue(label: "cc.loop", qos: .utility)
    private var timer: Timer?
    private var nodePath: String?
    private var eventOffsets: [String: UInt64] = [:]
    private var launchedAt: [String: Date] = [:]
    private var watching: Set<String> = []

    var scriptPath: String {
        if let p = ProcessInfo.processInfo.environment["CC_LOOP_SCRIPT"], !p.isEmpty { return p }
        return (Bundle.main.resourcePath ?? "") + "/loop/cc-loop.mjs"
    }
    static var root: String {
        ProcessInfo.processInfo.environment["CC_LOOP_DIR"] ?? NSHomeDirectory() + "/.commandcenter/loop"
    }

    func start() {
        guard timer == nil else { return }
        queue.async {
            self.nodePath = Self.findNode()
            self.installShim()
            DispatchQueue.main.async {
                if self.nodePath == nil { self.engineProblem = "Node.js wasn't found on your login PATH; Loop mode needs it." }
                else if !FileManager.default.fileExists(atPath: self.scriptPath) { self.engineProblem = "The loop engine is missing from the app bundle (\(self.scriptPath))." }
                self.refresh()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
    }

    /// The login shell's node (nvm etc.), resolved once.
    private static func findNode() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "command -v node"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(10)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return nil }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return s.split(separator: "\n").map(String.init).last(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
    }

    /// `~/.local/bin/cc-loop` so Jonathan (and Chief's sessions) can use the engine from any terminal.
    private func installShim() {
        guard let node = nodePath, FileManager.default.fileExists(atPath: scriptPath), Bundle.main.bundleIdentifier != nil else { return }
        let dir = NSHomeDirectory() + "/.local/bin"
        let file = dir + "/cc-loop"
        let body = "#!/bin/bash\n# Command Center Loop mode engine (written by Command Center).\nexec \(shellQuote(node)) \(shellQuote(scriptPath)) \"$@\"\n"
        if (try? String(contentsOfFile: file, encoding: .utf8)) == body { return }
        if let existing = try? String(contentsOfFile: file, encoding: .utf8), !existing.contains("written by Command Center") { return } // not ours
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? body.write(toFile: file, atomically: true, encoding: .utf8)
        chmod(file, 0o755)
    }

    // MARK: engine calls

    struct RunResult { let code: Int32; let out: String; let err: String }

    /// Runs cc-loop synchronously. Call off the main thread.
    func runRaw(_ args: [String], timeout: TimeInterval = 60) -> RunResult {
        guard let node = nodePath ?? Self.findNode() else { return RunResult(code: 127, out: "", err: "node not found") }
        if nodePath == nil { nodePath = node }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = [scriptPath] + args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":" + (node as NSString).deletingLastPathComponent + ":" + NSHomeDirectory() + "/.local/bin:/opt/homebrew/bin"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        var outData = Data(), errData = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        do { try p.run() } catch { return RunResult(code: 126, out: "", err: "\(error)") }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        g.wait()
        return RunResult(code: p.terminationStatus, out: String(data: outData, encoding: .utf8) ?? "", err: String(data: errData, encoding: .utf8) ?? "")
    }

    func runJSON(_ args: [String], timeout: TimeInterval = 60) throws -> CCJSON {
        let r = runRaw(args, timeout: timeout)
        guard r.code == 0 else {
            let msg = r.err.split(separator: "\n").map(String.init).last(where: { $0.hasPrefix("cc-loop:") })?.replacingOccurrences(of: "cc-loop: ", with: "")
                ?? r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CCFailure(code: r.code == 2 ? "bad_request" : "loop_error", message: msg.isEmpty ? "cc-loop exited \(r.code)" : msg)
        }
        guard let j = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? CCJSON else { throw CCFailure(code: "loop_error", message: "cc-loop didn't return JSON") }
        return j
    }

    /// Fire-and-forget from the UI: shows errors in `message`, refreshes after.
    func perform(_ args: [String], project: String? = nil, done: ((CCJSON) -> Void)? = nil) {
        queue.async {
            do {
                let r = try self.runJSON(args, timeout: ["ship", "checks", "undo"].contains(args.first ?? "") ? 1800 : 60)
                DispatchQueue.main.async { done?(r); self.refresh(); if let project { self.refreshStatus(project) } }
            } catch {
                DispatchQueue.main.async { self.message = (error as? CCFailure)?.message ?? "\(error)" }
            }
        }
    }

    /// Messages being processed by the Tell box, per project.
    @Published var telling: Set<String> = []

    func tell(_ project: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !telling.contains(project) else { return }
        telling.insert(project)
        // Show Jonathan's message right away; the engine logs it too.
        if var st = status[project] {
            var log = st["tell"] as? [CCJSON] ?? []
            log.append(["from": "jonathan", "text": t, "at": ISO8601DateFormatter.loop.string(from: Date()), "pending": true])
            st["tell"] = log; status[project] = st
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = self.runRaw(["tell", project, "--text", t], timeout: 420)
            DispatchQueue.main.async {
                self.telling.remove(project)
                if r.code != 0 { self.message = "The loop couldn't take that message: \(r.err.split(separator: "\n").last.map(String.init) ?? "error")" }
                self.refreshStatus(project)
            }
        }
    }

    func refresh() {
        queue.async {
            guard let r = try? self.runJSON(["list"], timeout: 20) else { return }
            let list = (r["projects"] as? [CCJSON] ?? []).map(LoopProject.init)
            DispatchQueue.main.async {
                if self.projects != list { self.projects = list }
                self.ensureRunners()
                self.tidyPreviews()
                self.checkEvents()
                for id in self.watching { self.refreshStatus(id) }
            }
        }
    }

    func refreshStatus(_ id: String) {
        queue.async {
            guard let r = try? self.runJSON(["status", id], timeout: 20) else { return }
            DispatchQueue.main.async { self.status[id] = r }
        }
    }
    func watch(_ id: String, _ on: Bool) { if on { watching.insert(id); refreshStatus(id) } else { watching.remove(id) } }

    // MARK: runners

    static func runnerName(_ p: LoopProject) -> String { "\(p.name) · Runner" }

    /// Runner terminals are recognised by their command, not their name, so renaming one is safe.
    static func isRunner(_ s: Session, _ p: LoopProject) -> Bool {
        let c = s.spec.command
        return c.contains("cc-loop.mjs") && (c.hasSuffix(" run " + shellQuote(p.id)) || c.hasSuffix(" run " + p.id))
    }
    static func isLoopTerminal(_ s: Session) -> Bool { s.spec.command.contains("cc-loop.mjs") }

    func runnerSession(_ p: LoopProject) -> Session? {
        SessionStore.shared?.sessions.first { Self.isRunner($0, p) && $0.isRunning }
    }

    /// Loop terminals used to live in a "Loop" sidebar group. They're hidden now, so drop that group once it
    /// holds nothing else (deleting a group never closes terminals).
    private var groupCleaned = false
    private func cleanOldGroup() {
        guard !groupCleaned, let store = SessionStore.shared else { return }
        groupCleaned = true
        let groups = GroupStore.shared
        guard let g = groups.groups.first(where: { $0.name == "Loop" }) else { return }
        for s in store.sessions where Self.isLoopTerminal(s) { groups.forget(GroupKey.of(s)) }
        if !groups.assignments.values.contains(g.id) { groups.delete(g) }
    }

    func previewSession(_ projectID: String) -> Session? {
        SessionStore.shared?.sessions.first { s in
            let c = s.spec.command
            return c.contains("cc-loop.mjs") && (c.contains(" preview \(shellQuote(projectID))") || c.contains(" preview \(projectID)"))
        }
    }

    /// Preview terminals are hidden, so close one once its preview has ended (showing why, if it failed early).
    private func tidyPreviews() {
        guard let store = SessionStore.shared else { return }
        for p in projects {
            for s in store.sessions where s.spec.command.contains("cc-loop.mjs") && (s.spec.command.contains(" preview \(shellQuote(p.id))") || s.spec.command.contains(" preview \(p.id)")) {
                guard Date().timeIntervalSince(s.started) > 20, runningPreview(p.id) == nil else { continue }
                let tail = s.preview(lines: 8).joined(separator: "\n")
                if tail.contains("NEEDS JONATHAN") || tail.contains("refusing") || tail.contains("failed") {
                    message = "The preview stopped:\n" + tail.replacingOccurrences(of: "── session ended · shell ready ──", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                store.close(s)
            }
        }
    }

    func stopPreview(_ projectID: String) {
        if let s = previewSession(projectID) { SessionStore.shared?.close(s) }
    }

    /// "Add pytest scaffolding and tests for trial distance helpers" → "Add pytest scaffolding and tests…"
    static func shortTitle(_ t: String, max: Int = 34) -> String {
        guard t.count > max else { return t }
        var out = ""
        for w in t.split(separator: " ") {
            if out.count + w.count + 1 > max { break }
            out += (out.isEmpty ? "" : " ") + w
        }
        return (out.isEmpty ? String(t.prefix(max)) : out) + "…"
    }

    /// One runner terminal per enabled project. Paused projects keep their runner (it just waits).
    private func ensureRunners() {
        guard let store = SessionStore.shared, let node = nodePath, FileManager.default.fileExists(atPath: scriptPath) else { return }
        for p in projects where p.enabled && !p.running {
            if let t = launchedAt[p.id], Date().timeIntervalSince(t) < 90 { continue }
            launchedAt[p.id] = Date()
            // The engine says no runner is alive (pid gone or no heartbeat for 3 minutes). A leftover runner
            // terminal has dropped back to a shell, so replace it instead of keeping a stale tab around.
            for old in store.sessions where Self.isRunner(old, p) { store.close(old) }
            let cmd = "\(shellQuote(node)) \(shellQuote(scriptPath)) run \(shellQuote(p.id))"
            let spec = LaunchSpec(name: Self.runnerName(p), directory: p.folder, kind: .custom, model: "", modelLabel: "", command: cmd)
            let previous = store.selection
            let s = store.launch(spec)
            store.selection = previous
            _ = s
        }
        cleanOldGroup()
    }

    /// The preview the engine says is up (preview.json, written once the app answers; removed when it stops).
    struct RunningPreview { let url: URL; let item: String? }
    func runningPreview(_ projectID: String) -> RunningPreview? {
        let file = Self.root + "/p/\(projectID)/preview.json"
        guard let data = FileManager.default.contents(atPath: file),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let u = (j["url"] as? String).flatMap(URL.init(string:)),
              let pid = j["pid"] as? Int, kill(pid_t(pid), 0) == 0 else { return nil }
        return RunningPreview(url: u, item: j["item"] as? String)
    }

    /// For a preview terminal's own menu: the URL if that terminal's preview is the one running.
    func previewURL(for s: Session) -> URL? {
        let c = s.spec.command
        guard c.contains("cc-loop.mjs") && c.contains(" preview ") else { return nil }
        for p in projects where c.contains(" preview \(shellQuote(p.id))") || c.contains(" preview \(p.id)") {
            guard let pv = runningPreview(p.id) else { continue }
            if let item = pv.item { if c.contains(item) { return pv.url } } else { return pv.url }
        }
        return nil
    }

    /// Runs the project's app on localhost (sandboxed) in its own terminal and opens the browser when it's up.
    /// `target`: an item id, "loop" (the loop's version) or nil (the base branch).
    func startPreview(_ p: LoopProject, target: String?, label: String) {
        guard let store = SessionStore.shared, let node = nodePath else { message = "Node.js wasn't found; can't start a preview."; return }
        if let pv = runningPreview(p.id) {
            if pv.item == target { NSWorkspace.shared.open(pv.url); return }
            stopPreview(p.id) // one preview at a time
        }
        var cmd = "\(shellQuote(node)) \(shellQuote(scriptPath)) preview \(shellQuote(p.id))"
        if let target { cmd += " " + shellQuote(target) }
        cmd += " --open"
        let previous = store.selection
        _ = store.launch(LaunchSpec(name: "Preview · " + Self.shortTitle(label), directory: p.folder, kind: .custom, model: "", modelLabel: "", command: cmd))
        store.selection = previous
    }

    // MARK: notifications

    private func checkEvents() {
        for p in projects {
            let file = Self.root + "/p/\(p.id)/events.jsonl"
            guard let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? UInt64 else { continue }
            guard let off = eventOffsets[p.id] else { eventOffsets[p.id] = size; continue } // start at the end
            if size < off { eventOffsets[p.id] = 0; continue }
            if size == off { continue }
            guard let h = FileHandle(forReadingAtPath: file) else { continue }
            try? h.seek(toOffset: off)
            let data = h.readDataToEndOfFile()
            try? h.close()
            eventOffsets[p.id] = off + UInt64(data.count)
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? CCJSON,
                      let kind = e["kind"] as? String, ["ready", "needs_you", "paused", "failed", "proposed", "shipped"].contains(kind) else { continue }
                notify(project: p, text: e["text"] as? String ?? kind)
            }
        }
    }

    private func notify(project: LoopProject, text: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = "Loop · \(project.name)"
        c.body = text
        c.sound = .default
        c.userInfo = ["loop": project.id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { err in
            if err != nil { DispatchQueue.main.async { NSApp.requestUserAttention(.informationalRequest) } }
        }
    }

    // MARK: control socket (Master Chief). Runs on the socket's thread, never the main thread.

    func control(_ method: String, _ p: CCJSON) throws -> CCJSON {
        func str(_ k: String) -> String? { (p[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func need(_ k: String) throws -> String { guard let v = str(k) else { throw CCFailure(code: "bad_request", message: "\(k) required") }; return v }
        let action = String(method.dropFirst("loop.".count))
        var args: [String]
        switch action {
        case "list": args = ["list"]
        case "status": args = ["status", try need("project")]
        case "events": args = ["events", try need("project")]
        case "start", "pause", "resume", "wake", "stop": args = [action, try need("project")]
            if action == "pause", let r = str("reason") { args += ["--reason", r] }
        case "init":
            let folder = (try need("folder") as NSString).expandingTildeInPath
            args = ["init", folder]; if let n = str("name") { args += ["--name", n] }
        case "add":
            args = ["add", try need("project"), "--title", try need("title"), "--source", "chief"]
            for k in ["detail", "kind", "size", "risk"] { if let v = str(k) { args += ["--\(k)", v] } }
            if let n = p["priority"] as? Int { args += ["--priority", String(n)] }
        case "approve", "reject", "park":
            args = [action, try need("project"), try need("item")]
            if let r = str("reason") { args += ["--reason", r] }
        case "answer": args = ["answer", try need("project"), try need("item"), "--text", try need("text")]
        case "tell":
            let r = try runJSON(["tell", try need("project"), "--text", try need("text")], timeout: 420)
            DispatchQueue.main.async { self.refresh() }
            return r
        case "ship", "discard", "merged", "keep", "undo":
            throw CCFailure(code: "jonathan_only", message: "Reviewing (keep / undo / discard), pushing and opening PRs are Jonathan's clicks in Command Center → Loop. Tell him what's there to look at.")
        default: throw CCFailure(code: "unknown_method", message: method)
        }
        let r = try runJSON(args, timeout: 60)
        DispatchQueue.main.async { self.refresh() }
        return r
    }
}

// MARK: - Views

struct LoopSidebarRow: View {
    let project: LoopProject
    var body: some View {
        HStack(spacing: 8) {
            ActivityDot(activity: project.activity, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).lineLimit(1)
                Text(project.statusLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            CountBadge(count: project.toLookAt)
        }
    }
}

func addLoopProject(store: SessionStore) {
    guard let folder = pickFolder() else { return }
    LoopStore.shared.perform(["init", folder]) { r in
        if let id = (r["project"] as? CCJSON)?["id"] as? String { store.selection = .loop(id) }
    }
}

/// One screen per project: what the loop is doing, a box to talk to it, the loop's version, things to look at
/// (none of which block it), ideas, what's next, and history.
struct LoopProjectView: View {
    @ObservedObject var loop = LoopStore.shared
    @EnvironmentObject var store: SessionStore
    let id: String
    @State private var tellText = ""
    @State private var newTitle = ""
    @State private var answers: [String: String] = [:]
    @State private var confirmShip: LoopItem?
    @State private var confirmDiscard: LoopItem?
    @State private var confirmUndo: LoopItem?
    @State private var undoReason = ""
    @State private var confirmStop = false
    @State private var diffText: String?
    @State private var diffTitle = ""
    @State private var showHistory = false

    private var project: LoopProject? { loop.projects.first { $0.id == id } }
    private var st: CCJSON { loop.status[id] ?? [:] }
    private var items: [LoopItem] { (st["items"] as? [CCJSON] ?? []).map(LoopItem.init) }
    private var settings: CCJSON { st["settings"] as? CCJSON ?? [:] }
    private var continuous: Bool { (settings["flow"] as? String) == "continuous" }
    private var windowHours: Int { (settings["reviewWindowHours"] as? NSNumber)?.intValue ?? 24 }
    private var base: String { settings["baseBranch"] as? String ?? "the base branch" }

    var body: some View {
        Group {
            if let p = project {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header(p)
                        explainer(p)
                        if let e = loop.engineProblem { banner(e, .red) }
                        if let e = st["settingsError"] as? String { banner(e, .orange) }
                        if let m = loop.message { banner(m, .orange, dismiss: { loop.message = nil }) }
                        tellBox(p)
                        questions()
                        if continuous { loopVersion(p) }
                        toLookAt(p)
                        ideas()
                        upNext()
                        history()
                    }
                    .padding(20)
                    .frame(maxWidth: 900, alignment: .leading)
                }
                .navigationTitle("Loop · \(p.name)")
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.largeTitle).foregroundStyle(.secondary)
                    Text("This Loop project was removed.").font(.headline)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { loop.watch(id, true) }
        .onDisappear { loop.watch(id, false) }
        .sheet(isPresented: Binding(get: { diffText != nil }, set: { if !$0 { diffText = nil } })) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(diffTitle).font(.headline); Spacer(); Button("Close") { diffText = nil }.keyboardShortcut(.cancelAction) }
                ScrollView([.vertical, .horizontal]) {
                    Text(diffText ?? "").font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16).frame(minWidth: 760, minHeight: 520)
        }
        .alert("Undo this change?", isPresented: Binding(get: { confirmUndo != nil }, set: { if !$0 { confirmUndo = nil } })) {
            TextField("Why? (optional; the loop learns from it)", text: $undoReason)
            Button("Undo", role: .destructive) {
                if let it = confirmUndo {
                    var args = ["undo", id, it.id]
                    if !undoReason.trimmingCharacters(in: .whitespaces).isEmpty { args += ["--reason", undoReason] }
                    loop.perform(args, project: id) { r in
                        if (r["undone"] as? Bool) == false { loop.message = "Later changes build on “\(it.title)”, so the loop will take it out carefully as its next task." }
                    }
                }
                confirmUndo = nil; undoReason = ""
            }
            Button("Cancel", role: .cancel) { confirmUndo = nil; undoReason = "" }
        } message: {
            Text("Takes “\(confirmUndo?.title ?? "")” out of the loop's version. The change itself is saved, and the loop remembers you didn't want it.")
        }
        .confirmationDialog("Push and open a pull request?", isPresented: Binding(get: { confirmShip != nil }, set: { if !$0 { confirmShip = nil } })) {
            Button("Push & Open Draft PR") { if let it = confirmShip { loop.perform(["ship", id, it.id, "--confirm"], project: id) }; confirmShip = nil }
        } message: {
            Text("This pushes branch \(confirmShip?.branch ?? "") to origin and opens a draft pull request into \(base) on GitHub, titled “\(confirmShip?.title ?? "")”. Nothing is merged.")
        }
        .confirmationDialog("Discard this change?", isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } })) {
            Button("Discard", role: .destructive) { if let it = confirmDiscard { loop.perform(["discard", id, it.id], project: id) }; confirmDiscard = nil }
        } message: {
            Text("Deletes \(confirmDiscard?.worktree != nil ? "its folder (the uncommitted change)" : "the local branch \(confirmDiscard?.branch ?? "")") and marks “\(confirmDiscard?.title ?? "")” rejected. The loop records it as a lesson.")
        }
        .confirmationDialog("Turn off Loop mode for this project?", isPresented: $confirmStop) {
            Button("Turn Off", role: .destructive) { loop.perform(["stop", id], project: id) }
        } message: {
            Text("The loop stops after its current step. Its version, ideas and history are kept; Start brings it back.")
        }
    }

    // MARK: header & explainer

    @ViewBuilder private func header(_ p: LoopProject) -> some View {
        HStack(alignment: .center, spacing: 12) {
            IconBadge(symbol: "arrow.triangle.2.circlepath", color: Theme.accent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(p.name).font(.title2.weight(.semibold))
                    StatusPill(activity: p.activity)
                }
                HStack(spacing: 6) {
                    if ["building", "scouting", "retro"].contains(p.phase) && p.running && !p.paused { ProgressView().controlSize(.small) }
                    Text(p.statusLine).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if !p.enabled {
                Button { loop.perform(["start", id], project: id) } label: { Label("Start", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            } else if p.paused {
                Button { loop.perform(["resume", id], project: id) } label: { Label("Resume", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            } else {
                Button { loop.perform(["pause", id], project: id) } label: { Label("Pause", systemImage: "pause.fill") }
            }
            Menu {
                Button("Do the Next Step Now") { loop.perform(["wake", id], project: id) }
                Button("Look for New Ideas Now") { loop.perform(["wake", id], project: id) }
                if let s = loop.runnerSession(p) { Button("Show Activity Log") { store.selection = .session(s.id) } }
                Divider()
                Button("Edit Scope (what to work on)…") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/SCOPE.md")) }
                Button("Edit Checks (checks.sh)…") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/checks.sh")) }
                Button("Edit Settings (loop.json)…") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/loop.json")) }
                Button("Test Checks Now") {
                    loop.message = "Running .loop/checks.sh on a fresh copy of \(base)…"
                    loop.perform(["checks", id], project: id) { r in
                        loop.message = (r["pass"] as? Bool) == true ? "Checks passed on a fresh copy of \(base)." : "Checks failed: \((r["tail"] as? String ?? "").suffix(600))"
                    }
                }
                if settings["preview"] is CCJSON { Button("Preview \(base) (without the loop's changes)") { loop.startPreview(p, target: nil, label: "\(p.name) \(base)") } }
                Divider()
                Button("Reveal Run Logs") { reveal(LoopStore.root + "/p/\(id)/runs") }
                if p.enabled { Button("Turn Off Loop Mode…") { confirmStop = true } }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 34)
        }
    }

    @ViewBuilder private func explainer(_ p: LoopProject) -> some View {
        let budget = (settings["dailyBudgetUSD"] as? NSNumber)?.doubleValue ?? 0
        let codexRuns = (settings["dailyCodexRuns"] as? NSNumber)?.intValue
        VStack(alignment: .leading, spacing: 4) {
            if continuous {
                Text("The loop keeps improving \(p.name) on its own. It takes the next idea, builds it in a private copy, tests it, gets an independent review, then adds it to **the loop's version** and moves on. Look at changes whenever you like; anything you haven't looked at is kept after \(windowHours)h. Your own branches are never touched.")
            } else {
                Text("The loop takes the next approved idea, builds it in a private copy, tests it and gets an independent review. Each finished change waits for you below.")
            }
            Text(String(format: "Spent today: $%.2f of $%.0f · building on %@", p.spendToday, budget, base)).foregroundStyle(.tertiary)
            Text([p.enginesLine ?? "Engine: whichever Chief's model policy allows for jobs (picked at the next step)",
                  p.usesCodex ? "Codex today: \(p.codexRunsToday)\(codexRuns.map { " of \($0)" } ?? "") runs, \(p.codexTokensToday.formatted()) tokens (ChatGPT plan, no dollar cost)" : nil]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.tertiary)
                .help("Chief's model policy (area Scheduled jobs) decides between Claude Code and Codex. Pin one with \"engine\" (and \"reviewEngine\") in .loop/loop.json; a pin the policy doesn't allow makes the loop wait.")
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    private func banner(_ text: String, _ color: Color, dismiss: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            if let dismiss { Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless) }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.12)))
    }

    private func section<Content: View>(_ title: String, _ count: Int? = nil, subtitle: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                if let count { CountBadge(count: count) }
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            content()
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).glowCard()
    }

    // MARK: tell the loop

    @ViewBuilder private func tellBox(_ p: LoopProject) -> some View {
        let log = Array((st["tell"] as? [CCJSON] ?? []).suffix(8))
        let busy = loop.telling.contains(id)
        card {
            Label("Tell the loop", systemImage: "bubble.left.and.bubble.right").font(.headline)
            if log.isEmpty {
                Text("Ask it anything or tell it what you want, in plain English. For example: “focus on the search page next”, “why did you skip the login tests?”, “add a test for the review workflow”, “pause until Monday”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(log.enumerated()), id: \.offset) { _, m in tellMessage(m) }
            if busy {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking…").font(.caption).foregroundStyle(.secondary) }
            }
            HStack(alignment: .bottom) {
                TextField("Message the loop…", text: $tellText, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                    .onSubmit { send() }
                    .disabled(busy)
                Button("Send") { send() }.buttonStyle(.borderedProminent)
                    .disabled(busy || tellText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func send() {
        let t = tellText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        loop.tell(id, t); tellText = ""
    }

    @ViewBuilder private func tellMessage(_ m: CCJSON) -> some View {
        let mine = (m["from"] as? String) == "jonathan"
        HStack {
            if mine { Spacer(minLength: 60) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                Text(m["text"] as? String ?? "")
                    .font(.callout).textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(mine ? Theme.accent.opacity(0.18) : Color.secondary.opacity(0.12)))
                ForEach(m["applied"] as? [String] ?? [], id: \.self) { a in
                    Label(a, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !mine { Spacer(minLength: 60) }
        }
    }

    // MARK: questions (the only thing that holds an item up)

    @ViewBuilder private func questions() -> some View {
        let blocked = items.filter { $0.status == "needs_jonathan" }
        if !blocked.isEmpty {
            section("The loop has a question", blocked.count, subtitle: "It's working on other things meanwhile") {
                ForEach(blocked) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        Label(it.blocker ?? "Needs your input", systemImage: "questionmark.bubble.fill").font(.callout).foregroundStyle(.orange)
                        HStack {
                            TextField("Your answer", text: Binding(get: { answers[it.id] ?? "" }, set: { answers[it.id] = $0 })).textFieldStyle(.roundedBorder)
                            Button("Send") {
                                let t = answers[it.id] ?? ""
                                guard !t.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                loop.perform(["answer", id, it.id, "--text", t], project: id); answers[it.id] = nil
                            }
                            Button("Skip It") { loop.perform(["reject", id, it.id, "--reason", "skipped instead of answering"], project: id) }
                        }
                    }
                }
            }
        }
    }

    // MARK: the loop's version

    @ViewBuilder private func loopVersion(_ p: LoopProject) -> some View {
        let lv = st["loopVersion"] as? CCJSON
        let n = (lv?["changes"] as? NSNumber)?.intValue ?? 0
        let pv = loop.runningPreview(id)
        let retro = st["lastRetro"] as? CCJSON
        card {
            HStack(alignment: .firstTextBaseline) {
                Label("The loop's version", systemImage: "square.stack.3d.up.fill").font(.headline)
                Text(n == 0 ? "no changes yet" : "\(base) + \(n) change\(n == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if settings["preview"] is CCJSON {
                    if let pv {
                        Button { NSWorkspace.shared.open(pv.url) } label: { Label("Open Preview", systemImage: "safari") }.buttonStyle(.borderedProminent)
                        Button("Stop Preview") { loop.stopPreview(id) }
                    } else {
                        Button { loop.startPreview(p, target: "loop", label: "\(p.name) (loop's version)") } label: { Label("Try It", systemImage: "play.rectangle") }
                            .buttonStyle(.borderedProminent).disabled(lv == nil)
                            .help("Runs the loop's version of the app on localhost and opens it in your browser")
                    }
                }
                Button("See All Changes") { showText("All changes in the loop's version", ["loopdiff", id]) }.disabled(n == 0)
                Button("Save as Patch…") { savePatch(p) }.disabled(n == 0)
                    .help("One patch file with every change, to apply to your own branch with git apply")
                if let f = lv?["folder"] as? String { Button("Open Folder") { reveal(f) } }
            }
            if let retro {
                let ok = (retro["checksPass"] as? Bool) ?? true
                Label {
                    Text("Last check-up: ").bold() + Text(retro["assessment"] as? String ?? "")
                } icon: { Image(systemName: ok ? "checkmark.seal" : "exclamationmark.triangle").foregroundStyle(ok ? .green : .orange) }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func savePatch(_ p: LoopProject) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(p.id)-loop.patch"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/Downloads")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loop.perform(["export", id, "--out", url.path], project: id) { r in
            loop.message = "Saved \((r["changes"] as? NSNumber)?.intValue ?? 0) change(s) to \(abbreviatePath(url.path)). Apply it on a branch with: git apply \"\(url.lastPathComponent)\""
        }
    }

    // MARK: changes to look at

    @ViewBuilder private func toLookAt(_ p: LoopProject) -> some View {
        let kept = items.filter { $0.status == "kept" }.sorted { ($0.keptAt ?? .distantPast) > ($1.keptAt ?? .distantPast) }
        let ready = items.filter { $0.status == "ready" }
        let shipped = items.filter { $0.status == "shipped" }
        if !kept.isEmpty || !ready.isEmpty || !shipped.isEmpty {
            section(continuous ? "Changes to look at" : "Ready for you", kept.count + ready.count,
                    subtitle: continuous ? "Optional: the loop doesn't wait for these" : nil) {
                ForEach(kept) { it in keptCard(it) }
                ForEach(ready) { it in readyCard(p, it) }
                ForEach(shipped) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        HStack {
                            Text("Pull request open; marked done when it's merged.").font(.caption).foregroundStyle(.secondary)
                            if let u = it.prUrl, let url = URL(string: u) { Link("Open PR", destination: url).font(.caption) }
                        }
                    }
                }
            }
        }
    }

    private func checkedLine(_ it: LoopItem) -> String {
        var parts: [String] = []
        if let c = it.checks { parts.append("tests \(c)") }
        parts.append(it.reviewFindings.contains { !$0.hasPrefix("minor") } ? "reviewer had notes" : "reviewer approved")
        if let r = it.fixRounds, r > 0 { parts.append("\(r) fix round\(r == 1 ? "" : "s")") }
        parts.append("\(it.risk) risk")
        return parts.joined(separator: " · ")
    }

    private func timeLeft(_ d: Date?) -> String {
        guard let d else { return "" }
        let h = d.timeIntervalSinceNow / 3600
        if h <= 0 { return "kept at the next step" }
        return h >= 1 ? "kept automatically in \(Int(h.rounded()))h" : "kept automatically in \(max(1, Int((h * 60).rounded())))m"
    }

    @ViewBuilder private func keptCard(_ it: LoopItem) -> some View {
        card {
            HStack(alignment: .firstTextBaseline) {
                Text(it.title).font(.body.weight(.semibold))
                Spacer()
                Text(timeLeft(it.reviewBy)).font(.caption).foregroundStyle(.tertiary)
            }
            if let s = it.summary, !s.isEmpty { Text(s).font(.callout) }
            if !it.why.isEmpty { (Text("Why: ").bold() + Text(it.why)).font(.caption).foregroundStyle(.secondary) }
            Label(checkedLine(it), systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
            if it.undoQueued != nil { Label("Being taken out as the loop's next task", systemImage: "arrow.uturn.backward").font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("See the Code") { showText(it.title, ["diff", id, it.id]) }
                Spacer()
                Button { loop.perform(["keep", id, it.id], project: id) } label: { Label("Looks Good", systemImage: "hand.thumbsup") }
                Button(role: .destructive) { confirmUndo = it } label: { Label("Undo…", systemImage: "arrow.uturn.backward") }
                    .disabled(it.undoQueued != nil)
            }
        }
    }

    @ViewBuilder private func readyCard(_ p: LoopProject, _ it: LoopItem) -> some View {
        card {
            Text(it.title).font(.body.weight(.semibold))
            if let s = it.summary { Text(s).font(.callout).foregroundStyle(.secondary) }
            Label(checkedLine(it), systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("See the Code") { showText(it.title, ["diff", id, it.id]) }
                if settings["preview"] is CCJSON { Button("Try It") { loop.startPreview(p, target: it.id, label: it.title) } }
                if let wt = it.worktree {
                    Button("Open Folder") { reveal(wt) }
                } else {
                    Button("Push & Open PR…") { confirmShip = it }.buttonStyle(.borderedProminent)
                    Button("Mark Merged") { loop.perform(["merged", id, it.id], project: id) }.help("You merged it yourself")
                }
                Spacer()
                Button("Discard…", role: .destructive) { confirmDiscard = it }
            }
        }
    }

    // MARK: ideas

    @ViewBuilder private func ideas() -> some View {
        let proposed = items.filter { $0.status == "proposed" }
        if !proposed.isEmpty {
            section("Ideas", proposed.count, subtitle: continuous ? "Approve to start sooner; non-risky ones start on their own after \(windowHours)h" : "Approve the ones you want built") {
                ForEach(proposed) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        if !it.why.isEmpty { Text(it.why).font(.callout).foregroundStyle(.secondary) }
                        else if !it.detail.isEmpty { Text(it.detail).font(.callout).foregroundStyle(.secondary).lineLimit(3) }
                        HStack {
                            Text("\(it.size == "S" ? "small" : it.size == "M" ? "medium" : "large") · \(it.risk) risk · from \(it.source == "scout" ? "the loop" : it.source)\(continuous && it.risk == "high" ? " · waits for you (high risk)" : "")")
                                .font(.caption).foregroundStyle(.tertiary)
                            Spacer()
                            Button("Approve") { loop.perform(["approve", id, it.id], project: id) }.buttonStyle(.borderedProminent)
                            Button("Skip") { loop.perform(["reject", id, it.id], project: id) }
                        }
                    }
                }
            }
        }
    }

    // MARK: up next

    @ViewBuilder private func upNext() -> some View {
        let queue = items.filter { ["building", "approved"].contains($0.status) }
            .sorted { ($0.status == "building" ? 1 : 0, $0.priority) > ($1.status == "building" ? 1 : 0, $1.priority) }
        section("Up next", queue.count) {
            card {
                HStack {
                    TextField("Add something for the loop to do", text: $newTitle).textFieldStyle(.roundedBorder).onSubmit { addItem() }
                    Button("Add") { addItem() }.disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if queue.isEmpty { Text("Nothing queued. The loop looks for new ideas when it runs low.").font(.caption).foregroundStyle(.secondary) }
                ForEach(queue) { it in
                    HStack(alignment: .top, spacing: 10) {
                        if it.status == "building" { ProgressView().controlSize(.small).frame(width: 16) }
                        else { Image(systemName: "circle").foregroundStyle(.secondary).frame(width: 16) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.title).fontWeight(it.status == "building" ? .semibold : .regular)
                            if it.status == "building" { Text("Working on it now").font(.caption).foregroundStyle(Theme.accent) }
                            else if let n = it.notes.last, it.attempts > 0 { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        if it.status != "building" { Button("Remove") { loop.perform(["reject", id, it.id], project: id) }.buttonStyle(.borderless).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func addItem() {
        let t = newTitle.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        loop.perform(["add", id, "--title", t], project: id); newTitle = ""
    }

    // MARK: history

    @ViewBuilder private func history() -> some View {
        let done = items.filter { ["accepted", "undone", "failed", "rejected", "done", "parked"].contains($0.status) }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        DisclosureGroup(isExpanded: $showHistory) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(done.prefix(25)) { it in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: historyIcon(it)).foregroundStyle(historyColor(it)).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.title)
                            Text(historyLine(it)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if ["failed", "parked"].contains(it.status) { Button("Try Again") { loop.perform(["approve", id, it.id], project: id) }.buttonStyle(.borderless) }
                        if it.status == "accepted" && continuous { Button("Undo…") { confirmUndo = it }.buttonStyle(.borderless) }
                    }
                }
                if let l = st["lessons"] as? String, !l.isEmpty {
                    Text("What the loop has learned").font(.subheadline.weight(.semibold)).padding(.top, 6)
                    Text(l).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(.top, 8)
        } label: {
            Text("History & what it learned").font(.headline)
        }
    }

    private func historyIcon(_ it: LoopItem) -> String {
        switch it.status { case "accepted", "done": return "checkmark.circle.fill"; case "undone": return "arrow.uturn.backward.circle"; case "failed": return "xmark.octagon"; default: return "minus.circle" }
    }
    private func historyColor(_ it: LoopItem) -> Color {
        switch it.status { case "accepted", "done": return .green; case "failed": return .red; case "undone": return .orange; default: return .secondary }
    }
    private func historyLine(_ it: LoopItem) -> String {
        switch it.status {
        case "accepted": return it.acceptedBy == "auto" ? "Kept automatically (not reviewed in time)" : "You kept it"
        case "undone": return "You took it out" + (it.notes.last.map { " · \($0)" } ?? "")
        case "done": return "Now part of \(base)"
        case "failed": return "The loop gave up" + (it.notes.last.map { " · \($0)" } ?? "")
        case "rejected": return "Skipped" + (it.notes.last.map { " · \($0)" } ?? "")
        default: return it.status
        }
    }

    private func showText(_ title: String, _ args: [String]) {
        diffTitle = title
        DispatchQueue.global().async {
            let r = LoopStore.shared.runRaw(args, timeout: 30)
            DispatchQueue.main.async { diffText = r.code == 0 ? r.out : "Couldn't load it: \(r.err)" }
        }
    }
}
