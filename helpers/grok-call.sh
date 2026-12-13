#!/usr/bin/env bash
# grok-call.sh — wrapper for the xAI Grok CLI (`grok`) per the cross-ai-review cycle.
# Cross-platform note: bash only for now (no grok-call.ps1 yet).
#
# Interface: identical to codex-call.sh / gemini-call.sh.
#   --layer <int>          Layer index. Recorded in per-call .md header.
#   --primitive <P1..P6>   Primitive code. Recorded in per-call .md header.
#   --phase <name>         One of: semantic-iterate | semantic-cross-check | semantic-verify
#   --outer <int>          Outer cycle index.
#   --iter <int>           Inner iteration (required for --role iterating).
#   --role <iterating|cross-check|verify>
#   --model <slug>         Requested model id from `grok models` (e.g. grok-4.7).
#                          A name ending in an effort level (-low, -medium, -high,
#                          -xhigh, any case) is refused before the call (exit 8):
#                          effort goes in --thinking-level, never in the name
#                          (same rule as modelcall's grok-cli recipe).
#   --thinking-level <fast|standard|deep>
#                          Translated to grok --reasoning-effort: fast→low,
#                          standard→medium, deep→high.
#   --prompt-file <path>   Reviewer prompt (host writes this beforehand).
#   --stdin-file <path>    Optional: artifact content, INLINED into the prompt.
#                          (grok -p does not deliver redirected stdin to the
#                          model, so piping is not an option.)
#   --schema <path|none>   Default ~/.claude/cross-ai-review-schema.json. NOT
#                          passed to grok: `--json-schema` is refused under
#                          Cursor-managed inference (a cursor.com login), so the
#                          schema is appended to the prompt and the reply is
#                          validated here, as gemini-call.sh does. Nothing
#                          constrains grok's output; a reply that is not one
#                          schema-valid JSON object halts as Class G. Pass the
#                          literal `none` for /clarify-style raw markdown.
#   --run-dir <path>       Run directory. Output written here.
#   --call-started <ts>    Timestamp prefix for output filenames.
#   --timeout <seconds>    Optional, default 600 (modelcall's default per-call
#                          timeout). grok runs in its own process group, which
#                          is stopped (TERM, then KILL 5 s later) when grok runs
#                          longer; the call halts as Class G with
#                          status field timed_out: true. A timeout is NOT
#                          classified as capacity (C): a hang does not say why.
#                          The host's own command timeout must exceed this.
#
# Read-only enforcement (verified 2026-11-30 against grok 1.0.96 — see
# methodology § Grok CLI). All per-invocation; no global config is touched:
#   --tools read,grep,glob      Built-in tool ALLOWLIST. Removes the shell and
#                               write/edit tools entirely. REQUIRED: grok imports
#                               permission allow-rules from ~/.claude/settings.json,
#                               and under dontAsk alone an imported rule such as
#                               Bash(mkdir:*) or Bash(find:*) executes. Verified.
#   --permission-mode dontAsk   Anything not pre-allowed is refused (no prompt in
#                               headless mode). Refuses an MCP tool only when no
#                               rule pre-approves it; an imported allow rule can,
#                               so the GROK_* variables below also stop grok
#                               loading Claude Code's / Cursor's MCP servers and
#                               hooks (grok's own config and plugins still load).
#   --disable-web-search        Removes WebSearch/WebFetch (also imported as allowed).
#   --no-subagents --no-memory  No delegated agents; no cross-session memory.
#   < /dev/null                 Never block on stdin.
# Deliberately NOT used:
#   --sandbox read-only         Verified NOT to block writes: with --always-approve
#                               grok overwrote a file and ran `touch` under it.
#   --permission-mode plan      Blocks writes, but makes grok answer with a PLAN
#                               instead of the requested output in plain-text mode.
#   --always-approve / bypassPermissions / acceptEdits / auto — forbidden.
#
# Model identity (Class E): every .modelUsage key must be <requested> or
# <requested>-build — compared trimmed and case-insensitively, with one trailing
# "-build" removed, as modelcall's grokCanon + judge do; no substring matching. With an xAI login grok reports
# the serving name `<requested>-build` for base ids (grok-4.7 → grok-4.7-build),
# which is real server-side evidence. With a cursor.com login (Cursor-managed
# inference) the key is the requested name echoed back (grok-4.6 → grok-4.6,
# though Cursor's catalog has no plain grok-4.6), which shows only that grok
# accepted the name and recorded no other model. The status field
# model_evidence says which case applied (server-reported | matches-request).
#
# Output (paths relative to --run-dir):
#   .tmp-<ts>-prompt-grok.txt  Final prompt sent (prompt + inlined artifact +,
#                              in schema mode, the REQUIRED RESPONSE FORMAT block)
#   .tmp-<ts>-out.json         Raw grok JSON envelope (or {"type":"error",...})
#   .tmp-<ts>-reviewer.json    Schema mode: the one findings JSON object taken
#                              from .text (or .result), validated here. No-schema
#                              mode: .text, or .result when .text is absent (raw
#                              markdown).
#   .tmp-<ts>-err              Stderr
#   stdout: JSON status object (gemini-call.sh's shape plus model_evidence and
#           timed_out).
#
# Exit codes: 0=ok, 1-7=halt classes A-G, 8=invalid args (same as siblings).

set -e
set -o pipefail

STDIN_FILE=""
SCHEMA="$HOME/.claude/cross-ai-review-schema.json"
MAX_TURNS=60
TIMEOUT_S=600

arg_error() { jq -nc --arg e "$1" '{error: $e}' >&2; exit 8; }

while [ $# -gt 0 ]; do
  # Every option takes a value; a missing one is a host argument error (exit 8),
  # not a set -e failure of `shift 2` (which would exit 1 = Class A).
  [ $# -ge 2 ] || arg_error "missing value for $1"
  case "$1" in
    --layer)            LAYER="$2"; shift 2 ;;
    --primitive)        PRIMITIVE="$2"; shift 2 ;;
    --phase)            PHASE="$2"; shift 2 ;;
    --outer)            OUTER="$2"; shift 2 ;;
    --iter)             ITER="$2"; shift 2 ;;
    --role)             ROLE="$2"; shift 2 ;;
    --model)            MODEL="$2"; shift 2 ;;
    --thinking-level)   THINKING_LEVEL="$2"; shift 2 ;;
    --prompt-file)      PROMPT_FILE="$2"; shift 2 ;;
    --stdin-file)       STDIN_FILE="$2"; shift 2 ;;
    --schema)           SCHEMA="$2"; shift 2 ;;
    --run-dir)          RUN_DIR="$2"; shift 2 ;;
    --call-started)     CALL_STARTED="$2"; shift 2 ;;
    --timeout)          TIMEOUT_S="$2"; shift 2 ;;
    *) arg_error "unknown arg: $1" ;;
  esac
done

for required in LAYER PRIMITIVE PHASE OUTER ROLE MODEL THINKING_LEVEL PROMPT_FILE RUN_DIR CALL_STARTED; do
  if [ -z "${!required:-}" ]; then
    arg_error "missing required arg: --$(echo $required | tr '[:upper:]' '[:lower:]' | tr '_' '-')"
  fi
done

# Malformed metadata is a host argument error (exit 8), not a provider call.
case "$LAYER" in ''|*[!0-9]*) arg_error "invalid --layer: $LAYER (must be a non-negative integer)" ;; esac
case "$OUTER" in ''|*[!0-9]*) arg_error "invalid --outer: $OUTER (must be a positive integer)" ;; esac
[ "$OUTER" -ge 1 ] || arg_error "invalid --outer: $OUTER (must be a positive integer)"
if [ -n "${ITER:-}" ]; then
  case "$ITER" in *[!0-9]*) arg_error "invalid --iter: $ITER (must be a positive integer)" ;; esac
  [ "$ITER" -ge 1 ] || arg_error "invalid --iter: $ITER (must be a positive integer)"
fi
case "$PRIMITIVE" in P1|P2|P3|P4|P5|P6) ;; *) arg_error "invalid --primitive: $PRIMITIVE (must be P1..P6)" ;; esac
case "$PHASE" in semantic-iterate|semantic-cross-check|semantic-verify) ;;
  *) arg_error "invalid --phase: $PHASE (must be semantic-iterate | semantic-cross-check | semantic-verify)" ;; esac
case "$ROLE" in iterating|cross-check|verify) ;;
  *) arg_error "invalid --role: $ROLE (must be iterating | cross-check | verify)" ;; esac

if [ "$ROLE" = "iterating" ] && [ -z "${ITER:-}" ]; then
  arg_error "--iter required for --role iterating"
fi
case "$TIMEOUT_S" in ''|*[!0-9]*) arg_error "invalid --timeout: $TIMEOUT_S (must be a positive integer of seconds)" ;; esac
[ "$TIMEOUT_S" -ge 1 ] || arg_error "invalid --timeout: $TIMEOUT_S (must be a positive integer of seconds)"

# Effort never travels in the model name (modelcall's grok-cli rule): a name
# such as grok-4.7-high is refused here, before any call, instead of being sent
# and then failing the identity check (grok reported grok-4.7 for a
# grok-4.7-high request under a cursor.com login, 2026-12-09). Catalog ids that
# end in an effort level (e.g. Cursor's cursor-grok-<v>-<effort>) are refused
# too: they would conflict with the separate --reasoning-effort.
# Same test as modelcall's grokSelect: the name trimmed, the suffix matched
# case-insensitively, and only with a non-empty base (a bare "-high" is not an
# effort-suffixed name; grok refuses it as an unknown model).
MODEL_LC=$(printf '%s' "$MODEL" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
case "$MODEL_LC" in
  -low|-medium|-high|-xhigh) ;;
  *-low|*-medium|*-high|*-xhigh)
    arg_error "invalid --model: $MODEL (effort-suffixed model names are refused; pass the base model id and set effort with --thinking-level)" ;;
esac

case "$THINKING_LEVEL" in
  fast)     NATIVE_EFFORT="low" ;;
  standard) NATIVE_EFFORT="medium" ;;
  deep)     NATIVE_EFFORT="high" ;;
  *) arg_error "invalid --thinking-level: $THINKING_LEVEL (must be fast | standard | deep)" ;;
esac
NATIVE_THINKING="grok reasoning_effort=$NATIVE_EFFORT"

[ -f "$PROMPT_FILE" ] || arg_error "prompt file not found: $PROMPT_FILE"
if [ -n "$STDIN_FILE" ] && [ ! -f "$STDIN_FILE" ]; then
  arg_error "stdin file not found: $STDIN_FILE"
fi
if [ "$SCHEMA" != "none" ]; then
  [ -f "$SCHEMA" ] || arg_error "schema file not found: $SCHEMA (pass --schema none for raw markdown)"
  # The schema is shown to the model and used by the validator, so it must be
  # exactly one JSON object (same rule as gemini-call.sh).
  jq -s -e 'length == 1 and (.[0] | type) == "object"' "$SCHEMA" >/dev/null 2>&1 \
    || arg_error "schema file is not a single JSON object: $SCHEMA"
fi

# --- classify-rules engine: keep IDENTICAL in every .sh helper (see classify-rules.json) ---
# Loads this provider's rows from classify-rules.json next to the helper, validates
# them (a missing or invalid file is an argument error: exit 8, before the reviewer
# is called), and applies them in order. Rows match line by line; the helper puts
# each source text in RULES_SRC_<source> (and the status in RULES_STATUS) first.
RULES_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)/classify-rules.json"
RULES_DATA=""
RULES_JQ='
def text_ok: type == "string" and length > 0 and (test("[\u0000-\u001f]") | not);
def opt_ok: . == null or text_ok;
def expand($d): reduce ($d | to_entries[]) as $e (.; split("{" + $e.key + "}") | join($e.value));
def no_placeholder($w): if test("[{][A-Za-z_][A-Za-z0-9_]*[}]") then error("\($w): unknown {NAME} placeholder in \(.)") else . end;
if length != 1 or (.[0] | type) != "object" then error("the file must hold exactly one JSON object") else .[0] end
| if (.schema_version | type) != "number" or .schema_version != 1 then error("schema_version must be 1") else . end
| (.defines // {}) as $defs
| if ($defs | type) != "object" or any($defs[]; text_ok | not) then error("defines must be non-empty strings") else . end
| (.providers[$p] // error("no rules for provider \($p)")) as $pv
| ($pv.patterns // {}) as $raw
| if ($raw | type) != "object" or any($raw[]; text_ok | not) or any($raw | keys[]; test("\\A[a-z_][a-z0-9_]*\\z") | not)
  then error("patterns must be non-empty strings with lower-case names") else . end
| ($raw | map_values(expand($defs) | no_placeholder("pattern"))) as $np
| ($ARGS.positional - ($np | keys)) as $missing
| if ($missing | length) > 0 then error("missing named pattern(s): \($missing | join(", "))") else . end
| ($pv.ladder) as $l
| if ($l | type) != "array" or ($l | length) == 0 then error("ladder must be a non-empty array") else . end
| ($np | to_entries[] | ["P", .key, .value] | join("\u001f")),
  ($l | to_entries[] | .key as $i | .value
   | if type != "object" then error("row \($i) is not an object")
     elif (keys - ["class","match","unless","line_match","line_unless","status","source","case_sensitive","c_locale","note"]) != []
       then error("row \($i): unknown field(s) \(keys - ["class","match","unless","line_match","line_unless","status","source","case_sensitive","c_locale","note"])")
     elif (.class | type) != "string" or (.class | test("\\A[A-G]\\z") | not) then error("row \($i): class must be one of A-G")
     elif any(.match, .unless, .line_match, .line_unless, .status, .source; opt_ok | not)
       then error("row \($i): pattern fields must be non-empty strings without control characters")
     elif .source != null and (.source | test("\\A[a-z_]+\\z") | not) then error("row \($i): source must be a lower-case name")
     elif .match == null and .status == null and .line_match == null then error("row \($i): needs match, status or line_match")
     elif .line_unless != null and .line_match == null then error("row \($i): line_unless needs line_match")
     elif any(.case_sensitive, .c_locale; . != null and type != "boolean") then error("row \($i): case_sensitive and c_locale must be booleans")
     else ["R", .class, (.source // "signal"), (if .case_sensitive then "1" else "" end), (if .c_locale then "1" else "" end),
           (.status, .match, .unless, .line_match, .line_unless | (. // "") | expand($defs + $np) | no_placeholder("row \($i)"))]
          | join("\u001f")
     end)'
rules_fail() { jq -nc --arg e "$1" '{error: $e}' >&2; exit 8; }
rules_load() { # $1 = provider; $2... = named patterns the helper reads with rules_pattern
  local p="$1" data kind cls src cs cl st m u lm lu x rc re
  shift
  [ -f "$RULES_FILE" ] || rules_fail "classification rules not found: $RULES_FILE (install classify-rules.json next to the helper)"
  if ! data="$(jq -s -r --arg p "$p" "$RULES_JQ" "$RULES_FILE" --args "$@" 2>&1)"; then
    rules_fail "classification rules invalid: $RULES_FILE: $data"
  fi
  # Every pattern must compile for grep -E (exit 2 = bad regex), every status pattern for [[ =~ ]].
  while IFS=$'\x1f' read -r kind cls src cs cl st m u lm lu; do
    case "$kind" in
      P) x="$src"; rc=0; grep -E -q -e "$x" <<< "" 2>/dev/null || rc=$?
         [ "$rc" -ne 2 ] || rules_fail "classification rules invalid: $RULES_FILE: pattern $cls does not compile: $x" ;;
      R) for x in "$m" "$u" "$lm" "$lu"; do
           [ -n "$x" ] || continue
           rc=0; grep -E -q -e "$x" <<< "" 2>/dev/null || rc=$?
           [ "$rc" -ne 2 ] || rules_fail "classification rules invalid: $RULES_FILE: pattern does not compile: $x"
         done
         if [ -n "$st" ]; then
           re="^($st)\$"; rc=0; [[ "" =~ $re ]] || rc=$?
           [ "$rc" -ne 2 ] || rules_fail "classification rules invalid: $RULES_FILE: status pattern does not compile: $st"
         fi ;;
      *) rules_fail "classification rules invalid: $RULES_FILE: unexpected loader output" ;;
    esac
  done <<< "$data"
  RULES_DATA="$data"
}
rules_pattern() { # $1 = named pattern; prints it (rules_load must have required it)
  local kind name val
  while IFS=$'\x1f' read -r kind name val; do
    if [ "$kind" = P ] && [ "$name" = "$1" ]; then printf '%s' "$val"; return 0; fi
  done <<< "$RULES_DATA"
  return 1
}
rules_grep() { # $1 = case-sensitive (1/""), $2 = C locale (1/""), $3 = pattern, $4 = text; any line matches
  local o="-i"
  if [ "$1" = 1 ]; then o=""; fi
  if [ "$2" = 1 ]; then LC_ALL=C grep -E -q $o -e "$3" <<< "$4"; else grep -E -q $o -e "$3" <<< "$4"; fi
}
rules_classify() { # prints the class of the first matching row; returns 1 when no row matches
  local kind cls src cs cl st m u lm lu t v re lines o
  while IFS=$'\x1f' read -r kind cls src cs cl st m u lm lu; do
    [ "$kind" = R ] || continue
    v="RULES_SRC_$src"; t="${!v-}"
    if [ -n "$st" ]; then re="^($st)\$"; [[ "${RULES_STATUS-}" =~ $re ]] || continue; fi
    if [ -n "$m" ]; then rules_grep "$cs" "$cl" "$m" "$t" || continue; fi
    if [ -n "$u" ]; then ! rules_grep "$cs" "$cl" "$u" "$t" || continue; fi
    if [ -n "$lm" ]; then
      o="-i"; if [ "$cs" = 1 ]; then o=""; fi
      # Existence via grep -q (a matching blank line counts); the matching lines are
      # captured with a sentinel so trailing blank lines survive command substitution.
      rules_grep "$cs" "$cl" "$lm" "$t" || continue
      if [ -n "$lu" ]; then
        if [ "$cl" = 1 ]; then lines="$(LC_ALL=C grep -E $o -e "$lm" <<< "$t"; printf x)"; else lines="$(grep -E $o -e "$lm" <<< "$t"; printf x)"; fi
        lines="${lines%x}"; lines="${lines%$'\n'}"
        if [ "$cl" = 1 ]; then LC_ALL=C grep -E -v -q $o -e "$lu" <<< "$lines" || continue
        else grep -E -v -q $o -e "$lu" <<< "$lines" || continue; fi
      fi
    fi
    printf '%s' "$cls"; return 0
  done <<< "$RULES_DATA"
  return 1
}
# --- end classify-rules engine ---
rules_load grok content_refusal not_401 strict_auth

TMP_PROMPT="$RUN_DIR/.tmp-$CALL_STARTED-prompt-grok.txt"
TMP_OUT="$RUN_DIR/.tmp-$CALL_STARTED-out.json"
TMP_REVIEWER="$RUN_DIR/.tmp-$CALL_STARTED-reviewer.json"
TMP_ERR="$RUN_DIR/.tmp-$CALL_STARTED-err"

# Build the final prompt file (artifact inlined under a clear delimiter).
cp "$PROMPT_FILE" "$TMP_PROMPT"
if [ -n "$STDIN_FILE" ]; then
  {
    printf '\n\n----- BEGIN ARTIFACT CONTENT -----\n'
    cat "$STDIN_FILE"
    printf '\n----- END ARTIFACT CONTENT -----\n'
  } >> "$TMP_PROMPT"
fi
# Schema mode: grok is not given --json-schema (see --schema above), so the
# required shape is stated in the prompt, last, where it is most visible.
if [ "$SCHEMA" != "none" ]; then
  {
    printf '\n\n----- REQUIRED RESPONSE FORMAT -----\n'
    printf 'Your final answer must be exactly ONE JSON object that validates against the JSON Schema below. '
    printf 'Output nothing after it: no prose, no code fences, no second object.\n\n'
    jq -c . "$SCHEMA"
    printf '\n----- END REQUIRED RESPONSE FORMAT -----\n'
  } >> "$TMP_PROMPT"
fi

GUARDRAIL="You are a strictly read-only reviewer. Do not modify, create, or delete any file and do not run commands. Output ONLY the structure requested in the user message: no preamble, no commentary, no code fences."

GROK_ARGS=(-m "$MODEL"
  --reasoning-effort "$NATIVE_EFFORT"
  --output-format json
  --permission-mode dontAsk
  --tools "read,grep,glob"
  --disable-web-search
  --no-subagents
  --no-memory
  --max-turns "$MAX_TURNS"
  --rules "$GUARDRAIL"
  --prompt-file "$TMP_PROMPT")
# No --json-schema, deliberately: grok refuses it under Cursor-managed inference
# ("outputSchema (--json-schema) does not apply to Cursor-managed inference",
# grok 2.0.13 logged in with cursor.com, 2026-12-07), and one code path for both
# logins keeps the behaviour the same. The reply is validated below instead.

# Environment, defense in depth (names from grok's configuration reference; a
# grok version that does not know one ignores it, which is why read-only rests
# on the flags above, which grok refuses if unknown):
#   GROK_MEMORY=0                 memory off, as --no-memory, even if that flag is renamed
#   GROK_CLAUDE_MCPS_ENABLED / GROK_CLAUDE_HOOKS_ENABLED / GROK_CURSOR_MCPS_ENABLED /
#   GROK_CURSOR_HOOKS_ENABLED=false
#                                 do not load MCP servers or hooks from Claude Code's
#                                 or Cursor's config: --tools does not remove MCP
#                                 tools, an allow rule imported from
#                                 ~/.claude/settings.json could pre-approve one under
#                                 dontAsk, and imported hooks would run the user's
#                                 commands inside the review call
#   GROK_DISABLE_AUTOUPDATER=1 / GROK_DISABLE_EXPERIMENTS=1
#                                 a review call never updates the CLI or applies
#                                 remote experiments
# MCP servers and hooks from grok's OWN config and installed grok plugins still load.
#
# Empty home (modelcall grok-cli grokHomeEnv, v0.2.0): grok 2.0.15 loads Claude
# Code plugins enabled in ~/.claude/settings.json from ~/.claude/plugins whatever
# the GROK_CLAUDE_* switches say, and no flag turns that off. A plugin's
# SessionStart and UserPromptSubmit hooks then run in every call, outside the
# --tools allowlist, and the latter receives the prompt; grok also reads
# ~/.claude/CLAUDE.md as instructions, Claude skills, and the permission rules in
# ~/.claude/settings.json. So grok runs with HOME (and USERPROFILE, if set) at a
# fresh private empty directory, removed when the helper exits, and GROK_HOME
# at the real ~/.grok so the sign-in, grok's own configuration and its
# folder-trust store still apply. A non-empty GROK_HOME already in the
# environment is kept; an empty one is replaced (it would point grok at the
# empty home and lose the sign-in).
#
# Timeout (--timeout, default 600 s = modelcall's default): grok runs in the
# background in its OWN process group (job control on for that one launch, so
# its group id is its pid), and a watchdog polls it once a second. Past the
# limit the watchdog writes the timeout marker and sends TERM to the whole
# group, then KILL to the group once 5 s pass with any member still alive —
# whether or not grok itself has already exited, so a child that ignores TERM
# is not left running. The helper waits for that bounded cleanup and, as a
# last step, sends KILL to the group again. The watchdog's own fds go to
# /dev/null so a leftover `sleep 1` can never hold the helper's stdout open for
# the caller. The marker is written only when grok is still running at the
# deadline, and then the call counts as timed out whatever grok's exit status:
# a grok that handles TERM can exit 0 with a cut-short or empty reply, which
# must not be read as an answer.
# Resolve grok with bash's own PATH lookup, under the real HOME, before HOME is
# replaced: `env` does not expand a literal "~" in a PATH entry the way bash
# does, so a grok reachable only through such an entry would otherwise fail to
# start. If grok is not found, the bare name is kept and the launch fails as
# before.
GROK_BIN=$(type -P grok 2>/dev/null || true)
[ -n "$GROK_BIN" ] || GROK_BIN=grok
REAL_HOME="${HOME:-}"
if [ -n "${GROK_HOME:-}" ]; then
  GROK_HOME_USE="$GROK_HOME"
elif [ -n "$REAL_HOME" ]; then
  GROK_HOME_USE="$REAL_HOME/.grok"
else
  echo "grok-call.sh: GROK_HOME is not set and HOME is unknown; cannot locate the grok sign-in" >&2
  exit 8
fi
EMPTY_HOME=$(mktemp -d "${TMPDIR:-/tmp}/grok-call-home.XXXXXX") || {
  echo "grok-call.sh: could not create the temporary empty home directory" >&2
  exit 8
}
trap 'rm -rf "$EMPTY_HOME"' EXIT
HOME_ENV=(HOME="$EMPTY_HOME" GROK_HOME="$GROK_HOME_USE")
if [ -n "${USERPROFILE:-}" ]; then HOME_ENV+=(USERPROFILE="$EMPTY_HOME"); fi

TIMEOUT_MARK="$RUN_DIR/.tmp-$CALL_STARTED-timeout"
rm -f "$TIMEOUT_MARK"
set +e
set -m
env "${HOME_ENV[@]}" \
GROK_MEMORY=0 \
GROK_CLAUDE_MCPS_ENABLED=false GROK_CLAUDE_HOOKS_ENABLED=false \
GROK_CURSOR_MCPS_ENABLED=false GROK_CURSOR_HOOKS_ENABLED=false \
GROK_DISABLE_AUTOUPDATER=1 GROK_DISABLE_EXPERIMENTS=1 \
  "$GROK_BIN" "${GROK_ARGS[@]}" < /dev/null > "$TMP_OUT" 2> "$TMP_ERR" &
GROK_PID=$!
set +m
(
  waited=0
  while [ "$waited" -lt "$TIMEOUT_S" ]; do
    sleep 1
    kill -0 "$GROK_PID" 2>/dev/null || exit 0
    waited=$((waited + 1))
  done
  : > "$TIMEOUT_MARK"
  kill -TERM -- "-$GROK_PID" 2>/dev/null || exit 0
  for _ in 1 2 3 4 5; do
    sleep 1
    kill -0 -- "-$GROK_PID" 2>/dev/null || exit 0
  done
  kill -KILL -- "-$GROK_PID" 2>/dev/null
) < /dev/null > /dev/null 2>&1 &
WATCH_PID=$!
# Braces + 2>/dev/null: bash reports a signalled job ("… Terminated: 15 grok …")
# on the shell's stderr during wait; that notice is noise for the caller.
{ wait "$GROK_PID"; GROK_EXIT=$?; } 2>/dev/null
if [ -e "$TIMEOUT_MARK" ]; then
  wait "$WATCH_PID" 2>/dev/null     # bounded: TERM, at most 5 s, KILL
else
  kill "$WATCH_PID" 2>/dev/null
  wait "$WATCH_PID" 2>/dev/null
fi
TIMED_OUT=0
if [ -e "$TIMEOUT_MARK" ]; then
  # Re-checked after the watchdog is gone: it may have reached the deadline
  # in the moment between grok's exit and the first check.
  TIMED_OUT=1
  kill -KILL -- "-$GROK_PID" 2>/dev/null
fi
rm -f "$TIMEOUT_MARK"
set -e
if [ "$TIMED_OUT" -eq 1 ]; then
  printf 'helper: grok timed out after %s s and was stopped (halt G, timed_out=true)\n' "$TIMEOUT_S" >> "$TMP_ERR"
fi

# Errors arrive as {"type":"error","message":...} on stdout AND "Error: ..." on stderr.
# stdout must be exactly ONE JSON value; a stream of several is malformed
# (and jq -e would judge only the last one).
STDOUT_VALUES=$(jq -s 'length' "$TMP_OUT" 2>/dev/null || echo "-1")
# The envelope must be exactly one JSON OBJECT: a lone array/number/string is
# malformed output too, and goes through the failure ladder below (→ F, one retry)
# instead of reaching the turn-completion check as G.
ENV_IS_OBJECT=0
jq -s -e 'length == 1 and (.[0] | type) == "object"' "$TMP_OUT" >/dev/null 2>&1 && ENV_IS_OBJECT=1
ENV_TYPE=$(jq -r -s 'if length == 1 then (.[0] | if type == "object" then (.type // empty) else empty end) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
ENV_MSG=$(jq -r -s 'if length == 1 then (.[0] | if type == "object" then
    (.message // (.error | if type == "string" then . elif type == "object" then (.message // tostring) else empty end)
     // (if .is_error == true then (.result | strings) else empty end) // empty)
  else empty end) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
# A result envelope flagged is_error:true (its .result is then the error text,
# not an answer) is a failed call even on exit 0.
IS_ERROR=0
jq -s -e 'length == 1 and (.[0] | type == "object" and .is_error == true)' "$TMP_OUT" >/dev/null 2>&1 && IS_ERROR=1
# An error-bearing envelope without the documented discriminator (e.g.
# {"error":{...}} on exit 0) must still go through the classifier.
HAS_ERROR_KEY=0
jq -s -e 'length == 1 and (.[0] | type == "object" and has("error"))' "$TMP_OUT" >/dev/null 2>&1 && HAS_ERROR_KEY=1
# The whole .error value (code/status/details as well as message), as JSON, so
# a structured 401/403 is not lost when .error.message also exists.
ENV_ERR_JSON=$(jq -r -s 'if length == 1 and (.[0] | type) == "object" and (.[0] | has("error")) then (.[0].error | if type == "string" then . else tojson end) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
# Top-level structured status fields of an error envelope (code / status /
# statusCode / error_code / errorCode), as JSON, so {"type":"error",
# "message":"Quota reached","code":403} still classifies on its 403.
ENV_META=$(jq -c -s 'if length == 1 and (.[0] | type) == "object" then (.[0] | {code, status, statusCode, error_code, errorCode} | with_entries(select(.value != null))) | select(length > 0) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
SIGNAL_TEXT="$ENV_MSG
$ENV_META
$ENV_ERR_JSON
$(cat "$TMP_ERR" 2>/dev/null)"

# A status number counts only in HTTP/status/code context ("HTTP 403",
# "status: 503", "code":402, "statusCode":401, "HTTP/1.1 529") — never a bare
# number such as a reset duration ("Resets in 403 seconds"): the STATUS define
# in classify-rules.json.

# The documented error shape is a {"type":"error","message":<string>} envelope
# on stdout. Anything else (no envelope, a stderr-only error, an envelope
# without a string message) is an undocumented shape.
DOCUMENTED_ERROR=0
if jq -s -e 'length == 1 and (.[0] | type == "object" and
     ((.type == "error" and (.message | type) == "string")
      or (.type == "result" and .is_error == true and (.result | type) == "string")))' "$TMP_OUT" >/dev/null 2>&1; then
  DOCUMENTED_ERROR=1
fi

# Ordered list — the first matching step wins (methodology § Grok CLI →
# Halt-signal classification).
HALT_CLASS=""
if [ "$TIMED_OUT" -eq 1 ]; then
  # 0. The helper stopped grok at --timeout. Its own label (timed_out: true),
  #    halt G: a hang does not say whether it was capacity, a stuck tool or a
  #    lost connection, so it is not C (which would move to the next model).
  HALT_CLASS="G"
elif [ "$GROK_EXIT" -ne 0 ] || [ ! -s "$TMP_OUT" ] || [ "$ENV_TYPE" = "error" ] \
   || [ "$HAS_ERROR_KEY" -eq 1 ] || [ "$IS_ERROR" -eq 1 ] || [ "$STDOUT_VALUES" != "1" ] || [ "$ENV_IS_OBJECT" -ne 1 ]; then
  # Ordered rules in classify-rules.json (providers.grok): the complete server-side
  # content-refusal signature (G, not auth); auth and suspension (A, before B so a
  # 403 that mentions quota still aborts); model not found (D, even as a 400);
  # other invalid requests (A); capacity (C, before B so a 429 with capacity text
  # is C; "Error: High Load" is the Cursor-managed wording, only that
  # Error:-prefixed form, with an ASCII word boundary as in modelcall's clihint);
  # quota / credits (B; a bare 429 is not B); billing (A); content unrelated to the
  # call (F).
  RULES_SRC_signal="$SIGNAL_TEXT"
  HALT_CLASS="$(rules_classify || true)"
  if [ -z "$HALT_CLASS" ]; then
    if [ "$DOCUMENTED_ERROR" -eq 0 ]; then
      # An error not in the documented shape → suspected transient bug; the
      # orchestrator retries once (§ Class F).
      HALT_CLASS="F"
    else
      # "max turns reached", a bare 429, and anything else → triage.
      HALT_CLASS="G"
    fi
  fi
fi

# Findings-schema validator (JSON-Schema subset the schema file uses: type incl.
# nullable lists, enum, required, properties, additionalProperties:false,
# items). Kept identical to the one in agy-call.sh.
FINDINGS_VALID='
def valid($sch):
  . as $v
  | (if ($sch | has("type")) then
       ($sch.type | if type == "array" then . else [.] end) as $ts
       | ($v | type) as $vt
       | any($ts[]; . == $vt or (. == "integer" and $vt == "number" and ($v == ($v | floor))))
     else true end)
  and (if ($sch | has("enum")) then any($sch.enum[]; . == $v) else true end)
  and (if ($v | type) == "object" then
         all(($sch.required // [])[]; . as $k | $v | has($k))
         and (if $sch.additionalProperties == false
              then all(($v | keys)[]; . as $k | ($sch.properties // {}) | has($k))
              else true end)
         and all(($v | to_entries)[]; . as $e
               | if (($sch.properties // {}) | has($e.key))
                 then ($e.value | valid($sch.properties[$e.key]))
                 else true end)
       else true end)
  and (if ($v | type) == "array" and ($sch | has("items"))
       then all($v[]; valid($sch.items))
       else true end);
if length == 1 then (.[0] | valid($s[0])) else false end'

# Turn completion. grok prints its envelope, and can exit 0, for a turn that did
# not finish: stopReason "cancelled" with a partial .text (e.g. after a refused
# tool), "max_tokens", or a stop reason grok does not document as success. Only
# stopReason "end_turn" is an answer; anything else is triage (G).
if [ -z "$HALT_CLASS" ] && ! jq -s -e 'length == 1 and (.[0] | type == "object" and .stopReason == "end_turn")' "$TMP_OUT" >/dev/null 2>&1; then
  HALT_CLASS="G"
fi

# Extract reviewer content on success.
# Strip ONLY a wrapping code fence (an opening ``` / ```json first line and a
# closing ``` last line) — the same rule as gemini-call.sh.
strip_fence() {
  awk '
    { line[NR] = $0 }
    END {
      first = 1; last = NR
      if (NR >= 2 && line[1] ~ /^```(json)?[ \t\r]*$/ && line[NR] ~ /^```[ \t\r]*$/) { first = 2; last = NR - 1 }
      for (i = first; i <= last; i++) print line[i]
    }'
}
findings_valid() { jq -s -e --slurpfile s "$SCHEMA" "$FINDINGS_VALID" "$1" > /dev/null 2>&1; }

# try_leadin <text>: accept <text> minus a plain-prose lead-in. Only the FIRST
# line that starts a JSON object or a code fence is tried, only when it is not
# line 1, and only when the lines before it contain no `{` and no ``` anywhere
# (indented or inline included) — so no earlier object or fenced block, a
# possible earlier answer, is ever thrown away. Fails closed: prose that merely
# mentions a brace halts as G, and so does any awk failure.
# The scan is ONE awk pass over the WHOLE text fed by a here-string: no
# pipeline, so no early-exiting reader, no SIGPIPE, and no pipefail status that
# could be misread as "clean". On success writes the reviewer file, notes the
# discarded line count on stderr (audit trail) and returns 0.
try_leadin() {
  local text="$1" scan first leadbad cand
  scan=$(awk '
    !found && /^(\{|```)/ { first = NR; found = 1 }
    !found && (index($0, "{") || index($0, "```")) { bad = 1 }
    END { print first + 0, bad + 0 }' <<< "$text") || scan="0 1"
  read -r first leadbad <<< "$scan"
  [ "${first:-0}" -gt 1 ] && [ "${leadbad:-1}" -eq 0 ] || return 1
  # Called from `if`, so set -e is OFF in here: every step checks its own
  # status, and any failure rejects (returns 1) rather than reporting success.
  cand="$TMP_REVIEWER.cand"
  if ! awk -v n="$first" 'NR >= n' <<< "$text" | strip_fence > "$cand"; then
    rm -f "$cand"; return 1
  fi
  if ! findings_valid "$cand"; then
    rm -f "$cand"; return 1
  fi
  if ! mv "$cand" "$TMP_REVIEWER"; then
    rm -f "$cand"; return 1
  fi
  printf 'helper: discarded %s line(s) of narration before the JSON answer\n' "$((first - 1))" >> "$TMP_ERR" || return 1
  return 0
}

if [ -z "$HALT_CLASS" ]; then
  # .text, or .result (documented as the same text) when a grok version omits
  # .text. An empty .text does not fall back.
  TEXT=$(jq -r 'if has("text") then (.text | strings) else (.result | strings) end' "$TMP_OUT" 2>/dev/null || echo "")
  if [ -z "$TEXT" ]; then
    HALT_CLASS="G"
  elif [ "$SCHEMA" = "none" ]; then
    printf '%s\n' "$TEXT" > "$TMP_REVIEWER"
  else
    # Schema mode. Nothing constrained the reply (no --json-schema), so this is
    # the only gate: exactly one JSON object, valid against the findings schema,
    # after removing a wrapping code fence.
    printf '%s\n' "$TEXT" | strip_fence > "$TMP_REVIEWER"
    if ! findings_valid "$TMP_REVIEWER"; then
      # One bounded tolerance beyond gemini-call.sh: grok's agent loop can put
      # narration of its tool use BEFORE the answer ("I'll look up the schema,
      # then …", observed live 2026-12-07 and in the 2026-12-08 cross-check).
      # It is tried on the reply as is, then on the reply with its wrapping
      # fence removed (a sentence just inside a line-1 fence, before the
      # object). The suffix must be exactly one schema-valid object; text after
      # it is never accepted.
      STRIPPED=$(cat "$TMP_REVIEWER")
      if try_leadin "$TEXT"; then :
      elif [ "$STRIPPED" != "$TEXT" ] && try_leadin "$STRIPPED"; then :
      else HALT_CLASS="G"
      fi
    fi
  fi
fi

# Strict auth evidence on stderr halts as A on EVERY result — even native exit
# 0 with a usable response — and overrides an empty / F / G classification
# (not B/C/D, and a later model mismatch still overrides as E). The documented
# content-refusal signature (without a contextual 401) is G — also on exit 0.
# Not applied to a timed-out call: the timeout's G is final (methodology § Grok
# CLI → Timeout; only a later model mismatch overrides it, as E).
if [ "$TIMED_OUT" -eq 1 ]; then
  :
elif { [ -z "$HALT_CLASS" ] || [ "$HALT_CLASS" = F ] || [ "$HALT_CLASS" = G ]; } \
   && grep -E -q -i -e "$(rules_pattern content_refusal)" <<< "$SIGNAL_TEXT" \
   && ! grep -E -q -i -e "$(rules_pattern not_401)" <<< "$SIGNAL_TEXT"; then
  HALT_CLASS="G"
elif { [ -z "$HALT_CLASS" ] || [ "$HALT_CLASS" = F ] || [ "$HALT_CLASS" = G ]; } \
   && grep -E -q -i -e "$(rules_pattern strict_auth)" "$TMP_ERR" 2>/dev/null; then
  HALT_CLASS="A"
fi

# Actual-model extraction (Class E). EVERY .modelUsage key must be an accepted
# identity (<requested> or <requested>-build); any other key — however few
# tokens it carries — means an unrequested model produced part of the
# response. model_actual records all keys, comma-separated, as reported.
# A reported mismatch is Class E even on a FAILED call: it overrides any
# earlier B/C/D/F/G classification, so a recoverable-looking error that
# reveals a different serving model can never lead to fallback. A missing
# map is an extraction failure only on an otherwise successful call.
MODEL_ACTUAL=""
MODEL_KEYS=""
if [ -s "$TMP_OUT" ]; then
  MODEL_KEYS=$(jq -r -s '.[] | select(type == "object") | (.modelUsage // {}) | if type == "object" then (keys[] | if . == "" then "<empty>" else . end) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
fi

# Unaccepted keys are counted on the ORIGINAL map in jq, so an empty-string key
# (which a shell read loop would lose) is a mismatch too.
# Names are compared as modelcall does: grokCanon (trim, remove one trailing
# "-build" in any case when something precedes it), then the judge's norm
# (trim again, lower-case), then equal.
JQ_CANON='def trimws: sub("^\\s+"; "") | sub("\\s+$"; "");
def lc: trimws | ascii_downcase;
def canon: trimws | (if length > 6 and (.[length - 6:] | ascii_downcase) == "-build" then .[0:length - 6] else . end) | lc;'
BAD_KEYS=$(jq -r -s --arg m "$MODEL" "$JQ_CANON"' [.[] | select(type == "object") | .modelUsage | select(type == "object") | keys[] | select(canon != ($m | canon))] | length' "$TMP_OUT" 2>/dev/null || echo 0)
if [ -n "$MODEL_KEYS" ] || [ "${BAD_KEYS:-0}" -gt 0 ]; then
  MODEL_ACTUAL=$(paste -sd, - <<< "$MODEL_KEYS")
  [ "${BAD_KEYS:-0}" -gt 0 ] && HALT_CLASS="E"
elif [ -z "$HALT_CLASS" ]; then
  HALT_CLASS="E"
  MODEL_ACTUAL="extraction-failed"
fi

# How much the accepted .modelUsage keys prove (status field model_evidence):
#   server-reported  every key that produced output (all keys if none did;
#                    blank keys ignored) has a "-build" segment (-build at the end or
#                    followed by "-", any case): the xAI API's serving form —
#                    grok-4.7 is renamed grok-4.7-build (modelcall's echo
#                    test), and xAI-only ids such as grok-4.7-build-fast come
#                    back unchanged; a cursor.com sign-in refuses those ids.
#                    Same rule as modelcall's grokEvidence ("proving").
#   matches-request  any key without a -build segment (modelcall's
#                    "reported"), such as the requested name. Under Cursor-
#                    managed inference (cursor.com login) this is the requested
#                    name echoed back: grok-4.6 was requested, is not in Cursor's
#                    catalog (which lists cursor-grok-4.6-<effort> variants), and
#                    came back as "grok-4.6" (2026-12-08). It shows that grok
#                    accepted the name and recorded no OTHER model name for the
#                    turn; it does NOT show which model or variant Cursor served,
#                    and cannot detect a substitution behind it — the same
#                    configuration-level strength as the Codex check.
#   null             no accepted identity (Class E, or no .modelUsage on a
#                    failed call).
MODEL_EVIDENCE=""
if [ "$HALT_CLASS" != "E" ] && [ -n "$MODEL_KEYS" ]; then
  # modelcall grokEvidence: blank keys are dropped; when any key produced
  # output (outputTokens > 0), keys with no output are dropped too; then every
  # remaining key, trimmed, must match (?i)-build(-|$). This affects only the
  # evidence label: the Class E check above still counts every key.
  if jq -s -e "$JQ_CANON"' [.[] | select(type == "object") | .modelUsage | select(type == "object") | to_entries[]
         | {k: (.key | trimws), w: (if (.value | type) == "object" and (.value.outputTokens | type) == "number" then .value.outputTokens else 0 end)}
         | select(.k != "")] as $e
       | ([$e[] | select(.w > 0)] | length > 0) as $producing
       | [$e[] | select((($producing | not) or .w > 0)) | .k] as $k
       | ($k | length) > 0 and all($k[]; test("-build(-|$)"; "i"))' "$TMP_OUT" >/dev/null 2>&1; then
    MODEL_EVIDENCE="server-reported"
  else
    MODEL_EVIDENCE="matches-request"
  fi
fi

case "$HALT_CLASS" in
  A) EXIT_CODE=1 ;;
  B) EXIT_CODE=2 ;;
  C) EXIT_CODE=3 ;;
  D) EXIT_CODE=4 ;;
  E) EXIT_CODE=5 ;;
  F) EXIT_CODE=6 ;;
  G) EXIT_CODE=7 ;;
  *) EXIT_CODE=0 ;;
esac

# Status object built with jq so paths / model ids are JSON-escaped.
jq -nc --argjson ec "$EXIT_CODE" --arg out "$TMP_OUT" --arg rev "$TMP_REVIEWER" --arg err "$TMP_ERR" \
  --arg ma "$MODEL_ACTUAL" --arg nt "$NATIVE_THINKING" --arg hc "$HALT_CLASS" --arg me "$MODEL_EVIDENCE" \
  --argjson to "$([ "$TIMED_OUT" -eq 1 ] && echo true || echo false)" \
  '{exit_code: $ec, output_file: $out, reviewer_file: $rev, stderr_file: $err, model_actual: $ma,
    model_evidence: (if $me == "" then null else $me end), timed_out: $to,
    native_thinking: $nt, halt_class: (if $hc == "" then null else $hc end)}'

exit $EXIT_CODE
