#!/usr/bin/env bash
set -euo pipefail

# Antigravity -> Local OpenAI Codex CLI dispatcher
# Wraps `codex -p worker exec` / `resume` / `review` with:
#   - Auto-discovery of local `codex` binary (PATH / ~/.local/bin / Homebrew / ChatGPT.app)
#   - Auto-bootstrapping of `$CODEX_HOME/worker.config.toml` (never modifies user's `config.toml`)
#   - Bundled JSON output schema (`assets/worker-output-schema.json`)
#   - Dynamic per-model 60% context auto-compaction budget calculation
#   - Structured JSON receipt with `session_id` and `context_budget` telemetry

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASSETS_DIR="$(cd "$SCRIPT_DIR/../assets" && pwd)"

resolve_codex_bin() {
  if [[ -n "${CODEX_BIN:-}" && -x "${CODEX_BIN}" ]]; then
    printf '%s\n' "$CODEX_BIN"
    return 0
  fi
  if command -v codex >/dev/null 2>&1; then
    command -v codex
    return 0
  fi
  local candidate
  for candidate in \
    "$HOME/.local/bin/codex" \
    "/opt/homebrew/bin/codex" \
    "/usr/local/bin/codex" \
    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
  do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

if ! CODEX_BIN="$(resolve_codex_bin)"; then
  echo '{"error":"codex binary not found; install OpenAI Codex CLI or set CODEX_BIN=/path/to/codex"}' >&2
  exit 127
fi

CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"
PROFILE_NAME="${CODEX_PROFILE:-worker}"
LOG_DIR="${TMPDIR:-/tmp}/codex-commander"
mkdir -p "$LOG_DIR"

# Auto-bootstrap `$CODEX_HOME/<profile>.config.toml` from bundled template if absent.
# Never overwrites an existing user-customized worker profile or base config.toml.
if [[ -z "${CODEX_SKIP_PROFILE:-}" && "$PROFILE_NAME" == "worker" ]]; then
  TARGET_PROFILE_FILE="$CODEX_HOME_DIR/worker.config.toml"
  TEMPLATE_PROFILE_FILE="$ASSETS_DIR/worker.config.toml"
  if [[ ! -f "$TARGET_PROFILE_FILE" && -f "$TEMPLATE_PROFILE_FILE" ]]; then
    mkdir -p "$CODEX_HOME_DIR"
    cp "$TEMPLATE_PROFILE_FILE" "$TARGET_PROFILE_FILE"
  fi
fi

# Resolve output schema: explicit env -> user override in $CODEX_HOME -> bundled plugin asset.
if [[ -n "${CODEX_WORKER_SCHEMA:-}" ]]; then
  SCHEMA_FILE="$CODEX_WORKER_SCHEMA"
elif [[ -f "$CODEX_HOME_DIR/worker-output-schema.json" ]]; then
  SCHEMA_FILE="$CODEX_HOME_DIR/worker-output-schema.json"
else
  SCHEMA_FILE="$ASSETS_DIR/worker-output-schema.json"
fi

usage() {
  cat >&2 <<'EOF'
Usage:
  codex-dispatch.sh run [options] < prompt.txt
  codex-dispatch.sh resume <session_id> [options] < prompt.txt
  codex-dispatch.sh review [options] [< prompt.txt]

Common options:
  --cwd <dir>               Working directory (default: current directory)
  --effort <level>          Reasoning effort: low|medium|high|xhigh|max|ultra (default: $CODEX_WORKER_EFFORT or high)
  --model <model>           Override Codex model slug
  --compact-percent <pct>   Auto-compact context threshold percent 1-95 (default: $CODEX_COMPACT_PERCENT or 60)
  --prompt-file <file>      Read prompt from file instead of stdin
  --no-schema               Do not enforce worker-output-schema.json

Run-only options:
  --mode <mode>             edit (workspace-write, default) | readonly (read-only) | full (danger-full-access)
  --worktree                Run in an isolated managed Git worktree
  --add-dir <dir>           Additional directory accessible to Codex (repeatable)

Review-only options:
  --uncommitted             Review staged, unstaged, and untracked changes
  --base <branch>           Review changes against base branch
  --commit <sha>            Review changes introduced by a commit

Environment overrides:
  CODEX_BIN                 Path to codex executable
  CODEX_HOME                Codex home directory (default: ~/.codex)
  CODEX_PROFILE             Codex profile name (default: worker)
  CODEX_WORKER_EFFORT       Default reasoning effort (default: high)
  CODEX_COMPACT_PERCENT     Default auto-compact percentage (default: 60)
  CODEX_CONTEXT_WINDOW      Explicit context window token override
  CODEX_WORKER_SCHEMA       Custom JSON schema file path
EOF
  exit 2
}

[[ $# -lt 1 ]] && usage
SUBCMD="$1"
shift

SESSION_ID=""
if [[ "$SUBCMD" == "resume" ]]; then
  [[ $# -lt 1 ]] && usage
  SESSION_ID="$1"
  shift
fi

CWD="$(pwd)"
MODE="edit"
WORKTREE=0
EFFORT="${CODEX_WORKER_EFFORT:-high}"
MODEL=""
COMPACT_PERCENT="${CODEX_COMPACT_PERCENT:-60}"
USE_SCHEMA=1
PROMPT_FILE=""
REVIEW_FLAG=""
REVIEW_ARG=""
ADD_DIRS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cwd) CWD="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --worktree) WORKTREE=1; shift ;;
    --add-dir) ADD_DIRS+=("$2"); shift 2 ;;
    --effort) EFFORT="$2"; shift 2 ;;
    --model) MODEL="$2"; shift 2 ;;
    --compact-percent) COMPACT_PERCENT="$2"; shift 2 ;;
    --prompt-file) PROMPT_FILE="$2"; shift 2 ;;
    --no-schema) USE_SCHEMA=0; shift ;;
    --uncommitted) REVIEW_FLAG="--uncommitted"; shift ;;
    --base) REVIEW_FLAG="--base"; REVIEW_ARG="$2"; shift 2 ;;
    --commit) REVIEW_FLAG="--commit"; REVIEW_ARG="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
done

case "$EFFORT" in
  low|medium|high|xhigh|max|ultra) ;;
  *) echo "Invalid --effort: $EFFORT (expected low|medium|high|xhigh|max|ultra)" >&2; exit 2 ;;
esac

# Dynamically compute the active model's context_window and target compaction token threshold.
BUDGET_INFO="$(python3 - "$CODEX_HOME_DIR" "$PROFILE_NAME" "$MODEL" "$COMPACT_PERCENT" "${CODEX_CONTEXT_WINDOW:-}" <<'PY'
import json, pathlib, re, sys

codex_home = pathlib.Path(sys.argv[1])
profile_name = sys.argv[2].strip()
cli_model = sys.argv[3].strip()
try:
    pct = max(1, min(95, int(sys.argv[4])))
except Exception:
    pct = 60
env_cw_raw = sys.argv[5].strip()

def read_root_toml_keys(path: pathlib.Path) -> dict:
    out = {}
    if not path.exists():
        return out
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except Exception:
        return out
    in_multiline = False
    for raw in text.splitlines():
        line = raw.strip()
        if in_multiline:
            if '"""' in line or "'''" in line:
                in_multiline = False
            continue
        if not line or line.startswith("#"):
            continue
        if line.startswith("["):
            break
        if '"""' in line or "'''" in line:
            q = '"""' if '"""' in line else "'''"
            if line.count(q) == 1:
                in_multiline = True
            continue
        m_str = re.match(r'^([A-Za-z0-9_]+)\s*=\s*"([^"]*)"', line)
        if m_str:
            out[m_str.group(1)] = m_str.group(2)
            continue
        m_int = re.match(r'^([A-Za-z0-9_]+)\s*=\s*([0-9_]+)\b', line)
        if m_int:
            out[m_int.group(1)] = int(m_int.group(2).replace("_", ""))
    return out

base_cfg = read_root_toml_keys(codex_home / "config.toml")
worker_cfg = read_root_toml_keys(codex_home / f"{profile_name}.config.toml") if profile_name else {}

resolved_model = cli_model or worker_cfg.get("model") or base_cfg.get("model") or ""

context_window = 0
if env_cw_raw.isdigit() and int(env_cw_raw) > 0:
    context_window = int(env_cw_raw)

if context_window <= 0:
    explicit_cw = worker_cfg.get("model_context_window") or base_cfg.get("model_context_window")
    if isinstance(explicit_cw, int) and explicit_cw > 0:
        context_window = explicit_cw

if context_window <= 0 and resolved_model:
    cache_path = codex_home / "models_cache.json"
    if cache_path.exists():
        try:
            catalog = json.loads(cache_path.read_text(encoding="utf-8", errors="replace"))
            for m in catalog.get("models", []):
                if m.get("slug") == resolved_model and isinstance(m.get("context_window"), int):
                    context_window = m["context_window"]
                    break
        except Exception:
            pass

# Conservative fallback when model window cannot be inferred (272k -> 163.2k at 60%)
if context_window <= 0:
    context_window = 272000

auto_compact_limit = max(16384, (context_window * pct) // 100)
print(f"{resolved_model}|{context_window}|{pct}|{auto_compact_limit}")
PY
)"

IFS='|' read -r RESOLVED_MODEL CONTEXT_WINDOW COMPACT_PERCENT AUTO_COMPACT_LIMIT <<< "$BUDGET_INFO"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
EVENTS_LOG="$LOG_DIR/$RUN_ID.events.jsonl"
STDERR_LOG="$LOG_DIR/$RUN_ID.stderr.log"
LAST_MSG="$LOG_DIR/$RUN_ID.last.txt"
PROMPT_TMP="$LOG_DIR/$RUN_ID.prompt.txt"

if [[ -n "$PROMPT_FILE" ]]; then
  cp "$PROMPT_FILE" "$PROMPT_TMP"
elif [[ ! -t 0 ]]; then
  cat > "$PROMPT_TMP"
else
  : > "$PROMPT_TMP"
fi

SKIP_GIT_ARGS=()
if ! git -C "$CWD" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  SKIP_GIT_ARGS+=(--skip-git-repo-check)
fi

CMD=("$CODEX_BIN")
if [[ -z "${CODEX_SKIP_PROFILE:-}" && -n "$PROFILE_NAME" ]]; then
  CMD+=(-p "$PROFILE_NAME")
fi
CMD+=(
  -c "model_reasoning_effort=\"$EFFORT\""
  -c "model_auto_compact_token_limit=$AUTO_COMPACT_LIMIT"
  -c "model_post_turn_compact_threshold_percent=$COMPACT_PERCENT"
)
if [[ -n "$RESOLVED_MODEL" ]]; then
  CMD+=(-c "review_model=\"$RESOLVED_MODEL\"")
fi
if [[ -n "$MODEL" ]]; then
  CMD+=(-m "$MODEL")
fi

case "$SUBCMD" in
  run)
    SANDBOX="workspace-write"
    case "$MODE" in
      edit) SANDBOX="workspace-write" ;;
      readonly) SANDBOX="read-only" ;;
      full) SANDBOX="danger-full-access" ;;
      *) echo "Invalid --mode: $MODE" >&2; exit 2 ;;
    esac
    CMD+=(exec -s "$SANDBOX" -C "$CWD" --json -o "$LAST_MSG")
    [[ "$WORKTREE" -eq 1 ]] && CMD+=(--worktree)
    if [[ ${#ADD_DIRS[@]} -gt 0 ]]; then
      for dir in "${ADD_DIRS[@]}"; do
        CMD+=(--add-dir "$dir")
      done
    fi
    [[ ${#SKIP_GIT_ARGS[@]} -gt 0 ]] && CMD+=("${SKIP_GIT_ARGS[@]}")
    if [[ "$USE_SCHEMA" -eq 1 && -f "$SCHEMA_FILE" ]]; then
      CMD+=(--output-schema "$SCHEMA_FILE")
    fi
    CMD+=(-)
    ;;

  resume)
    CMD+=(exec resume --json -o "$LAST_MSG")
    [[ ${#SKIP_GIT_ARGS[@]} -gt 0 ]] && CMD+=("${SKIP_GIT_ARGS[@]}")
    if [[ "$USE_SCHEMA" -eq 1 && -f "$SCHEMA_FILE" ]]; then
      CMD+=(--output-schema "$SCHEMA_FILE")
    fi
    CMD+=("$SESSION_ID" -)
    ;;

  review)
    CMD+=(exec review --json -o "$LAST_MSG")
    [[ ${#SKIP_GIT_ARGS[@]} -gt 0 ]] && CMD+=("${SKIP_GIT_ARGS[@]}")
    if [[ -n "$REVIEW_FLAG" ]]; then
      CMD+=("$REVIEW_FLAG")
      [[ -n "$REVIEW_ARG" ]] && CMD+=("$REVIEW_ARG")
    fi
    if [[ -s "$PROMPT_TMP" ]]; then
      CMD+=(-)
    fi
    ;;

  *)
    echo "Unknown subcommand: $SUBCMD" >&2
    usage
    ;;
esac

set +e
(
  cd "$CWD"
  if [[ "$SUBCMD" == "review" && ! -s "$PROMPT_TMP" ]]; then
    "${CMD[@]}" > "$EVENTS_LOG" 2> "$STDERR_LOG"
  else
    "${CMD[@]}" < "$PROMPT_TMP" > "$EVENTS_LOG" 2> "$STDERR_LOG"
  fi
)
EXIT_CODE=$?
set -e

python3 - "$EXIT_CODE" "$EVENTS_LOG" "$LAST_MSG" "$STDERR_LOG" "$SESSION_ID" "$RESOLVED_MODEL" "$CONTEXT_WINDOW" "$COMPACT_PERCENT" "$AUTO_COMPACT_LIMIT" "$EFFORT" <<'PY'
import json, sys, pathlib

exit_code = int(sys.argv[1])
events_path = pathlib.Path(sys.argv[2])
last_msg_path = pathlib.Path(sys.argv[3])
stderr_path = pathlib.Path(sys.argv[4])
fallback_session = sys.argv[5]
resolved_model = sys.argv[6] or "default"
context_window = int(sys.argv[7])
compact_percent = int(sys.argv[8])
auto_compact_limit = int(sys.argv[9])
reasoning_effort = sys.argv[10]

session_id = fallback_session
error_messages = []
last_usage = None
turn_item_count = 0

if events_path.exists():
    for line in events_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            ev = json.loads(line)
        except Exception:
            continue
        if ev.get("type") == "item.completed":
            turn_item_count += 1
        if not session_id:
            for key in ("thread_id", "session_id"):
                if isinstance(ev.get(key), str) and ev[key]:
                    session_id = ev[key]
                    break
        if ev.get("type") == "error":
            msg = ev.get("message") or ev.get("error")
            if msg:
                error_messages.append(str(msg))
        if ev.get("type") == "turn.completed" and isinstance(ev.get("usage"), dict):
            last_usage = ev["usage"]

raw_last = last_msg_path.read_text(encoding="utf-8", errors="replace").strip() if last_msg_path.exists() else ""
parsed_result = raw_last
if raw_last:
    try:
        parsed_result = json.loads(raw_last)
    except Exception:
        parsed_result = raw_last

stderr_text = stderr_path.read_text(encoding="utf-8", errors="replace").strip() if stderr_path.exists() else ""
stderr_tail = "\n".join(stderr_text.splitlines()[-20:]) if stderr_text else ""

context_budget = {
    "model": resolved_model,
    "reasoning_effort": reasoning_effort,
    "context_window": context_window,
    "compact_threshold_percent": compact_percent,
    "auto_compact_token_limit": auto_compact_limit,
    "turn_item_count": turn_item_count,
}
if isinstance(last_usage, dict) and isinstance(last_usage.get("input_tokens"), int):
    in_tok = last_usage["input_tokens"]
    context_budget["last_turn_input_tokens"] = in_tok
    if context_window > 0:
        context_budget["last_turn_usage_percent"] = round(in_tok * 100.0 / context_window, 1)
    if turn_item_count > 1:
        context_budget["usage_note"] = (
            f"input_tokens is cumulative across all tool steps in this turn; "
            f"Codex auto-compacts active context internally at {compact_percent}%"
        )

out = {
    "exit_code": exit_code,
    "session_id": session_id,
    "context_budget": context_budget,
    "result": parsed_result,
    "events_log": str(events_path),
}
if error_messages:
    out["errors"] = error_messages
if exit_code != 0 and stderr_tail:
    out["stderr_tail"] = stderr_tail

print(json.dumps(out, ensure_ascii=False, indent=2))
PY

exit "$EXIT_CODE"
