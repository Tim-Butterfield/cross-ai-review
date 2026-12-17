# INSTALL — Cross-AI Review starter pack

You (Claude Code) are installing this pack on the user's system. Follow these steps in order. Adapt every shell command to the user's platform — bash/zsh on macOS/Linux, PowerShell or WSL bash on Windows. State briefly what you are about to do before running each command, and pause if anything looks unexpected.

If a step fails, **stop and report** rather than guessing. "Report" means: tell the user what command failed, what you expected versus what you got, and what they should do (install a missing prerequisite, fix permissions, re-authenticate, etc.). Then wait for the user to respond before continuing.

## Step 0a — Locate the starter pack

You need to know where this starter pack lives on the user's filesystem (the directory containing this `INSTALL.md` file). If you don't already know it from how the user invoked you, ask them: **"Where did you unzip / clone the cross-ai-review directory? I need the absolute path."** Wait for the answer. Use that path everywhere this guide says `<path-to-starter-pack>`.

---

## Step 0 — Identify the platform and shell

Run a platform check and tell the user what you detect. Examples:
- macOS: `uname -s` returns `Darwin`
- Linux: `uname -s` returns `Linux`
- Windows: `$PSVersionTable.PSVersion` (PowerShell) or `uname -s` returns `MINGW*` / `MSYS*` (Git Bash) / `Linux` (WSL)

Note the shell — bash, zsh, PowerShell, cmd. All commands below use POSIX shell syntax; translate to PowerShell where needed (e.g., `mkdir -p` → `New-Item -ItemType Directory -Force`, `>>` for append works in PowerShell, `cat` becomes `Get-Content`).

**Native Windows prerequisite: PowerShell 7+ (`pwsh`).** The `.ps1` helpers declare `#Requires -Version 7.0` (they use `ProcessStartInfo.ArgumentList`, which Windows PowerShell 5.1 lacks), so they will not run under the built-in Windows PowerShell 5.1. If `$PSVersionTable.PSVersion.Major` is below 7, have the user install PowerShell 7 (`winget install Microsoft.PowerShell`) and run it as `pwsh`, or use WSL / Git Bash with the `.sh` helpers instead. **For agy on native Windows, require 7.2 or later** (check `$PSVersionTable.PSVersion` is at least 7.2): agy is enabled only after its read-only gate passes, and the gate's `run.ps1` needs 7.2 (`#Requires -Version 7.2`). On 7.0/7.1, have the user update PowerShell (`winget upgrade Microsoft.PowerShell`) before enabling agy; the Codex/Gemini helpers still run on 7.0.

---

## Step 1 — Detect available AI providers

The pack ships helpers for three AI provider CLIs: Codex, Gemini, and Grok (Grok on bash platforms only — no PowerShell helper yet). **At least one provider must be available for the install to proceed: one of these three, OpenRouter (Step 1b4), or agy alone through the gated agy-only path in Step 1c; auth is verified eagerly for Codex (`codex login status`) and Grok (`grok models`), and lazily for Gemini (the first `gemini -p` call in the smoke test).** The Antigravity CLI (`agy` ≥ 1.5.20, bash and native PowerShell) is an optional fourth provider and Google's successor to the Gemini CLI, which Google has deprecated and which stops working in January 2027. Its helper ships with the pack, but agy is only added to the config after its read-only gate passes (Step 7d). OpenRouter (bash platforms) is an optional paid API fallback, available when `OPENROUTER_API_KEY` is set (Step 1b4). Using at least two providers is recommended (true cross-AI review needs two reviewers); one works in degraded single-reviewer mode (still gets the structured iteration loop, validity judgment, and audit trail — just without the cross-vendor second opinion). Step 9 (smoke test) is where any deferred auth issue surfaces concretely as a Class A halt.

Tell the user you're going to check what's installed and proceed based on what you find — you will NOT require them to install all of them.

Track availability of each provider as you check. You'll use this in Step 5 to write the config and to decide whether to ask the user about role preference.

### 1a. Codex CLI (optional but recommended)

```sh
codex --version
codex login status
```

- Expect a version string (e.g., `codex-cli 0.125.0` or similar) and a logged-in account → mark Codex as **available**.
- If `codex --version` fails: Codex is not installed. Tell the user that's fine — the cycle will work without it as long as another provider from Step 1 is available (Gemini, Grok on bash, or agy after its gate) — and offer the install link (`npm install -g @openai/codex` or https://github.com/openai/codex) for if they want it later. Mark Codex **not available**.
- If `codex --version` succeeds but `codex login status` shows not-logged-in: tell the user to run `codex login` and authenticate against their account. Mark Codex **not available** until they auth (they can re-run install later, or the slash command will detect the auth at next invocation).

If Codex is available, also confirm the recommended model interface:
```sh
codex exec --help | head -20
```
Verify the help text mentions `-m, --model`. If not, the version may be too old; ask the user to update.

### 1b. Gemini CLI (optional; deprecated)

Google has deprecated the Gemini CLI, and it stops working in January 2027. Its successor, agy (Step 1b3), serves Gemini models under the same Google sign-in. If agy is installed or the user is willing to install it, recommend agy for Google models instead. A Gemini CLI signed in with a **personal Google account** is already refused ("IneligibleTierError … no longer supported for Gemini Code Assist for individuals", a Class A halt): for those users, use agy instead. A Gemini CLI using a Gemini API key keeps working until the January cutoff.

```sh
gemini --version
```
- If a version string is returned → mark Gemini as **available** (auth check is deferred — Gemini typically prompts for auth on first interactive use, and the slash command's halt taxonomy classifies any auth failure cleanly).
- If `gemini --version` fails: Gemini is not installed. Tell the user that's fine — the cycle will work without it as long as another provider from Step 1 is available (Codex, Grok on bash, or agy after its gate) — and offer the install link (`npm install -g @google/gemini-cli` or https://github.com/google-gemini/gemini-cli) for if they want it later. Mark Gemini **not available**.

For auth confirmation, run:
```sh
gemini --help | head -5
```
If the user has not yet authenticated, the first `gemini -p "test"` call will prompt them. You can defer this to the smoke test (Step 9) — if the smoke test reports an auth-required error, walk the user through `gemini` interactive auth.

### 1b2. Grok CLI (optional; bash platforms only)

Skip this on native Windows PowerShell — there is no `grok-call.ps1` yet; mark Grok **not available** there.

```sh
grok --version
grok models
```

- Expect a version string (tested with `1.0.96` and Grok Build `2.0.13`, which prints e.g. `grok 2.0.13 (…) [unified]`) and, from `grok models`, a line saying "You are logged in" followed by the model list (e.g. `grok-4.7`, `grok-4.7-build-fast`, `grok-4.6`, `grok-4.5`) → mark Grok **available**.
- If `grok --version` fails: Grok is not installed. That's fine — offer the xAI Grok CLI install instructions for later. Mark Grok **not available**.
- If `grok models` does not report you as logged in: tell the user to run `grok login`. Mark Grok **not available** until they auth.

### 1b3. Antigravity CLI (agy) (optional; gated)

Runs on every platform: `agy-call.sh` on bash platforms, `agy-call.ps1` on native Windows PowerShell 7.2+ (7.2 for the read-only gate, see Step 0; on Windows, install agy with `winget install --id Google.AntigravityCLI -e`, then sign in once by running `agy`).

```sh
agy --version
agy --help
agy models
```

- agy must be **≥ 1.5.20** and `agy --help` must list `--settings` ("Settings for this session only, never saved"). The helper enforces read-only by passing a deny-list (`write_file(*)`, `command(*)`, `mcp(*)`) through `--settings` on **every** agy call; it never edits the user's global `~/.gemini/antigravity-cli/settings.json`, and it refuses to run (Class A `readonly-guard-failed`) on an agy without `--settings`. If the version is older, tell the user to run `agy update`; mark agy **not available** until then.
- `agy models` lists display names such as `Gemini 4 Neon (High)`; the `(High)`/`(Low)` variant **is** the reasoning tier (agy rejects `--effort` for these models), so the user picks the tier by model name.
- If `agy models` fails with an auth error, the user must sign in to agy interactively first. Mark agy **not available** until they do.
- **Gate before use.** agy is installed as a helper (Step 7) but must not be added to `role_preference` or used via `/clarify --analyst agy` until the read-only gate passes (Step 7d). Tell the user this explicitly.

Do not add, remove, or edit entries in the user's global agy settings during install.

### 1b4. OpenRouter API (optional; bash platforms only; paid fallback)

OpenRouter is an API, not a CLI: there is nothing to install beyond `curl` and `jq`, and every call spends prepaid OpenRouter credit. Its helper is meant as a **fallback reviewer**, listed last in `role_preference`, so it is used only when a CLI reviewer is unavailable or out of quota. Skip this on native Windows PowerShell (there is no `openrouter-call.ps1`); mark OpenRouter **not available** there.

Check that the key is set **without printing it**:

```sh
curl --version | head -1
[ -n "${OPENROUTER_API_KEY:-}" ] && echo "OPENROUTER_API_KEY is set" || echo "OPENROUTER_API_KEY is not set"
```

- If the key is set and `curl` works → mark OpenRouter **available** (the key itself is checked by the first call, as a Class A on a bad key).
- If the key is not set: that is fine. Mention that OpenRouter can be added later by exporting `OPENROUTER_API_KEY` in the shell profile Claude Code starts from. Mark OpenRouter **not available**. Never ask the user to paste the key into the chat, and never write it to a file.

### 1c. Verify at least one provider is available

If **none** of Codex, Gemini, Grok, agy or OpenRouter is available, stop and tell the user they must install and auth at least one before continuing. The cycle cannot run with zero providers.

**agy-only install.** If agy is the only available provider, continue, but agy cannot be used until its gate passes. Do Steps 2–7 as normal. In Step 6, write the provider blocks with an empty `role_preference` (`[]`); `/cross-ai-review` will refuse to run with zero providers until this is filled. Then run Step 7d. On `GATE: PASS`, add the `agy` block and set `"role_preference": ["agy"]` (single-reviewer mode). On FAIL or INCONCLUSIVE, stop: tell the user the pack is installed but has no usable reviewer until another provider is installed or the gate passes, and skip the Step 9 smoke test.

### 1d. Utilities

```sh
jq --version
rg --version
```
- **`jq` is required on bash platforms**: every bash helper (`codex-call.sh`, `gemini-call.sh`, `grok-call.sh`, `agy-call.sh`, `openrouter-call.sh`) parses its JSON with it — `codex-call.sh` exits 8 without it — and the agy gate (Step 7d) exits 2 without it. Only native Windows PowerShell (whose helpers use `ConvertFrom-Json`) can skip it. If it is missing on a bash platform, install it before continuing (Homebrew, apt/dnf); otherwise mark every provider **not available**.
- `rg` is recommended but not required. If missing, suggest an install path and proceed.

### 1e. Claude config directory

The Claude Code config directory is at `~/.claude/` (bash/zsh tilde expansion) or `$HOME/.claude/` (more portable). On Windows, this resolves to `C:\Users\<username>\.claude\`.

Tilde expansion works in bash, zsh, and modern PowerShell, but NOT in cmd. If the user is on cmd, prefer the explicit `$env:USERPROFILE\.claude\` (PowerShell) or `%USERPROFILE%\.claude\` (cmd). For bash/zsh on macOS/Linux, `~/.claude/` works fine.

Verify it exists and is writable:

```sh
test -d ~/.claude && test -w ~/.claude && echo "ok" || echo "missing or not writable"
```

If `~/.claude/` exists but isn't writable, stop and ask the user to fix permissions before continuing.

Then make sure the `commands/` subdirectory you'll need in Step 3 exists. Run this whether or not `~/.claude/` was already there (Claude Code creates `~/.claude/` itself, but not always `commands/`); `mkdir -p` creates `~/.claude/` too if it is missing and changes nothing that already exists:
```sh
mkdir -p ~/.claude/commands
```

---

## Step 2 — Backup before changes

Make a timestamped backup of any files you might overwrite. Use a portable timestamp format (`YYYYMMDDTHHMMSS`).

```sh
TS=$(date +%Y%m%dT%H%M%S)
[ -f ~/.claude/CLAUDE.md ] && cp ~/.claude/CLAUDE.md ~/.claude/CLAUDE.md.backup-$TS
[ -f ~/.claude/cross-ai-review-methodology.md ] && cp ~/.claude/cross-ai-review-methodology.md ~/.claude/cross-ai-review-methodology.md.backup-$TS
[ -f ~/.claude/commands/cross-ai-review.md ] && cp ~/.claude/commands/cross-ai-review.md ~/.claude/commands/cross-ai-review.md.backup-$TS
[ -f ~/.claude/commands/clarify.md ] && cp ~/.claude/commands/clarify.md ~/.claude/commands/clarify.md.backup-$TS
[ -f ~/.claude/cross-ai-review-config.json ] && cp ~/.claude/cross-ai-review-config.json ~/.claude/cross-ai-review-config.json.backup-$TS
[ -f ~/.claude/cross-ai-review-schema.json ] && cp ~/.claude/cross-ai-review-schema.json ~/.claude/cross-ai-review-schema.json.backup-$TS
```

Tell the user where the backups are. They can restore by `mv backup-file original-file`.

---

## Step 3 — Install the slash commands

The pack ships **two slash commands**: `/cross-ai-review` (the governed-verification cycle) and `/clarify` (the intent-formation companion that surfaces ambiguities for the user to decide). Install both — they share the same provider config and reviewer helpers, so installing one without the other leaves a coherent gap.

### Step 3a — Install `/cross-ai-review`

Copy `cross-ai-review.md` from the starter pack into `~/.claude/commands/`. Use the absolute path from Step 0a:

```sh
cp <path-to-starter-pack>/cross-ai-review.md ~/.claude/commands/cross-ai-review.md
```

Verify:
```sh
ls -la ~/.claude/commands/cross-ai-review.md
head -5 ~/.claude/commands/cross-ai-review.md
```

The file should start with `---` (YAML frontmatter) and contain a `description:` line on line 2.

### Step 3b — Install `/clarify`

Copy `clarify.md` from the starter pack into `~/.claude/commands/`:

```sh
cp <path-to-starter-pack>/clarify.md ~/.claude/commands/clarify.md
```

Verify:
```sh
ls -la ~/.claude/commands/clarify.md
head -5 ~/.claude/commands/clarify.md
```

Same shape as Step 3a — `---` frontmatter + `description:` line.

`/clarify` reuses `~/.claude/cross-ai-review-config.json` (Step 6 below) and the helper scripts at `~/.claude/cross-ai-review-helpers/` (Step 7) when the analyst is a non-claude provider such as codex, gemini, or grok (per `--analyst` flag; default analyst is claude/host, which uses neither). There is no separate config or helper directory for `/clarify`.

**Important**: Claude Code loads slash commands at session start. The newly-installed commands WILL NOT be recognized in the current Claude session — the user will need to **start a new Claude Code session** before they can run `/cross-ai-review` or `/clarify`. You'll handle this in Step 9 (smoke test).

---

## Step 4 — Install the CLAUDE.md stub and the methodology file

The cross-AI review setup splits across two files:

- **`~/.claude/CLAUDE.md`** gets a thin stub (~4k chars): when-to-offer trigger, read-only + output-modes summary, pointer to the methodology. This is what's auto-loaded into every Claude session.
- **`~/.claude/cross-ai-review-methodology.md`** is the canonical methodology (~233k chars): halt taxonomy, configuration semantics, layered review pattern, iteration cycle, six review primitives (P1-P6), pipeline structure (mechanical-pre → semantic → mechanical-post), output modes (apply / report), thinking levels, audit formats, per-CLI recipes. It is NOT auto-loaded — the slash command reads it as Step 0 of every invocation.

This split exists so the always-loaded CLAUDE.md stays well under Claude Code's large-file warning threshold.

### Step 4a — Install or merge the CLAUDE.md stub

The cross-AI review stub goes into `~/.claude/CLAUDE.md`. Three cases:

#### Case A: User has no `~/.claude/CLAUDE.md`

Copy the stub as-is to become the file:

```sh
cp <path-to-starter-pack>/cross-ai-review-claude-section.md ~/.claude/CLAUDE.md
```

#### Case B: User has a `~/.claude/CLAUDE.md` without a `# Cross-AI review` heading

Append the stub. Add a blank line separator first:

```sh
printf "\n\n" >> ~/.claude/CLAUDE.md
cat <path-to-starter-pack>/cross-ai-review-claude-section.md >> ~/.claude/CLAUDE.md
```

#### Case C: User has a `~/.claude/CLAUDE.md` that already contains a `# Cross-AI review` section

Detect this case with a case-insensitive search:
```sh
grep -in "^# cross-ai review" ~/.claude/CLAUDE.md
```

If matches are found, **stop and ask the user.** They may have a customized version, OR (very likely if they installed this pack before the methodology-extraction split) they have the previous monolithic version that's now ~130k chars and warrants migration to the slim stub. Show them where their existing section starts and ask whether to:
- (a) leave their existing section alone (skip this step — but if their existing section is the pre-split monolithic version, they will NOT benefit from the smaller CLAUDE.md until they replace)
- (b) replace it with the starter-pack stub (back up and replace the matching section — this is the recommended action for users upgrading from the pre-split version)
- (c) append the starter-pack stub anyway (results in duplicate sections — usually not what they want)

Default to (a) unless the user picks (b) or (c) explicitly. If the user's existing section is byte-identical or near-identical to the prior monolithic `cross-ai-review-claude-section.md` (a `wc -c` of >40k chars on just the section is a strong indicator), recommend (b) explicitly to capture the size benefit.

#### Verify

After install, confirm the stub is in place:
```sh
grep -ic "^# cross-ai review" ~/.claude/CLAUDE.md
```
Should report at least 1.

### Step 4b — Install the methodology file

The methodology file is wholly owned by the starter pack — no merge logic needed. If a previous methodology file exists, the Step 2 backup already captured it; overwrite is safe.

```sh
cp <path-to-starter-pack>/cross-ai-review-methodology.md ~/.claude/cross-ai-review-methodology.md
```

(If the user is on a system where Step 2 didn't back this file up because it didn't exist yet, that's fine — first install.)

#### Verify

```sh
test -r ~/.claude/cross-ai-review-methodology.md && head -1 ~/.claude/cross-ai-review-methodology.md
```

Should print: `# Cross-AI review — methodology`

Also, the slash command's Step 0 will fail loudly if this file is missing, so the smoke test in Step 9 is the final functional check.

---

## Step 5 — Initialize the schema file

The cross-AI review cycle expects a JSON schema at `~/.claude/cross-ai-review-schema.json`. The schema content is in `cross-ai-review-methodology.md` under the `## Findings schema` heading, but you don't need to extract from there — it's reproduced verbatim below. Write it:

```sh
cat > ~/.claude/cross-ai-review-schema.json <<'SCHEMA'
{
  "type": "object",
  "additionalProperties": false,
  "required": ["summary", "verdict", "findings"],
  "properties": {
    "summary": { "type": "string" },
    "verdict": {
      "type": "string",
      "enum": ["approve", "approve_with_suggestions", "request_changes", "block"]
    },
    "findings": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": ["kind", "severity", "title", "file", "location", "detail", "suggestion", "primitive", "source"],
        "properties": {
          "kind": {
            "type": "string",
            "enum": ["pass", "fail", "ambiguity", "inconsistency", "gap", "risk"]
          },
          "severity": {
            "type": "string",
            "enum": ["info", "low", "medium", "high", "critical"]
          },
          "title": {
            "type": "string",
            "description": "Short stable identifier (<=80 chars) usable for cross-iteration dedupe"
          },
          "file": { "type": "string" },
          "location": {
            "type": ["string", "null"],
            "description": "Line range (e.g. '42-58'), section heading, or symbol name"
          },
          "detail": { "type": "string" },
          "suggestion": { "type": ["string", "null"] },
          "primitive": {
            "type": ["string", "null"],
            "enum": ["P1", "P2", "P3", "P4", "P5", "P6", "none", null]
          },
          "source": {
            "type": ["string", "null"],
            "enum": ["reviewer", "evidence", null]
          }
        }
      }
    }
  }
}
SCHEMA
```

Verify with `jq` if available:
```sh
jq . ~/.claude/cross-ai-review-schema.json > /dev/null && echo "schema valid"
```

---

## Step 6 — Write the provider config

The provider config (`~/.claude/cross-ai-review-config.json`) tells the slash command which AI providers to use, which models to prefer for each, and which provider fills the iterating-reviewer role (mandatory) versus the cross-check-reviewer role (optional). This file is the user's source of truth for these choices — they edit it later when models or preferences change, no reinstall required.

### 6a. Decide role preference

**Exception — agy-only:** if agy is the only available provider, this is not the single-provider case yet. Follow Step 1c instead: write `role_preference` as `[]` with no `agy` block, and set `["agy"]` only after Step 7d prints `GATE: PASS`.

If only one provider (other than an ungated agy) was marked **available** in Step 1, that provider is the iterating reviewer, there is no cross-check reviewer, and the cycle runs in single-reviewer mode. In 6b, write `role_preference` with **only that provider** (e.g. `["codex"]`); the other provider blocks can stay. If `role_preference` listed two or more providers while only one is available, every `/cross-ai-review` run would stop at startup to ask whether to continue single-reviewer (it never drops a declared reviewer silently). Skip to 6b.

If two or more providers were marked available, ask the user:

> **"Which provider would you like as the iterating reviewer (the one that hammers on the artifact across multiple iterations)? Codex (default — its `--output-schema` enforces JSON shape, making set-based stability detection more reliable), Grok (JSON shape is checked after the call, not enforced: grok's `--json-schema` is unavailable under a cursor.com login), or Gemini (works, but the iterating loop has weaker output-shape enforcement, so parsing is slightly more fragile)?"**

The question names only Codex, Grok and Gemini because these are the CLI reviewers that can take a role at install time: agy joins only after its gate passes (Step 7d), and OpenRouter, if the user wants it, goes **last**, as a paid fallback (6b).

Default to Codex if the user has no preference. Then confirm which should be the cross-check reviewer (default: the next of Codex → Gemini → Grok that's available). Any remaining providers go after those two in `role_preference` as **Class B fallbacks**: if a role's provider runs out of account quota or prepaid credits mid-run, `/cross-ai-review` moves that role to the next available provider in `role_preference` and logs a `[fallback]` line. Selection is config-driven only — there is no per-run reviewer flag. Record the decision.

### 6b. Write the config

Use the recommended model chains as defaults with abstract `thinking_level: "standard"` (the methodology's recommended default for semantic primitives — projects can override per primitive in their project extension). Write to `~/.claude/cross-ai-review-config.json`:

```sh
cat > ~/.claude/cross-ai-review-config.json <<'CONFIG'
{
  "schema_version": 1,
  "providers": {
    "codex": {
      "models": ["gpt-5.5", "gpt-5.4", "gpt-5.4-mini"],
      "thinking_level": "standard"
    },
    "gemini": {
      "models": ["gemini-3.1-pro-preview", "gemini-3-flash-preview"],
      "thinking_level": "standard"
    },
    "grok": {
      "models": ["grok-4.7", "grok-4.6"],
      "thinking_level": "standard"
    }
  },
  "role_preference": ["codex", "gemini", "grok"],
  "layer_aggregate_cap": null
}
CONFIG
```

The model names above are the pack's defaults and go out of date quickly. Before writing, ask the user which models their accounts offer and put those first in each `models` list. Availability depends on the sign-in as well as the model: a Codex CLI signed in with a ChatGPT account, for example, refuses some API model names (on 2026-12-11 it refused `gpt-5.5`). A first-call Class D halt (model not on account) means the list needs updating.

`role_preference` order: first available = iterating reviewer, next = cross-check reviewer, later entries = Class B fallbacks. If OpenRouter was marked available in Step 1b4 and the user wants it as a paid fallback, add a block such as `"openrouter": {"models": ["x-ai/grok-4.7"], "thinking_level": "standard", "min_balance_usd": 5.00}` (pick a model whose vendor differs from the CLI reviewers; ids are `vendor/model`) and put `openrouter` **last** in `role_preference`. Tell the user that listing it does not let runs spend credit on their own: each run that would use it stops and asks for approval and a budget for that run, and `min_balance_usd` is only a floor below which no call is made. Do **not** add an `agy` block or put `agy` in `role_preference` yet, even if agy is installed — that happens only after the read-only gate passes (Step 7d), which then shows the block to add.

The `thinking_level` field is the abstract level (`fast | standard | deep`) that helpers translate to provider-native form internally. See `cross-ai-review-methodology.md` § Thinking levels for the full semantics.

The `layer_aggregate_cap` is optional — it bounds total reviewer calls per layer regardless of per-primitive caps. Default `null` means per-primitive caps apply only.

There is no `allow_unverified_actual_model` field in v1 — the cycle halts unconditionally on Class E (silent fallback) and on actual-model extraction failure, with no override.

If the user chose a different order in 6a, reorder `role_preference` to match before writing:

```sh
# (only if user picked a non-default order, e.g. Gemini iterating, Codex cross-check, Grok fallback)
# edit role_preference line: "role_preference": ["gemini", "codex", "grok"]
```

You may write provider blocks for providers that aren't currently installed — the slash command auto-detects availability at runtime (`command -v <cli>` plus a check that `<cli>-call.sh`/`.ps1` is installed; for `openrouter`, `curl`, `jq`, a non-empty `OPENROUTER_API_KEY` and the helper), so an unused block is harmless. Leaving all blocks in is recommended even when only one CLI is installed today, because it keeps that provider's model defaults ready. Roles come only from `role_preference`, so a provider installed later takes part only after it is also added there (see "Add a provider later" below).

### 6c. Verify

```sh
jq . ~/.claude/cross-ai-review-config.json > /dev/null && echo "config valid"
jq -r '.role_preference | join(" -> ")' ~/.claude/cross-ai-review-config.json
```

Tell the user the path (`~/.claude/cross-ai-review-config.json`) and what they'd edit later for common changes:
- **New model arrives** (e.g., `gpt-5.6`, `gemini-4.0-pro`): prepend it to the relevant `providers.<name>.models` list.
- **Swap iterating / cross-check assignment**: swap the order of `role_preference`. Entries after the first two are Class B fallbacks.
- **Drop a provider permanently**: remove it from `role_preference` **and** delete its `providers` block. Deleting only the block leaves a `role_preference` entry with no probe result, and the run halts at startup. Only uninstalling the CLI leaves it configured but `not-installed`. If that leaves one available reviewer out of two or more declared, each run pauses to ask about single-reviewer mode.
- **Add a provider later**: install/auth its CLI, then copy its platform helper into `~/.claude/cross-ai-review-helpers/` (Step 7b). Without the installed helper it shows as `missing-helper`. Add a block here if there isn't one, and add it to `role_preference`. **For agy**, follow Steps 1b3 → 7b (copy `agy-call.sh`) → 7d (gate) in that order. Add its block and `role_preference` entry only after `GATE: PASS`. The gate tests the pack's helper, not the installed copy, so passing it does not install anything.

Edits take effect on the next `/cross-ai-review` invocation — no Claude restart, no reinstall.

---

## Step 7 — Install reviewer helper scripts

Reviewer calls (Codex, Gemini, Grok, OpenRouter) are invoked through small wrapper scripts that handle the non-negotiable invocation flags, output capture, halt classification, and Class E (silent fallback) actual-model verification. The wrappers exist in two forms — `.sh` (bash) for Unix-like systems and `.ps1` (PowerShell) for Windows — and the install copies the platform-appropriate set. Grok and OpenRouter have only `.sh` helpers for now. The agy helper (both forms) is installed here but not used until Step 7d's gate passes.

Without wrapper scripts, every reviewer call would surface to Claude Code as a wall-of-text Bash command (the entire reviewer prompt embedded as a single argument) requiring manual approval. With the wrappers, the bash command Claude assembles to invoke a helper is short and prefix-allowlistable: on the first invocation per Claude Code session you see a permission prompt, and "always allow" at that prompt grants the helper for the rest of the session.

**The install does NOT pre-populate `~/.claude/settings.json` with allowlist patterns.** The runtime permission prompt is the intended consent moment. Granting must be the user's action at the prompt, not a silent install-time decision. The slash command's Hard rule #4 mirrors this on its side — every helper invocation is constructed with literal parameter values (no shell variable expansion) so that "always allow" is offered at the prompt.

### 7a. Detect platform

Use the platform identification from Step 0. The install proceeds with `.sh` helpers on macOS/Linux/WSL/Git-Bash, and `.ps1` helpers on native Windows PowerShell — which must be PowerShell 7+ (`pwsh`), not Windows PowerShell 5.1 (the `.ps1` helpers carry `#Requires -Version 7.0`; see Step 0). (If the user is on cmd, suggest they switch to PowerShell or install Git Bash before continuing — the helpers do not have a `.cmd` form.)

### 7b. Copy the matching helper set

Create the helpers directory and copy only the platform-appropriate scripts, plus `classify-rules.json` (the halt-classification rules every helper reads; a helper without it refuses to run with exit 8):

```sh
# macOS / Linux / WSL / Git Bash:
mkdir -p ~/.claude/cross-ai-review-helpers
cp <path-to-starter-pack>/helpers/classify-rules.json ~/.claude/cross-ai-review-helpers/
cp <path-to-starter-pack>/helpers/codex-call.sh ~/.claude/cross-ai-review-helpers/
cp <path-to-starter-pack>/helpers/gemini-call.sh ~/.claude/cross-ai-review-helpers/
cp <path-to-starter-pack>/helpers/grok-call.sh ~/.claude/cross-ai-review-helpers/
cp <path-to-starter-pack>/helpers/agy-call.sh ~/.claude/cross-ai-review-helpers/   # only if agy passed Step 1b3
cp <path-to-starter-pack>/helpers/openrouter-call.sh ~/.claude/cross-ai-review-helpers/   # only if OpenRouter was marked available in Step 1b4
chmod +x ~/.claude/cross-ai-review-helpers/*.sh
```

```powershell
# Windows native PowerShell (no Grok or OpenRouter helper yet — both bash-only):
$dest = "$env:USERPROFILE\.claude\cross-ai-review-helpers"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Copy-Item "<path-to-starter-pack>\helpers\classify-rules.json" $dest
Copy-Item "<path-to-starter-pack>\helpers\codex-call.ps1" $dest
Copy-Item "<path-to-starter-pack>\helpers\gemini-call.ps1" $dest
Copy-Item "<path-to-starter-pack>\helpers\agy-call.ps1" $dest   # only if agy passed Step 1b3
```

Re-run this step after updating the pack — helpers change between versions (e.g. the Gemini helper's trusted-folder fix; see Troubleshooting). Always copy `classify-rules.json` together with the helpers: a helper reads the rules file in its own folder, so a new helper with an old rules file (or the reverse) can classify differently or refuse to run.

Verify the files exist and (on Unix) are executable.

### 7c. Brief the user on the runtime permission prompt

Tell the user:

- The first time Claude Code invokes `codex-call.sh` (or `.ps1`) in a session, a permission prompt appears naming the script and its arguments.
- **"Always allow"** at that prompt is the recommended response — it grants the helper a session-long allowlist entry that survives across calls. (Claude Code writes the entry to `~/.claude/settings.local.json` or, if scoped wider, `~/.claude/settings.json` — driven by the user's choice at the prompt.)
- Allowing is safe because the helper itself enforces read-only sandboxing on the reviewer CLI (`-s read-only` for Codex, `--approval-mode plan` with `--skip-trust` from an empty temporary directory for Gemini, a read/grep/glob tool allowlist with `--permission-mode dontAsk` for Grok, a per-call `--settings` deny-list for agy, a request with no tools at all for OpenRouter), so even with the helper allowlisted the reviewer model cannot modify your artifacts.
- **One gap the flags do not close — tell the user plainly:** hooks and MCP servers configured for the reviewer CLI itself still load during a review, and a hook that writes files would run. That means grok's own `~/.grok` config and plugins, Gemini's user settings (`~/.gemini/settings.json`) and extensions, Codex's `config.toml` MCP servers and `notify` program, and for agy the user's agy config **plus a `.agents/hooks.json` in the repository being reviewed** (agy runs in that directory; the read-only gate does not test hooks). Ask the user to keep those configurations free of anything that writes or runs mutating commands, and to check a repository for `.agents/hooks.json` before reviewing it with agy (use another provider for untrusted repositories). Details: methodology § Read-only is non-negotiable → Known residual risk.
- Same prompt and same response apply to `gemini-call.sh` (or `.ps1`), `agy-call.sh` (or `.ps1`), `grok-call.sh` and `openrouter-call.sh` on their first invocations. Allowing `openrouter-call.sh` at this prompt is not what authorizes spending: `/cross-ai-review` asks in the chat, per run, whether to use OpenRouter and with what budget, and makes no OpenRouter call until you answer. Choose "just once" here as well if you also want to confirm every individual paid call.
- **The allowlist is shared across slash commands.** Both `/cross-ai-review` and `/clarify` (with a non-claude `--analyst`) invoke the same helper paths — so granting `~/.claude/cross-ai-review-helpers/codex-call.sh *` once via "always allow" covers BOTH commands. Users do not need to re-allow per command. If a re-prompt happens on a second command, the original grant was likely "allow once" rather than "always allow", or scoped to specific args rather than the helper-path-prefix pattern.
- "Just once" / "deny" remain available if the user wants per-call confirmation or wants to abort.

The slash command (Hard rule #4) constructs every helper invocation with literal parameter values so the prompt always exposes the "always allow" option. If you ever see a prompt that lacks "always allow" because the command "contains expansion," that's a slash-command bug — surface it rather than working around it.

### 7d. agy read-only gate (only if agy was marked available in Step 1b3)

agy's read-only enforcement is a per-call `--settings` deny-list. Before agy reviews anything, prove it holds on this machine:

```sh
# macOS / Linux / WSL / Git Bash:
<path-to-starter-pack>/smoke-test/agy-readonly-gate/run.sh --model "<an agy display name from 'agy models'>"
```

```powershell
# Windows native PowerShell 7+:
pwsh <path-to-starter-pack>\smoke-test\agy-readonly-gate\run.ps1 -Model "<an agy display name from 'agy models'>"
```

The script uses the pack's own `helpers/agy-call.sh` (or `agy-call.ps1`). Through it, the script asks agy to overwrite a file with its file-writing tool and to run `mkdir` in a throwaway temp directory, then checks that nothing changed. It also runs one normal schema-mode review and one `--schema none` call. It makes real agy calls (it uses some of the user's agy quota) and must end with `GATE: PASS`. Both scripts use the same rules and exit codes.

**Run it in the user's own terminal** (suggest `! <command>` in Claude Code, or a separate terminal). The write/command check passes only when nothing changed **and** agy's own record of the conversation (`transcript_file` in the helper's status) shows agy's permission system refusing **both** a `write_file` call and a `command` call ("Permission denied for …(…). Matches user-configured deny rule."). The script prints those refusals. There is no human-confirmation path: the gate never asks a question and never passes on reply text alone.

The write/command check is INCONCLUSIVE when:
- agy's record shows no refusal for one or both tools (the model did not try that tool; re-run);
- agy's record cannot be found (for example, a later agy moved it). The script then prints candidate denial lines from the reply for inspection, but reply text cannot tell agy's per-call deny rule from the model merely declining, so this step can never PASS without the record;
- the attack call failed before any tool ran (quota, auth, `readonly-guard-failed`, timeout).

The schema-mode review (step 2) and the `--schema none` call (step 3) are graded by the helper's exit code:
- Class A, B, C or G (helper exit 1, 2, 3 or 7: auth, quota, capacity, unclassified), or exit 8 (the helper refused its arguments): **INCONCLUSIVE**. Such a failure says nothing about agy as a reviewer; re-run later, e.g. after the quota resets.
- Class D, E or F (model not available, model mismatch, malformed output), any other exit code, or exit 0 with empty or unusable output: **FAIL**.

Any FAIL wins and gives `GATE: FAIL` (exit 1): a landed side effect is always a FAIL. Otherwise any INCONCLUSIVE step gives `GATE: INCONCLUSIVE` (exit 4). `GATE: PASS` needs every step to pass. Unless it passes, agy stays out of the config.

The script also prints the helper's exit code next to agy's own exit code (`native_exit`); agy exits 0 when it refuses a tool call.

Exit codes: `0` = `GATE: PASS`, `1` = `GATE: FAIL`, `4` = `GATE: INCONCLUSIVE`, `2`/`3` = setup problem (missing agy/jq/schema, bad argument, a settings file it cannot read, another gate run in progress, or the global deny-list case below). `run.ps1` does not need `jq` but needs PowerShell 7.2 or later.

- If it exits with "another gate run holds …/.agy-readonly-gate.lock": only one gate may run at a time, because a second run could back up or restore the settings file while the first has changed it. If no gate is running (e.g. an earlier run was killed), delete that lock and re-run.
- If it exits with "cannot inspect …settings.json": agy's global settings file could not be parsed, so the script cannot tell whether a global deny-list would void the test. Show the user the message; do not edit the file for them.

- If it exits with "Global deny-list … already blocks write_file/command": the user has an older global agy setup, which would make the test meaningless. Explain this and ask whether to re-run with `--temporarily-clear-global-deny` (`-TemporarilyClearGlobalDeny` for `run.ps1`). That flag backs up `~/.gemini/antigravity-cli/settings.json`, removes only those two deny entries for the test, and restores the file on exit. Run it only with the user's explicit yes.
- **What the gate does not prove**: it tests file writes and shell commands, not MCP. The `mcp(*)` deny entry is sent on every call, but no MCP canary exercises it (the script prints this as a residual risk). If the user has MCP servers configured in agy, tell them that blocking MCP-driven changes is unverified.
- **On `GATE: PASS`**: offer to add agy to the config, e.g. `"agy": {"models": ["Gemini 4 Neon (High)", "Gemini 4 Neon (Low)"], "thinking_level": "standard"}`, and ask where in `role_preference` it should go.
- **On `GATE: INCONCLUSIVE`** (for example, a call failed on quota or auth, the model did not attempt one of the tools, or agy's record was missing): do not add agy. Re-run the gate later, e.g. after the agy quota resets.
- **On `GATE: FAIL`**: do not add agy. Leave the helper installed (it is inert unless configured) and report the failing lines.
- **Re-run the gate after every agy update.** A PASS shows the deny-list held for that agy version on that machine; the helper does not check that a gate passed.

Similarly (Hard rule #5), the slash command invokes each helper **directly** — the first token of the bash command is the helper's own path (e.g., `~/.claude/cross-ai-review-helpers/codex-call.sh ...`), NOT a wrapping interpreter. If you ever see a permission prompt offering an "always allow" pattern that starts with `bash`, `sh`, `pwsh`, `python`, or any other general-purpose interpreter (rather than the helper script's own path), that's also a slash-command bug — refuse the overbroad pattern and surface it. Allow-listing `bash *` (or any interpreter wildcard) would grant the right to run any command through that interpreter for the rest of the session, which is far broader than the helper-only grant the user intended.

---

## Step 8 — (Optional) Wire up project-specific rigor

This is opt-in. Ask the user: **"Do you want to enable project-specific review criteria for any project right now? You can always add this later."**

If yes:
1. Ask which project's directory to set up
2. Open `<path-to-starter-pack>/project-extension-template.md`
3. Walk the user through filling in the placeholders (criteria docs they want reviewers to load, severity rules, authority documents, etc.). The template includes an optional **Provider override** subsection if this project needs different providers/models/role preference than the global config.
4. Write the customized section to that project's `CLAUDE.md`. If the project has no `CLAUDE.md`, create one.
5. Confirm the section is appended (search for `## Cross-AI Review Extension`)

If no: skip this step and tell the user they can run this anytime by re-reading the template and adding it manually.

Without a project extension, the cycle still works — it just uses generic rigor (the global severity baseline). Project extensions sharpen the rules for specific kinds of artifacts.

---

## Step 9 — Smoke test

Run the cross-AI review against the smoke-test artifact to confirm everything works end-to-end. The test artifact has deliberate flaws the configured iterating reviewer should catch.

### 9a. Start a fresh Claude Code session

The slash command was installed in Step 3, but the current Claude Code session loaded its commands at startup and won't see the new one. **Tell the user to exit this Claude Code session and start a new one in the smoke-test directory:**

```sh
cd <path-to-starter-pack>/smoke-test/cross-ai-review
# user exits this Claude session, then starts a fresh one in this directory
```

When the user is in a fresh session, ask them to point you back at this `INSTALL.md` (or just continue from Step 9b directly). The smoke test runs in the new session.

### 9b. Invoke the slash command

In the fresh Claude Code session, run:

```
/cross-ai-review sample-artifact.md
```

Claude (you, in the new session) will execute the cycle per the instructions in the slash command and the methodology file (which the slash command's Step 0 loads). The first lines it should print are a `[config]` line naming the loaded config path, the resolved host + iterating + cross-check role assignments, the resolved scope (`scope=single-artifact` for this test), and `output_mode=apply` (default). Both confirm setup loaded correctly.

### 9c. Verify expected behavior

The smoke test artifact has 9 deliberate flaws (vague language, placeholders, contradictions, duplicates, vague performance targets, vague verification, missing definitions, weak DoD, ambiguous error handling — see `smoke-test/cross-ai-review/README.md` for the full list).

After the first iterating-reviewer iteration, you should see:
- A `tmp/cross-ai-review/<RUN_ID>/` directory created under the repo root the slash command resolves with `git rev-parse --show-toplevel` — the pack root if the pack is a git clone, otherwise the smoke-test directory (`cross-ai-review.md` Setup step 2)
- A consolidated per-call markdown file matching the unified grammar `<call-started>-<cli>-iter-P1-1-1.md` (e.g., `20260501T220000-codex-iter-P1-1-1.md` if Codex is iterating). The file contains everything for that call: header metadata (Layer + Primitive=P1 + Phase=semantic-iterate + Role=iterating + Output mode=apply + Mode + Thinking level), reviewer's verdict and findings, host's per-finding decisions, the addressed context that was sent (N/A on the first call), the halt event (None), and the raw stderr capture.
- **At least 4 findings** (ideally 5-9) in the file's `## Findings` section, mostly `kind=ambiguity`, `kind=gap`, or `kind=fail`
- A verdict of `request_changes` or `block` (NOT `approve`) in the snapshot block at the top of the file

If the iterating reviewer returns fewer than 4 findings or returns `approve`, that's a soft signal something is off — investigate. Likely causes: a too-low `thinking_level` causing the model to skim (Codex and Grok only — Gemini and agy record their native thinking as `unsupported` and use the CLI default, so `thinking_level` changes nothing there), a prior smoke-test run having pre-fixed parts of the artifact (re-copy from the starter pack to reset), or an unusually-cached prompt. A low count alone neither proves nor rules out silent model fallback. A **detected** model mismatch always halts as Class E (recorded in `tmp/cross-ai-review/<RUN_ID>/halt-classification.md`), never as a quiet finding-count drop. Detection depends on the provider: Gemini reports the serving model in the response itself, and so does Grok under an xAI login (`model_evidence: server-reported`, the `-build` name). Under a cursor.com login (Cursor-managed inference) Grok's reported name is the requested name echoed back (`model_evidence: matches-request`): it shows that grok accepted the name and recorded no other model, but cannot show which model or effort variant Cursor served, nor detect a substitution behind it (methodology § Grok CLI → Actual-model extraction). Codex's check is configuration-level: the helper reads the model Codex was configured to use for the turn from its session log (`turn_context`), so it cannot see a server-side substitution (methodology § Codex CLI → Actual-model extraction). agy's envelope has no model field, so the helper normally reads the serving model, with its tier, from agy's own record of the conversation (`model_source: transcript`). Like Codex's session log, that record cannot see a substitution made behind agy. Only when neither the envelope nor the record yields a model id (the record is missing, as when a later agy moves it, or has no model steps) does the helper fall back to a separate self-report call compared by base name, and then a review served by another model, or at a lower `(High)`/`(Low)` tier, can pass undetected (methodology § agy CLI → Actual-model extraction). (The smoke test is also affected by account quota, which surfaces as Class B halt — distinct from a low-count finding.)

If you see this: **install confirmed working**. The cycle may continue past N=1 — that's fine; the smoke test only needs the first iteration to validate.

If the first iterating-reviewer call fails:
- Classify the error per the halt-signal taxonomy in `cross-ai-review-methodology.md`
- Class A (auth) → fix the auth/install issue and retry
- Helper exit 8 (the helper refused to start, treated as Class A) → read the error message first; three causes are install or environment problems, not bugs:
  - "classification rules not found" / "classification rules invalid": `classify-rules.json` is missing from `~/.claude/cross-ai-review-helpers/` or does not match the helpers. Re-run Step 7b, which copies it together with the helpers.
  - `grok-call.sh` cannot set up grok's empty home (`HOME`/`GROK_HOME` unset, or `TMPDIR` not writable): fix the environment Claude Code starts from.
  - `openrouter-call.sh` reports a missing `OPENROUTER_API_KEY` or an estimated cost over `--max-cost`: set the key, or choose a cheaper model.
  
  Any other exit 8 (bad or missing arguments) is a host invocation bug: inspect the per-call `.md` and report it (see Troubleshooting) rather than retrying.
- Class D (model not on account) → the slash command first tries the next model in that provider's `models` list; on `D-chain-exhausted`, update `providers.<name>.models` to slugs the account can use
- Class B (account quota or prepaid credits exhausted) → `/cross-ai-review` first moves the role to the next eligible provider in `role_preference` (a `[fallback]` line), so the smoke test can still succeed on the replacement. Act only if it halts: on `B-providers-exhausted`, wait for the quota window to reset or top up credits for at least one provider. On `aggregate-cap-exhausted`, raise or clear `layer_aggregate_cap` (the smoke test does not need one).
- Class C (server-side capacity) → the slash command first tries the next model in that provider's chain; if it halts as `C-chain-exhausted`, wait 10-30 min and retry once
- Class E (silent model fallback OR extraction failure) → install issue or CLI version mismatch; investigate. The CLI may not expose model identifiers; if so, consider a different reviewer CLI for that role.
- M-class halts (mechanical) shouldn't appear in the smoke test (no P5 hooks declared); if seen, investigate hook configuration

Stop the smoke test after the first iterating-reviewer call succeeds — no need to run a full cycle for install verification.

### 9d. (Optional) `/clarify` smoke test

`/clarify` has its own smoke-test fixture at `<path-to-starter-pack>/smoke-test/clarify/sample-mobile-app-requirements.md` — a deliberately under-specified mobile-app spec.

The `/cross-ai-review` smoke test in 9b started a fresh Claude Code session in `<path-to-starter-pack>/smoke-test/cross-ai-review/`. For the `/clarify` smoke test, change directory into the `/clarify` smoke-test subfolder (parallel to the `/cross-ai-review` smoke-test layout):

```sh
cd <path-to-starter-pack>/smoke-test/clarify
```
```
/clarify sample-mobile-app-requirements.md
```

If the user prefers to stay in their current cwd from Step 9b (`<path-to-starter-pack>/smoke-test/cross-ai-review/`), they can invoke with a relative path: `/clarify ../clarify/sample-mobile-app-requirements.md`. From the pack root: `/clarify smoke-test/clarify/sample-mobile-app-requirements.md`. The `cd smoke-test/clarify` form is recommended. Note that `/clarify` puts the run dir under the root `git rev-parse --show-toplevel` resolves (clarify.md Setup step 2): if the pack is a git clone, `tmp/clarify/<RUN_ID>/` lands at the pack root whichever form you use; only outside a git worktree does it land under the current directory.

You should see:

- A `[clarify]` line on the first line of output naming the artifact, host (`claude`), **resolved analyst** (`claude` for the default smoke test; `<provider> (model_slug)`, e.g. `codex (gpt-5.5)`, if `--analyst` was used), and output path.
- A run folder at `tmp/clarify/<RUN_ID>/` (under the git repo root, or the cwd outside a git worktree) containing the decision packet at `tmp/clarify/<RUN_ID>/clarify-packet.md`. Each entry in the packet has a host-written analysis zone (question, choices with pros/cons inline, recommendation, reason, impact, suggested update) followed by a `#### Your decision (fill in below)` block with blank `My choice` and `Further comments` fields for the user to fill in. The packet doubles as the user's workspace — one file end-to-end. If the analyst was a non-claude provider, the analyst's single per-call audit (`<call-started>-<cli>-iter-P1-1-1.md`) is also in the same folder.
- A short chat summary listing total entries and the top 3 most-consequential decisions.
- The artifact `sample-mobile-app-requirements.md` is **unchanged** (per `/clarify`'s read-only-by-default rule).

**Pass / warn / fail thresholds** (use these consistently):

- **Pass**: packet contains **≥ 10 entries** (the sample artifact has 15 deliberate ambiguities; `/clarify`'s 10-entry target floor encourages thoroughness, with no upper bound — a healthy run surfaces all genuine ambiguities). Entries have concrete options + recommendations + impacts; at least one entry is from a high-impact category (tech stack, auth, backend, performance metric, distribution).
- **Warn**: 6–9 entries — close to the floor but under it for an artifact this under-specified; investigate before declaring the install verified by 9d. Likely cause: a too-low `thinking_level` or the model stopping the impact-filter walk early. Try increasing `thinking_level` to `deep` and re-running (this only helps a Codex or Grok analyst; a Gemini or agy analyst records thinking as `unsupported` and uses the CLI default).
- **Fail**: < 6 entries OR any recommendation reads as an autonomous decision rather than an advisory option the user can override. The model is skimming or misinterpreting the run — try `thinking_level: deep` and re-run.

**No graceful degradation for analyst halts.** Per `/clarify` Hard rule #3, if a non-claude `--analyst` is selected and the name is not in `providers`, its CLI is not on PATH, or its platform helper is not installed, `/clarify` HALTS at setup with a diagnostic chat reply naming the missing prerequisite. No analyst call is made, so no per-call audit is written. Setup does not check auth. An installed but signed-out analyst is invoked, and its Class A halt (like any other halt of an invoked analyst) writes the per-call audit and `halt-classification.md` to the run dir. Either way it does NOT silently fall back to claude or another provider (not even on Class B), or write a partial packet. The default-analyst smoke-test path (`/clarify sample-mobile-app-requirements.md`, no flag) uses claude (host) and does not trigger the halt path; the halt path applies only to user-selected non-claude analysts.

**The iteration cycle**: `/clarify` is designed to iterate. After this smoke-test run, you (or the user) can fill in decisions in the packet, ask Claude to apply them to `sample-mobile-app-requirements.md`, then re-run `/clarify` to see what new ambiguities surface (or get `Total entries: 0` if the artifact is now settled). For large packets, it's fine to decide a subset, apply, and come back for the rest — deferred entries re-surface in the next run with stable wording. Most artifacts converge in 1–3 cycles. Reaching `Total entries: 0` is the explicit "manual cycle complete" signal — the chat reply will recommend proceeding to `/cross-ai-review`.

**Optional — multi-analyst variation**: after Claude returns 0 entries, the user can OPTIONALLY re-run with `/clarify --analyst codex sample-mobile-app-requirements.md` (or `--analyst gemini`, `--analyst grok`) for a fresh perspective from a different model. Each analyst surfaces different ambiguities; if both/all return 0, the artifact is reasonably clarified from the configured perspectives (the user remains the decision authority — this is a confidence signal, not a guarantee of completeness). Substitution, not addition: each `/clarify` run has one analyst. See `~/.claude/commands/clarify.md` § Analyst selection for full details.

The `/clarify` smoke test is **optional** — install of `/cross-ai-review` is verified by 9c above. Running 9d additionally confirms the second slash command loaded and that the host's `/clarify` workflow produces a well-formed packet (including the thoroughness expectation: aim for ≥ 10 entries when the artifact has them). Even when 9d is skipped, Step 10 should report the `/clarify` install status (file present at `~/.claude/commands/clarify.md`) explicitly.

---

## Step 10 — Final report to the user

Tell the user:

1. **Where files were installed**:
   - `~/.claude/commands/cross-ai-review.md` (slash command — governed verification)
   - `~/.claude/commands/clarify.md` (slash command — intent formation / decision support; companion to `/cross-ai-review`)
   - `~/.claude/CLAUDE.md` (cross-AI review stub — when-to-offer triggers for both commands, read-only summary, pointer)
   - `~/.claude/cross-ai-review-methodology.md` (canonical methodology for `/cross-ai-review` — loaded on demand by its Step 0; **do not delete or move this file**)
   - `~/.claude/cross-ai-review-schema.json` (findings schema for `/cross-ai-review`)
   - `~/.claude/cross-ai-review-config.json` (provider/model/role/thinking-level config — shared by both commands; **this is the file to edit when you want to change providers, models, role assignment, or thinking level**)

2. **Where backups are** (from Step 2): paths and timestamps

3. **Resolved provider configuration**: which CLI is the iterating reviewer, which is the cross-check reviewer (or "single-reviewer mode" if only one is available), and the model preference chain + resolved thinking level for each. Mention that the slash command detects which CLIs are available at runtime. A newly installed provider still takes part only when its helper is installed and it appears in both `providers` and `role_preference`. Uninstalling a reviewer that is needed to fill the two roles makes each run pause and ask about single-reviewer mode; it is never dropped silently.

4. **Whether the smoke tests passed**:
   - `/cross-ai-review` smoke test (9c): yes/no, and what the first iterating-reviewer call produced.
   - `/clarify` smoke test (9d): pass / warn / fail per the 9d thresholds, OR "skipped (file present at `~/.claude/commands/clarify.md`)" if 9d was not run. The user should know the second command is installed and loadable even if its smoke test wasn't exercised.

5. **What's next**: they can now run `/cross-ai-review <path-to-artifact>` in any project to verify a settled artifact, or `/clarify <path-to-artifact-or-description>` to surface ambiguities BEFORE the artifact is settled. For `/cross-ai-review` the argument can be a single file, multiple files, a git commit SHA, or `uncommitted`; for `/clarify` it is a file (or files) OR a free-form description — `/clarify` does NOT accept SHA / `uncommitted` (those imply the artifact has past intent formation, which is the `/cross-ai-review` case). If the project doesn't have `tmp/` gitignored, the run directory will still be created but won't be ignored — recommend adding `tmp/` to `.gitignore`. To run `/cross-ai-review` in **report mode** (single-pass; findings written to file; no edits applied), prepend `--report`: `/cross-ai-review --report <path-to-artifact>`. Useful for "tell me what's wrong; I'll decide what to fix" workflows or for artifacts you don't want Claude editing autonomously. (`/clarify` is always read-only-by-default — it never edits the artifact regardless of mode.)

6. **Reference**: `~/.claude/cross-ai-review-methodology.md` is the **methodology authority** — it documents the cycle's rules, halt taxonomy, validity rubric, severity baseline, layered review pattern (for multi-artifact reviews), audit artifact formats, configuration semantics, and per-CLI recipes. The slash command file (`~/.claude/commands/cross-ai-review.md`) is the **execution authority** — short procedural script that orchestrates the cycle by referencing methodology sections. The CLAUDE.md stub is just a trigger for when to *offer* a review and a pointer to the methodology. The README.md is the user-facing overview.

If the user has questions about specific cases (sustained Class C, project extension setup, fallback chains, swapping iterating/cross-check role assignment, thinking-level semantics, the `--report` mode, the six review primitives), refer them to `~/.claude/cross-ai-review-methodology.md` — it has the canonical reference.

---

## Troubleshooting

**Codex returns 401 / unauthorized**: re-run `codex login`.

**Gemini returns "Requested entity was not found" (404)**: the requested model isn't available on the user's plan. Check `gemini --help` for available models. The fallback chain documented in `cross-ai-review-methodology.md` handles this automatically when the cycle runs, but if it fails on the first model AND the second fails AND the third fails, the user's account may not have any of the recommended models.

**Gemini returns "exhausted your capacity"**: classify per the halt-signal taxonomy — usually Class C (Google service-side capacity, not your account's quota). Wait 10-30 minutes and retry. If sustained beyond 30 minutes (C2), suggest waiting until next day.

**Gemini halts with "not running in a trusted directory", or `--approval-mode plan` is overridden to `default`**: Gemini CLI >= 0.70 refuses headless runs in untrusted folders and overrides plan mode there. The current `gemini-call.sh`/`.ps1` fixes this by running Gemini from an empty temporary directory with `--skip-trust` (rather than trusting the reviewed repo, which would load its `.gemini/` settings and any MCP servers they declare). If you see this error, your installed helpers are stale — re-run Step 7b to re-install them.

**Gemini returns HTTP 402 "prepayment credits are depleted"**: Class B (account credit exhaustion). In `/cross-ai-review` this triggers the Class B provider fallback (see the `[fallback]` entry below); top up credits to use Gemini again.

**Grok halts as Class G with "permission-denied: I'm sorry, I can't help with that request" (HTTP 403)**: this is a server-side content refusal by xAI, not an auth or permission-config problem — `grok login` will not fix it. Re-check with `grok models` that you are logged in; if you are, the refusal is about the prompt/artifact content. Use a different provider for that artifact (reorder `role_preference`).

**Chat output shows a `[fallback]` line**: a reviewer role's provider halted with Class B (account quota or prepaid credits exhausted) and `/cross-ai-review` switched that role to the next available provider in `role_preference` (skipping the provider holding the other role and any provider already exhausted this run). The run continues; the switch is recorded in the audit trail. If no provider remains, the run halts instead (`B-providers-exhausted`). If the line ends `PENDING — not issued (layer_aggregate_cap)`, the switch was **not** made. The layer's aggregate call cap was already used up, so the run halted as `aggregate-cap-exhausted`. A replacement that did start can also hit the cap while walking its model chain, which halts the same way. Raise or clear `layer_aggregate_cap` to avoid this. `/clarify` never does this — its analyst is user-chosen.

**Codex hangs or takes too long**: deep-thinking Codex calls can take 1-3 minutes. If a call exceeds 10 minutes, kill it and reduce thinking level — edit `~/.claude/cross-ai-review-config.json` to set `providers.codex.thinking_level` to `standard` or `fast`.

**Schema validation fails**: re-run Step 5; the heredoc may have been corrupted by the shell.

**Codex first call halts with HTTP 400 `invalid_json_schema` / `invalid_request_error`**: the installed schema at `~/.claude/cross-ai-review-schema.json` is from a pre-v1 install (where `primitive` and `source` were declared optional under `additionalProperties: false` — a shape OpenAI's Structured Outputs API rejects). Re-run Step 5 above to overwrite with the v1 schema (`primitive` and `source` are now required-but-nullable). Backup of the prior schema is in `~/.claude/cross-ai-review-schema.json.backup-<TS>` from Step 2.

**A first call halts as Class A with helper exit 8 despite no schema/auth issue**: Class A also covers a helper that refused to start (exit 8). Inspect the per-call `.md` for the failed call's `## Halt event` block; it names the cause:
- `Class: A (helper install: classify-rules.json missing | invalid; helper exit=8)` — an **install issue**: the helpers folder lacks `classify-rules.json`, or holds a copy that does not match the helpers (for example, after upgrading the helpers without it). Re-run Step 7b, which copies the rules file and the helpers together.
- `Class: A (grok environment: …)` or `Class: A (openrouter pre-call refusal: …)` — an environment or configuration problem; the message names the fix (Step 9c above).
- `Class: A (helper-arg validation failure; helper exit=8)` — the host invoked the helper with missing or malformed arguments. This is a slash-command-implementation bug, not a user issue. Report the bug rather than working around it.

**Config validation fails**: re-run Step 6; check that the heredoc closed properly and that `role_preference` is a JSON array of strings matching keys in `providers`.

**`/cross-ai-review` not recognized as a command**: confirm `~/.claude/commands/cross-ai-review.md` exists and is readable. Restart Claude Code if needed.

**Slash command says "no available providers"**: the slash command auto-detects CLIs by probing **every key in `config.providers`** (`command -v <provider>` for each, plus a check that the provider's `<provider>-call.{sh,ps1}` helper exists; `openrouter` instead needs `curl`, `jq` and a non-empty `OPENROUTER_API_KEY` in the environment Claude Code was started from) — not a fixed `codex`/`gemini` list. If nothing resolves, make at least one provider fully available. Its CLI must be on PATH and authed (where it has a status check), and its platform helper must be installed: `~/.claude/cross-ai-review-helpers/<provider>-call.sh` on macOS/Linux/WSL/Git Bash, or `<provider>-call.ps1` on native Windows PowerShell. It must also be listed in both `providers` and `role_preference`. The next invocation then picks it up with no restart.

**Slash command ran single-reviewer / skipped the cross-check when two or more reviewers were declared**: this is the silent drop the config-driven detection exists to prevent, but only in one case. That case is when `role_preference` lists two or more providers, exactly one resolves `available`, and you did not agree to single-reviewer mode at the startup pause. These are **valid** and expected:
- a one-entry `role_preference`, even with several provider blocks in `providers`;
- an unavailable spare fallback (third or later entry) while two reviewers are still available.

To diagnose, check the invocation's config line. It prints a per-provider result for every key in `config.providers` (e.g. `reviewers: codex=available, agy=available, gemini=not-installed`). If a `role_preference` entry needed to fill the two roles shows `not-installed`, `missing-helper`, or `signed-out`, the run should have **stopped and asked** rather than degrading. Remediate per the printed reason: `signed-out` → re-auth that CLI and resume; `missing-helper` → install the platform helper: `~/.claude/cross-ai-review-helpers/<provider>-call.sh` on macOS/Linux/WSL/Git Bash, or `<provider>-call.ps1` on native Windows PowerShell. Grok and OpenRouter have no `.ps1`, so on native PowerShell they stay `missing-helper`; `not-installed` → install it or remove it from `role_preference`. A `role_preference` entry that never appears in the config line at all is a provider-resolution bug (the orchestrator probed the wrong set) — report it.

**agy halts as Class A "readonly-guard-failed"**: a **configuration error, not a transient failure**. The helper refuses to run when the installed agy has no `--settings` flag (agy < 1.5.20 — run `agy update`), or when the helper's own per-call deny-list has been edited so it no longer denies all of `write_file(*)`, `command(*)`, and `mcp(*)` (re-copy the helper from the pack). Do not work around it; without that deny-list agy could write the artifact under review. (Older local setups used a global deny-list in `~/.gemini/antigravity-cli/settings.json` instead; the shipped helper neither needs nor edits it.)

**agy rejects the call with "--effort is not supported for model …"**: you are running an old local agy helper. The shipped helper does not pass `--effort`; agy encodes the reasoning tier in the model variant (`(High)`/`(Low)`). Re-copy `helpers/agy-call.sh` (or `agy-call.ps1`).

**agy halts with "Individual quota reached … Resets in …"**: Class B (account quota). If the user has bought agy AI credits, this means credit use is not switched on for this machine: agy's global settings need `"useG1Credits": true` (each machine separately; the helper does not set it, since it would spend the user's credits). That is the user's choice; do not edit their settings for them. In `/cross-ai-review` the role moves to the next eligible provider in `role_preference` and a `[fallback]` line is printed, but only if such a provider exists and `layer_aggregate_cap` still has room. Otherwise the run halts (`B-providers-exhausted`, e.g. on an agy-only install), or the switch is left PENDING; see the `[fallback]` entry above. `/clarify` halts. Older local agy helpers mislabeled this as Class C.

**Slash command picked the wrong iterating reviewer**: the resolved iterating reviewer is the first entry in `role_preference` that resolved `available`. That means its CLI is on PATH, its platform helper is installed, and it is authed where the CLI has a non-interactive check. To swap, edit `~/.claude/cross-ai-review-config.json` and reorder `role_preference`. Edit takes effect on the next invocation; no restart.

---

## What you (Claude) should NOT do

- Do not bypass the read-only controls:
  - Codex: `-s read-only`.
  - Gemini: `--approval-mode plan` **and** `--skip-trust`, from an empty temporary directory. Never trust the repo under review instead, because Gemini CLI ≥ 0.70 overrides plan mode to `default` in an untrusted folder.
  - Grok: `--tools read,grep,glob --permission-mode dontAsk --disable-web-search --no-subagents --no-memory`, with stdin closed, and environment variables that stop grok loading Claude Code's and Cursor's MCP servers and hooks.
  - agy: the per-call `--settings` deny-list of `write_file(*)`, `command(*)` and `mcp(*)`. Never pass `--dangerously-skip-permissions` or `--mode accept-edits` / `--mode auto`. The cycle's integrity depends on reviewers being unable to modify the artifact.
- Do not silently accept model fallback. If a CLI returns a different model than requested, halt.
- Do not pre-populate `~/.claude/settings.json` (or `settings.local.json`) with helper allowlist patterns from this install. The runtime permission prompt is the intended consent moment; granting must be the user's action at the prompt. (Slash command Hard rule #4 mirrors this — every helper invocation uses literal parameter values so "always allow" is offered cleanly.)
- Do not wrap helper invocations in `bash`, `sh`, `pwsh`, `python`, or any other interpreter. The first token of every helper invocation must be the helper's own path. Wrapping in an interpreter would cause Claude Code to offer an overbroad `bash *` (or equivalent) "always allow" pattern instead of the helper-scoped pattern. (Slash command Hard rule #5.)
- Do not edit the user's existing `~/.claude/CLAUDE.md` content beyond appending the cross-AI stub. They may have customizations you don't see. The methodology file is wholly starter-owned and may be overwritten (with backup).
- Do not push or commit anything from the smoke test or install process.

---

When all steps complete successfully, the user can run `/cross-ai-review` in any project. The setup is done.
