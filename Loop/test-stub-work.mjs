// Shared stand-in work for test-stub-claude.mjs and test-stub-codex.mjs: what the "model" does for a stage
// (scout | build-1 | fix-N | review-N | retro | tell), driven by STUB_SCENARIO flags.
import fs from "node:fs";
import path from "node:path";
export function stubWork(stage, sc, cwd = process.cwd()) {
  let out;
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
  return out;
}
