---
name: codex-commander
description: >-
  Orchestrate the local OpenAI Codex CLI as a disciplined execution worker under
  Antigravity's supervision. Use this skill whenever the user asks Antigravity to
  command, delegate to, or collaborate with Codex, or when a heavy implementation,
  deep refactoring, second-opinion debugging, or independent code review benefits
  from dispatching work to local Codex.
---

# Codex Commander

Use this skill to act as the **Lead Architect & Verifier** while dispatching focused, zero-ambiguity work orders to the user's local OpenAI Codex CLI via the bundled `codex-dispatch.sh` dispatcher and anti-defensive `worker` profile.

The user should **never** have to deal with Codex's defensive hedging or clarifying back-and-forth. Antigravity owns requirement clarification, architectural decisions, work-order drafting, diff/test verification, and rework loops.

---

## Division of Labor

| Responsibility | Owner |
| :--- | :--- |
| Talking with the user, clarifying ambiguous requirements | **Antigravity** |
| Reading repo architecture, deciding design & interfaces | **Antigravity** |
| Small/trivial edits (1–2 quick changes) | **Antigravity** (no dispatch overhead) |
| Heavy feature implementation, multi-file refactor, tough bug hunt | **Dispatch to Codex** (`run`) |
| Independent code review of changes | **Dispatch to Codex** (`review`) |
| Inspecting `git diff`, running final tests, rejecting incomplete work | **Antigravity** (`resume` on reject) |

---

## Core Workflow

### 1. Prepare a Zero-Ambiguity Work Order

Never forward vague human prompts verbatim to Codex — vagueness triggers Codex's defensive disclaimers and questions. Before dispatching:

1. Inspect the relevant files yourself first so you know exact paths, symbols, and conventions.
2. Resolve every design ambiguity upfront (name exact files, types, function signatures, and behavior).
3. Draft the work order using this structure:

```text
TASK: <One-sentence concrete goal>

SCOPE (ONLY touch these files unless strictly required by imports/tests):
- <path/to/file1>
- <path/to/file2>

SPECIFICATION:
1. <Exact change 1 with symbol names and behavior>
2. <Exact change 2>

CONSTRAINTS:
- Do NOT ask questions or add disclaimers. Execute directly.
- Do NOT refactor unrelated code.

VERIFICATION:
- Run: <exact test / typecheck / build command>
```

### 2. Dispatch via Bundled Helper Script

Always invoke the bundled helper script [codex-dispatch.sh](./scripts/codex-dispatch.sh) located inside this skill directory (resolve `DISPATCH_SCRIPT` from the path of this `SKILL.md`, e.g. `<skill_dir>/scripts/codex-dispatch.sh` whether installed globally at `~/.gemini/config/plugins/codex-commander/` or in a workspace `.agents/plugins/codex-commander/`).

The script automatically:
- Discovers local `codex` (`CODEX_BIN` -> `PATH` -> `~/.local/bin/codex` -> Homebrew -> macOS ChatGPT app bundle)
- Bootstraps `$CODEX_HOME/worker.config.toml` from bundled [worker.config.toml](./assets/worker.config.toml) on first run without modifying the user's base `~/.codex/config.toml`
- Applies `-p worker` (fast headless startup without `node_repl`, no desktop notifications, anti-defensive `developer_instructions`)
- Computes **60% Context Auto-Compaction** dynamically from the active model's `context_window` (`model_auto_compact_token_limit` + `model_post_turn_compact_threshold_percent=60`)
- Enforces bundled [worker-output-schema.json](./assets/worker-output-schema.json) for crisp JSON receipts (`status`, `summary`, `changed_files`, `verification`, `blockers`)
- Captures JSONL event logs, extracts `session_id`, and reports `context_budget` telemetry (`last_turn_input_tokens`, `last_turn_usage_percent`)

**New execution task (`run`):**

```bash
"<skill_dir>/scripts/codex-dispatch.sh" run \
  --cwd "/path/to/repo" \
  --mode edit \
  --effort high <<'EOF'
TASK: ...
SCOPE: ...
SPECIFICATION: ...
CONSTRAINTS: ...
VERIFICATION: ...
EOF
```

Useful flags:
- `--mode readonly`: Read-only codebase diagnosis, root-cause analysis, or architecture second opinions.
- `--mode edit` (default): `workspace-write` sandbox for normal coding tasks.
- `--mode full`: Only if the task genuinely requires `danger-full-access` (e.g., network installs or paths outside workspace).
- `--worktree`: Use for large/risky refactors or parallel execution so Codex edits inside an isolated Git worktree without polluting the working tree.
- `--add-dir <dir>`: Grant additional directory access alongside `--cwd` (repeatable for cross-repo audits).
- `--effort <level>`: `low|medium|high` (default: `high`, universally supported across Codex CLI models; power users on models that support higher tiers can pass `xhigh`, `max`, or `ultra`, or set `CODEX_WORKER_EFFORT`).
- `--model <slug>`: Override the user's active Codex model for this call.
- `--compact-percent <pct>`: Override auto-compaction threshold percent (default: `60`).
- `--no-schema`: Disable JSON schema output when free-form Markdown analysis is explicitly desired.

**Independent code review (`review`):**

```bash
"<skill_dir>/scripts/codex-dispatch.sh" review \
  --cwd "/path/to/repo" \
  --uncommitted
```

(Supports `--uncommitted`, `--base <branch>`, or `--commit <sha>`, plus optional custom focus instructions via stdin.)

### 3. Verify & Loop with `resume` (Never Let Slippage Reach the User)

1. Read the JSON receipt returned by `codex-dispatch.sh`, note `session_id`, and check `context_budget`.
2. Independently verify the workspace: inspect `git diff` / modified files and confirm verification commands actually passed.
3. If Codex hedged, left TODOs, skipped a requirement, or failed a test, **do not bother the user** — immediately send a terse correction to the same session:

```bash
"<skill_dir>/scripts/codex-dispatch.sh" resume "<SESSION_ID>" \
  --cwd "/path/to/repo" <<'EOF'
REJECTED. Fix these exact items and re-run verification:
1. <Specific gap or test failure>
2. <Specific fix required>
EOF
```

4. If a multi-turn `resume` session approaches 60% active context usage after completing a milestone, summarize the milestone concisely and start a fresh `run` session for the next sub-task.
5. Only after your own verification passes, present a concise final summary to the user.

---

## Troubleshooting

- If `codex-dispatch.sh` exits `127`, verify `codex` is installed and on `PATH` (or set `CODEX_BIN=/path/to/codex`).
- If `codex-dispatch.sh` exits non-zero, check `stderr_tail`, `errors`, and `events_log` in its JSON output.
- If a user's Codex model does not recognize an `--effort` tier (e.g. `ultra`), retry with `--effort high`.
- User interactive defaults stay untouched in `~/.codex/config.toml`; worker overrides live in `~/.codex/worker.config.toml`.
