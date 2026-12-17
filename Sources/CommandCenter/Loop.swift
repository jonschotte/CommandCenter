import SwiftUI
import AppKit
import Darwin
import UserNotifications

// Loop mode: an always-on improve → test → review cycle per project.
// The engine is `cc-loop` (Loop/cc-loop.mjs, bundled in Resources/loop). It is the only writer of the loop's
// files; this app reads its JSON output, runs it for every change, and keeps one runner terminal per enabled
// project alive (in the "Loop" group). Master Chief drives it through the control socket (`loop.*`), except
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
    }

    var activity: SessionActivity {
        if !enabled { return .exited }
        if attention > 0 && (ready > 0 || needsYou > 0) { return .needsYou }
        if paused || !running { return .idle }
        return ["building", "scouting"].contains(phase) ? .working : .yourTurn
    }

    var statusLine: String {
        if !enabled { return "Off" }
        if paused { return "Paused: \(pausedReason ?? "")" }
        if !running { return "Starting runner…" }
        switch phase {
        case "building": return "Building: \(currentTitle ?? "")"
        case "scouting": return "Scouting for ideas"
        case "waiting": return waitingReason ?? "Waiting"
        default: return waitingReason ?? "Idle between cycles"
        }
    }
}

struct LoopItem: Identifiable {
    let id: String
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
                let r = try self.runJSON(args, timeout: ["ship", "checks"].contains(args.first ?? "") ? 1800 : 60)
                DispatchQueue.main.async { done?(r); self.refresh(); if let project { self.refreshStatus(project) } }
            } catch {
                DispatchQueue.main.async { self.message = (error as? CCFailure)?.message ?? "\(error)" }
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

    private func loopGroup() -> SessionGroup {
        let groups = GroupStore.shared
        return groups.groups.first(where: { $0.name == "Loop" }) ?? groups.create("Loop")
    }

    /// Loop terminals (runners, previews) that aren't in any group yet go into "Loop".
    /// One you've moved to another group yourself is left where you put it.
    private func tidyGroups() {
        guard let store = SessionStore.shared else { return }
        let groups = GroupStore.shared
        for s in store.sessions where Self.isLoopTerminal(s) && groups.assignments[GroupKey.of(s)] == nil {
            groups.assign(GroupKey.of(s), to: loopGroup())
        }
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
            GroupStore.shared.assign(GroupKey.of(s), to: loopGroup())
        }
        tidyGroups()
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
    func startPreview(_ p: LoopProject, item: LoopItem?) {
        guard let store = SessionStore.shared, let node = nodePath else { message = "Node.js wasn't found; can't start a preview."; return }
        var cmd = "\(shellQuote(node)) \(shellQuote(scriptPath)) preview \(shellQuote(p.id))"
        if let item { cmd += " " + shellQuote(item.id) }
        cmd += " --open"
        let name = "Preview · " + (item.map { Self.shortTitle($0.title) } ?? "\(p.name) (base branch)")
        let s = store.launch(LaunchSpec(name: name, directory: p.folder, kind: .custom, model: "", modelLabel: "", command: cmd))
        GroupStore.shared.assign(GroupKey.of(s), to: loopGroup())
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
        case "ship", "discard", "merged":
            throw CCFailure(code: "jonathan_only", message: "Pushing, opening PRs and discarding work are Jonathan's clicks in Command Center → Loop. Tell him the change is ready there.")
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
            CountBadge(count: project.ready + project.needsYou + project.proposed)
        }
    }
}

func addLoopProject(store: SessionStore) {
    guard let folder = pickFolder() else { return }
    LoopStore.shared.perform(["init", folder]) { r in
        if let id = (r["project"] as? CCJSON)?["id"] as? String { store.selection = .loop(id) }
    }
}

struct LoopProjectView: View {
    @ObservedObject var loop = LoopStore.shared
    @EnvironmentObject var store: SessionStore
    let id: String
    @State private var newTitle = ""
    @State private var newDetail = ""
    @State private var answers: [String: String] = [:]
    @State private var confirmShip: LoopItem?
    @State private var confirmDiscard: LoopItem?
    @State private var confirmStop = false
    @State private var diffText: String?
    @State private var diffTitle = ""

    private var project: LoopProject? { loop.projects.first { $0.id == id } }
    private var st: CCJSON { loop.status[id] ?? [:] }
    private var items: [LoopItem] { (st["items"] as? [CCJSON] ?? []).map(LoopItem.init) }
    private var settings: CCJSON { st["settings"] as? CCJSON ?? [:] }

    var body: some View {
        Group {
            if let p = project {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header(p)
                        if let e = loop.engineProblem { banner(e, .red) }
                        if let e = st["settingsError"] as? String { banner(e, .orange) }
                        if let m = loop.message { banner(m, .orange, dismiss: { loop.message = nil }) }
                        stats(p)
                        needsYou(p)
                        backlog(p)
                        recent()
                        lessons()
                    }
                    .padding(20)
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
        .confirmationDialog("Push and open a pull request?", isPresented: Binding(get: { confirmShip != nil }, set: { if !$0 { confirmShip = nil } })) {
            Button("Push & Open Draft PR") { if let it = confirmShip { loop.perform(["ship", id, it.id, "--confirm"], project: id) }; confirmShip = nil }
        } message: {
            Text("This pushes branch \(confirmShip?.branch ?? "") to origin and opens a draft pull request into \(settings["baseBranch"] as? String ?? "the base branch") on GitHub, titled “\(confirmShip?.title ?? "")”. Nothing is merged.")
        }
        .confirmationDialog("Discard this change?", isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } })) {
            Button("Discard", role: .destructive) { if let it = confirmDiscard { loop.perform(["discard", id, it.id], project: id) }; confirmDiscard = nil }
        } message: {
            Text("Deletes \(confirmDiscard?.worktree != nil ? "its worktree (the uncommitted change)" : "the local branch \(confirmDiscard?.branch ?? "")") and marks “\(confirmDiscard?.title ?? "")” rejected. The loop records it as a lesson.")
        }
        .confirmationDialog("Turn off Loop mode for this project?", isPresented: $confirmStop) {
            Button("Turn Off", role: .destructive) { loop.perform(["stop", id], project: id) }
        } message: {
            Text("The runner stops after its current step. Branches waiting for review and the backlog are kept.")
        }
    }

    @ViewBuilder private func header(_ p: LoopProject) -> some View {
        HStack(alignment: .center, spacing: 12) {
            IconBadge(symbol: "arrow.triangle.2.circlepath", color: Theme.accent, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(p.name).font(.title2.weight(.semibold))
                    StatusPill(activity: p.activity)
                }
                Text(p.statusLine).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Text(abbreviatePath(p.folder)).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            if let pv = loop.runningPreview(id) {
                Button { NSWorkspace.shared.open(pv.url) } label: { Label("Open Preview", systemImage: "safari") }
                    .buttonStyle(.borderedProminent)
                    .help("Open the running localhost preview (\(pv.url.absoluteString)) in your browser")
            }
            if !p.enabled {
                Button { loop.perform(["start", id], project: id) } label: { Label("Start Loop", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            } else {
                if p.paused {
                    Button { loop.perform(["resume", id], project: id) } label: { Label("Resume", systemImage: "play.fill") }
                } else {
                    Button { loop.perform(["pause", id], project: id) } label: { Label("Pause", systemImage: "pause.fill") }
                }
                Button { loop.perform(["wake", id], project: id) } label: { Label("Run Now", systemImage: "forward.fill") }.help("Start the next cycle now")
                Button { confirmStop = true } label: { Image(systemName: "stop.fill") }.help("Turn Loop mode off")
            }
            Menu {
                if let s = loop.runnerSession(p) { Button("Show Runner Terminal") { store.selection = .session(s.id) } }
                Button("Edit Scope (SCOPE.md)") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/SCOPE.md")) }
                Button("Edit Checks (checks.sh)") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/checks.sh")) }
                Button("Edit Settings (loop.json)") { NSWorkspace.shared.open(URL(fileURLWithPath: p.folder + "/.loop/loop.json")) }
                Button("Reveal .loop Folder") { reveal(p.folder + "/.loop") }
                Button("Reveal Run Logs") { reveal(LoopStore.root + "/p/\(id)/runs") }
                Divider()
                if settings["preview"] is CCJSON {
                    Button("Preview Base Branch on localhost") { loop.startPreview(p, item: nil) }
                }
                Button("Test Checks Now") {
                    loop.message = "Running .loop/checks.sh in a sandboxed worktree…"
                    loop.perform(["checks", id], project: id) { r in
                        loop.message = (r["pass"] as? Bool) == true ? "Checks passed on a fresh worktree of the base branch." : "Checks failed: \((r["tail"] as? String ?? "").suffix(600))"
                    }
                }
                Button("Scout for Ideas Now") { loop.perform(["wake", id], project: id) }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 34)
        }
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

    @ViewBuilder private func stats(_ p: LoopProject) -> some View {
        let budget = (settings["dailyBudgetUSD"] as? NSNumber)?.doubleValue ?? 0
        HStack(spacing: 12) {
            stat("Cycle", "\(p.cycle)")
            stat("Spent today", String(format: "$%.2f / $%.0f", p.spendToday, budget), help: "API-equivalent estimate from Claude Code, not a bill")
            stat("Waiting for you", "\(p.ready + p.needsYou + p.proposed)")
            stat("Autonomy", "\((settings["autonomy"] as? NSNumber)?.intValue ?? 2) of 4", help: "1 propose only · 2 build approved · 3 + auto-approve low-risk small · 4 + medium")
            stat("Base", settings["baseBranch"] as? String ?? "?")
            stat("Gate", (settings["commit"] as? Bool) == false ? "No commits" : (settings["gate"] as? String) == "pr" ? "Auto PR" : "Your click")
        }
    }
    private func stat(_ label: String, _ value: String, help: String = "") -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).glowCard().help(help)
    }

    private func section<Content: View>(_ title: String, _ count: Int? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title).font(.headline); if let count { CountBadge(count: count) } }
            content()
        }
    }

    private func meta(_ it: LoopItem) -> String {
        [it.kind, "size \(it.size)", "\(it.risk) risk", it.source == "scout" ? "from scout" : "from \(it.source)", it.attempts > 0 ? "\(it.attempts) attempt(s)" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func needsYou(_ p: LoopProject) -> some View {
        let ready = items.filter { $0.status == "ready" }
        let blocked = items.filter { $0.status == "needs_jonathan" }
        let proposed = items.filter { $0.status == "proposed" }
        let shipped = items.filter { $0.status == "shipped" }
        if !(ready.isEmpty && blocked.isEmpty && proposed.isEmpty && shipped.isEmpty) {
            section("Needs you", ready.count + blocked.count + proposed.count) {
                ForEach(ready) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        if let s = it.summary { Text(s).font(.callout).foregroundStyle(.secondary) }
                        Text(it.worktree != nil ? "Checks passed · independent review passed · uncommitted, in its own worktree" : "Checks passed · independent review passed · branch \(it.branch ?? "")").font(.caption).foregroundStyle(.secondary)
                        ForEach(it.reviewFindings, id: \.self) { f in Text("• " + f).font(.caption).foregroundStyle(.tertiary) }
                        HStack {
                            Button("View Diff") { showDiff(it) }
                            if settings["preview"] is CCJSON {
                                if let pv = loop.runningPreview(id), pv.item == it.id {
                                    Button("Open Preview") { NSWorkspace.shared.open(pv.url) }
                                        .help("This change is already running at \(pv.url.absoluteString). Opens it in your browser.")
                                } else {
                                    Button("Preview on localhost") { loop.startPreview(p, item: it) }
                                        .help("Runs the app from this change on localhost, sandboxed: local test database, no network but localhost. Ctrl-C in its terminal stops it.")
                                }
                            }
                            if let wt = it.worktree {
                                Button("Open Worktree") { reveal(wt) }.buttonStyle(.borderedProminent).help(wt)
                                Button("Terminal Here") {
                                    let prev = store.selection
                                    _ = store.launch(LaunchSpec(name: "Loop review · \(it.title.prefix(30))", directory: wt, kind: .shell, model: "", modelLabel: "", command: ""))
                                    _ = prev
                                }
                            } else {
                                Button("Push & Open PR…") { confirmShip = it }.buttonStyle(.borderedProminent)
                                Button("Mark Merged") { loop.perform(["merged", id, it.id], project: id) }.help("You merged it yourself")
                            }
                            Spacer()
                            Button("Discard…", role: .destructive) { confirmDiscard = it }
                        }
                    }
                }
                ForEach(blocked) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        Label(it.blocker ?? "Needs your input", systemImage: "hand.raised.fill").font(.callout).foregroundStyle(.orange)
                        HStack {
                            TextField("Your answer (goes to the builder as a note)", text: Binding(get: { answers[it.id] ?? "" }, set: { answers[it.id] = $0 }))
                                .textFieldStyle(.roundedBorder)
                            Button("Send & Retry") {
                                let t = answers[it.id] ?? ""
                                guard !t.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                loop.perform(["answer", id, it.id, "--text", t], project: id); answers[it.id] = nil
                            }
                            Button("Park") { loop.perform(["park", id, it.id], project: id) }
                        }
                    }
                }
                ForEach(proposed) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        if !it.detail.isEmpty { Text(it.detail).font(.callout).foregroundStyle(.secondary) }
                        Text(meta(it)).font(.caption).foregroundStyle(.tertiary)
                        HStack {
                            Button("Approve") { loop.perform(["approve", id, it.id], project: id) }.buttonStyle(.borderedProminent)
                            Button("Reject") { loop.perform(["reject", id, it.id], project: id) }
                        }
                    }
                }
                ForEach(shipped) { it in
                    card {
                        Text(it.title).font(.body.weight(.semibold))
                        HStack {
                            Text("Pull request open; the loop marks it done when it's merged.").font(.caption).foregroundStyle(.secondary)
                            if let u = it.prUrl, let url = URL(string: u) { Link("Open PR", destination: url).font(.caption) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func backlog(_ p: LoopProject) -> some View {
        let rest = items.filter { ["approved", "building", "failed", "parked"].contains($0.status) }
            .sorted { ($0.status == "building" ? 1 : 0, $0.priority) > ($1.status == "building" ? 1 : 0, $1.priority) }
        section("Backlog", rest.count) {
            card {
                HStack {
                    TextField("Add an item for the loop to build", text: $newTitle).textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let t = newTitle.trimmingCharacters(in: .whitespaces)
                        guard !t.isEmpty else { return }
                        var args = ["add", id, "--title", t]
                        if !newDetail.isEmpty { args += ["--detail", newDetail] }
                        loop.perform(args, project: id); newTitle = ""; newDetail = ""
                    }.disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                TextField("Details (optional): what done looks like", text: $newDetail, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
            }
            ForEach(rest) { it in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: icon(it.status)).foregroundStyle(color(it.status)).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(it.title)
                        Text(meta(it) + (it.notes.last.map { " · " + $0 } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if it.status == "failed" || it.status == "parked" { Button("Retry") { loop.perform(["approve", id, it.id], project: id) } }
                    if it.status != "building" { Button("Remove") { loop.perform(["reject", id, it.id], project: id) }.buttonStyle(.borderless).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func icon(_ s: String) -> String {
        switch s { case "building": return "hammer.fill"; case "failed": return "xmark.octagon.fill"; case "parked": return "parkingsign.circle"; default: return "circle" }
    }
    private func color(_ s: String) -> Color {
        switch s { case "building": return Theme.accent; case "failed": return .red; case "parked": return .gray; default: return .secondary }
    }

    @ViewBuilder private func recent() -> some View {
        let runs = st["recentRuns"] as? [CCJSON] ?? []
        if !runs.isEmpty {
            section("Recent cycles") {
                ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                    HStack {
                        Text(r["run"] as? String ?? "").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                        Text((r["title"] as? String).map { "\($0): " } ?? "").font(.caption) + Text(r["outcome"] as? String ?? (r["kind"] as? String ?? "")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let c = (r["cost"] as? NSNumber)?.doubleValue { Text(String(format: "$%.2f", c)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func lessons() -> some View {
        if let l = st["lessons"] as? String, !l.isEmpty {
            section("What the loop has learned") {
                Text(l).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) { content() }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).glowCard()
    }

    private func showDiff(_ it: LoopItem) {
        diffTitle = it.title
        let pid = id
        DispatchQueue.global().async {
            let r = LoopStore.shared.runRaw(["diff", pid, it.id], timeout: 30)
            DispatchQueue.main.async { diffText = r.code == 0 ? r.out : "Couldn't load the diff: \(r.err)" }
        }
    }
}
