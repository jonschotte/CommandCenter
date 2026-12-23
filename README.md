# Command Center

A native macOS app for running and watching all your coding-agent terminals, local models, and system resources.

## Build & install

```sh
./build.sh            # builds build/Command Center.app
./build.sh --install  # also copies it to /Applications
./build.sh --clean    # rebuild the vendored SwiftTerm library too
```

Requires only the Xcode Command Line Tools. SwiftPM is broken on this machine, so the build calls `swiftc` directly.
SwiftTerm v1.20.0 is vendored in `Vendor/SwiftTerm` (MIT).

## Features

- **Sessions**: pick a folder and an agent (Claude Code with a chosen model, a local MLX model, a shell, or any command) and launch it in an embedded terminal. Each session shows live status (working / idle / exited), CPU and RAM for its whole process tree, and a 🔔 badge when it finishes a burst of work while you're looking elsewhere. When the agent exits, the tab drops into a shell in the same folder. ⌘T opens a new session; ⇧⌘T opens a plain terminal right away. Terminals use your default Terminal.app profile (font, colors, cursor) and keep 10,000 lines of scrollback. The Terminal menu has Find (⌘F, ⌘G), Clear Scrollback (⌘K) and text size (⌘+, ⌘−, ⌘0).
- **Codex sessions**: New Session → *Codex* runs OpenAI's Codex CLI (the copy inside ChatGPT.app, or `CODEX_BIN`, or one on PATH) with your ChatGPT sign-in. Pick a model (from Codex's own catalog, `~/.codex/models_cache.json`), sandbox, approvals, and whether to resume the last conversation. Codex sessions get the same status dots, notifications and live sub-line through Codex's hooks (`~/.codex/hooks.json`, events including `PermissionRequest`), which Codex runs only after you approve them once with `/hooks` inside Codex. Move Here resumes an outside Codex session by its id when the hooks have reported it, else opens Codex's resume picker. The control socket's `terminals.open` takes `kind: "codex"` with `model`, `sandbox`, `approval`.
- **Sessions survive quitting**: each in-app session runs under `cc-keeper` (`Keeper/cc-keeper.c`), a small background process that holds the terminal. Quit or crash the app and the sessions keep running. They reconnect on the next launch and replay up to 512 KB of recent output. **Stop Sessions & Quit** ends them instead. State lives in `~/.commandcenter/s/`.
- **Status from Claude itself**: in-app Claude sessions load `~/.commandcenter/hooks/cc-settings.json` through `claude --settings`. Claude Code's hooks report *Working*, *Needs you* (permission prompt), and *Your turn* (finished), and these drive the status dots, dock badge, and macOS notifications. Settings (⌘,) has notification toggles and an opt-in to add the hook to `~/.claude/settings.json` so sessions started anywhere report too. A backup is made first.
- **Live sub-line**: under each session's name, a line says what it's doing: the step or tool it's on ("Editing Sessions.swift", "Running ./build.sh", the in-progress to-do item), "Needs you: …" when it's blocked, or "Your turn · <task>" when it's done. The task is your latest prompt, kept across restarts. Hover a row for task, step and current action together. Comes from Claude Code's hooks (including `PreToolUse`), so it costs no model calls. Outside terminals show it too when the hook is installed globally.
- **Groups**: make named, colored groups (sidebar **Group** button or a row's *Move to Group* menu). Drag terminals from the sidebar or dashboard onto a group, or onto *Sessions* to ungroup. Groups hold in-app sessions and outside terminals, persist across launches, and follow a session through Restart and Move Here. Right-click a terminal → *Rename…* to give it your own name (kept across restarts). Right-click → *Name Follows Task* makes the name change to each new prompt instead (typing a name turns it off). The dashboard shows each group as a section of live-preview tiles.
- **Memory**: click RAM in the sidebar or the Memory card for a breakdown (app, wired, compressed, cached, free) and every app ranked by memory, with helper processes grouped under their app. Expand an app to see or quit its processes.
- **Other Terminals**: agents already running in Terminal.app or iTerm2 appear in the sidebar. Click one to see a live mirror of its tab. Type in the box and press Return to send text. The buttons send Esc, ⌃C, ↑/↓, ⇧Tab, and Enter. The first use triggers macOS's Automation prompt. Special keys also need Accessibility permission. **Move Here** reopens one as a full terminal inside the app. For Claude it resumes the same conversation, using `~/.claude/sessions/<pid>.json`, and can close the original tab.
- **All Running Agents**: finds claude, codex, aider, gemini, opencode, and other agents, plus model servers (ollama, llama-server, mlx_lm), anywhere on the Mac. Shows each one's folder, host app, uptime, CPU, and RAM. You can stop or kill them, reveal the folder, or resume a Claude conversation inside the app.
- **System**: CPU (total and per core), memory breakdown, swap, GPU utilization and memory, storage per volume, network, thermal state, and top processes.
- **Models & Server**: lists MLX, safetensors, and GGUF models in `~/.lmstudio/models`, the Hugging Face cache, and any folders you add. One click installs the MLX engine (uv, Python 3.12, and mlx-lm in `~/Library/Application Support/CommandCenter/venv`). Starts and stops `mlx_lm.server` with any chat model. If the port (default 8080) is taken by another app, it moves to the next free port and notes it in the server log.
- **Chat**: streaming chat against the built-in server, LM Studio (:1234), or Ollama (:11434).
- **API Access**: OpenAI-compatible endpoint info with copy-paste curl, Python, and JS snippets. An optional toggle exposes it on your LAN.

## Layout

| File | Purpose |
|---|---|
| `Sources/CommandCenter/Sessions.swift` | Session model, PTY launch, store, terminal hosting |
| `Sources/CommandCenter/ProcessScanner.swift` | `ps`/`lsof` scan, agent detection, process trees |
| `Sources/CommandCenter/SystemMonitor.swift` | Mach/IOKit CPU, memory, GPU, disk, network |
| `Sources/CommandCenter/TerminalBridge.swift` | AppleScript control of Terminal.app / iTerm2 tabs by tty |
| `Sources/CommandCenter/AgentEvents.swift` | Claude Code hook events → status + notifications |
| `Keeper/cc-keeper.c` | Background session keeper (survives app quit) |
| `Sources/CommandCenter/Groups.swift` | Terminal groups: storage, menus, drag-and-drop |
| `Sources/CommandCenter/Theme.swift` | Colors, gradients, glow cards, Core Animation status pulse |
| `Sources/CommandCenter/Models.swift` | Model discovery, mlx_lm.server control, chat client |
| `Sources/CommandCenter/*View*.swift` | SwiftUI screens |

## Loop mode

An always-on improve → test → review cycle per git project. Sidebar **Loop → Add Project…** sets up `.loop/` in the repo:
`SCOPE.md` (what "better" means), `checks.sh` (must exit 0), `loop.json` (base branch, autonomy 1–4, budgets, protected paths, gate).

**Two flows** (`"flow"` in `loop.json`; default continuous when `"commit": false`):
- **Continuous**: the loop never waits for you. A finished change joins **the loop's version** (a private worktree:
  base branch + every kept change, staged, never committed, never your branches) and the loop moves on. The panel
  lists *Changes to look at* (Looks Good / Undo… / See the Code); anything not looked at within `reviewWindowHours`
  (24) is kept automatically, and ideas that aren't high-risk are approved after the same window. Every `retroEvery`
  (4) builds a **check-up** runs the checks on the whole version and reviews how recent work went (fix rounds,
  reviewer notes, your undos and messages), saving lessons and queuing follow-ups. When the base branch moves, the
  version is rebuilt on it (changes already in the base are marked done; ones that no longer fit are rebuilt).
  `maxUnreviewed` (20) is a safety cap. **Try It** previews the loop's version; **Save as Patch…** exports it.
- **Review** (the original): each change waits on a local branch (or its own worktree) for you.

**Tell the loop**: a message box at the top of the panel. Plain English in; the loop replies and may add work, add a
note to `SCOPE.md`, answer one of its own questions, skip or re-prioritize items, pause/resume, or remember a lesson
(`cc-loop tell <project> <message>`, log in `p/<id>/tell.jsonl`). It reads code only from the loop's version or a
clean checkout, never your project folder.

The runner and preview terminals are hidden from the sidebar and dashboard; the panel's ⋯ menu has *Show Activity Log*.

Each cycle: pick the top approved backlog item (or scout for ideas when the backlog runs low) → fresh git worktree →
builder (Claude Code or Codex, sandboxed: writes only in the worktree, no network, never prompts) → the
project's checks, run by the engine under `sandbox-exec` (the builder can't change them) → guards (protected paths,
secret patterns, size limit) → an independent read-only reviewer → commit on a local `loop/…` branch → **Needs you**.
Nothing is pushed or merged unless you click **Push & Open PR…** (draft PR) or set `"gate": "pr"`.
It stops building while `maxPendingReview` changes wait, pauses itself after repeated failures, honors daily limits
(below), and obeys Chief's model policy.

- **Engines: Claude Code or Codex.** Chief's model policy decides: the loop uses the first of `claude-code` / `codex`
  in area `jobs`'s allow list that is available (Codex: the binary resolves via `CODEX_BIN` → the ChatGPT app's
  `codex-cli/bin/codex` → `codex` on PATH, and `codex login status` says logged in). An engine not on the list is
  never used, and there is no silent fallback: if none is usable the loop waits and says why. The model comes from
  `loop.json` `model` / `reviewModel` (a string = Claude Code only; `{"claude-code": "…", "codex": "…"}` per engine),
  else the policy's model for that engine, else the engine's default. Pin an engine with `"engine"` (and optionally a
  different `"reviewEngine"`, for an independent second opinion); a pin the policy doesn't allow makes the loop wait.
  Scout, check-up and Tell use the builder's engine. The panel shows the engines and models in use. Commits and PRs
  name the engines actually used (the Claude co-author trailer only when Claude Code built the change).
- **Codex runs** (`codex exec --json`): builder and fix rounds get `-s workspace-write -C <worktree>` (writes in the
  worktree and temp only; network off, also forced with `sandbox_workspace_write.network_access=false`); scout,
  reviewer, check-up and Tell get `-s read-only`. Always `approval_policy="never"`, `--ignore-user-config`,
  `--ignore-rules`, `--ephemeral`, `--web-search disabled`, `--no-subagents`, and browser, computer use, apps, plugins,
  hooks and goals disabled. Structured results use `--output-schema` (made strict: optional fields become nullable).
  A fix round is a fresh run with the task restated, not a resume.
- **Daily limits.** Each applies to the engine it measures: `dailyBudgetUSD` (Claude Code's API-equivalent estimate;
  `runBudgetUSD` caps one Claude run). Codex runs on the ChatGPT plan and reports tokens, not dollars, so it gets
  `dailyCodexRuns` (40) and `dailyCodexTokens` (30M, input incl. cached + output, as Codex reports per run); set
  either to `null` to turn it off. A single Codex run has no token cap (Codex has no such flag): its timeout bounds it.
  Limits are checked before each step, so one step can go a little past them.

- **Preview on localhost** (on a ready change, or the base branch from the ⋯ menu): runs the app from that worktree on a
  free localhost port in its own terminal, sandboxed like the checks (writes only in the worktree, network to localhost
  only), and opens the browser. Configure with `"preview": {"setup"?, "command", "env"?}` in `loop.json`; `$PORT`,
  `$WORKTREE`, `$LOOP_FILES` (snapshot of `.loop/`) and `$PREVIEW_PASSWORD` are set. Ctrl-C stops it.
- `"commit": false` in `loop.json`: the loop never commits or branches; a finished change stays uncommitted in its own
  worktree (Open Worktree / Terminal Here / Preview / Discard).
- Engine: `Loop/cc-loop.mjs` (zero-dependency Node, bundled at `Contents/Resources/loop/`, shim `~/.local/bin/cc-loop`).
  It is the only writer of `~/.commandcenter/loop/`. Tests: `node Loop/test-loop.mjs` (stand-in Claude, Codex and ChiefHost; no cost).
- **Preview data from a dev database**: `preview.secrets` (`{"VAR": "keychain:<service>"}`) reads credentials from your login Keychain at launch and hands them only to the app (never to setup, the builder or checks; never printed or saved). `preview.networkPorts` (e.g. `[3306]`) lets the app reach those TCP ports; all other traffic stays localhost-only. `preview.denyEnv` (e.g. `{"RDS_DB_NAME": ["curova"]}`) refuses to start if a value is forbidden, such as a production database name.
- **Open Preview**: when a preview is running, the project header and that change's card show *Open Preview* (and the preview terminal's right-click menu has *Open Preview in Browser*) instead of starting a second copy.
- Runner: one hidden terminal per enabled project (`<Project> · Runner`, running `cc-loop run <id>`); the app restarts it if it dies. Runners are found by their command, so renaming one is safe. A preview terminal is closed when its preview ends.
- Master Chief: control socket `loop.*` and the ChiefHost MCP tool `commandcenter_loop` (list, status, init, start,
  pause, resume, wake, stop, add, approve, reject, park, answer, tell, events). Keep/undo/discard and push/PR are refused there: Jonathan's clicks only.
