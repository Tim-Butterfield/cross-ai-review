#!/usr/bin/env bash
# codex-call.sh — wrapper for Codex CLI invocation per the cross-ai-review cycle.
# Cross-platform note: this is the bash version; the PowerShell equivalent
# (codex-call.ps1) implements the same interface for Windows-native shells.
#
# Interface (same on .sh and .ps1):
#   --layer <int>          Layer index (0, 1, ...). Recorded in per-call .md header.
#   --primitive <P1..P6>   Primitive code. Recorded in per-call .md header.
#   --phase <name>         One of: semantic-iterate | semantic-cross-check | semantic-verify
#                          (mechanical phases run by host directly, not via this helper)
#   --outer <int>          Outer cycle index (1, 2, 3).
#   --iter <int>           Inner iteration index (1, 2, 3, 4). Required for --role iterating; omitted for cross-check/verify.
#   --role <iterating|cross-check|verify>
#                          Determines audit metadata.
#   --model <slug>         Requested model slug (e.g., gpt-5.5).
#   --thinking-level <fast|standard|deep>
#                          Abstract thinking level. Helper translates to Codex's native model_reasoning_effort:
#                          fast→low, standard→medium, deep→high.
#   --prompt-file <path>   Path to file containing the reviewer prompt (host writes this beforehand).
#   --stdin-file <path>    Optional. Artifact content appended to the prompt between
#                          "----- BEGIN/END ARTIFACT CONTENT -----" markers (as agy-call.sh
#                          does), so a Class B fallback that re-issues another provider's
#                          call (which carries --stdin-file) works unchanged. The combined
#                          prompt still goes to Codex on stdin. Codex can also read repo files.
#   --schema <path>        Path to JSON schema (default: ~/.claude/cross-ai-review-schema.json).
#   --run-dir <path>       Run directory (e.g., tmp/cross-ai-review/<RUN_ID>/). Output written here.
#   --call-started <ts>    Timestamp prefix for output filenames (e.g., 20260430T223050).
#
# No override flag exists for actual-model extraction failure — the cycle halts
# as Class E unconditionally per methodology § Actual-model extraction failure.
#
# Output:
#   - Writes raw CLI output to <run-dir>/.tmp-<call-started>-out.json
#   - Writes raw CLI stderr to <run-dir>/.tmp-<call-started>-err
#   - Writes the CLI's JSONL event stream (codex exec --json) to <run-dir>/.tmp-<call-started>-events.jsonl
#   - Prints to stdout a JSON status object: {exit_code, output_file, stderr_file, events_file, model_actual, model_evidence, native_thinking, halt_class|null}
#     model_evidence is always "configured": model_actual is the model Codex was
#     CONFIGURED to use for the turn (session log), not a server-reported serving model.
#   - Requires jq (missing jq → exit 8).
#
# Exit codes:
#   0  — success (output produced, schema-valid, model_actual verified)
#   1  — Class A halt (auth/permission)
#   2  — Class B halt (account quota exhausted)
#   3  — Class C halt (server-side capacity / transient overload)
#   4  — Class D halt (model not on account)
#   5  — Class E halt (silent fallback or extraction failure)
#   6  — Class F halt (suspected transient bug, retry exhausted)
#   7  — Class G halt (unclassified)
#   8  — Invalid arguments

set -e
set -o pipefail

# Default values
SCHEMA="$HOME/.claude/cross-ai-review-schema.json"

# Parse args
# Argument errors as valid JSON on stderr. Pure bash (no jq: a missing jq is itself
# reported this way): escape backslash, double quote, and tab/CR/LF.
json_err() {
  local m="$1"
  m="${m//\\/\\\\}"; m="${m//\"/\\\"}"; m="${m//$'\t'/\\t}"; m="${m//$'\r'/\\r}"; m="${m//$'\n'/\\n}"
  printf '{"error": "%s"}\n' "$m" >&2
}

while [ $# -gt 0 ]; do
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
    *) json_err "unknown arg: $1"; exit 8 ;;
  esac
done

# Validate required args
for required in LAYER PRIMITIVE PHASE OUTER ROLE MODEL THINKING_LEVEL PROMPT_FILE RUN_DIR CALL_STARTED; do
  if [ -z "${!required:-}" ]; then
    json_err "missing required arg: --$(echo $required | tr '[:upper:]' '[:lower:]' | tr '_' '-')"
    exit 8
  fi
done

if [ "$ROLE" = "iterating" ] && [ -z "${ITER:-}" ]; then
  json_err "--iter required for --role iterating"
  exit 8
fi

# Translate thinking level → Codex native model_reasoning_effort
case "$THINKING_LEVEL" in
  fast)     NATIVE_REASONING="low" ;;
  standard) NATIVE_REASONING="medium" ;;
  deep)     NATIVE_REASONING="high" ;;
  *) json_err "invalid --thinking-level: $THINKING_LEVEL (must be fast | standard | deep)"; exit 8 ;;
esac

# Resolve output paths
TMP_OUT="$RUN_DIR/.tmp-$CALL_STARTED-out.json"
TMP_ERR="$RUN_DIR/.tmp-$CALL_STARTED-err"
TMP_EVENTS="$RUN_DIR/.tmp-$CALL_STARTED-events.jsonl"

# Read prompt
if [ ! -f "$PROMPT_FILE" ]; then
  json_err "prompt file not found: $PROMPT_FILE"
  exit 8
fi
if [ -n "${STDIN_FILE:-}" ] && [ ! -f "$STDIN_FILE" ]; then
  json_err "stdin file not found: $STDIN_FILE"
  exit 8
fi
# What Codex reads on stdin: the prompt file as-is, or, with --stdin-file, the
# prompt followed by the artifact between markers (same format as agy-call.sh).
PROMPT_INPUT="$PROMPT_FILE"
if [ -n "${STDIN_FILE:-}" ]; then
  PROMPT_INPUT="$RUN_DIR/.tmp-$CALL_STARTED-in.txt"
  # Each step is checked on its own: inside a `{ } || ...` group errexit is off, so an
  # unreadable artifact would otherwise reach Codex as empty markers.
  : > "$PROMPT_INPUT" 2>/dev/null || { json_err "could not write $PROMPT_INPUT"; exit 8; }
  if ! cat "$PROMPT_FILE" >> "$PROMPT_INPUT" 2>/dev/null; then
    rm -f "$PROMPT_INPUT"; json_err "could not read prompt file: $PROMPT_FILE"; exit 8
  fi
  printf '\n\n----- BEGIN ARTIFACT CONTENT -----\n' >> "$PROMPT_INPUT" || { rm -f "$PROMPT_INPUT"; json_err "could not write $PROMPT_INPUT"; exit 8; }
  if ! cat "$STDIN_FILE" >> "$PROMPT_INPUT" 2>/dev/null; then
    rm -f "$PROMPT_INPUT"; json_err "could not read stdin file: $STDIN_FILE"; exit 8
  fi
  printf '\n----- END ARTIFACT CONTENT -----\n' >> "$PROMPT_INPUT" || { rm -f "$PROMPT_INPUT"; json_err "could not write $PROMPT_INPUT"; exit 8; }
elif [ ! -r "$PROMPT_FILE" ]; then
  json_err "could not read prompt file: $PROMPT_FILE"; exit 8
fi

# Invoke Codex
# Non-negotiable flags per methodology § Codex CLI:
#   -s read-only             — sandbox prevents file modification
#   -c approval_policy="never" — a command the sandbox blocks fails straight
#                              back to the model instead of raising an approval
#                              request that codex exec would auto-reject. The
#                              sandbox is unchanged (a write still fails; checked
#                              2026-12-11). Without it, newer Codex prints "This
#                              thread is configured to ask a human for approval"
#                              on every call. (`codex -a never exec` did not
#                              take effect; the exec-level -c does.)
#   --skip-git-repo-check    — required for non-git directories
#   - < "$PROMPT_FILE"       — the prompt is read from stdin (`-`), not passed as
#                              one argv string: a large prompt would exceed the OS
#                              argument limits (128 KiB per arg on Linux, 32,767
#                              chars per command line on Windows), and a prompt
#                              starting with `-` could be parsed as an option
#
# Schema mode (default): --output-schema enforces JSON shape; codex writes
# validated JSON to -o "$TMP_OUT". Used by /cross-ai-review.
#
# No-schema mode (--schema none): --output-schema flag is omitted; codex
# writes the model's raw text response (typically markdown) to -o "$TMP_OUT".
# Used by /clarify when the analyst is codex (the analyst returns a packet's
# entry-block markdown directly, not schema-enforced JSON).
#
# Event mode (--json): Codex prints its session as JSONL events on stdout
# (captured to $TMP_EVENTS) and keeps stderr free of the transcript. This is
# what lets classification tell Codex's own errors from transcript text: in the
# default human mode stderr carries the whole session, including the full
# output of every command the reviewer runs (the text of every file it reads),
# so quoted error text in a reviewed file could decide the halt class.
if ! command -v jq >/dev/null 2>&1; then
  echo '{"error": "jq is required by codex-call.sh (event parsing and Class E check)"}' >&2
  exit 8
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
rules_load codex
set +e
if [ "$SCHEMA" = "none" ]; then
  codex exec --json -s read-only -c approval_policy='"never"' --skip-git-repo-check \
    -m "$MODEL" -c model_reasoning_effort="$NATIVE_REASONING" \
    -o "$TMP_OUT" \
    - < "$PROMPT_INPUT" > "$TMP_EVENTS" 2> "$TMP_ERR"
else
  codex exec --json -s read-only -c approval_policy='"never"' --skip-git-repo-check \
    -m "$MODEL" -c model_reasoning_effort="$NATIVE_REASONING" \
    --output-schema "$SCHEMA" \
    -o "$TMP_OUT" \
    - < "$PROMPT_INPUT" > "$TMP_EVENTS" 2> "$TMP_ERR"
fi
CODEX_EXIT=$?
# The combined prompt is derived data (prompt file + --stdin-file): remove it.
if [ "$PROMPT_INPUT" != "$PROMPT_FILE" ]; then rm -f "$PROMPT_INPUT"; fi
set -e

# Halt-signal classification
HALT_CLASS=""
# Ordered rules (classify-rules.json): auth / account hard halts (A) and
# structured invalid requests (A, model-not-found excepted → D) come BEFORE
# quota/credit (B), because Class B triggers cross-provider fallback — a 403 that
# mentions payment must abort. Status numbers count only in HTTP/status/code context.

# Classify ONLY Codex's own errors (methodology § Codex CLI → Error source):
#   - top-level `error` events (.message) and `turn.failed` events
#     (.error.message) on the event stream. Command output lives inside
#     item.aggregated_output strings and is never read here, and the non-fatal
#     `item.completed` items of type "error" (e.g. "Model metadata … not found")
#     are skipped;
#   - stderr lines starting `ERROR` / `Error` / `error` (process-level failures
#     raised before or outside the event stream; stderr carries no transcript
#     in event mode), minus the benign `failed to record rollout items` line.
# Non-JSON stdout lines are ignored (fromjson?).
ERR_TEXT="$( { jq -R -r 'fromjson? | objects
      | if .type == "error" then (.message // empty | tostring)
        elif .type == "turn.failed" then (.error.message // empty | tostring)
        else empty end' "$TMP_EVENTS" 2>/dev/null
    grep -E '^(ERROR|Error|error)([: ]|$)' "$TMP_ERR" 2>/dev/null | grep -v -F 'failed to record rollout items'
  } || true)"
if [ $CODEX_EXIT -ne 0 ] || [ ! -s "$TMP_OUT" ]; then
  # The ordered text rules live in classify-rules.json (providers.codex).
  RULES_SRC_signal="$ERR_TEXT"
  HALT_CLASS="$(rules_classify || true)"
  if [ -z "$HALT_CLASS" ]; then
    if [ "$CODEX_EXIT" -ge 128 ] && [ -z "$ERR_TEXT" ]; then
      # Killed by a signal (exit 128+N, e.g. 143 = SIGTERM) with no Codex error
      # event or line: no API failure is evidenced, so this is a suspected
      # transient (F, one host retry), not an unclassified error.
      HALT_CLASS="F"
    else
      HALT_CLASS="G"
    fi
  fi
fi

# Actual-model extraction (Class E check)
# Event mode prints no `model:` header, and no event names the model. Codex
# records each turn's model in its session log, `rollout-*-<thread_id>.jsonl`
# under ${CODEX_HOME:-~/.codex}/sessions/, as `turn_context` records
# (.payload.model). The thread id comes from the run's single `thread.started`
# event. EVERY turn_context model must equal --model; an empty value is
# reported as `<empty>`. No thread id, more than one, no log, or no
# turn_context record leaves MODEL_ACTUAL empty → Class E below (fail closed).
MODEL_ACTUAL=""
THREAD_IDS="$(jq -R -r 'fromjson? | objects | select(.type == "thread.started") | (.thread_id // empty | tostring)' "$TMP_EVENTS" 2>/dev/null | sort -u || true)"
if [ -n "$THREAD_IDS" ] && [ "$(printf '%s\n' "$THREAD_IDS" | wc -l | tr -d ' ')" = "1" ] \
   && printf '%s' "$THREAD_IDS" | grep -E -q '^[A-Za-z0-9-]+$'; then
  SESS_DIR="${CODEX_HOME:-$HOME/.codex}/sessions"
  ROLLOUT="$(find "$SESS_DIR" -type f -name "rollout-*-${THREAD_IDS}.jsonl" 2>/dev/null | head -n 1 || true)"
  if [ -n "$ROLLOUT" ]; then
    MODEL_ACTUAL="$(jq -R -r 'fromjson? | objects | select(.type == "turn_context")
        | (.payload.model // "" | tostring) | if . == "" then "<empty>" else (gsub("\r"; "\\r") | gsub("\n"; "\\n")) end' "$ROLLOUT" 2>/dev/null \
      | sort -u | paste -s -d, - || true)"
  fi
fi

if [ -z "$MODEL_ACTUAL" ] && [ -z "$HALT_CLASS" ]; then
  # Extraction failed — halt as Class E unconditionally (no override flag in v1)
  HALT_CLASS="E"
  MODEL_ACTUAL="extraction-failed"
elif [ -n "$MODEL_ACTUAL" ] && [ "$MODEL_ACTUAL" != "$MODEL" ]; then
  # Silent fallback detected — halt as Class E
  HALT_CLASS="E"
fi

# Map halt class to exit code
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

# Output structured status. Built with jq so paths and model_actual (external
# data from the session log) are escaped; halt_class is null when empty.
NATIVE_THINKING="codex model_reasoning_effort=$NATIVE_REASONING"

jq -n -c --argjson exit_code "$EXIT_CODE" --arg output_file "$TMP_OUT" --arg stderr_file "$TMP_ERR" \
  --arg events_file "$TMP_EVENTS" --arg model_actual "$MODEL_ACTUAL" --arg native_thinking "$NATIVE_THINKING" \
  --arg halt_class "$HALT_CLASS" \
  '{exit_code: $exit_code, output_file: $output_file, stderr_file: $stderr_file, events_file: $events_file,
    model_actual: $model_actual, model_evidence: "configured", native_thinking: $native_thinking,
    halt_class: (if $halt_class == "" then null else $halt_class end)}'

exit $EXIT_CODE
