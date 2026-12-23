#!/usr/bin/env node
// Stand-in for `codex login status` and `codex exec --json …` used by test-loop.mjs (event shapes copied from a
// real codex-cli 0.180.0-alpha.5.1 run). STUB_CODEX_LOGGED_OUT=1 → not signed in. STUB_CODEX_BADSCHEMA=1 → fail
// like the API would if --output-schema isn't strict (every object closed, every property required).
import fs from "node:fs";
import { stubWork } from "./test-stub-work.mjs";
const args = process.argv.slice(2);
if (args[0] === "login" && args[1] === "status") {
  if (process.env.STUB_CODEX_LOGGED_OUT === "1") { process.stdout.write("Not logged in\n"); process.exit(1); }
  process.stderr.write("Logged in using ChatGPT\n"); process.exit(0); // the real one prints this on stderr
}
const stage = process.env.CC_LOOP_STAGE || "";
const sc = new Set((process.env.STUB_SCENARIO || "").split(",").filter(Boolean));
const val = (f) => { const i = args.indexOf(f); return i >= 0 ? args[i + 1] : null; };
const cwd = val("-C") || process.cwd();
const prompt = args[args.length - 1];
fs.appendFileSync(process.env.STUB_LOG || "/dev/null", JSON.stringify({ engine: "codex", stage, cwd, args, prompt }) + "\n");
const emit = (o) => process.stdout.write(JSON.stringify(o) + "\n");
const strict = (s) => {
  if (!s || typeof s !== "object") return true;
  if (s.type === "object" || s.properties) {
    if (s.additionalProperties !== false) return false;
    if (JSON.stringify([...(s.required || [])].sort()) !== JSON.stringify(Object.keys(s.properties || {}).sort())) return false;
  }
  return Object.values(s).every((v) => typeof v !== "object" || strict(v));
};
emit({ type: "thread.started", thread_id: "stub-thread" });
emit({ type: "turn.started" });
const schemaFile = val("--output-schema");
if (schemaFile && !strict(JSON.parse(fs.readFileSync(schemaFile, "utf8")))) {
  emit({ type: "turn.failed", error: { message: "Invalid schema for response_format" } }); process.exit(1);
}
emit({ type: "item.started", item: { id: "item_1", type: "command_execution", command: "/bin/zsh -lc 'cat a.py'", status: "in_progress" } });
let out = stubWork(stage, sc, cwd);
// Strict output: optional fields come back as null.
if (out && (stage.startsWith("build") || stage.startsWith("fix"))) out = { lesson: null, blocker: null, ...out };
emit({ type: "item.completed", item: { id: "item_2", type: "agent_message", text: "Working on it.", phase: "commentary" } });
emit({ type: "item.completed", item: { id: "item_3", type: "agent_message", text: JSON.stringify(out), phase: "final_answer" } });
emit({ type: "turn.completed", usage: { input_tokens: 1000, cached_input_tokens: 400, cache_write_input_tokens: 0, output_tokens: 50, reasoning_output_tokens: 0 } });
