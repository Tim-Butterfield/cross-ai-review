#!/usr/bin/env bash
# agy-call.sh — wrapper for the Antigravity `agy` CLI per the cross-ai-review cycle.
# Cross-platform note: PowerShell equivalent at agy-call.ps1 (keep in sync).
#
# STATUS: PER-INVOCATION READ-ONLY, GATED.
# This form enforces read-only with agy's session-only `--settings` flag
# (agy >= 1.5.20: "Settings for this session only, never saved"), passing the
# deny-list on EVERY agy call. It does NOT read or modify the user's global
# ~/.gemini/antigravity-cli/settings.json. Live 2026-12-11 (agy 1.5.29): agy's
# permission system refused write_file and command calls under this deny-list
# ("Permission denied for write_file(…). Matches user-configured deny rule.";
# the gate passed on Windows via agy-call.ps1). A user enables agy only
# after smoke-test/agy-readonly-gate/run.sh passes on their machine; see
# methodology § agy CLI → Verification gate.
#
# Interface: identical to codex-call.sh / gemini-call.sh / grok-call.sh.
#   --layer --primitive --phase --outer --iter --role --model --thinking-level
#   --prompt-file --stdin-file --schema --run-dir --call-started
#
# agy specifics:
#   --model <display-name>  e.g. "Gemini 4 Neon (High)" (from `agy models`).
#   --thinking-level        Validated, recorded as native `unsupported`. The
#                           reasoning tier is the model variant suffix
#                           ("(High)/(Low)"); agy rejects --effort for those models.
#   Read-only:              --settings '{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)"]}}'
#                           on every call (main review call AND self-report call).
#                           Never --dangerously-skip-permissions, never --mode
#                           accept-edits / auto.
#   Prompt transport:       stream-json, both modes: `--input-format stream-json
#                           --output-format stream-json`, with the prompt (and the
#                           inlined artifact) as ONE NDJSON user message on stdin,
#                           {"event":"user","message":{"content":"…"}}. Never on
#                           argv: Linux caps one argument at 128 KiB and Windows a
#                           whole command line at 32,767 characters, and agy's
#                           `-p` ignores piped stdin.
#   Output:                 NDJSON events on stdout: init (conversation_id,
#                           init.model = the REQUESTED name, an echo — never used
#                           as identity evidence), step_update…, then one
#                           `result` event. Its .result object (observed
#                           2026-12-11): conversation_id, status ("SUCCESS" |
#                           "ERROR"), response, error (on ERROR), duration_seconds,
#                           num_turns, usage, json_schema + structured_output
#                           (schema mode), finished_reason. No model field.
#   Schema mode:            adds --json-schema <schema file>. Findings are read
#                           from .result.structured_output / .response (or other
#                           usual fields) and validated post hoc.
#   Text mode (--schema none): the reviewer text is .result.response.
#   Model identity:         first source found, recorded as status.model_source:
#                           1. "envelope": a model field in the result object
#                              (agy has none today; kept for when it adds one).
#                           2. "transcript": agy's own record of the
#                              conversation, ~/.gemini/antigravity-cli/brain/
#                              <conversation_id>/.system_generated/logs/
#                              transcript.jsonl; each model step carries the
#                              serving model id with its tier (e.g.
#                              "claude-sonnet-5-5-medium"). The file is
#                              undocumented and may move in a later agy.
#                           3. "self-report": a short second call asking the
#                              model for its identifier, compared with the
#                              "(...)" variant suffix stripped from both sides.
#                              Used only on a successful call when 1 and 2 give
#                              nothing. Weakest — see methodology § agy CLI.
#                           The transcript also yields status.denied_tool_calls:
#                           steps agy itself refused under the deny-list.
#
# Output files in --run-dir: .tmp-<ts>-in.jsonl (the stdin message),
# .tmp-<ts>-out.txt (raw event stream), .tmp-<ts>-result.json (the final
# result object), .tmp-<ts>-reviewer.json (findings JSON or markdown text),
# .tmp-<ts>-err (stderr). Exit codes: same JSON status object and
# 0=ok / 1-7=Class A-G / 8=args contract as the sibling helpers.

set -e
set -o pipefail

STDIN_FILE=""
SCHEMA="$HOME/.claude/cross-ai-review-schema.json"
PRINT_TIMEOUT="1200s"

# Per-call read-only policy. All three entries are REQUIRED; the guard below
# refuses to run if any is missing (protects against a local edit weakening it).
# mcp(*) closes MCP servers configured in the user's agy setup, which can write
# files or run commands outside agy's built-in tools.
READONLY_SETTINGS='{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)"]}}'

arg_error() { jq -nc --arg e "$1" '{error: $e}' >&2; exit 8; }

while [ $# -gt 0 ]; do
  # Every option takes a value; a missing one is a host argument error (exit 8),
  # not a set -e failure of `shift 2` (which would exit 1 = Class A).
  [ $# -ge 2 ] || arg_error "missing value for $1"
  case "$1" in
    --layer)          LAYER="$2"; shift 2 ;;
    --primitive)      PRIMITIVE="$2"; shift 2 ;;
    --phase)          PHASE="$2"; shift 2 ;;
    --outer)          OUTER="$2"; shift 2 ;;
    --iter)           ITER="$2"; shift 2 ;;
    --role)           ROLE="$2"; shift 2 ;;
    --model)          MODEL="$2"; shift 2 ;;
    --thinking-level) THINKING_LEVEL="$2"; shift 2 ;;
    --prompt-file)    PROMPT_FILE="$2"; shift 2 ;;
    --stdin-file)     STDIN_FILE="$2"; shift 2 ;;
    --schema)         SCHEMA="$2"; shift 2 ;;
    --run-dir)        RUN_DIR="$2"; shift 2 ;;
    --call-started)   CALL_STARTED="$2"; shift 2 ;;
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

case "$THINKING_LEVEL" in
  fast|standard|deep) : ;;
  *) arg_error "invalid --thinking-level: $THINKING_LEVEL (must be fast | standard | deep)" ;;
esac
# agy binds the reasoning level into the model variant ("(High)", "(Low)", …).
# Verified 2026-11-30: `--effort` is REJECTED for variant models ("--effort is
# not supported for model …"), so it is not passed. The abstract level is
# validated and recorded with the native marker `unsupported`; pick the tier via
# the model display name in providers.agy.models.
NATIVE_THINKING="unsupported"

[ -f "$PROMPT_FILE" ] || arg_error "prompt file not found: $PROMPT_FILE"
if [ -n "$STDIN_FILE" ] && [ ! -f "$STDIN_FILE" ]; then
  arg_error "stdin file not found: $STDIN_FILE"
fi
if [ "$SCHEMA" != "none" ] && [ ! -f "$SCHEMA" ]; then
  arg_error "schema file not found: $SCHEMA (pass --schema none for raw markdown)"
fi
# Output paths are built from these two values: the run dir must already exist,
# and the timestamp must be a plain filename token (no separators, so it can
# never point outside the run dir).
[ -d "$RUN_DIR" ] && [ -w "$RUN_DIR" ] || arg_error "run dir not found or not writable: $RUN_DIR"
[[ "$CALL_STARTED" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || arg_error "invalid --call-started: $CALL_STARTED (letters, digits, '.', '_', '-' only)"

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
rules_load agy strict_auth timeout

TMP_IN="$RUN_DIR/.tmp-$CALL_STARTED-in.jsonl"
TMP_OUT="$RUN_DIR/.tmp-$CALL_STARTED-out.txt"
TMP_RESULT="$RUN_DIR/.tmp-$CALL_STARTED-result.json"
TMP_REVIEWER="$RUN_DIR/.tmp-$CALL_STARTED-reviewer.json"
TMP_ERR="$RUN_DIR/.tmp-$CALL_STARTED-err"

emit_status() {
  # $1=exit_code $2=halt_class(or empty) $3=model_actual
  # Built with jq so paths and self-reported model names are JSON-escaped.
  # native_exit: agy's own exit code for the main review call (null when the
  # helper refused before calling agy) — recorded by the verification gate.
  # model_source / conversation_id / transcript_file are null when unknown;
  # denied_tool_calls is null when agy's transcript was not read.
  jq -nc --argjson ec "$1" --arg hc "$2" --arg ma "$3" --arg out "$TMP_OUT" --arg res "$TMP_RESULT" \
    --arg rev "$TMP_REVIEWER" --arg err "$TMP_ERR" --arg nt "$NATIVE_THINKING" --argjson ne "${AGY_EXIT:-null}" \
    --arg ms "${MODEL_SOURCE:-}" --arg cid "${CONV_ID:-}" --arg tf "${TRANSCRIPT_FILE:-}" \
    --argjson dtc "${DENIED_TOOL_CALLS:-null}" \
    'def nn: if . == "" then null else . end;
     {exit_code: $ec, output_file: $out, result_file: $res, reviewer_file: $rev, stderr_file: $err,
      model_actual: $ma, model_source: ($ms | nn), native_thinking: $nt, halt_class: ($hc | nn),
      native_exit: $ne, conversation_id: ($cid | nn), transcript_file: ($tf | nn),
      denied_tool_calls: $dtc}'
}

# --- Read-only safety guards (Class A config errors, never transient). ---
# 1. The per-call policy must parse as JSON and its permissions.deny array
#    must hold all three entries (checked on the parsed value, not as
#    substrings, so moving an entry to "allow" fails), with no allow list.
for required_deny in 'write_file(*)' 'command(*)' 'mcp(*)'; do
  if ! jq -e --arg d "$required_deny" \
       '(.permissions.deny | type == "array" and index([$d]) != null) and ((.permissions.allow // []) | length == 0)' \
       <<< "$READONLY_SETTINGS" > /dev/null 2>&1; then
    echo "agy read-only NOT enforced: READONLY_SETTINGS in agy-call.sh does not deny $required_deny (or adds an allow list). Refusing to run." > "$TMP_ERR" 2>/dev/null || true
    emit_status 1 "A" "readonly-guard-failed"; exit 1
  fi
done
# 2. The installed agy must support the session-only --settings flag. Without
#    it there is no per-call read-only mechanism at all, so refuse rather than
#    run unconstrained. Fix: upgrade agy (`agy update`).
#    (Capture, then match without a pipe: `agy --help | grep -q` under pipefail
#    fails intermittently when grep exits early and agy takes SIGPIPE.)
AGY_HELP="$(agy --help 2>&1 || true)"
if [[ "$AGY_HELP" != *"--settings"* ]]; then
  echo "agy read-only NOT enforceable: installed agy has no --settings flag (need agy >= 1.5.20; run 'agy update'). Refusing to run." > "$TMP_ERR" 2>/dev/null || true
  emit_status 1 "A" "readonly-guard-failed"; exit 1
fi

# --- Build the stdin message: prompt + inlined artifact as ONE stream-json
#     user message. --rawfile reads the text from a file, so it never passes
#     through argv either. ---
TMP_PROMPT="$RUN_DIR/.tmp-$CALL_STARTED-prompt.txt"
{
  cat "$PROMPT_FILE"
  if [ -n "$STDIN_FILE" ] && [ -s "$STDIN_FILE" ]; then
    printf '\n\n----- BEGIN ARTIFACT CONTENT -----\n'
    cat "$STDIN_FILE"
    printf '\n----- END ARTIFACT CONTENT -----\n'
  fi
} > "$TMP_PROMPT"
jq -nc --rawfile c "$TMP_PROMPT" '{event: "user", message: {content: $c}}' > "$TMP_IN"
rm -f "$TMP_PROMPT"

AGY_ARGS=(--model "$MODEL"
  --settings "$READONLY_SETTINGS"
  --print-timeout "$PRINT_TIMEOUT"
  --disable-slash-commands
  --input-format stream-json --output-format stream-json)
if [ "$SCHEMA" != "none" ]; then
  AGY_ARGS+=(--json-schema "$SCHEMA")
fi

# --- Main review call (read-only via per-call --settings deny-list). ---
set +e
agy "${AGY_ARGS[@]}" < "$TMP_IN" > "$TMP_OUT" 2> "$TMP_ERR"
AGY_EXIT=$?
set -e

# --- Read the event stream. ---
# One summary object: how many valid result events, how many JSON-looking lines
# failed to parse (a truncated or corrupt event; a plain-text line is not one),
# the LAST result event's .result, the first init event's conversation_id, and
# any plain-text (non-JSON) stdout lines.
STREAM="$(jq -R -s -c '
  [split("\n")[] | select(test("\\S"))] as $lines
  | [ $lines[] | . as $l | (try fromjson catch (if ($l | test("^\\s*[{\\[]")) then {"__bad": true} else {"__text": $l} end)) ] as $p
  | [ $p[] | select(type == "object" and .event == "result") ] as $r
  | { results: ($r | length),
      bad: ([ $p[] | select(type == "object" and .__bad == true) ] | length),
      result: ($r | last | .result // null),
      all_results: [ $r[] | .result | select(type == "object") ],
      init_cid: ([ $p[] | select(type == "object" and .event == "init") | .conversation_id | strings ] | first // null),
      text: ([ $p[] | select(type == "object" and has("__text")) | .__text ] | join("\n")) }' "$TMP_OUT" 2>/dev/null \
  || echo '{"results":0,"bad":1,"result":null,"all_results":[],"init_cid":null,"text":""}')"
RESULT_COUNT="$(jq -r '.results' <<< "$STREAM")"
BAD_LINES="$(jq -r '.bad' <<< "$STREAM")"
if jq -e '.result | type == "object"' <<< "$STREAM" >/dev/null 2>&1; then
  jq -c '.result' <<< "$STREAM" > "$TMP_RESULT"
else
  : > "$TMP_RESULT"
fi
RESULT_STATUS="$(jq -r '.result.status // empty | tostring' <<< "$STREAM" 2>/dev/null || true)"
# The result's .error as text (a structured error kept whole as JSON, so a
# status like PERMISSION_DENIED or RESOURCE_EXHAUSTED is not lost).
ENV_ERROR="$(jq -r '.result.error // empty | if type == "string" then . else tojson end' <<< "$STREAM" 2>/dev/null || true)"
ENV_META="$(jq -c '.result // {} | if type == "object" then ({code, statusCode, error_code, errorCode} | with_entries(select(.value != null))) | select(length > 0) else empty end' <<< "$STREAM" 2>/dev/null || true)"
STDOUT_TEXT="$(jq -r '.text' <<< "$STREAM" 2>/dev/null || true)"

# --- Halt classification on failure (best-effort; default Class G). ---
# The class patterns run on the ERROR SIGNAL only — stderr, the result's .error
# and its structured code fields, and plain-text (non-JSON) stdout lines — never
# on a review body, which may quote the artifact (a methodology under review
# contains "quota", "authentication", "401", ...). In stream mode stderr holds
# only agy's own error lines (empty on a good call).
HALT_CLASS=""
# Lines that are agy's own deny-list tool refusals ("Permission denied for
# command(grep -n authentication …). Matches user-configured deny rule.") are
# read-only enforcement working, not errors. Only the refusal itself (from
# agy's optional "permission check failed for <tool> …:" lead-in through
# "Matches user-configured deny rule.") is cut out, before any pattern runs —
# from stderr, plain stdout lines AND the result's .error — so words inside a
# refused command can never classify the call (e.g. "authentication" → A),
# while anything else on the same line (a real "HTTP 401") is kept. A refusal
# is recognised only with both agy markers present.
# Each replacement is bounded to ONE refusal record: the end marker is first
# turned into a control character (\001) that the record body ([^\001]*) cannot
# cross, so text between two refusals on one line (a real "HTTP 401", a quota
# error) is never swallowed. (POSIX ERE has no lazy quantifier.)
DENY_M=$'\001'
drop_deny_events() {
  sed -E "s/Matches user-configured deny rule\.?/${DENY_M}/g; s/(permission check failed for [a-z_]+ [^${DENY_M}]*: )?Permission denied for (write_file|command|mcp)\([^${DENY_M}]*${DENY_M}/[deny-list refusal]/g; s/${DENY_M}/Matches user-configured deny rule./g"
}
STDERR_TEXT="$(drop_deny_events < "$TMP_ERR" 2>/dev/null || true)"
ENV_ERROR="$(drop_deny_events <<< "$ENV_ERROR")"
# Nothing but tool refusals (and whitespace): not a call error.
[ -z "$(printf '%s' "${ENV_ERROR//\[deny-list refusal\]/}" | tr -d '[:space:]')" ] && ENV_ERROR=""
SIGNAL_TEXT="$STDERR_TEXT
$ENV_META
$ENV_ERROR
$(drop_deny_events <<< "$STDOUT_TEXT")"
# Strict account-auth predicate (classify-rules.json, agy pattern strict_auth),
# shared by the success-path stderr guard and the self-report check. Unambiguous
# signals only — never bare "permission denied" / "forbidden", which deny-list
# tool refusals can print on a good call.
AGY_STRICT_AUTH="$(rules_pattern strict_auth)"
# Ordered list — the first matching row wins (classify-rules.json, providers.agy;
# methodology § agy CLI → Halt-signal classification): account auth / permission
# (a plain "permission denied" only as the result's own .error, and any other
# denial line only when it is not a deny-list tool event), model not found (D, even
# as a structured 400), other invalid requests (A), quota / credits (B), billing (A),
# capacity (C), content unrelated to the call (F).
if [ "$AGY_EXIT" -ne 0 ] || [ "$RESULT_COUNT" -eq 0 ] || [ "$RESULT_STATUS" != "SUCCESS" ] || [ -n "$ENV_ERROR" ]; then
  RULES_SRC_signal="$SIGNAL_TEXT"
  RULES_SRC_env_error="$ENV_ERROR"
  HALT_CLASS="$(rules_classify || true)"
  if [ -z "$HALT_CLASS" ]; then
    if ! grep -E -q -i -e "$(rules_pattern timeout)" <<< "$SIGNAL_TEXT" \
       && { [ "$RESULT_COUNT" -eq 0 ] || [ "$BAD_LINES" -gt 0 ]; }; then
      # A malformed stream — no result event at all, or a JSON-looking line that
      # does not parse (truncated/corrupt) — with no recognized error → suspected
      # transient bug, one retry (§ Class F). A timeout is a recognized condition,
      # not a malformed shape, so it lands in G rather than being retried. A
      # well-formed result event carrying an unrecognized error also lands in G.
      HALT_CLASS="F"
    else
      # Timeout and anything else → triage.
      HALT_CLASS="G"
    fi
  fi
fi
# One turn yields exactly ONE result event. Several (even on exit 0), or a
# corrupt JSON-looking line, is a malformed shape → F (§ Class F).
if [ -z "$HALT_CLASS" ] && { [ "$RESULT_COUNT" -ne 1 ] || [ "$BAD_LINES" -gt 0 ]; }; then
  HALT_CLASS="F"
fi

# --- Extract reviewer content from the result object. ---
# Schema mode: accept the findings object from .structured_output or any of the
# usual result fields, as an object or a (possibly fenced) JSON string.
ENVELOPE_FINDINGS='
  def asobj: if type == "object" then .
             elif type == "string" then (gsub("^\\s*```(json)?\\s*|\\s*```\\s*$"; "") | try fromjson catch null)
             else null end;
  def isfindings: type == "object" and has("summary") and has("verdict") and has("findings");
  # Only when the findings object IS the result root does it also carry
  # result metadata (model, usage, ...), so only then are just the reviewer
  # fields kept. A nested reviewer object (in .response etc.) is passed through
  # UNCHANGED, so an unexpected property still fails additionalProperties:false.
  if isfindings then {summary, verdict, findings}
  else
    [ .structured_output, .structuredOutput, .result, .response, .text, .output ]
    | map(select(. != null) | asobj | select(isfindings))
    | first // empty
  end'
# Validates the extracted object against the findings schema file itself (so
# rules cannot drift). Supports the JSON-Schema keywords that schema uses:
# type (incl. nullable type lists), enum, required, properties,
# additionalProperties:false, items. Kept identical in grok-call.sh.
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
if [ -z "$HALT_CLASS" ]; then
  if [ "$SCHEMA" = "none" ]; then
    # /clarify-style raw markdown: the result's .response text, which must not
    # be empty or whitespace-only.
    if ! jq -j '.response | strings' "$TMP_RESULT" > "$TMP_REVIEWER" 2>/dev/null \
       || ! grep -q '[^[:space:]]' "$TMP_REVIEWER" 2>/dev/null; then
      HALT_CLASS="G"
    fi
  else
    if ! jq "$ENVELOPE_FINDINGS" "$TMP_RESULT" > "$TMP_REVIEWER" 2>/dev/null || [ ! -s "$TMP_REVIEWER" ]; then
      HALT_CLASS="G"
    elif ! jq -s -e --slurpfile s "$SCHEMA" "$FINDINGS_VALID" "$TMP_REVIEWER" >/dev/null 2>&1; then
      # Post-hoc schema validation (types, enums, required finding fields):
      # agy's --json-schema enforcement is unverified, so do not trust key
      # presence alone.
      HALT_CLASS="G"
    fi
  fi
fi

# Strict auth evidence on stderr halts as A on EVERY result — even native exit
# 0 with a usable response — and overrides an empty / F / G classification
# (not B/C/D; a later model mismatch still overrides as E). Bare "permission
# denied" is excluded: deny-list tool refusals print it on good calls.
if { [ -z "$HALT_CLASS" ] || [ "$HALT_CLASS" = F ] || [ "$HALT_CLASS" = G ]; } \
   && grep -E -q -i "$AGY_STRICT_AUTH" <<< "$(drop_deny_events < "$TMP_ERR" 2>/dev/null)"; then
  HALT_CLASS="A"
fi

# --- Actual-model extraction (Class E). ---
# Normalized comparison: lowercase, alphanumerics only, so a display name
# "Gemini 4 Neon (High)" and an id "gemini-4-neon-high" compare equal.
norm() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9'; }
strip_variant_suffix() { printf '%s' "$1" | sed -E 's/[[:space:]]*\([^)]*\)[[:space:]]*$//'; }
MODEL_ACTUAL=""
MODEL_SOURCE=""
ENVELOPE_IDS=""
# 1. Model id(s) from the result object — read on FAILED calls too. EVERY
#    identity present is collected and compared: each non-empty scalar
#    (.model / .model_id / .modelId) AND every .modelUsage key, so one field
#    naming the requested model cannot hide another naming a fallback. Empty
#    scalars are ignored; an empty .modelUsage key is kept as "<empty>" (→ E).
#    Identities come from EVERY result event, not only the last one (an earlier
#    event disclosing a substitute model must still halt E). An id containing
#    CR/LF is shown escaped and prefixed "<newline-in-id>", so it can neither
#    split into several lines that each look like the requested model nor
#    normalize into a match (the prefix survives normalization) → always E.
ENVELOPE_IDS="$(jq -r '
  .all_results[] |
    ([.model, .model_id, .modelId][] | select(type == "string" and length > 0)),
    ((.modelUsage // {}) | if type == "object" then (keys[] | if . == "" then "<empty>" else . end) else empty end)
  | if test("[\r\n]") then "<newline-in-id>" + (gsub("\r"; "\\r") | gsub("\n"; "\\n")) else . end' <<< "$STREAM" 2>/dev/null | LC_ALL=C sort -u || true)"

# 2. agy's own per-conversation record. The conversation id comes from the
#    result object, else the init event. Read on FAILED calls too, like the
#    result object. The id must be a UUID before it is used in a path. Lines
#    are parsed one by one (fromjson?) so one malformed line cannot hide the
#    rest. Each MODEL planner step's .model is a serving-model id with its tier
#    ("claude-sonnet-5-5-medium"); an empty or non-string one is kept as
#    "<empty>" (→ E). denied_tool_calls counts steps agy itself refused under
#    the deny-list.
CONV_ID="$(jq -r '(.result.conversation_id | strings | select(length > 0)) // (.init_cid | strings) // empty' <<< "$STREAM" 2>/dev/null || true)"
TRANSCRIPT_FILE=""
TRANSCRIPT_IDS=""
DENIED_TOOL_CALLS=""
valid_conv_id() { local LC_ALL=C; [[ "$1" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; }
if valid_conv_id "$CONV_ID"; then
  T="$HOME/.gemini/antigravity-cli/brain/$CONV_ID/.system_generated/logs/transcript.jsonl"
  if [ -f "$T" ] && [ -r "$T" ]; then
    TRANSCRIPT_FILE="$T"
    TRANSCRIPT_IDS="$(jq -R -r 'fromjson? | select(type == "object" and .source == "MODEL" and .type == "PLANNER_RESPONSE" and has("model"))
      | .model | if type == "string" and length > 0 then (if test("[\r\n]") then "<newline-in-id>" + (gsub("\r"; "\\r") | gsub("\n"; "\\n")) else . end) else "<empty>" end' "$T" 2>/dev/null | LC_ALL=C sort -u || true)"
    DENIED_TOOL_CALLS="$(jq -R -s '[split("\n")[] | fromjson? | select(type == "object" and .status == "ERROR"
      and ((.error // "") | type == "string" and test("Permission denied for [a-z_]+\\(") and test("deny rule")))] | length' "$T" 2>/dev/null || true)"
    case "$DENIED_TOOL_CALLS" in ''|*[!0-9]*) DENIED_TOOL_CALLS="" ;; esac
  fi
else
  CONV_ID=""
fi

# Per id: a base-name-only value is compared to the requested base (tier
# unverified); a value carrying a tier is compared in full, which also catches a
# High→Low variant downgrade. A failing id is Class E and OVERRIDES any earlier
# B/C/D/F/G classification — a recoverable-looking error that reveals a
# different serving model must never lead to fallback. "<empty>" never matches.
check_ids() {
  local id req_base
  req_base="$(norm "$(strip_variant_suffix "$MODEL")")"
  while IFS= read -r id; do
    [ -z "$id" ] && continue
    if [ "$id" = "<empty>" ]; then
      HALT_CLASS="E"
    elif [ "$(norm "$id")" = "$req_base" ]; then
      continue
    elif [ "$(norm "$id")" != "$(norm "$MODEL")" ]; then
      HALT_CLASS="E"
    fi
  done <<< "$1"
}

if [ -n "$ENVELOPE_IDS" ]; then
  # Envelope first for reporting, but EVERY available identity is checked: a
  # transcript naming a different serving model must not be hidden by a
  # matching envelope. model_actual lists all of them.
  MODEL_SOURCE="envelope"
  ALL_IDS="$(printf '%s\n%s\n' "$ENVELOPE_IDS" "$TRANSCRIPT_IDS" | grep -v '^$' | LC_ALL=C sort -u || true)"
  MODEL_ACTUAL="$(paste -sd, - <<< "$ALL_IDS")"
  check_ids "$ALL_IDS"
elif [ -n "$TRANSCRIPT_IDS" ]; then
  MODEL_SOURCE="transcript"
  MODEL_ACTUAL="$(paste -sd, - <<< "$TRANSCRIPT_IDS")"
  check_ids "$TRANSCRIPT_IDS"
elif [ -z "$HALT_CLASS" ]; then
  # 3. No result-object or transcript identity on an otherwise successful
  #    call: a short self-report call — with the SAME per-call read-only
  #    settings; this second call must never run unconstrained. (A failed call
  #    with no identity keeps its own class; no self-report is needed.) The
  #    prompt is a short fixed string, so `-p` on argv is safe here.
  #    Its stderr is appended to the call's stderr file (after a marker line)
  #    so the evidence is kept for audit; a FAILED self-report never counts
  #    as verification.
  SR_ERR="$RUN_DIR/.tmp-$CALL_STARTED-selfreport-err"
  set +e
  MR="$(agy -p 'Reply with ONLY your exact model identifier and nothing else.' \
        --model "$MODEL" --settings "$READONLY_SETTINGS" --print-timeout 120s \
        --disable-slash-commands < /dev/null 2> "$SR_ERR")"
  SR_EXIT=$?
  set -e
  { printf '\n--- self-report call (exit %s) stderr ---\n' "$SR_EXIT"; cat "$SR_ERR" 2>/dev/null; } >> "$TMP_ERR"
  rm -f "$SR_ERR"
  MODEL_ACTUAL="$(printf '%s\n' "$MR" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | grep -v '^$' | head -1 || true)"
  if grep -E -q -i "$AGY_STRICT_AUTH" <<< "$(drop_deny_events < "$TMP_ERR" 2>/dev/null)"; then
    # Auth failure on the self-report (or anywhere in the call's stderr) → A.
    HALT_CLASS="A"
    [ -n "$MODEL_ACTUAL" ] || MODEL_ACTUAL="extraction-failed"
  elif [ "$SR_EXIT" -ne 0 ] || [ -z "$MODEL_ACTUAL" ]; then
    # A self-report that failed or said nothing cannot verify the model → E.
    HALT_CLASS="E"
    MODEL_ACTUAL="extraction-failed"
  else
    MODEL_SOURCE="self-report"
    # Self-report gives only the base identity; compare bases. A real fallback
    # (e.g. Pro→Flash) still changes the base name and halts.
    [ "$(norm "$(strip_variant_suffix "$MODEL_ACTUAL")")" != "$(norm "$(strip_variant_suffix "$MODEL")")" ] && HALT_CLASS="E"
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

emit_status "$EXIT_CODE" "$HALT_CLASS" "$MODEL_ACTUAL"
exit $EXIT_CODE
