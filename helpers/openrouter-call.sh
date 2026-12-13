#!/usr/bin/env bash
# openrouter-call.sh — reviewer over the OpenRouter chat-completions API, per the
# cross-ai-review cycle. Bash only for now (no .ps1 yet). Needs curl and jq.
#
# Interface: same as grok-call.sh, plus --max-cost.
#   --layer <int> --primitive <P1..P6> --outer <int> [--iter <int>]
#   --phase <semantic-iterate|semantic-cross-check|semantic-verify>
#   --role <iterating|cross-check|verify>
#   --model <vendor/model>  An OpenRouter model id, e.g. x-ai/grok-4.7. Refused
#                           before any call (exit 8): a router (openrouter/...),
#                           a ":variant" suffix (:free, :nitro, :batch, ...),
#                           or anything not shaped vendor/model.
#   --thinking-level <fast|standard|deep>
#                           Sent as {"reasoning":{"effort":…}}: fast→low,
#                           standard→medium, deep→high.
#   --prompt-file <path>    Reviewer prompt (host writes this beforehand).
#   --stdin-file <path>     Optional: artifact content, INLINED into the prompt.
#                           The model cannot read files, so everything it must
#                           review has to be in the prompt or this file.
#   --schema <path|none>    Default ~/.claude/cross-ai-review-schema.json. The
#                           schema is appended to the prompt and the reply is
#                           validated here (no response_format: not every
#                           upstream supports it). Pass `none` for raw markdown.
#   --run-dir <path> --call-started <ts>
#   --timeout <seconds>     Optional, default 1800. curl's --max-time; past it
#                           the call halts as Class G with timed_out: true. The
#                           host's own command timeout must exceed this (run the
#                           helper in the background). 600 s was too short for
#                           x-ai/grok-4.7 at medium effort on ~20k input tokens
#                           (2026-12-11). The request is streamed, so stopping
#                           it also stops the work and its billing where the
#                           upstream supports cancellation (OpenRouter lists
#                           xAI); the cost of a stopped call is then looked up
#                           (see Cost below).
#   --max-cost <usd>        Optional, default 1.00. Before calling, the helper
#                           looks up the model's prices (public /models list) and
#                           refuses the call (exit 8) when the estimated worst
#                           case exceeds it: prompt bytes / 3 tokens at the
#                           highest prompt price (base or any conditional
#                           override, e.g. a long-context tier), plus N output
#                           tokens at the highest completion or reasoning price,
#                           plus any fixed per-request fee, where N = 64000 or
#                           the model's own completion limit if lower. The
#                           request then sends max_tokens = N and
#                           provider.max_price at those prices, so no pricier
#                           upstream is chosen. Reasoning tokens were observed
#                           not to be capped by max_tokens, so this is an
#                           estimate, not a guarantee; the reported cost is in
#                           the status (cost_usd) and a call that went over is
#                           noted on stderr.
#   --min-balance <usd>     Optional, default 5.00 (the host passes the config's
#                           providers.openrouter.min_balance_usd). Just before
#                           the paid call the helper reads the remaining credit
#                           (GET /credits, lowered to the key's limit_remaining
#                           if the key has a limit; both free). If the balance
#                           minus this call's worst-case estimate would fall
#                           below the floor, the call is not made and the helper
#                           exits as Class B (2), so the role moves on to the
#                           next provider. The credit is shared with other
#                           sessions, so it is read at every call.
#
# Balance-only mode:  openrouter-call.sh --balance [--min-balance <usd>]
#   Spends nothing. Prints {"exit_code","balance_usd","min_balance_usd",
#   "available","halt_class","note"} and exits 0 (at or above the floor),
#   2 (below it, Class B), 1/6/... (the balance could not be read), or 8 (bad
#   args, no OPENROUTER_API_KEY). The host runs it at startup to decide whether
#   openrouter is available as a fallback.
#
# Generation-cost mode:  openrouter-call.sh --generation <gen-id>
#   Spends nothing. Looks up what one earlier call cost (GET /generation) and
#   prints {"exit_code","generation_id","cost_usd","note"}: exit 0 with the
#   cost, 6 (Class F) when OpenRouter has no record of it yet (try again a
#   little later), 1 on an auth failure, 8 on a malformed id or no key. Used
#   by the host to settle the cost of a call whose status had cost_usd null.
#
# Cost: cost_usd is the cost the final stream chunk reports (cost_source
# "reported"). When the call got a generation id (X-Generation-Id header, or
# the chunks' id) and no cost was reported (the call was stopped by the
# timeout, cut off, or ended in an error), the helper asks GET /generation for
# it, up to three times over about 17 s (cost_source "generation-lookup"). If
# that still has no record, cost_usd is null and generation_id is set, for a
# later --generation lookup. A call that never got an HTTP 200 is not looked
# up. request_sent says whether the paid request was sent at all: when it is
# true and cost_usd is null, the host counts the call at its full --max-cost
# (a missing id does not prove nothing was billed).
#
# Read-only: an API model has no tools here (none are sent), so it cannot read,
# write or run anything; it sees only the prompt.
#
# Key: OPENROUTER_API_KEY from the environment. It is passed to curl on stdin
# (--config -), never on a command line, and never written to any file. Both
# curl calls start with -q so a user ~/.curlrc (e.g. --verbose or --trace,
# which would log the Authorization header into the stderr file) is not read.
#
# Privacy: the request asks OpenRouter to route only to providers that do not
# collect prompts ({"provider":{"data_collection":"deny"}}, as modelcall's
# OpenRouter preset does) and to use only the requested model
# (allow_fallbacks: false). No attribution headers are sent.
#
# Model identity (Class E): the response's `model` field is OpenRouter's report
# of the model that answered (a router request comes back naming the model it
# routed to, so it is not an echo). It must equal --model, compared trimmed,
# lower-cased, with "-" between two digits read as "." (OpenRouter reports
# anthropic/claude-haiku-5-5 as anthropic/claude-haiku-5.5; modelcall's
# openRouterSpelling). model_evidence is "server-reported". `provider` names the
# upstream that served the call and is recorded.
#
# Output (paths relative to --run-dir):
#   .tmp-<ts>-prompt-openrouter.txt  Final prompt (prompt + artifact + schema block)
#   .tmp-<ts>-request.json           Request body (no key)
#   .tmp-<ts>-stream.txt             Raw response as received: the SSE stream,
#                                    or a plain JSON error body
#   .tmp-<ts>-out.json               The response as one JSON object, assembled
#                                    from the stream: id, model, provider,
#                                    choices[0].{finish_reason, message.content,
#                                    error}, usage, error, and stream:{chunks,
#                                    unparsable, done}. A plain JSON body is
#                                    copied unchanged. On a timeout it holds
#                                    whatever had arrived.
#   .tmp-<ts>-reviewer.json          Schema mode: the validated findings object;
#                                    no-schema mode: the answer text
#   .tmp-<ts>-err                    Helper notes, curl errors, served line
#   stdout: JSON status object (grok-call.sh's shape plus provider, cost_usd,
#           cost_source, generation_id, request_sent, balance_usd and
#           stream_file). With a stream, model_actual lists every model
#           name the chunks reported when any of them differs (Class E).
#
# Exit codes: 0=ok, 1-7=halt classes A-G, 8=invalid args or refused before the
# call (bad model id, cost estimate over --max-cost, no OPENROUTER_API_KEY).

set -e
set -o pipefail

STDIN_FILE=""
SCHEMA="$HOME/.claude/cross-ai-review-schema.json"
TIMEOUT_S=1800
MAX_COST="1.00"
OUT_CEILING=64000
API="https://openrouter.ai/api/v1"

MIN_BALANCE="5.00"
BALANCE_ONLY=0

arg_error() { jq -nc --arg e "$1" '{error: $e}' >&2; exit 8; }

# Classification helpers, shared by the balance check, the pre-call lookup and
# the call itself.
CURL_EXIT=0; HTTP=0; TIMED_OUT=0; HALT_CLASS=""; STATUS_CODE=0; ERR_TEXT=""
classify_failure() { # uses STATUS_CODE and ERR_TEXT; sets HALT_CLASS
  # The status and text rules live in classify-rules.json (providers.openrouter);
  # no matching row → G.
  RULES_SRC_signal="$ERR_TEXT"; RULES_STATUS="$STATUS_CODE"
  HALT_CLASS="$(rules_classify || true)"
  [ -n "$HALT_CLASS" ] || HALT_CLASS="G"
}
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
rules_load openrouter

curl_failure() { # $1 = curl exit; sets HALT_CLASS / TIMED_OUT
  case "$1" in
    28) TIMED_OUT=1; HALT_CLASS="G" ;;
    5|6|7|35|52|55|56) HALT_CLASS="F" ;;
    *) HALT_CLASS="G" ;;
  esac
}

# Remaining credit, in USD: the account's total_credits - total_usage
# (GET /credits), lowered to the key's own limit_remaining when the key has a
# spending limit (GET /key). Both are free, read-only calls. Sets BALANCE, or
# HALT_CLASS (and BAL_NOTE) when it cannot be read: a curl failure or an
# unreadable body is F, an HTTP error is classified like any other (401 = A).
BALANCE=""; BAL_NOTE=""
bal_get() { # $1 = endpoint; prints the body; returns curl's exit; sets BAL_HTTP
  local resp rc
  set +e
  resp=$(printf 'header = "Authorization: Bearer %s"\n' "$OPENROUTER_API_KEY" \
    | curl -q -sS --config - --connect-timeout 30 --max-time 60 -w '\n%{http_code}' "$API/$1" 2>/dev/null)
  rc=$?
  set -e
  CURL_EXIT=$rc
  BAL_HTTP="${resp##*$'\n'}"
  BAL_BODY="${resp%$'\n'*}"
  return $rc
}
bal_http_fail() { # $1 = what; classifies a non-200 balance response like any other
  STATUS_CODE="$BAL_HTTP"; ERR_TEXT="${BAL_BODY:0:500}"   # no pipe: a large body must not SIGPIPE under pipefail
  classify_failure
  [ "$HALT_CLASS" = "D" ] && HALT_CLASS="F"   # no model is involved in a balance read
  BAL_NOTE="$1 returned HTTP $BAL_HTTP"
}
# Every check below fails closed: anything but one well-formed object with the
# expected numbers is Class F, never "no limit" or "enough".
get_balance() {
  local credits keylim
  if ! bal_get credits; then
    HALT_CLASS="F"; BAL_NOTE="could not reach OpenRouter to read the credit balance"; return
  fi
  if [ "$BAL_HTTP" != "200" ]; then bal_http_fail "credit balance request (GET /credits)"; return; fi
  credits=$(printf '%s' "$BAL_BODY" | jq -s -r 'if length == 1 and (.[0] | type) == "object" then
               (.[0] | (.data // .)) as $d
               | if ($d | type) == "object" and ($d.total_credits | type) == "number" and ($d.total_usage | type) == "number"
                 then "ok \($d.total_credits - $d.total_usage)" else "bad" end
             else "bad" end' 2>/dev/null || echo "bad")
  case "$credits" in
    "ok "*) BALANCE="${credits#ok }" ;;
    *) HALT_CLASS="F"; BAL_NOTE="credit balance response was not one object with numeric total_credits/total_usage"; return ;;
  esac
  if ! bal_get key; then
    HALT_CLASS="F"; BALANCE=""; BAL_NOTE="could not reach OpenRouter to read the key's spending limit"; return
  fi
  if [ "$BAL_HTTP" != "200" ]; then BALANCE=""; bal_http_fail "key limit request (GET /key)"; return; fi
  # limit_remaining: a number = the key's own remaining limit; null = the key
  # has no limit (explicitly). Missing, or any other type, is unreadable.
  keylim=$(printf '%s' "$BAL_BODY" | jq -s -r 'if length == 1 and (.[0] | type) == "object" then
               (.[0] | (.data // .)) as $d
               | if ($d | type) == "object" and ($d | has("limit_remaining")) then
                   ($d.limit_remaining | if type == "number" then "lim \(.)" elif . == null then "none" else "bad" end)
                 else "bad" end
             else "bad" end' 2>/dev/null || echo "bad")
  case "$keylim" in
    none) ;;
    "lim "*) BALANCE=$(jq -n --argjson a "$BALANCE" --argjson b "${keylim#lim }" '[$a, $b] | min') ;;
    *) HALT_CLASS="F"; BALANCE=""; BAL_NOTE="key limit response was not one object with limit_remaining (number or null)"; return ;;
  esac
}
# below "$a" "$b" "$floor": prints yes when a - b < floor, no when not; any
# error (an unparsable number) prints nothing, which callers treat as a failure.
below() { jq -n -r --argjson a "$1" --argjson b "$2" --arg m "$3" 'if ($a - $b) < ($m | tonumber) then "yes" else "no" end' 2>/dev/null || true; }

# Cost of one generation, in USD (GET /generation?id=; free). Sets GEN_COST, or
# GEN_CLASS and GEN_NOTE. The id is checked against OpenRouter's documented
# pattern before it goes into the URL.
# Whole-string match (bash [[ =~ ]] anchors the entire value, unlike grep's
# per-line anchors, so an embedded newline cannot smuggle a second line in).
valid_gen_id() { local LC_ALL=C; [[ "$1" =~ ^gen-[0-9A-Za-z-]+$ ]]; }
GEN_COST=""; GEN_CLASS=""; GEN_NOTE=""
gen_cost() { # $1 = generation id
  local c
  GEN_COST=""; GEN_CLASS=""; GEN_NOTE=""
  if ! bal_get "generation?id=$1"; then
    GEN_CLASS="F"; GEN_NOTE="could not reach OpenRouter to look up the generation"; return
  fi
  if [ "$BAL_HTTP" != "200" ]; then
    STATUS_CODE="$BAL_HTTP"; ERR_TEXT="${BAL_BODY:0:500}"
    local saved="$HALT_CLASS"; classify_failure; GEN_CLASS="$HALT_CLASS"; HALT_CLASS="$saved"
    # 404 = no record yet (or never): retryable, not "model not found".
    [ "$GEN_CLASS" = "D" ] && GEN_CLASS="F"
    GEN_NOTE="generation lookup returned HTTP $BAL_HTTP"; return
  fi
  c=$(printf '%s' "$BAL_BODY" | jq -s -r 'if length == 1 and (.[0] | type) == "object" and (.[0].data | type) == "object"
               and (.[0].data.total_cost | type) == "number" then "ok \(.[0].data.total_cost)" else "bad" end' 2>/dev/null || echo "bad")
  case "$c" in
    "ok "*) GEN_COST="${c#ok }" ;;
    *) GEN_CLASS="F"; GEN_NOTE="generation lookup response had no numeric data.total_cost" ;;
  esac
}

# --generation: look up the cost of an earlier call, then exit. Spends nothing.
if [ "${1:-}" = "--generation" ]; then
  [ $# -eq 2 ] || arg_error "usage: --generation <gen-id>"
  valid_gen_id "$2" || arg_error "invalid generation id: $2 (must match gen-[0-9A-Za-z-]+)"
  [ -n "${OPENROUTER_API_KEY:-}" ] || arg_error "OPENROUTER_API_KEY is not set"
  gen_cost "$2"
  case "$GEN_CLASS" in A) EC=1 ;; B) EC=2 ;; C) EC=3 ;; F) EC=6 ;; G) EC=7 ;; *) EC=0 ;; esac
  jq -nc --argjson ec "$EC" --arg id "$2" --arg c "$GEN_COST" --arg n "$GEN_NOTE" \
    '{exit_code: $ec, generation_id: $id, cost_usd: (if $c == "" then null else ($c | tonumber) end),
      note: (if $n == "" then null else $n end)}'
  exit "$EC"
fi

# --balance: report the remaining credit and whether it is at or above
# --min-balance, then exit. No completion is requested and nothing is spent.
# Used by the host at startup to decide if openrouter is available as a
# fallback. Exit 0 = at or above the floor, 2 = below it (Class B), else the
# class of the failure to read it.
if [ "${1:-}" = "--balance" ]; then
  shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || arg_error "missing value for $1"
    case "$1" in
      --min-balance) MIN_BALANCE="$2"; shift 2 ;;
      *) arg_error "unknown arg with --balance: $1 (only --min-balance is accepted)" ;;
    esac
  done
  jq -n -e --arg c "$MIN_BALANCE" '$c | test("^[0-9]+(\\.[0-9]+)?$")' >/dev/null 2>&1 \
    || arg_error "invalid --min-balance: $MIN_BALANCE (must be a non-negative number of US dollars)"
  [ -n "${OPENROUTER_API_KEY:-}" ] || arg_error "OPENROUTER_API_KEY is not set"
  get_balance
  if [ -z "$HALT_CLASS" ]; then
    case "$(below "$BALANCE" 0 "$MIN_BALANCE")" in
      no) ;;
      yes) HALT_CLASS="B"; BAL_NOTE="credit balance is below --min-balance" ;;
      *) HALT_CLASS="F"; BAL_NOTE="could not compare the balance with --min-balance" ;;
    esac
  fi
  case "$HALT_CLASS" in A) EC=1 ;; B) EC=2 ;; C) EC=3 ;; D) EC=4 ;; F) EC=6 ;; G) EC=7 ;; *) EC=0 ;; esac
  jq -nc --argjson ec "$EC" --arg b "$BALANCE" --arg m "$MIN_BALANCE" --arg hc "$HALT_CLASS" --arg n "$BAL_NOTE" \
    '{exit_code: $ec, balance_usd: (if $b == "" then null else ($b | tonumber) end), min_balance_usd: ($m | tonumber),
      available: ($ec == 0), halt_class: (if $hc == "" then null else $hc end), note: (if $n == "" then null else $n end)}'
  exit "$EC"
fi

while [ $# -gt 0 ]; do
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
    --max-cost)         MAX_COST="$2"; shift 2 ;;
    --min-balance)      MIN_BALANCE="$2"; shift 2 ;;
    *) arg_error "unknown arg: $1" ;;
  esac
done

for required in LAYER PRIMITIVE PHASE OUTER ROLE MODEL THINKING_LEVEL PROMPT_FILE RUN_DIR CALL_STARTED; do
  if [ -z "${!required:-}" ]; then
    arg_error "missing required arg: --$(echo $required | tr '[:upper:]' '[:lower:]' | tr '_' '-')"
  fi
done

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
jq -n -e --arg c "$MAX_COST" '$c | test("^[0-9]+(\\.[0-9]+)?$") and (tonumber > 0)' >/dev/null 2>&1 \
  || arg_error "invalid --max-cost: $MAX_COST (must be a positive number of US dollars)"
jq -n -e --arg c "$MIN_BALANCE" '$c | test("^[0-9]+(\\.[0-9]+)?$")' >/dev/null 2>&1 \
  || arg_error "invalid --min-balance: $MIN_BALANCE (must be a non-negative number of US dollars)"

# Model id: exactly vendor/model, no router, no :variant (a variant can change
# the serving provider or terms, and would not match the reported model).
MODEL=$(printf '%s' "$MODEL" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
case "$MODEL" in
  *:*) arg_error "invalid --model: $MODEL (\":variant\" suffixes are refused; pass the plain vendor/model id)" ;;
esac
printf '%s' "$MODEL" | LC_ALL=C grep -E -q '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || arg_error "invalid --model: $MODEL (must be an OpenRouter vendor/model id, e.g. x-ai/grok-4.7)"
case "$(printf '%s' "$MODEL" | tr '[:upper:]' '[:lower:]')" in
  openrouter/*) arg_error "invalid --model: $MODEL (routers are refused: they pick the model; name one model)" ;;
esac

case "$THINKING_LEVEL" in
  fast)     NATIVE_EFFORT="low" ;;
  standard) NATIVE_EFFORT="medium" ;;
  deep)     NATIVE_EFFORT="high" ;;
  *) arg_error "invalid --thinking-level: $THINKING_LEVEL (must be fast | standard | deep)" ;;
esac
NATIVE_THINKING="openrouter reasoning.effort=$NATIVE_EFFORT"

[ -d "$RUN_DIR" ] || arg_error "run dir not found: $RUN_DIR"
[ -f "$PROMPT_FILE" ] || arg_error "prompt file not found: $PROMPT_FILE"
if [ -n "$STDIN_FILE" ] && [ ! -f "$STDIN_FILE" ]; then
  arg_error "stdin file not found: $STDIN_FILE"
fi
if [ "$SCHEMA" != "none" ]; then
  [ -f "$SCHEMA" ] || arg_error "schema file not found: $SCHEMA (pass --schema none for raw markdown)"
  jq -s -e 'length == 1 and (.[0] | type) == "object"' "$SCHEMA" >/dev/null 2>&1 \
    || arg_error "schema file is not a single JSON object: $SCHEMA"
fi
[ -n "${OPENROUTER_API_KEY:-}" ] || arg_error "OPENROUTER_API_KEY is not set"

TMP_PROMPT="$RUN_DIR/.tmp-$CALL_STARTED-prompt-openrouter.txt"
TMP_REQ="$RUN_DIR/.tmp-$CALL_STARTED-request.json"
TMP_OUT="$RUN_DIR/.tmp-$CALL_STARTED-out.json"
TMP_STREAM="$RUN_DIR/.tmp-$CALL_STARTED-stream.txt"
TMP_HDR="$RUN_DIR/.tmp-$CALL_STARTED-headers.txt"
GEN_ID=""; CALL_MADE=0; COST_SOURCE=""
TMP_REVIEWER="$RUN_DIR/.tmp-$CALL_STARTED-reviewer.json"
TMP_ERR="$RUN_DIR/.tmp-$CALL_STARTED-err"
: > "$TMP_ERR"

cp "$PROMPT_FILE" "$TMP_PROMPT"
if [ -n "$STDIN_FILE" ]; then
  {
    printf '\n\n----- BEGIN ARTIFACT CONTENT -----\n'
    cat "$STDIN_FILE"
    printf '\n----- END ARTIFACT CONTENT -----\n'
  } >> "$TMP_PROMPT"
fi
if [ "$SCHEMA" != "none" ]; then
  {
    printf '\n\n----- REQUIRED RESPONSE FORMAT -----\n'
    printf 'Your final answer must be exactly ONE JSON object that validates against the JSON Schema below. '
    printf 'Output nothing else: no prose, no code fences, no second object.\n\n'
    jq -c . "$SCHEMA"
    printf '\n----- END REQUIRED RESPONSE FORMAT -----\n'
  } >> "$TMP_PROMPT"
fi

GUARDRAIL="You are a strictly read-only reviewer. You have no tools. Output ONLY the structure requested in the user message: no preamble, no commentary, no code fences."

# Pre-call: price lookup (public list, no key) and the --max-cost estimate.
# An unknown model is Class D with nothing spent.
MODELS_JSON="$RUN_DIR/.tmp-$CALL_STARTED-models.json"
set +e
curl -q -sS --connect-timeout 30 --max-time 60 -o "$MODELS_JSON" -w '%{http_code}' "$API/models" > "$RUN_DIR/.tmp-$CALL_STARTED-models.http" 2>> "$TMP_ERR"
CURL_EXIT=$?
set -e
COST_EST=""
if [ "$CURL_EXIT" -ne 0 ]; then
  printf 'helper: could not fetch the model list for the cost estimate (curl exit %s); no call made\n' "$CURL_EXIT" >> "$TMP_ERR"
  curl_failure "$CURL_EXIT"; TIMED_OUT=0
  [ "$HALT_CLASS" = "G" ] && HALT_CLASS="F"
elif [ "$(cat "$RUN_DIR/.tmp-$CALL_STARTED-models.http")" != "200" ]; then
  printf 'helper: model list returned HTTP %s; no call made\n' "$(cat "$RUN_DIR/.tmp-$CALL_STARTED-models.http")" >> "$TMP_ERR"
  HALT_CLASS="F"
elif ! jq -s -e 'length == 1 and (.[0] | type == "object") and (.[0].data | type == "array")' "$MODELS_JSON" >/dev/null 2>&1; then
  # A 200 that is not the documented {data:[...]} list is a service fault (F),
  # never "model not found" (D), which would wrongly walk the model chain.
  printf 'helper: model list is not valid JSON with a data array; no call made\n' >> "$TMP_ERR"
  HALT_CLASS="F"
else
  # Same name rule as the identity check below (openRouterSpelling).
  # Prices are USD per token (per request for .request). The estimate takes the
  # highest prompt and completion price across the base price and every
  # conditional override (long-context tiers, time windows), counts
  # internal_reasoning at no less than the completion price, adds the fixed
  # per-request fee, and caps output at the model's own completion limit when
  # it is lower than OUT_CEILING. Output: "<est> <prompt> <completion> <request> <out_tokens>".
  PROMPT_BYTES=$(wc -c < "$TMP_PROMPT" | tr -d ' ')
  PRICE=$(jq -r --arg m "$MODEL" --argjson b "$PROMPT_BYTES" --argjson ceil "$OUT_CEILING" '
    def vd: ascii_downcase | gsub("(?<a>[0-9])-(?=[0-9])"; "\(.a).");
    def num: if type == "number" then . elif type == "string" and test("^[0-9]+(\\.[0-9]+)?([eE][-+]?[0-9]+)?$") then tonumber else null end;
    ([.data[] | select(type == "object" and ((.id | strings | vd) == ($m | vd)))][0]) as $e
    | if $e == null then "absent" else
        ($e.pricing // {}) as $p
        | ([$p] + [($p.overrides // [])[]? | objects]) as $tiers
        | ([$tiers[] | .prompt | num] | map(select(. != null))) as $pin
        | ([$tiers[] | .completion | num] + [($p.internal_reasoning | num)] | map(select(. != null))) as $pout
        | (($p.request | num) // 0) as $req
        | ($e.top_provider.max_completion_tokens | num) as $mct
        | (if $mct != null and $mct > 0 and $mct < $ceil then $mct else $ceil end) as $out
        | if ($pin | length) == 0 or ($pout | length) == 0 then "noprice"
          else ($pin | max) as $pi | ($pout | max) as $po
          | "\(($b / 3 | ceil) * $pi + $out * $po + $req) \($pi) \($po) \($req) \($out)" end
      end' "$MODELS_JSON" 2>/dev/null || echo "noprice")
  if [ "$PRICE" = "absent" ]; then
    printf 'helper: model %s is not in OpenRouter'"'"'s model list; no call made\n' "$MODEL" >> "$TMP_ERR"
    HALT_CLASS="D"
  elif [ "$PRICE" = "noprice" ] || [ -z "$PRICE" ]; then
    printf 'helper: no usable price for %s; no call made\n' "$MODEL" >> "$TMP_ERR"
    HALT_CLASS="G"
  else
    read -r COST_EST P_IN P_OUT P_REQ OUT_TOKENS <<< "$PRICE"
    if jq -n -e --argjson e "$COST_EST" --arg c "$MAX_COST" '$e > ($c | tonumber)' >/dev/null; then
      rm -f "$MODELS_JSON" "$RUN_DIR/.tmp-$CALL_STARTED-models.http"
      arg_error "estimated worst-case cost \$$(printf '%.4f' "$COST_EST") for $MODEL exceeds --max-cost $MAX_COST; no call made"
    fi
  fi
fi
rm -f "$MODELS_JSON" "$RUN_DIR/.tmp-$CALL_STARTED-models.http"

# Balance gate: the credit is shared (other sessions spend it too), so it is
# read now, just before spending. The call goes ahead only if, after its
# worst-case estimate, at least --min-balance would remain. Otherwise it is
# Class B (credits) with nothing spent, which moves the role to the next
# provider in role_preference (methodology § Cross-provider role fallback).
if [ -z "$HALT_CLASS" ]; then
  get_balance
  if [ -n "$HALT_CLASS" ]; then
    printf 'helper: %s; no call made\n' "${BAL_NOTE:-could not read the credit balance}" >> "$TMP_ERR"
  else
    case "$(below "$BALANCE" "$COST_EST" "$MIN_BALANCE")" in
      no)
        printf 'helper: credit balance $%s (floor %s)\n' "$BALANCE" "$MIN_BALANCE" >> "$TMP_ERR" ;;
      yes)
        printf 'helper: credit balance $%s minus this call'"'"'s worst-case estimate $%s is below --min-balance %s; no call made (Class B)\n' \
          "$BALANCE" "$(printf '%.4f' "$COST_EST")" "$MIN_BALANCE" >> "$TMP_ERR"
        HALT_CLASS="B" ;;
      *)
        printf 'helper: could not compare the balance with the floor; no call made\n' >> "$TMP_ERR"
        HALT_CLASS="F" ;;
    esac
  fi
fi

if [ -z "$HALT_CLASS" ]; then
  # max_price (USD per MILLION tokens; the model list is per token) holds the
  # upstream to the prices the estimate used: with data_collection "deny" the
  # listed price may belong to an upstream that is excluded, and a pricier one
  # must not be chosen silently. max_tokens bounds the answer at the estimate's
  # output allowance (reasoning may not be bounded; see the header).
  jq -n --arg m "$MODEL" --arg sys "$GUARDRAIL" --rawfile p "$TMP_PROMPT" --arg e "$NATIVE_EFFORT" \
        --argjson pi "$P_IN" --argjson po "$P_OUT" --argjson pr "$P_REQ" --argjson out "$OUT_TOKENS" '{
    model: $m,
    messages: [{role: "system", content: $sys}, {role: "user", content: $p}],
    reasoning: {effort: $e},
    max_tokens: $out,
    provider: {allow_fallbacks: false, data_collection: "deny",
               max_price: {prompt: ($pi * 1000000), completion: ($po * 1000000), request: $pr}},
    usage: {include: true},
    stream: true
  }' > "$TMP_REQ"
  # Streamed: the answer arrives as SSE chunks, so a stopped call keeps what
  # had arrived, closing the connection cancels the upstream work where
  # supported, and the generation id (X-Generation-Id header) is known from
  # the first byte, which lets the cost of a stopped call be looked up.
  set +e
  HTTP=$(printf 'header = "Authorization: Bearer %s"\n' "$OPENROUTER_API_KEY" \
    | curl -q -sS --config - --connect-timeout 30 --max-time "$TIMEOUT_S" \
        -H 'Content-Type: application/json' --data-binary @"$TMP_REQ" \
        -D "$TMP_HDR" -o "$TMP_STREAM" -w '%{http_code}' "$API/chat/completions" 2>> "$TMP_ERR")
  CURL_EXIT=$?
  set -e
  CALL_MADE=1
  [ -f "$TMP_STREAM" ] || : > "$TMP_STREAM"
  if [ "$CURL_EXIT" -ne 0 ]; then
    curl_failure "$CURL_EXIT"
    if [ "$TIMED_OUT" -eq 1 ]; then
      printf 'helper: no complete response within %s s; call stopped (halt G, timed_out=true)\n' "$TIMEOUT_S" >> "$TMP_ERR"
    fi
  fi
  if [ -f "$TMP_HDR" ]; then
    GEN_ID=$(tr -d '\r' < "$TMP_HDR" | awk 'tolower($1) == "x-generation-id:" { id = $2 } END { print id }')
    rm -f "$TMP_HDR"
  fi
  if jq -s -e 'length == 1 and (.[0] | type) == "object"' "$TMP_STREAM" >/dev/null 2>&1; then
    # A plain JSON body: an error sent before the stream started.
    cp "$TMP_STREAM" "$TMP_OUT"
  else
    # Assemble the SSE stream: ": ..." comment lines are keep-alives; each
    # "data: {...}" line is one chunk; "data: [DONE]" ends a complete stream.
    # A chunk that does not parse (a timeout can cut the last one) is counted.
    jq -R -s '
      [split("\n")[] | sub("\r$"; "") | select(startswith("data:")) | sub("^data: ?"; "")] as $lines
      | ([$lines[] | select(. == "[DONE]")] | length > 0) as $done
      | [$lines[] | select(. != "[DONE]") | (try fromjson catch null)] as $all
      | [$all[] | objects] as $c
      | {id: ([$c[].id | strings] | first),
         model: ([$c[].model | strings] | first),
         models: ([$c[].model | strings] | unique),
         provider: ([$c[].provider | strings] | first),
         choices: [{finish_reason: ([$c[] | .choices[0]?.finish_reason | strings] | last),
                    message: {role: "assistant", content: ([$c[] | .choices[0]?.delta?.content | strings] | add // "")},
                    error: ([$c[] | .choices[0]?.error? | select(. != null)] | first)}],
         usage: ([$c[].usage | objects] | last),
         error: ([$c[].error | select(. != null)] | first),
         stream: {chunks: ($c | length), unparsable: ([$all[] | select(type != "object")] | length), done: $done}}
      | if .error == null then del(.error) else . end
      | if .choices[0].error == null then del(.choices[0].error) else . end' "$TMP_STREAM" > "$TMP_OUT" 2>/dev/null || : > "$TMP_OUT"
  fi
  # The id goes into a URL, so only the documented shape is used.
  valid_gen_id "$GEN_ID" || GEN_ID=""
  if [ -z "$GEN_ID" ]; then
    GEN_ID=$(jq -r '.id // empty | strings' "$TMP_OUT" 2>/dev/null || echo "")
    valid_gen_id "$GEN_ID" || GEN_ID=""
  fi
else
  : > "$TMP_OUT"
fi

ONE_OBJ=0
jq -s -e 'length == 1 and (.[0] | type) == "object"' "$TMP_OUT" >/dev/null 2>&1 && ONE_OBJ=1
SERVED_MODEL=""; PROVIDER=""; COST=""
if [ "$ONE_OBJ" -eq 1 ]; then
  SERVED_MODEL=$(jq -r '.model // empty | strings' "$TMP_OUT" 2>/dev/null || echo "")
  PROVIDER=$(jq -r '.provider // empty | strings' "$TMP_OUT" 2>/dev/null || echo "")
  COST=$(jq -r '.usage.cost // empty | numbers' "$TMP_OUT" 2>/dev/null || echo "")
  [ -n "$COST" ] && COST_SOURCE="reported"
  [ -n "$SERVED_MODEL$PROVIDER" ] && printf 'served: model=%s provider=%s cost_usd=%s\n' "$SERVED_MODEL" "$PROVIDER" "${COST:-unreported}" >> "$TMP_ERR"
fi

if [ -z "$HALT_CLASS" ]; then
  if [ "$ONE_OBJ" -ne 1 ]; then
    STATUS_CODE="$HTTP"; ERR_TEXT=$(head -c 2000 "$TMP_OUT")
    if [ "$HTTP" = "200" ]; then HALT_CLASS="F"; else classify_failure; fi
  elif [ "$HTTP" != "200" ] || jq -e 'has("error") or (.choices[0].error? != null)' "$TMP_OUT" >/dev/null 2>&1; then
    # Error object: top-level .error, or an upstream error inside a 200 at
    # .choices[0].error, whose numeric code is the upstream status.
    ERR_TEXT=$(jq -r '[(.error // .choices[0].error) | if type == "object" then (.message // empty), (.metadata | tostring) else tostring end] | join(" ")' "$TMP_OUT" 2>/dev/null || echo "")
    EC=$(jq -r '(.error // .choices[0].error) | if type == "object" then (.code // empty) else empty end | tostring' "$TMP_OUT" 2>/dev/null || echo "")
    case "$EC" in [1-5][0-9][0-9]) STATUS_CODE="$EC" ;; *) STATUS_CODE="$HTTP" ;; esac
    printf 'helper: service error (HTTP %s, code %s): %s\n' "$HTTP" "${EC:-none}" "$(printf '%s' "$ERR_TEXT" | head -c 500)" >> "$TMP_ERR"
    classify_failure
  elif jq -e 'has("stream") and (.stream.done != true or .stream.unparsable > 0)' "$TMP_OUT" >/dev/null 2>&1; then
    # Cut off without an error event (a dropped connection) or garbled: a
    # transport fault, like curl's own connection errors.
    printf 'helper: the stream ended without [DONE] or had unreadable chunks (%s)\n' \
      "$(jq -c '.stream' "$TMP_OUT" 2>/dev/null || echo '?')" >> "$TMP_ERR"
    HALT_CLASS="F"
  else
    FINISH=$(jq -r '.choices[0].finish_reason // "" | strings' "$TMP_OUT" 2>/dev/null || echo "")
    if [ "$FINISH" != "stop" ]; then
      printf 'helper: the turn did not end normally (finish_reason "%s")\n' "$FINISH" >> "$TMP_ERR"
      HALT_CLASS="G"
    fi
  fi
fi

# Findings-schema validator — identical to grok-call.sh / agy-call.sh.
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
strip_fence() {
  awk '
    { line[NR] = $0 }
    END {
      first = 1; last = NR
      if (NR >= 2 && line[1] ~ /^```(json)?[ \t\r]*$/ && line[NR] ~ /^```[ \t\r]*$/) { first = 2; last = NR - 1 }
      for (i = first; i <= last; i++) print line[i]
    }'
}

if [ -z "$HALT_CLASS" ]; then
  TEXT=$(jq -r '.choices[0].message.content // "" | strings' "$TMP_OUT" 2>/dev/null || echo "")
  if [ -z "$(printf '%s' "$TEXT" | tr -d '[:space:]')" ]; then
    printf 'helper: the response carried no answer text\n' >> "$TMP_ERR"
    HALT_CLASS="G"
  elif [ "$SCHEMA" = "none" ]; then
    printf '%s\n' "$TEXT" > "$TMP_REVIEWER"
  else
    # Exactly one schema-valid JSON object, after removing a wrapping fence.
    # No narration tolerance: with no tools there is no tool-use narration.
    printf '%s\n' "$TEXT" | strip_fence > "$TMP_REVIEWER"
    if ! jq -s -e --slurpfile s "$SCHEMA" "$FINDINGS_VALID" "$TMP_REVIEWER" >/dev/null 2>&1; then
      printf 'helper: the reply is not one schema-valid JSON object\n' >> "$TMP_ERR"
      HALT_CLASS="G"
    fi
  fi
fi

# Identity (Class E). A reported model that differs is E even on a failed call,
# so an error that reveals a substitution can never lead to fallback. A missing
# model field is an extraction failure only on an otherwise successful call.
# A stream reports the model in every chunk: each distinct name is checked, so
# a switch after the first chunk cannot pass on the first chunk's name.
# The comparison runs inside jq on the intact strings, so a name containing a
# newline cannot split into "matching" lines and an empty name is a mismatch.
# jcanon: trimmed, lower-cased, "-" between two digits read as "."
# (modelcall's openRouterSpelling).
MODEL_ACTUAL=""; MODEL_EVIDENCE=""
ID_CHECK=""
[ "$ONE_OBJ" -eq 1 ] && ID_CHECK=$(jq -c --arg want "$MODEL" '
    def jcanon: sub("^\\s+"; "") | sub("\\s+$"; "") | ascii_downcase | gsub("(?<a>[0-9])-(?=[0-9])"; "\(.a).");
    [(.models // [])[], .model] | map(strings) | unique
    | {names: ., bad: [.[] | select(jcanon != ($want | jcanon))]}' "$TMP_OUT" 2>/dev/null || echo "")
if [ -n "$ID_CHECK" ] && [ "$(jq -r '.names | length' <<< "$ID_CHECK")" -gt 0 ]; then
  if [ "$(jq -r '.bad | length' <<< "$ID_CHECK")" -gt 0 ]; then
    MODEL_ACTUAL=$(jq -r '.names | if length == 1 then .[0] else map(tojson) | join(", ") end' <<< "$ID_CHECK")
    printf 'helper: OpenRouter reports model %s, not the requested %s (Class E)\n' \
      "$(jq -r '.bad | map(tojson) | join(", ")' <<< "$ID_CHECK")" "$MODEL" >> "$TMP_ERR"
    HALT_CLASS="E"
  else
    MODEL_ACTUAL="$SERVED_MODEL"
    MODEL_EVIDENCE="server-reported"
  fi
elif [ -z "$HALT_CLASS" ]; then
  HALT_CLASS="E"
  MODEL_ACTUAL="extraction-failed"
fi
[ "$HALT_CLASS" = "E" ] && MODEL_EVIDENCE=""

# Cost of a call that reported none (stopped by the timeout, cut off, or ended
# in an error after the stream started): ask OpenRouter. Its record may lag the
# end of the call, so up to three tries. Never changes the halt class.
if [ "$CALL_MADE" -eq 1 ] && [ "$HTTP" = "200" ] && [ -z "$COST" ] && [ -n "$GEN_ID" ]; then
  for wait_s in 2 5 10; do
    sleep "$wait_s"
    gen_cost "$GEN_ID"
    [ -n "$GEN_COST" ] && break
  done
  if [ -n "$GEN_COST" ]; then
    COST="$GEN_COST"; COST_SOURCE="generation-lookup"
    printf 'helper: no cost reported; generation %s cost $%s (looked up)\n' "$GEN_ID" "$COST" >> "$TMP_ERR"
  else
    printf 'helper: no cost reported and generation %s not yet recorded (%s); look it up later with: openrouter-call.sh --generation %s\n' \
      "$GEN_ID" "${GEN_NOTE:-no record}" "$GEN_ID" >> "$TMP_ERR"
  fi
fi

if [ -n "$COST" ] && jq -n -e --argjson c "$COST" --arg m "$MAX_COST" '$c > ($m | tonumber)' >/dev/null 2>&1; then
  printf 'helper: reported cost $%s exceeded --max-cost %s (the estimate was $%s)\n' "$COST" "$MAX_COST" "${COST_EST:-n/a}" >> "$TMP_ERR"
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

jq -nc --argjson ec "$EXIT_CODE" --arg out "$TMP_OUT" --arg rev "$TMP_REVIEWER" --arg err "$TMP_ERR" \
  --arg ma "$MODEL_ACTUAL" --arg nt "$NATIVE_THINKING" --arg hc "$HALT_CLASS" --arg me "$MODEL_EVIDENCE" \
  --arg pv "$PROVIDER" --arg cost "$COST" --arg bal "$BALANCE" --arg cs "$COST_SOURCE" --arg gid "$GEN_ID" \
  --arg sf "$([ "$CALL_MADE" -eq 1 ] && printf '%s' "$TMP_STREAM")" \
  --argjson to "$([ "$TIMED_OUT" -eq 1 ] && echo true || echo false)" \
  --argjson rs "$([ "$CALL_MADE" -eq 1 ] && echo true || echo false)" \
  '{exit_code: $ec, request_sent: $rs, output_file: $out, stream_file: (if $sf == "" then null else $sf end),
    reviewer_file: $rev, stderr_file: $err, model_actual: $ma,
    model_evidence: (if $me == "" then null else $me end), timed_out: $to,
    provider: (if $pv == "" then null else $pv end),
    cost_usd: (if $cost == "" then null else ($cost | tonumber) end),
    cost_source: (if $cs == "" then null else $cs end),
    generation_id: (if $gid == "" then null else $gid end),
    balance_usd: (if $bal == "" then null else ($bal | tonumber) end),
    native_thinking: $nt, halt_class: (if $hc == "" then null else $hc end)}'

exit $EXIT_CODE
