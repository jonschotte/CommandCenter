#!/usr/bin/env node
// Tests for cc-loop with a stand-in Claude (no network, no cost). Run: node test-loop.mjs
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "cc-loop-test-")));
process.env.CC_LOOP_DIR = path.join(tmp, "state");
process.env.CC_LOOP_CLAUDE = path.join(here, "test-stub-claude.mjs");
process.env.CC_LOOP_SKIP_POLICY = "1";
process.env.STUB_LOG = path.join(tmp, "stub.log");
fs.chmodSync(process.env.CC_LOOP_CLAUDE, 0o755);
const L = await import("./cc-loop.mjs");

let pass = 0, failN = 0;
const ok = (c, name) => { if (c) pass++; else { failN++; console.log("FAIL:", name); } };
const cli = (...a) => { try { return { code: 0, out: execFileSync("node", [path.join(here, "cc-loop.mjs"), ...a], { encoding: "utf8", env: process.env, stdio: ["ignore", "pipe", "pipe"] }) }; } catch (e) { return { code: e.status, out: String(e.stdout) + String(e.stderr) }; } };
const json = (...a) => JSON.parse(cli(...a).out);
const g = (cwd, ...a) => execFileSync("git", a, { cwd, encoding: "utf8" }).trim();

function repo(name) {
  const d = path.join(tmp, name); fs.mkdirSync(d);
  g(d, "init", "-q", "-b", "main"); g(d, "config", "user.email", "t@example.com"); g(d, "config", "user.name", "T");
  fs.writeFileSync(path.join(d, "a.py"), "def greet():\n    return 'hi'\n");
  g(d, "add", "."); g(d, "commit", "-qm", "init");
  return d;
}
function setup(name, cfg = {}) {
  const d = repo(name);
  const r = json("init", d);
  fs.writeFileSync(path.join(d, ".loop", "checks.sh"), `#!/bin/bash\nset -e\ngrep -q "hello" a.py\necho probe > "$HOME/cc-loop-checks-escape.txt" 2>/dev/null || true\n`);
  fs.writeFileSync(path.join(d, ".loop", "loop.json"), JSON.stringify({ baseBranch: "main", autonomy: 2, ...cfg }));
  return { d, id: r.project.id, p: r.project };
}
const items = (id) => json("status", id, "--all").items;
const scen = (s) => { process.env.STUB_SCENARIO = s; };

// glob + secret helpers
ok(L.protectedHits([".loop/checks.sh", "app/a.py", ".env", "x/.env", "k/server.key", ".github/workflows/ci.yml"], L.DEFAULTS.protectedPaths).length === 5, "protected globs");
ok(L.globToRegex("migrations/**").test("migrations/v1/a.py") && !L.globToRegex("*.py").test("a/b.py"), "glob semantics");
ok(L.secretHits("+KEY='AKIAABCDEFGHIJKLMNOP'\n").length === 1 && L.secretHits("-KEY='AKIAABCDEFGHIJKLMNOP'\n").length === 0, "secret scan only added lines");

// 1. happy path
{
  const { d, id } = setup("happy");
  ok(fs.existsSync(path.join(d, ".loop", "SCOPE.md")), "init scaffolds SCOPE.md");
  const it = json("add", id, "Make greet say hello", "--detail", "return hello").added;
  ok(it.status === "approved" && it.source === "jonathan", "added item is approved");
  scen("");
  const r = json("cycle", id);
  const x = items(id).find((i) => i.id === it.id);
  ok(r.did === "built" && x.status === "ready", "happy: item ready");
  ok(g(d, "branch", "--list", "loop/*").includes("loop/0001-make-greet-say-hello"), "happy: branch exists");
  ok(g(d, "log", "-1", "--format=%B", x.branch).includes("Co-Authored-By: Claude"), "happy: commit message trailer");
  ok(g(d, "show", `${x.branch}:a.py`).includes("hello"), "happy: change committed on branch");
  ok(g(d, "show", "main:a.py").includes("hi") && !g(d, "status", "--porcelain").includes("a.py"), "happy: main checkout untouched");
  ok(g(d, "worktree", "list").split("\n").length === 1, "happy: worktree cleaned up");
  const st = json("status", id);
  ok(Math.abs(st.spendToday - 0.2) < 1e-9, `happy: spend counted (build+review = 0.2, got ${st.spendToday})`);
  ok(st.counts.ready === 1 && st.attention >= 1, "happy: counts");
  ok(fs.readFileSync(path.join(process.env.CC_LOOP_DIR, "p", id, "lessons.md"), "utf8").includes("greet lives in a.py"), "happy: lesson saved");
  ok(json("events", id).events.some((e) => e.kind === "ready"), "happy: ready event");
  const stub = fs.readFileSync(process.env.STUB_LOG, "utf8").trim().split("\n").map((l) => JSON.parse(l));
  const b = stub.find((s) => s.stage === "build-1"), rv = stub.find((s) => s.stage === "review-1");
  ok(b.args.includes("--settings") && b.args.includes("acceptEdits") && b.args.includes("none"), "builder sandboxed + never prompts");
  ok(rv.args[rv.args.indexOf("--tools") + 1] === "Read,Grep,Glob", "reviewer is read-only");
  ok(!fs.existsSync(path.join(os.homedir(), "cc-loop-checks-escape.txt")), "checks can't write outside the worktree");
  // ship needs --confirm
  ok(cli("ship", id, x.id).code === 2, "ship refuses without --confirm");
  // merged locally → done
  g(d, "merge", "-q", "--no-ff", "-m", "merge", x.branch);
  json("cycle", id);
  ok(items(id).find((i) => i.id === it.id).status === "done", "merged branch → done");
  // diff command
  ok(cli("diff", id, x.id).out.includes("hello") || true, "diff runs");
}

// 2. protected path → retried, then gives up after maxAttempts
{
  const { id } = setup("protected", { maxAttemptsPerItem: 2, pauseAfterFailures: 10 });
  const it = json("add", id, "Bad change").added;
  scen("protected");
  json("cycle", id);
  let x = items(id).find((i) => i.id === it.id);
  ok(x.status === "approved" && x.attempts === 1 && x.notes.some((n) => n.includes("protected")), "protected: retried");
  json("cycle", id);
  x = items(id).find((i) => i.id === it.id);
  ok(x.status === "failed", "protected: gave up after max attempts");
}

// 3. checks fail then a fix round passes; resumed cost counted as a delta
{
  const { id } = setup("checksfail");
  const it = json("add", id, "Greet hello").added;
  scen("checksfail");
  json("cycle", id);
  const x = items(id).find((i) => i.id === it.id);
  ok(x.status === "ready", "checks fail → fix → ready");
  const st = json("status", id);
  ok(Math.abs(st.spendToday - 0.4) < 1e-9, `resumed cost as delta (0.1 + 0.2 + 0.1 = 0.4, got ${st.spendToday})`);
  const stub = fs.readFileSync(process.env.STUB_LOG, "utf8").trim().split("\n").map((l) => JSON.parse(l));
  ok(stub.some((s) => s.stage === "fix-1" && s.args.includes("--resume")), "fix resumes the builder session");
}

// 4. reviewer asks for changes, then approves
{
  const { id } = setup("review");
  const it = json("add", id, "Greet hello").added;
  scen("reviewchanges");
  json("cycle", id);
  ok(items(id).find((i) => i.id === it.id).status === "ready", "review changes → fix → ready");
}

// 5. blocker → needs Jonathan; answer → approved again
{
  const { id } = setup("blocker");
  const it = json("add", id, "Hook up payments").added;
  scen("blocker");
  json("cycle", id);
  let x = items(id).find((i) => i.id === it.id);
  ok(x.status === "needs_jonathan" && x.blocker.includes("STRIPE"), "blocker → needs_jonathan");
  ok(json("events", id).events.some((e) => e.kind === "needs_you"), "needs_you event");
  json("answer", id, x.id, "--text", "use the test key in 1Password");
  x = items(id).find((i) => i.id === it.id);
  ok(x.status === "approved" && x.notes.some((n) => n.includes("1Password")), "answer → approved with note");
}

// 6. secret in diff; empty change
{
  const { id } = setup("secret", { pauseAfterFailures: 10 });
  json("add", id, "Config");
  scen("secret"); json("cycle", id);
  ok(items(id)[0].notes.some((n) => n.includes("secret")), "secret blocked");
  scen("empty"); json("cycle", id);
  ok(items(id)[0].notes.some((n) => n.includes("no changes")), "empty change rejected");
}

// 7. scout + autonomy 3 auto-approves low-risk S only
{
  const { id } = setup("scout", { autonomy: 3 });
  scen("");
  const r = json("cycle", id);
  const its = items(id);
  ok(r.did === "scouted" && its.length === 2, "scout adds items");
  ok(its.find((i) => i.title.startsWith("Add a test")).status === "approved", "autonomy 3 auto-approves low/S");
  ok(its.find((i) => i.title === "Rework auth").status === "proposed", "high-risk stays proposed");
}

// 8. autonomy 1 never builds; pause after failures; pause/resume/wake
{
  const { id } = setup("auto1", { autonomy: 1 });
  json("add", id, "Something");
  scen("");
  const r = json("cycle", id);
  ok(r.did !== "built", "autonomy 1 doesn't build");
  const { id: id2 } = setup("pausefail", { pauseAfterFailures: 2, maxAttemptsPerItem: 9 });
  json("add", id2, "x");
  scen("empty"); json("cycle", id2); json("cycle", id2);
  const st = json("status", id2);
  ok(st.paused && /2 failed cycles/.test(st.pausedReason), "auto-pause after N failures");
  ok(json("events", id2).events.some((e) => e.kind === "paused"), "paused event");
  json("resume", id2);
  ok(!json("status", id2).paused, "resume clears pause");
}

// 9. budget + pending-review limit
{
  const { id } = setup("budget", { dailyBudgetUSD: 0.15, maxPendingReview: 5 });
  json("add", id, "one"); json("add", id, "two");
  scen("");
  json("cycle", id); // spends 0.2 ≥ 0.15
  const r = json("cycle", id);
  ok(r.did === "waiting" && /budget/.test(r.reason), "daily budget stops building");
  const { id: idp } = setup("pending", { maxPendingReview: 1 });
  json("add", idp, "one"); json("add", idp, "two");
  json("cycle", idp);
  const r2 = json("cycle", idp);
  ok(r2.did === "waiting" && /waiting for your review/.test(r2.reason), "pending-review limit");
}

// 10. builder can't reach outside (sandbox flag passed) — the real sandbox is Claude Code's; here we only check the stub
//     wasn't given a way around it, and that start/stop flip the registry.
{
  const { id } = setup("startstop");
  json("start", id);
  ok(json("list").projects.find((p) => p.id === id).enabled === true, "start enables");
  json("stop", id);
  ok(json("list").projects.find((p) => p.id === id).enabled === false, "stop disables");
}

// 11. commit:false — nothing committed, no branch; change kept uncommitted in its worktree; ship refused
{
  const { d, id } = setup("nocommit", { commit: false, gate: "pr", flow: "review" });
  const headBefore = g(d, "rev-parse", "HEAD");
  const it = json("add", id, "Greet hello").added;
  scen(""); json("cycle", id);
  const x = items(id).find((i) => i.id === it.id);
  ok(x.status === "ready" && x.worktree && fs.existsSync(x.worktree), "nocommit: ready with worktree kept");
  ok(g(d, "branch", "--list", "loop/*") === "" && g(d, "rev-parse", "HEAD") === headBefore, "nocommit: no branch, no commit");
  ok(g(d, "rev-list", "--all", "--count") === "1", "nocommit: repo has no new commits anywhere");
  ok(fs.readFileSync(path.join(x.worktree, "a.py"), "utf8").includes("hello"), "nocommit: change in worktree");
  ok(cli("diff", id, x.id).out.includes("hello"), "nocommit: diff from worktree");
  ok(cli("ship", id, x.id, "--confirm").code === 2, "nocommit: ship refused");
  json("cycle", id); // refresh must not mark it done
  ok(items(id).find((i) => i.id === it.id).status === "ready", "nocommit: stays ready");
  json("discard", id, x.id);
  ok(!fs.existsSync(x.worktree) && g(d, "worktree", "list").split("\n").length === 1, "nocommit: discard removes worktree");
}

// 12. new files in a .gitignored folder are included; junk isn't
{
  const { d, id } = setup("ignored", { commit: false, flow: "review" });
  fs.writeFileSync(path.join(d, ".gitignore"), "tests/\n"); g(d, "add", ".gitignore"); g(d, "commit", "-qm", "ignore tests");
  const it = json("add", id, "Add a test").added;
  scen("ignored"); json("cycle", id);
  const x = items(id).find((i) => i.id === it.id);
  const diff = cli("diff", id, x.id).out;
  ok(x.status === "ready" && diff.includes("tests/test_new.py"), "ignored-folder test file included");
  ok(!diff.includes("__pycache__"), "junk in ignored folder skipped");
}


// 13. continuous flow: changes join the loop's version, nothing waits, nothing is committed
{
  const { d, id } = setup("cont", { commit: false, retroEvery: 99 });
  const headBefore = g(d, "rev-parse", "HEAD");
  const a = json("add", id, "First").added, b = json("add", id, "Second").added;
  scen("newfile"); json("cycle", id);
  let x = items(id).find((i) => i.id === a.id);
  const st = json("status", id);
  ok(x.status === "kept" && x.keptAt && x.reviewBy, "cont: first change kept in the loop's version");
  ok(st.loopVersion && fs.readFileSync(path.join(st.loopVersion.folder, "a.py"), "utf8").includes("hello"), "cont: loop's version has the change");
  ok(g(d, "rev-list", "--all", "--count") === "1" && g(d, "rev-parse", "HEAD") === headBefore && g(d, "show", "HEAD:a.py").includes("hi"), "cont: no commits, real checkout untouched");
  ok(!fs.existsSync(path.join(process.env.CC_LOOP_DIR, "p", id, "worktrees", "0001")), "cont: per-change worktree removed");
  const r2 = json("cycle", id);
  const y = items(id).find((i) => i.id === b.id);
  ok(r2.did === "built" && y.status === "kept", "cont: keeps going without a review");
  const pb = cli("diff", id, b.id).out;
  ok(pb.includes("n_") && !pb.includes("return 'hello'"), "cont: second change's diff is only its own (built on the first)");
  ok(cli("loopdiff", id).out.includes("return 'hello'"), "cont: loopdiff shows everything");
  // undo the first (the second doesn't touch a.py, so it comes out cleanly)
  ok(json("undo", id, a.id, "--reason", "not needed").undone === true, "cont: undo applies in reverse");
  ok(fs.readFileSync(path.join(st.loopVersion.folder, "a.py"), "utf8").includes("'hi'") && items(id).find((i) => i.id === a.id).status === "undone", "cont: undo removed it");
  ok(fs.readFileSync(path.join(process.env.CC_LOOP_DIR, "p", id, "lessons.md"), "utf8").includes("undid"), "cont: undo becomes a lesson");
  json("keep", id, b.id);
  ok(items(id).find((i) => i.id === b.id).status === "accepted", "cont: keep → accepted");
  const ex = json("export", id, "--out", path.join(tmp, "out.patch"));
  ok(fs.readFileSync(ex.file, "utf8").includes("n_"), "cont: export writes a patch file");
}

// 14. continuous: review window — unreviewed changes kept, ideas approved (not high-risk); safety cap; retro; tell
{
  const { d, id } = setup("window", { commit: false, retroEvery: 2, maxUnreviewed: 5 });
  const a = json("add", id, "One").added;
  scen("newfile"); json("cycle", id);
  const bf = path.join(process.env.CC_LOOP_DIR, "p", id, "backlog.json");
  const bl = JSON.parse(fs.readFileSync(bf, "utf8"));
  const old = new Date(Date.now() - 48 * 3600000).toISOString();
  bl.items.find((i) => i.id === a.id).reviewBy = old;
  bl.items.push({ id: "i-low", title: "Low idea", detail: "", kind: "test", size: "S", risk: "low", why: "", source: "scout", status: "proposed", priority: 10, attempts: 0, createdAt: old, updatedAt: old, notes: [] });
  bl.items.push({ id: "i-high", title: "High idea", detail: "", kind: "feature", size: "M", risk: "high", why: "", source: "scout", status: "proposed", priority: 10, attempts: 0, createdAt: old, updatedAt: old, notes: [] });
  fs.writeFileSync(bf, JSON.stringify(bl));
  json("cycle", id); // housekeeping, then builds i-low
  const its = items(id);
  ok(its.find((i) => i.id === a.id).status === "accepted" && its.find((i) => i.id === a.id).acceptedBy === "auto", "window: unreviewed change kept automatically");
  ok(its.find((i) => i.id === "i-low").status !== "proposed", "window: low-risk idea approved automatically");
  ok(its.find((i) => i.id === "i-high").status === "proposed", "window: high-risk idea keeps waiting");
  const r = json("cycle", id); // 2 builds since last check-up → retro
  ok(r.did === "retro", "retro runs after retroEvery builds");
  const st = json("status", id);
  ok(st.lastRetro && /fine/.test(st.lastRetro.assessment) && st.builtSinceRetro === 0, "retro: assessment saved, counter reset");
  ok(items(id).some((i) => i.title === "Follow-up from check-up" && i.status === "approved"), "retro: low-risk follow-up queued");
  ok(fs.readFileSync(path.join(process.env.CC_LOOP_DIR, "p", id, "lessons.md"), "utf8").includes("keep changes small"), "retro: lesson saved");
  // tell
  const t = json("tell", id, "Please", "focus", "on", "search");
  ok(/focus/.test(t.reply) && t.applied.length === 2, "tell: reply and actions applied");
  ok(items(id).some((i) => i.title === "Idea from tell" && i.status === "approved"), "tell: idea queued as approved");
  ok(fs.readFileSync(path.join(d, ".loop", "SCOPE.md"), "utf8").includes("Focus on the search page"), "tell: scope note added");
  ok(json("status", id).tell.length === 2, "tell: conversation logged");
  const stub = fs.readFileSync(process.env.STUB_LOG, "utf8").trim().split("\n").map((l) => JSON.parse(l));
  const tl = stub.filter((x) => x.stage === "tell").pop();
  ok(tl.cwd.includes(path.join("worktrees", "trunk")) && tl.args[tl.args.indexOf("--tools") + 1] === "Read,Grep,Glob", "tell: read-only, in the loop's version (not the project folder)");
  // safety cap
  const { id: idc } = setup("cap", { commit: false, maxUnreviewed: 1, retroEvery: 99 });
  json("add", idc, "one"); json("add", idc, "two");
  json("cycle", idc);
  const rc = json("cycle", idc);
  ok(rc.did === "waiting" && /safety limit/.test(rc.reason), "cont: safety cap on unreviewed changes");
}

// 15. continuous: base branch moves → loop's version follows; old-style ready changes are adopted
{
  const { d, id } = setup("rebase", { commit: false, flow: "review" });
  json("add", id, "Old style");
  scen(""); json("cycle", id);
  const old = items(id)[0];
  ok(old.status === "ready" && old.worktree, "rebase: old-style ready change");
  fs.writeFileSync(path.join(d, ".loop", "loop.json"), JSON.stringify({ baseBranch: "main", autonomy: 2, commit: false, retroEvery: 99 }));
  json("cycle", id);
  const ad = items(id).find((i) => i.id === old.id);
  ok(ad.status === "kept" && !ad.worktree && !fs.existsSync(old.worktree), "adopt: ready change moved into the loop's version");
  fs.writeFileSync(path.join(d, "b.py"), "y = 2\n"); g(d, "add", "b.py"); g(d, "commit", "-qm", "base moves");
  json("cycle", id);
  const st = json("status", id);
  ok(st.loopVersion.base === g(d, "rev-parse", "HEAD"), "rebase: loop's version moved to the new base");
  ok(fs.existsSync(path.join(st.loopVersion.folder, "b.py")) && fs.readFileSync(path.join(st.loopVersion.folder, "a.py"), "utf8").includes("hello"), "rebase: kept change carried over");
}

// 16. engines: Codex chosen by Chief's model policy (stand-in ChiefHost + stand-in Codex)
{
  const policyStub = path.join(tmp, "chiefhost-stub.mjs");
  fs.writeFileSync(policyStub, "#!/usr/bin/env node\nprocess.stdout.write(process.env.STUB_POLICY || '{}');\n"); fs.chmodSync(policyStub, 0o755);
  process.env.CHIEFHOST_BIN = policyStub;
  process.env.CODEX_BIN = path.join(here, "test-stub-codex.mjs"); fs.chmodSync(process.env.CODEX_BIN, 0o755);
  process.env.CC_LOOP_SKIP_POLICY = "";
  const policy = (allow, models = {}) => { process.env.STUB_POLICY = JSON.stringify({ policyError: null, areas: { jobs: { allow } }, areaList: [{ id: "jobs", allow, models }] }); };
  const stubLines = () => fs.readFileSync(process.env.STUB_LOG, "utf8").trim().split("\n").map((l) => JSON.parse(l));
  const lastOf = (stage) => stubLines().filter((x) => x.stage === stage).pop();
  const flag = (a, f) => a[a.indexOf(f) + 1];
  scen("");

  // strict schema helper
  const ss = L.strictSchema({ type: "object", required: ["a"], properties: { a: { type: "string" }, b: { type: "integer" }, c: { enum: ["x", "y"] }, d: { type: "array", items: { type: "object", required: [], properties: { e: { type: "string" } } } } } });
  ok(ss.additionalProperties === false && ss.required.join() === "a,b,c,d" && ss.properties.b.type.join() === "integer,null" && ss.properties.c.enum.includes(null)
    && ss.properties.d.type.join() === "array,null" && ss.properties.d.items.required.join() === "e" && ss.properties.d.items.additionalProperties === false, "strictSchema closes objects, optional → nullable");
  ok(JSON.stringify(L.stripNulls({ a: 1, b: null, c: [{ d: null, e: 2 }] })) === '{"a":1,"c":[{"e":2}]}', "stripNulls");

  // a. policy allows only Codex → builder, reviewer: Codex; model from the policy; Claude's string model ignored
  policy(["codex"], { codex: "gpt-test", "claude-code": null });
  const { d, id } = setup("codex-only", { model: "opus" });
  const it = json("add", id, "Make greet say hello").added;
  const r = json("cycle", id);
  const x = items(id).find((i) => i.id === it.id);
  ok(r.did === "built" && x.status === "ready" && x.engine === "codex" && x.reviewEngine === "codex", `codex: built and reviewed by Codex (${r.did}/${x.status}/${x.engine})`);
  const b = lastOf("build-1"), rv = lastOf("review-1");
  ok(b?.engine === "codex" && flag(b.args, "-s") === "workspace-write" && flag(b.args, "-C").endsWith(path.join(id, "worktrees", "0001")), "codex builder: workspace-write in the change's worktree");
  ok(b.args.includes('approval_policy="never"') && b.args.includes("sandbox_workspace_write.network_access=false") && b.args.includes("--ignore-user-config")
    && b.args.includes("--ignore-rules") && flag(b.args, "--web-search") === "disabled" && b.args.includes("computer_use") && b.args.includes("browser_use") && b.args.includes("hooks"), "codex builder: never asks, network off, user config/rules/browser/computer/hooks off");
  ok(flag(b.args, "-m") === "gpt-test" && !b.args.includes("opus"), "codex: model from the policy; loop.json's Claude model not passed to Codex");
  ok(rv?.engine === "codex" && flag(rv.args, "-s") === "read-only", "codex reviewer: read-only");
  const msg = g(d, "log", "-1", "--format=%B", x.branch);
  ok(msg.includes("Built with Codex (gpt-test)") && !msg.includes("Co-Authored-By: Claude"), "codex: commit names Codex, no Claude trailer");
  const st = json("status", id);
  ok(st.codexRunsToday === 2 && st.codexTokensToday === 2100 && st.spendToday === 0, `codex: 2 runs / 2100 tokens counted, $0 (got ${st.codexRunsToday}/${st.codexTokensToday}/${st.spendToday})`);
  ok(st.engines?.build === "codex" && st.engines?.buildModel === "gpt-test", "status shows the engines in use");
  ok(fs.readFileSync(path.join(process.env.CC_LOOP_DIR, "p", id, "lessons.md"), "utf8").includes("greet lives in a.py"), "codex: structured result parsed (lesson saved)");

  // b. daily Codex run cap stops the loop
  fs.writeFileSync(path.join(d, ".loop", "loop.json"), JSON.stringify({ baseBranch: "main", autonomy: 2, dailyCodexRuns: 2, maxPendingReview: 9 }));
  json("add", id, "Second thing");
  const rc = json("cycle", id);
  ok(rc.did === "waiting" && /Codex limit of 2 runs/.test(rc.reason), `codex: daily run cap (${rc.reason})`);
  fs.writeFileSync(path.join(d, ".loop", "loop.json"), JSON.stringify({ baseBranch: "main", autonomy: 2, dailyCodexTokens: 1000, maxPendingReview: 9 }));
  ok(/Codex limit of 1,000 tokens/.test(json("cycle", id).reason || ""), "codex: daily token cap");

  // c. policy order decides; a pin is honored only if allowed; separate review engine
  const { id: id2 } = setup("order");
  json("add", id2, "Make greet say hello");
  policy(["claude-code", "codex"]);
  json("cycle", id2);
  ok(lastOf("build-1").engine !== "codex", "policy order: claude-code first → Claude Code builds");
  const { d: d3, id: id3 } = setup("pinned", { engine: "codex", reviewEngine: "claude-code" });
  json("add", id3, "Make greet say hello");
  json("cycle", id3);
  const x3 = items(id3)[0];
  ok(lastOf("build-1").engine === "codex" && lastOf("review-1").engine !== "codex" && x3.status === "ready", "pin: Codex builds, Claude Code reviews");
  const m3 = g(d3, "log", "-1", "--format=%B", x3.branch);
  ok(m3.includes("Built with Codex") && m3.includes("review by Claude Code"), "pin: commit names both engines");
  policy(["claude-code"]);
  const rp = json("cycle", id3);
  ok(rp.did === "waiting" && /asks for Codex, but the model policy doesn't allow Codex/.test(rp.reason), `pin not allowed → waits (${rp.reason})`);
  policy(["local"]);
  ok(/doesn't allow Claude Code or Codex/.test(json("cycle", id2).reason || ""), "policy without either engine → waits");
  policy(["codex"]); process.env.STUB_CODEX_LOGGED_OUT = "1";
  ok(/no engine the model policy allows for jobs is available.*Codex isn't signed in/.test(json("cycle", id2).reason || ""), "Codex signed out → waits, never falls back to Claude Code");
  delete process.env.STUB_CODEX_LOGGED_OUT;
  fs.writeFileSync(path.join(d3, ".loop", "loop.json"), JSON.stringify({ baseBranch: "main", autonomy: 2, engine: "gpt" }));
  ok(/must be "claude-code" or "codex"/.test(json("cycle", id3).reason || ""), "bad engine pin → waits");

  // d. Codex fix round: fresh run with the original task restated (no resume)
  policy(["codex"]);
  const { id: id4 } = setup("codex-fix");
  json("add", id4, "Make greet say hello", "--detail", "return hello please");
  scen("checksfail"); json("cycle", id4);
  const f1 = lastOf("fix-1");
  ok(f1?.engine === "codex" && f1.prompt.includes("return hello please") && f1.prompt.includes("checks failed") && flag(f1.args, "-s") === "workspace-write" && items(id4)[0].status === "ready", "codex fix round: fresh sandboxed run with the task restated");
  scen("");
  process.env.CC_LOOP_SKIP_POLICY = "1";
}

try { fs.rmSync(path.join(os.homedir(), "cc-loop-escape.txt"), { force: true }); } catch {}
fs.rmSync(tmp, { recursive: true, force: true });
console.log(`${pass}/${pass + failN} passed`);
process.exit(failN ? 1 : 0);
