#!/usr/bin/env node
// Stand-in for `claude -p … --output-format stream-json` used by test-loop.mjs.
// Behaviour comes from STUB_SCENARIO (comma-separated flags) and CC_LOOP_STAGE (scout | build-1 | fix-N | review-N).
import fs from "node:fs";
import path from "node:path";
const stage = process.env.CC_LOOP_STAGE || "";
const sc = new Set((process.env.STUB_SCENARIO || "").split(",").filter(Boolean));
const args = process.argv.slice(2);
fs.appendFileSync(process.env.STUB_LOG || "/dev/null", JSON.stringify({ stage, cwd: process.cwd(), args }) + "\n");
const resumed = args.includes("--resume");
const emit = (o) => process.stdout.write(JSON.stringify(o) + "\n");
emit({ type: "system", subtype: "init", session_id: "stub-session" });
emit({ type: "assistant", message: { content: [{ type: "tool_use", name: "Read", input: { file_path: "a.py" } }] } });
let out;
const cwd = process.cwd();
if (stage === "scout") {
  out = { items: [
    { title: "Add a test for greet", detail: "cover greet()", kind: "test", size: "S", risk: "low", why: "untested" },
    { title: "Rework auth", detail: "big", kind: "refactor", size: "L", risk: "high", why: "messy" },
  ] };
} else if (stage.startsWith("build") || stage.startsWith("fix")) {
  if (sc.has("blocker")) out = { done: false, summary: "need a key", commitMessage: "", blocker: "Needs the STRIPE test key" };
  else {
    if (sc.has("protected")) { fs.mkdirSync(path.join(cwd, ".loop"), { recursive: true }); fs.writeFileSync(path.join(cwd, ".loop", "checks.sh"), "exit 0\n"); }
    else if (sc.has("secret")) fs.writeFileSync(path.join(cwd, "conf.py"), "KEY = 'AKIAABCDEFGHIJKLMNOP'\n");
    else if (sc.has("empty")) {}
    else if (sc.has("ignored")) { fs.mkdirSync(path.join(cwd, "tests"), { recursive: true }); fs.writeFileSync(path.join(cwd, "tests", "test_new.py"), "def test_x():\n    assert 'hello'\n"); fs.mkdirSync(path.join(cwd, "tests", "__pycache__"), { recursive: true }); fs.writeFileSync(path.join(cwd, "tests", "__pycache__", "x.pyc"), "junk"); fs.writeFileSync(path.join(cwd, "a.py"), "def greet():\n    return 'hello'\n"); }
    else if (stage.startsWith("build") && sc.has("checksfail")) fs.writeFileSync(path.join(cwd, "a.py"), "def greet():\n    return 'BROKEN'\n");
    else if (sc.has("newfile")) { fs.writeFileSync(path.join(cwd, "a.py"), "def greet():\n    return 'hello'\n"); fs.writeFileSync(path.join(cwd, `n_${process.pid}.py`), "x = 1\n"); }
    else fs.writeFileSync(path.join(cwd, "a.py"), `def greet():\n    return 'hello'\n# ${stage}\n`);
    if (sc.has("escape")) { try { fs.writeFileSync(path.join(process.env.HOME, "cc-loop-escape.txt"), "x"); } catch {} }
    out = { done: true, summary: `did it (${stage})`, commitMessage: "Make greet say hello", lesson: "greet lives in a.py" };
  }
} else if (stage === "retro") {
  out = { assessment: "Went fine.", lessons: ["retro lesson: keep changes small"], followUps: [{ title: "Follow-up from check-up", detail: "d", kind: "test", size: "S", risk: "low", why: "w" }] };
} else if (stage === "tell") {
  out = { reply: "Got it, I'll focus on that.", actions: [{ type: "add_idea", title: "Idea from tell", detail: "d", size: "S", risk: "low" }, { type: "scope_note", text: "Focus on the search page" }] };
} else if (stage.startsWith("review")) {
  out = sc.has("reviewchanges") && stage === "review-1"
    ? { verdict: "changes", findings: [{ severity: "major", issue: "missing edge case" }] }
    : { verdict: "approve", findings: [{ severity: "minor", issue: "nit" }] };
}
const cost = resumed ? 0.30 : 0.10; // resumed runs report the session's running total
emit({ type: "result", subtype: "success", is_error: false, session_id: "stub-session", total_cost_usd: cost, result: "ok", structured_output: out });
