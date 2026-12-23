#!/usr/bin/env node
// Stand-in for `claude -p … --output-format stream-json` used by test-loop.mjs.
// Behaviour comes from STUB_SCENARIO (comma-separated flags) and CC_LOOP_STAGE (scout | build-1 | fix-N | review-N).
import fs from "node:fs";
import { stubWork } from "./test-stub-work.mjs";
const stage = process.env.CC_LOOP_STAGE || "";
const sc = new Set((process.env.STUB_SCENARIO || "").split(",").filter(Boolean));
const args = process.argv.slice(2);
fs.appendFileSync(process.env.STUB_LOG || "/dev/null", JSON.stringify({ stage, cwd: process.cwd(), args }) + "\n");
const resumed = args.includes("--resume");
const emit = (o) => process.stdout.write(JSON.stringify(o) + "\n");
emit({ type: "system", subtype: "init", session_id: "stub-session" });
emit({ type: "assistant", message: { content: [{ type: "tool_use", name: "Read", input: { file_path: "a.py" } }] } });
const out = stubWork(stage, sc);
const cost = resumed ? 0.30 : 0.10; // resumed runs report the session's running total
emit({ type: "result", subtype: "success", is_error: false, session_id: "stub-session", total_cost_usd: cost, result: "ok", structured_output: out });
