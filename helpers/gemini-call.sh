#!/usr/bin/env bash
# gemini-call.sh — wrapper for Gemini CLI invocation per the cross-ai-review cycle.
# Cross-platform note: PowerShell equivalent at gemini-call.ps1.
#
# Interface (same on .sh and .ps1):
#   --layer <int>          Layer index. Recorded in per-call .md header.
#   --primitive <P1..P6>   Primitive code. Recorded in per-call .md header.
#   --phase <name>         One of: semantic-iterate | semantic-cross-check | semantic-verify
#   --outer <int>          Outer cycle index.
#   --iter <int>           Inner iteration (only required when --role iterating).
#   --role <iterating|cross-check|verify>
#   --model <slug>         Requested model slug (e.g., gemini-3.1-pro-preview).
#   --thinking-level <fast|standard|deep>
#                          Abstract thinking level. Validated and recorded, but Gemini CLI
#                          (checked through 0.70) exposes no thinking-budget flag, so nothing
#                          is passed and native_thinking is always "unsupported"; the CLI's
#                          default thinking applies.
#   --prompt-file <path>   Path to file containing the reviewer prompt.
#   --stdin-file <path>    REQUIRED: file piped via stdin carrying all review inputs
#                          (artifact content). Gemini runs from an empty neutral
#                          directory and cannot read the repo, so a call without it
#                          would review nothing; the helper exits 8 instead.
#   --schema <path|none>   Schema mode (default): validate the response against the findings
#                          schema file (default ~/.claude/cross-ai-review-schema.json).
#                          `none`: treat the response as raw markdown (/clarify).
#   --run-dir <path>       Run directory.
#   --call-started <ts>    Timestamp prefix for output filenames.
#
# No override flag exists for actual-model extraction failure — the cycle halts
# as Class E unconditionally per methodology § Actual-model extraction failure.
#
# Output:
#   - Raw envelope to <run-dir>/.tmp-<call-started>-out.json
#   - Stripped reviewer JSON to <run-dir>/.tmp-<call-started>-reviewer.json
#   - Stderr to <run-dir>/.tmp-<call-started>-err
#   - Stdout: JSON status object (same shape as codex-call.sh).
#
# Exit codes match codex-call.sh: 0=ok, 1-7=halt classes A-G, 8=invalid args.

set -e
set -o pipefail

STDIN_FILE=""
SCHEMA=""  # default: validate envelope's .response as /cross-ai-review findings JSON. Set --schema none for /clarify-style markdown response.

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

if [ ! -f "$PROMPT_FILE" ]; then
  json_err "prompt file not found: $PROMPT_FILE"
  exit 8
fi

if [ -z "$STDIN_FILE" ]; then
  json_err "--stdin-file required: gemini runs from an empty neutral directory and cannot read the repo"
  exit 8
fi
if [ ! -f "$STDIN_FILE" ]; then
  json_err "stdin file not found: $STDIN_FILE"
  exit 8
fi

# Thinking level: validated only. Gemini CLI has no thinking-budget flag, so no
# native value is applied and the audit records "unsupported".
case "$THINKING_LEVEL" in
  fast|standard|deep) ;;
  *) json_err "invalid --thinking-level: $THINKING_LEVEL (must be fast | standard | deep)"; exit 8 ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  echo '{"error": "jq is required by gemini-call.sh"}' >&2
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
rules_load gemini strict_auth

# Schema mode needs the findings schema file for validation.
if [ "$SCHEMA" != "none" ]; then
  SCHEMA_FILE="${SCHEMA:-$HOME/.claude/cross-ai-review-schema.json}"
  if [ ! -f "$SCHEMA_FILE" ]; then
    json_err "schema file not found: $SCHEMA_FILE"
    exit 8
  fi
  # Exactly one JSON object: an empty file would make --slurpfile yield [] and the
  # validator would then check against null, i.e. accept anything.
  if ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$SCHEMA_FILE" >/dev/null 2>&1; then
    json_err "schema file is not a single JSON object: $SCHEMA_FILE"
    exit 8
  fi
fi

TMP_OUT="$RUN_DIR/.tmp-$CALL_STARTED-out.json"
TMP_REVIEWER="$RUN_DIR/.tmp-$CALL_STARTED-reviewer.json"
TMP_ERR="$RUN_DIR/.tmp-$CALL_STARTED-err"

PROMPT=$(cat "$PROMPT_FILE")

# Absolutize paths: gemini runs from a neutral directory (below), so relative
# --run-dir / --stdin-file values must be resolved against the caller's cwd first.
# A Windows drive-letter path (C:/… or C:\…, as `git rev-parse --show-toplevel`
# prints under Git Bash) is already absolute.
abspath() { case "$1" in /*|[A-Za-z]:[/\\]*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
TMP_OUT="$(abspath "$TMP_OUT")"
TMP_REVIEWER="$(abspath "$TMP_REVIEWER")"
TMP_ERR="$(abspath "$TMP_ERR")"
STDIN_FILE="$(abspath "$STDIN_FILE")"

# Neutral working directory. Gemini CLI >= 0.70 refuses headless runs in an
# untrusted folder AND overrides --approval-mode plan to "default" there.
# --skip-trust fixes both, but trusting a folder makes gemini load that folder's
# .gemini/ settings — which can declare MCP servers (commands run at startup).
# The repo under review is not ours to trust, and gemini needs no file access
# (the artifact arrives via --stdin-file), so trust an EMPTY temp dir instead.
NEUTRAL_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cair-gemini.XXXXXX")"
trap 'rm -rf "$NEUTRAL_DIR"' EXIT

# Invoke Gemini. Required flags per methodology § Gemini CLI:
#   --approval-mode plan   — read-only sandbox
#   --skip-trust           — trust ONLY the empty neutral dir (keeps plan mode in force)
#   --output-format json   — produces the envelope {response, stats, error}
set +e
( cd "$NEUTRAL_DIR" && gemini -p "$PROMPT" -m "$MODEL" --approval-mode plan --skip-trust --output-format json < "$STDIN_FILE" > "$TMP_OUT" 2> "$TMP_ERR" )
GEMINI_EXIT=$?
set -e

# Halt-signal classification
HALT_CLASS=""
# Prepaid-credit (402) evidence may be on stderr OR in the stdout envelope's
# .error — check both, whatever the exit code.
CREDIT_TEXT="$(cat "$TMP_ERR" 2>/dev/null || true)
$(jq -c '.error // empty' "$TMP_OUT" 2>/dev/null || true)"
# Authentication / permission errors (§ Class A) are checked FIRST, on the same
# stderr + envelope evidence, so an auth failure that also mentions payment
# can never become Class B and trigger provider fallback.
# Status numbers count only in HTTP/status/code context (never a bare number
# such as a reset duration "Resets in 403 seconds"). The ordered rules live in
# classify-rules.json (providers.gemini): hard auth/account signals first
# (pattern strict_auth, including IneligibleTier — Google no longer serves this
# Gemini CLI sign-in; the user must switch to agy or an API key); "billing issue"
# and bare "permission denied" only after the B/C/D checks find nothing.
AUTH_RE="$(rules_pattern strict_auth)"
# One ordered taxonomy check, applied to stderr + envelope .error on the
# non-zero path AND to the envelope .error on the exit-0 path, so an error
# reported only in the envelope is classified the same as one on stderr.
# Prints the class letter, or nothing when no taxonomy pattern matches.
classify_text() {
  RULES_SRC_signal="$1"
  rules_classify || true
}
if [ $GEMINI_EXIT -ne 0 ] || [ ! -s "$TMP_OUT" ]; then
  HALT_CLASS="$(classify_text "$CREDIT_TEXT")"
  if [ -n "$HALT_CLASS" ]; then
    :
  elif grep -E -q "Ripgrep is not available" "$TMP_ERR" && [ -s "$TMP_OUT" ]; then
    # F-pattern but call may have succeeded — fall through to envelope parse below
    :
  elif [ -s "$TMP_OUT" ] && ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$TMP_OUT" >/dev/null 2>&1; then
    # No taxonomy signal and stdout is not one JSON object: a malformed shape → F
    # (one retry), the same class the exit-0 path gives it below.
    HALT_CLASS="F"
  else
    HALT_CLASS="G"
  fi
fi

# Parse envelope and extract reviewer response if successful.
#
# Schema mode (default): the envelope's .response field is validated as JSON
# matching /cross-ai-review's findings shape (.summary, .verdict, .findings).
# Used by /cross-ai-review.
#
# No-schema mode (--schema none): the envelope's .response field is treated as
# raw markdown text. No JSON validation. Used by /clarify when the analyst is
# gemini (the analyst returns packet entry-block markdown directly, not JSON).
MODEL_ACTUAL=""
NATIVE_THINKING="unsupported"

# Findings-schema validator (JSON-Schema subset the schema file uses). Kept
# identical to the one in grok-call.sh and agy-call.sh.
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
# stdout must be exactly ONE JSON object (the envelope). Concatenated or
# non-object output is a malformed shape → F (one retry); jq would otherwise
# process each value and accept the stream. A reported model mismatch still
# overrides as E below.
if [ -z "$HALT_CLASS" ] && [ -s "$TMP_OUT" ] \
   && ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$TMP_OUT" >/dev/null 2>&1; then
  HALT_CLASS="F"
fi
if [ -z "$HALT_CLASS" ] && [ -s "$TMP_OUT" ]; then
  ENV_ERROR=$(jq -c '.error // empty' "$TMP_OUT" 2>/dev/null || echo "")
  if [ -n "$ENV_ERROR" ] && [ "$ENV_ERROR" != "null" ]; then
    # The envelope error goes through the same ordered taxonomy check, on the
    # same combined stderr + envelope evidence as the non-zero path (auth on
    # stderr must still win on exit 0); only an unmatched error is G.
    HALT_CLASS="$(classify_text "$CREDIT_TEXT")"
    [ -n "$HALT_CLASS" ] || HALT_CLASS="G"
  else
    RESPONSE=$(jq -r '.response // empty' "$TMP_OUT" 2>/dev/null || echo "")
    # Strip ONLY a wrapping code fence: an opening ``` / ```json first line and a
    # closing ``` last line. Inner fences and blank lines are kept, so a
    # --schema none markdown packet keeps its paragraphs and code blocks.
    RESPONSE_CLEAN=$(printf '%s\n' "$RESPONSE" | awk '
      { line[NR] = $0 }
      END {
        first = 1; last = NR
        if (NR >= 2 && line[1] ~ /^```(json)?[ \t\r]*$/ && line[NR] ~ /^```[ \t\r]*$/) { first = 2; last = NR - 1 }
        for (i = first; i <= last; i++) print line[i]
      }')
    if [ "$SCHEMA" = "none" ]; then
      # No-schema mode: write the response as raw text; caller (e.g. /clarify) parses it.
      printf '%s\n' "$RESPONSE_CLEAN" > "$TMP_REVIEWER"
    else
      # Schema mode: exactly one JSON value, valid against the findings schema
      # (Gemini has no server-side schema enforcement, so this is the only gate).
      printf '%s\n' "$RESPONSE_CLEAN" > "$TMP_REVIEWER"
      if ! jq -s -e --slurpfile s "$SCHEMA_FILE" "$FINDINGS_VALID" "$TMP_REVIEWER" > /dev/null 2>&1; then
        HALT_CLASS="G"
      fi
    fi
  fi
fi

# Actual model — read from the envelope on EVERY call, including error
# envelopes, so a reported mismatch is Class E and overrides any B/C/D/F/G
# classification (a recoverable-looking error must never mask a fallback).
# EVERY .stats.models key is compared (observed real envelopes list only the
# serving model); model_actual records all of them, comma-separated.
MODEL_MISMATCH=0
if [ -s "$TMP_OUT" ]; then
  # An empty-string key is shown as "<empty>" and never matches, so a shell
  # read loop cannot silently drop it. CR/LF inside a key are escaped to a
  # literal "\r"/"\n", so one key can never split into several lines that each
  # equal the requested model (the escaped form never matches it).
  MODEL_KEYS=$(jq -r 'if type == "object" then (.stats.models // {} | if type == "object" then (keys[] | if . == "" then "<empty>" else (gsub("\r"; "\\r") | gsub("\n"; "\\n")) end) else empty end) else empty end' "$TMP_OUT" 2>/dev/null || echo "")
  if [ -n "$MODEL_KEYS" ]; then
    MODEL_ACTUAL=$(paste -sd, - <<< "$MODEL_KEYS")
    while IFS= read -r k; do
      [ -n "$k" ] && [ "$k" != "$MODEL" ] && MODEL_MISMATCH=1
    done <<< "$MODEL_KEYS"
  fi
fi

# Auth evidence on stderr halts as A even when the CLI exited 0 with a usable
# response and no envelope .error. Strict signals only (contextual 401/403,
# authentication words) — bare "permission denied" is excluded here because a
# read-only tool refusal can print it on an otherwise successful call. It also
# overrides an F / G from malformed output (an auth failure must not be
# retried); B/C/D keep their class, and a model mismatch still overrides as E.
if { [ -z "$HALT_CLASS" ] || [ "$HALT_CLASS" = F ] || [ "$HALT_CLASS" = G ]; } && grep -E -q -i "$AUTH_RE" "$TMP_ERR" 2>/dev/null; then
  HALT_CLASS="A"
fi

# Class E check — extraction failure halts unconditionally on an otherwise
# successful call (no override in v1); a mismatch halts on any call.
if [ -z "$MODEL_ACTUAL" ] && [ -z "$HALT_CLASS" ]; then
  HALT_CLASS="E"
  MODEL_ACTUAL="extraction-failed"
elif [ "$MODEL_MISMATCH" -eq 1 ]; then
  HALT_CLASS="E"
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

# Status built with jq so paths and model_actual (envelope data) are escaped.
jq -n -c --argjson exit_code "$EXIT_CODE" --arg output_file "$TMP_OUT" --arg reviewer_file "$TMP_REVIEWER" \
  --arg stderr_file "$TMP_ERR" --arg model_actual "$MODEL_ACTUAL" --arg native_thinking "$NATIVE_THINKING" \
  --arg halt_class "$HALT_CLASS" \
  '{exit_code: $exit_code, output_file: $output_file, reviewer_file: $reviewer_file, stderr_file: $stderr_file,
    model_actual: $model_actual, native_thinking: $native_thinking,
    halt_class: (if $halt_class == "" then null else $halt_class end)}'

exit $EXIT_CODE
