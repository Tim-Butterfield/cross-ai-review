# cross-ai-review

A self-contained starter pack for **two complementary Claude Code slash commands**.

**Why it exists.** One model reviewing its own work, or another model's, misses things that a model from a different vendor catches. This pack has Claude Code send an artifact to reviewers from other vendors, keeps those reviewers read-only, has Claude judge every finding before anything changes, and writes an audit trail of every call and decision.

- **`/cross-ai-review`** — the main workflow. An autonomous review cycle where two CLI-based AI reviewers (any two of OpenAI's Codex, xAI's Grok, and Google's models through the Gemini CLI, which stops working in January 2027, or its successor agy once agy's read-only gate passes; OpenRouter's API is an optional paid fallback) evaluate a settled artifact against its declared upstream authority, and Claude Code (the agent reading this) judges each finding's validity and applies the valid ones (apply mode) or records them (report mode).
- **`/clarify`** — the companion. Surfaces ambiguities, missing decisions, hidden assumptions, and unresolved tradeoffs in an artifact BEFORE it is settled — output is a decision packet for the user, not edits. Claude is the host (always orchestrates and applies decisions). The **analyst** — the entity that surfaces ambiguities — defaults to Claude, with `--analyst <provider>` (any configured provider with an installed helper — e.g. `codex`, `gemini`, `grok`) available as alternative single-analyst-per-run substitutions for a fresh perspective.

The two commands share the same provider config and reviewer helpers but serve **different stages of artifact maturity**:

> Use `/clarify` for **intent formation and human decision support**.
>
> Use `/cross-ai-review` for **governed verification against declared intent**.

Together they harden artifacts at both ends: `/clarify` makes the intent deliberate before work begins; `/cross-ai-review` verifies the work matches the intent before declaring done.

A single artifact needs no separate authority document: `/cross-ai-review` then checks it for internal consistency. For a set of documents, it checks each against the documents it derives from (see "Multi-artifact reviews" below).

## What this pack contains

| File | Purpose |
|---|---|
| `README.md` | This file — user orientation |
| `INSTALL.md` | **Claude-readable install instructions** — open Claude Code, point it at this file |
| `CHANGELOG.md` | Release history and upgrade notes |
| `cross-ai-review-claude-section.md` | **CLAUDE.md stub** (~4k chars) — installed/merged into `~/.claude/CLAUDE.md`. Always-loaded. Contains the when-to-offer trigger, a one-paragraph read-only + output-modes summary, and a pointer to the methodology file. |
| `cross-ai-review-methodology.md` | **Methodology authority** (~233k chars, methodology v1) — installed to `~/.claude/cross-ai-review-methodology.md`. Loaded on demand by the slash command's Step 0, NOT auto-loaded into every Claude session. Defines the cycle's rules, formats, halt taxonomy, validity rubric, severity baseline, layered review pattern, six review primitives (P1-P6), pipeline structure (mechanical-pre → semantic → mechanical-post), output modes (apply / report), thinking levels, audit artifact formats, and per-CLI recipes. |
| `cross-ai-review.md` | **Execution authority for `/cross-ai-review`** — the slash command (installed to `~/.claude/commands/`). Orchestrates the cycle following the methodology, which it loads as Step 0 of every invocation. |
| `clarify.md` | **Execution authority for `/clarify`** — the companion slash command (installed to `~/.claude/commands/`). Self-contained: hard rules + workflow + decision-packet format are inline in this file. Reuses `~/.claude/cross-ai-review-config.json` and the helper scripts when the analyst is a non-claude provider (per `--analyst` flag). |
| `cross-ai-review-config.example.json` | Example provider/model/role config (installed to `~/.claude/cross-ai-review-config.json`). Shared by both `/cross-ai-review` and `/clarify`. |
| `project-extension-template.md` | Optional per-project rigor extension template for `/cross-ai-review` (project-specific severity rules, evaluation criteria, layered DAG / peer-mode scope declaration, P3-P6 primitive declarations, etc.). Not used by `/clarify`. |
| `helpers/` | Wrapper scripts for reviewer CLIs — `.sh` (bash) and `.ps1` (PowerShell 7+ / `pwsh` — not Windows PowerShell 5.1) versions of `codex-call`, `gemini-call` and the gated `agy-call`, plus `grok-call.sh` and the OpenRouter API helper `openrouter-call.sh` (both bash only for now). INSTALL.md detects platform and copies the matching set to `~/.claude/cross-ai-review-helpers/`. Reduces per-call permission-prompt friction. Used by `/cross-ai-review` (always; for the iterating + cross-check + verify reviewers) and by `/clarify` (when the analyst is a non-claude provider). `helpers/README.md` documents the helper interface, exit codes and per-provider behaviour. |
| `helpers/classify-rules.json` | The halt-classification rules (which error text or HTTP status means which halt class, per provider), read by every helper in both shells. **Required**: install it next to the helpers (INSTALL.md Step 7b); a helper without it, or with an invalid copy, refuses to run (exit 8). |
| `smoke-test/` | Install-verification fixtures, with parallel subfolders per command. `smoke-test/cross-ai-review/sample-artifact.md` is the deliberately-flawed spec for `/cross-ai-review`; `smoke-test/clarify/sample-mobile-app-requirements.md` is the deliberately-under-specified mobile-app spec for `/clarify`. Each subfolder has its own `README.md` with run instructions and pass/warn/fail thresholds. The top-level `smoke-test/README.md` is an index. |
| `smoke-test/agy-readonly-gate/` | The read-only gate for the optional agy reviewer: `run.sh` (bash) and `run.ps1` (PowerShell 7.2+). It must print `GATE: PASS` on a machine before agy is added to the config there (INSTALL.md Step 7d). |
| `examples/` | A case study of one real `/cross-ai-review` run, with private details removed |
| `LICENSE` | MIT |

## Prerequisites

You need:

1. **Claude Code** — installed and able to run slash commands in your target workspace.
2. **At least one** AI provider CLI:
   - **Codex CLI** (OpenAI) — https://github.com/openai/codex. Verify with `codex --version` and `codex login status`.
   - **Gemini CLI** (Google) — https://github.com/google-gemini/gemini-cli. Verify with `gemini --version`. Deprecated by Google; it stops working in January 2027. New installs should use agy (below) for Google models.
   - **Grok CLI** (xAI) — the `grok` command (tested with v1.0.96 and Grok Build 2.0.13). Authenticate with `grok login`; verify with `grok models` (prints "You are logged in" and the available models). Bash platforms only for now (no PowerShell helper yet).
   - _Optional:_ **Antigravity CLI** (`agy` ≥ 1.5.20; macOS, Linux and Windows). Google's successor to the Gemini CLI, which Google has deprecated and which stops working in January 2027; prefer agy for Google models. Its helper enforces read-only per call via agy's session-only `--settings` (your global agy settings are not touched). Run `smoke-test/agy-readonly-gate/run.sh` (or `run.ps1` on native Windows, which needs PowerShell 7.2 or later, not the built-in Windows PowerShell 5.1) once and get `GATE: PASS` before adding agy to your config. agy also runs hooks from the reviewed repository's `.agents/hooks.json`, which the deny-list and gate do not cover, so check for that file before reviewing a repository with agy.

   > **Read-only covers the reviewer model, not hooks.** For every reviewer CLI, the helpers stop the model from writing or running commands, but hooks and MCP servers configured for that CLI itself (and, for agy, in the reviewed repository) still load during a review. Keep them free of anything that writes. See methodology § Read-only is non-negotiable → Known residual risk.
   - _Optional:_ **OpenRouter API** (bash platforms; needs `curl`, `jq` and `OPENROUTER_API_KEY` in the environment). Not a CLI: the helper sends the prompt with no tools, so the model only answers, and every call spends prepaid credit. The example config lists it **last** in `role_preference`, as a fallback for when a CLI reviewer is unavailable or out of quota, but it is never used on its own: when a run would turn to it, Claude stops, shows the current balance, and asks you whether to use it for that run and with what budget. Your answer covers that run only. Two safety stops sit under the approval: a per-call `--max-cost` guard (default 1.00 USD), which refuses a call whose *estimated* worst-case cost is higher (an estimate, not a hard cap: reasoning tokens can push the billed cost above it), and a balance floor (`min_balance_usd`, default 5.00) below which no call is made.

Using at least two providers is recommended (true cross-AI review needs two reviewers); one works in single-reviewer mode (degraded but still useful — see methodology § Configuration → Single-reviewer mode degradation for what's preserved and what's skipped). A fallback exists only when a provider besides the two role holders resolved available at startup. If an earlier `role_preference` entry is unavailable, a later entry fills its role and is not a spare. If no other eligible provider remains, a Class B halt then stops the run as `B-providers-exhausted` (see below).

### Reviewer selection

Reviewer selection is **config-driven only** — there is no per-run reviewer flag. In `~/.claude/cross-ai-review-config.json`, `role_preference` lists providers in order: the first available one is the iterating reviewer, the next is the cross-check reviewer, and any later entries are fallbacks. Each provider block's `models` list is that provider's model preference chain.

If a reviewer halts mid-run with **Class B** (account quota or prepaid-credit exhaustion), `/cross-ai-review` moves that role to the next provider in `role_preference` that resolved available at startup (skipping the provider holding the other role and any provider that already hit Class B this run), prints a `[fallback]` line, and continues, as long as the optional `layer_aggregate_cap` still leaves room for the replacement call. If no provider remains, it halts. If the cap is already used up, it prints `[fallback] … PENDING — not issued (layer_aggregate_cap)` and halts. Other halt classes keep their own policies: C (capacity) and D (model not on account) try the next model in the same provider's `models` list, F (suspected transient) gets one retry, and A (auth), E (silent model fallback) and G (unclassified) stop the run. `/clarify` never falls back — its analyst is the one you chose.

Each provider's billing terms and model availability change over time and vary by region — check OpenAI's, Google's, and xAI's documentation. The cycle is billing-model-agnostic: it just needs your account to be able to invoke the configured models.

`jq` is **required** on bash platforms for every helper (Codex, Gemini, Grok, agy, OpenRouter) and the agy gate (a native Windows PowerShell install can skip it; that install needs PowerShell 7+ (`pwsh`), since the `.ps1` helpers declare `#Requires -Version 7.0`). Optional: `ripgrep` / `rg`. Both are installable via Homebrew (macOS), apt/dnf (Linux), or scoop/winget/choco (Windows).

## Install

Open Claude Code in this directory (or any directory) and tell it:

> Read INSTALL.md from this starter pack and execute the install steps. Adapt commands to my platform.

Claude will verify prerequisites, back up existing config, install both slash commands (`/cross-ai-review` and `/clarify`), the CLAUDE.md stub, and the methodology file, write a config file based on what you have installed and your role preference, optionally walk you through the project extension, and run a smoke test.

### Upgrading

Upgrading re-copies files into `~/.claude`; your config file (`~/.claude/cross-ai-review-config.json`) is kept. Per-release details are in [`CHANGELOG.md`](CHANGELOG.md).

- **From v1.1.0 to v1.2.x**: re-run INSTALL.md Step 7b, which now copies `helpers/classify-rules.json` next to the helpers (always copy the two together; a helper without the rules file refuses to run with exit 8). Re-install the two slash commands and the methodology (Steps 3 and 4b), and update the cross-AI section of `~/.claude/CLAUDE.md` with the current stub (Step 4a, which keeps your own customizations); the v1.1.0 stub still says the cycle halts on quota errors, without the provider fallback. Existing configs keep working; to use a new provider (Grok, agy, OpenRouter), add its block and list it in `role_preference` (see `cross-ai-review-config.example.json`; agy only after its gate passes).
- **From v1.2.0 to v1.2.1**: documentation only. No helper, rules file or slash command changed. Re-copying the methodology (Step 4b) updates only its version line; nothing else needs re-installing.

## How to invoke

In any project, after install you have **two slash commands**:

```
/cross-ai-review <path-to-artifact>
/clarify         <path-to-artifact-or-description>
```

For `/cross-ai-review`, the argument can be a single file, multiple files, a git commit SHA, or `uncommitted`. For `/clarify`, the argument is a single file or multiple files OR a free-form description (when the artifact isn't yet written down) PLUS an optional `--analyst <name>` flag (`claude` — the default — or any configured provider with an installed helper, e.g. `codex`, `gemini`, `grok`) selecting which model surfaces the ambiguities. `/clarify` does NOT accept git commit SHAs / `uncommitted` — those are `/cross-ai-review`-only because they imply the artifact has past intent formation.

The first thing each slash command prints is a config line naming the resolved provider configuration. `/cross-ai-review`'s line additionally names the dependency DAG (for multi-artifact reviews); `/clarify`'s line names the resolved analyst (`claude` by default; `<provider> (model_slug)`, e.g. `codex (gpt-5.5)` or `grok (grok-4.7)`, if `--analyst` was used).

## When to use `/clarify` vs `/cross-ai-review`

The two commands serve different stages of artifact maturity. The right command depends on whether the artifact's **intent is settled**:

| If the artifact... | Use | Why |
|---|---|---|
| Is new, under-specified, or you're unsure what to build | **`/clarify`** | Intent isn't settled. Surface ambiguities for the user to decide before any review. |
| Is being designed and you'd silently default major decisions if you started reviewing | **`/clarify`** | Defaulting silently propagates implicit choices as if intentional. |
| Has firm intent and you want to verify correctness | **`/cross-ai-review`** | Intent is settled. Review checks adherence to declared upstream authority. |
| Has been edited since the last review and you're not sure what's drifted | **`/cross-ai-review`** | Detects drift; doesn't second-guess intent. |
| Names what it is but not how to do it (mobile-app spec with no tech stack) | **`/clarify`** | Major architectural decisions aren't documented; downstream consumers will pick silently. |
| Is settled enough that you're ready to ship and want one last look | **`/cross-ai-review`** | The kind of "second-opinion" pass the cycle is built for. |

If you're not sure: try `/clarify` first. If the packet has `Total entries: 0`, the artifact is settled (from this analyst's perspective) and `/cross-ai-review` is the right next step. If the packet has any entries, decide and apply them, then re-run `/clarify` (mandatory after any apply); only when `/clarify` returns 0 entries is the artifact ready for `/cross-ai-review`.

### What `/clarify` outputs

`/clarify` writes a **per-run folder** at `tmp/clarify/<RUN_ID>/` (parallel to `/cross-ai-review`'s `tmp/cross-ai-review/<RUN_ID>/`) containing one file plus optional reviewer audits:

- **`clarify-packet.md`** — the decision packet. **Each entry has two zones:**
  - **Host-written analysis (8 fields)**: question, why it matters, choices (with pros/cons inline under each option), recommendation, reason, impact if left unresolved, suggested artifact update after deciding, source attribution.
  - **User-fill-in `Your decision` block (2 fields)**: `My choice` (the option label the user picks; blank = defer) and `Further comments` (optional notes, follow-up questions for Claude, or dissent from the recommendation).
- **`<call-started>-<cli>-iter-P1-1-1.md`** — per-call analyst audit, present only when a non-claude analyst (`--analyst codex`, `gemini`, `grok`, …) was used (one call per `/clarify` run; substitutive design, not multi-reviewer cross-check). Same filename grammar as `/cross-ai-review`'s per-call files; the `iter` segment reflects that this is the analyst's single surfacing call (not a cross-check phase, which doesn't exist in `/clarify`).

The packet doubles as the user's workspace: read the question + choices + recommendation, fill in `My choice` and (if helpful) `Further comments`, then ask Claude to apply the filled packet to the target artifact. **One file end-to-end** — no separate decisions template to coordinate with.

The packet ends with a **`## Next steps for the user`** section explaining how to read entries, fill in decisions, ask follow-up questions (in chat or via `Further comments`), apply filled decisions, defer entries, and re-run. This makes the run folder self-documenting — a user who closes Claude and comes back later (in a new session, possibly weeks later) has everything they need without the original chat history.

`/clarify` does NOT edit the artifact and does NOT modify the packet's analysis zone after writing it. The user decides; Claude applies the user's recorded decisions to the **target artifact** named in the apply request, leaving the packet itself as a permanent record of what was surfaced and what was chosen.

### The iteration cycle (when to use `/clarify` vs. `/cross-ai-review` in time)

`/clarify` is designed to **iterate** until the artifact's intent is settled. The natural workflow:

1. Run `/clarify <artifact>` → packet with **at least 10 entries** when that many genuine ambiguities exist, and as many more as the impact filter surfaces. There is no upper cap; thoroughness is encouraged. (For small or already-mostly-settled artifacts, the packet may have fewer than 10.)
2. Read the packet, fill in `My choice` per entry, ask follow-up questions if needed, save. For large packets, decide a subset and apply, then come back for the rest.
3. Ask Claude to apply: `Apply my decisions in tmp/clarify/<RUN_ID>/clarify-packet.md to <artifact>`. Claude updates the artifact for entries with `My choice` filled; deferred entries are skipped.
4. **MUST re-run `/clarify`** after any apply (unless the run that triggered the apply already returned `Total entries: 0`). New decisions can surface new downstream ambiguities — e.g., picking "React Native" as the tech stack may surface a new question about navigation library. Skipping the re-run leaves you uncertain whether intent is settled. Each new run gets a fresh folder; deferred entries from prior runs re-surface with stable wording.
5. Iterate steps 2–4 until `/clarify` returns **`Total entries: 0`** ("no questions surfaced — artifact's intent appears settled").
6. Move to `/cross-ai-review <artifact>` for governed verification.

Most artifacts converge in 1–3 cycles. The 0-entries response is the explicit "manual cycle complete (with this analyst)" signal; the user is informed in the chat reply that the artifact is ready either for `/cross-ai-review` or — optionally — for a fresh perspective from another analyst.

### Multi-analyst /clarify (optional)

After Claude (the default analyst) returns 0 entries, you can OPTIONALLY re-run with `--analyst <provider>` (any provider in your config whose CLI and helper are installed) for a different perspective. Each analyst surfaces different ambiguities; running them in sequence can catch things one model alone might miss.

```sh
/clarify <artifact>                        # default: analyst = claude (host)
/clarify --analyst codex <artifact>        # analyst = codex; claude orchestrates
/clarify --analyst gemini <artifact>       # analyst = gemini; claude orchestrates
/clarify --analyst grok <artifact>         # analyst = grok; claude orchestrates
```

(`--analyst agy` also works once agy is configured and its read-only gate has passed.)

Substitution, not addition: each `/clarify` run has exactly **one analyst**. The flag swaps the analyst; it does NOT consult multiple analysts in one run.

If multiple analysts each surface no further material ambiguities, the artifact is **reasonably clarified from those configured perspectives**. This is a confidence signal, not a guarantee of completeness — the user remains the decision authority. Different analysts may not agree on what's ambiguous; agreement (in the form of "every analyst returned 0") raises confidence, but only the user knows the domain well enough to judge whether intent is fully settled.

For the full `/clarify` rules, see `~/.claude/commands/clarify.md` (the slash command's execution authority is inline — there's no separate methodology file because the cycle is much simpler than `/cross-ai-review`'s).

## Two output modes (`/cross-ai-review` only)

The cycle runs in one of two modes per invocation:

| Mode | Invocation | What happens | Output |
|---|---|---|---|
| **apply** (default) | `/cross-ai-review <args>` | The host (Claude) iterates with the reviewers and **autonomously applies valid actionable findings** between iterations. Cycle continues to set-stability per primitive per layer (caps: 3 outer × 4 inner) plus cross-check + verify + per-layer final self-critique. | Updated artifact(s) + `review-summary.md` + per-call audit trail |
| **report** | `/cross-ai-review --report <args>` | Single-pass per primitive — no iteration, no edits applied. Findings adjudicated by the host (validity rubric + severity baseline + dedup) and written to file. The user decides what to fix manually. | Unchanged artifact(s) + `findings-summary.md` + per-call audit trail |

Apply is the default for "make my artifact better." Report is for "tell me what's wrong; I'll decide what to fix" — useful when you want a second opinion without authorizing autonomous edits, or when the artifact lives in a system you don't want Claude editing through this cycle (e.g., shared docs, frozen branches).

Both modes use the same reviewer infrastructure, the same halt taxonomy (a detected silent model fallback always halts — what each provider can detect is under "Limitations" below; quota errors switch the role to the next `role_preference` provider, or halt if none remains; etc.), and the same per-call audit format. Differences are documented in methodology § Output modes.

## Reading the audit trail

Every `/cross-ai-review` invocation creates a **run directory** at `tmp/cross-ai-review/<RUN_ID>/` (relative to your project repo root) where every reviewer call's findings, every decision Claude made, every halt event, and every per-cycle metric is persisted. Open that folder months later and you can reconstruct what was reviewed, what was found, and what was applied — without needing transcripts.

### What's in the folder (apply mode)

```
tmp/cross-ai-review/20260430T223050-36134/
├── review-summary.md                                   ← start here — top-level summary
├── 20260430T223050-codex-iter-P1-1-1.md                ← per-call review records (unified grammar)
├── 20260430T223200-codex-iter-P1-1-2.md
├── 20260430T223315-gemini-xchk-P1-1.md
├── 20260430T223400-codex-vfy-P1-1.md
├── 20260430T223450-host-mpre-P5-1-1.md                 ← mechanical pre-check (host runs validation hook)
├── 20260430T223500-host-mpost-P5-1-1.md                ← mechanical post-check
├── 20260430T223510-disposition-2.md                    ← per-cycle disposition (only for cycle ≥ 2; per-primitive)
├── 20260430T223520-growth-2.md                         ← per-cycle growth metric (per-primitive)
├── 20260430T223530-codex-iter-P1-2-1.md
├── ... more per-call files ...
├── 20260430T224000-final-self-critique.md              ← post-layer self-check (one per layer; apply mode only)
├── 20260430T224100-propagation.md                      ← only present at inter-layer transitions
└── halt-classification.md                              ← only present if a halt occurred
```

In **report mode**, instead of `review-summary.md` the folder gets `findings-summary.md` (a consolidated findings file) plus optional per-primitive filtered views (`findings-P1-authority.md`, etc.). No `final-self-critique.md` (skipped in report mode).

Files are named with a leading timestamp so they sort chronologically — the order in the folder listing is the order calls happened.

### Folder name vs. file names

The folder name (the `<RUN_ID>`, e.g. `20260430T223050-36134`) and the per-file timestamps mean different things — both matter:

| Element | What the timestamp captures | Scope |
|---|---|---|
| Folder: `<RUN_ID>` = `<YYYYMMDDTHHMMSS>-<PID>` | Start of the `/cross-ai-review` **invocation** (when Setup ran), UTC | The whole run: every layer, every outer cycle, every reviewer call lands in this one folder. Set once and never changes. |
| Per-file timestamp prefix (e.g. `20260430T223200-codex-iter-P1-1-2.md`) | Start of **that single reviewer call**, UTC | One per call. Drifts forward as the run progresses, which is why `ls` order = call order. |

The trailing `-<PID>` segment of the folder name (e.g. `-36134`) is a collision-avoidance disambiguator for the rare case of two `/cross-ai-review` invocations starting the same second — it's the shell process ID, not a sequence number.

The folder is **not** scoped to a Claude Code session. Two `/cross-ai-review` invocations in the same Claude session produce two folders; one invocation that runs through a Claude restart still lives in its single folder.

### Filename segments

The unified per-call grammar is `<call-started>-<cli-or-host>-<phase-short>-<primitive>-<O>[-<N>].md`:

| Segment | Meaning |
|---|---|
| `<call-started>` (e.g. `20260430T223050`) | When this call started (YYYYMMDD T HHMMSS UTC) |
| `<cli-or-host>` (e.g. `codex`, `gemini`, `grok`, `host`) | The CLI invoked for semantic phases, or the literal `host` for mechanical phases |
| `<phase-short>` | One of: `iter` (semantic-iterate), `xchk` (semantic-cross-check), `vfy` (semantic-verify), `mpre` (mechanical-pre), `mpost` (mechanical-post) |
| `<primitive>` | One of: `P1` / `P2` / `P3` / `P4` / `P5` / `P6` (or `none` during transition) |
| `<O>` | **Outer cycle** — re-runs (1, 2, 3) when edits applied and the primitive needs another full pass |
| `<N>` | **Inner iteration** — for `iter`, `mpre`, `mpost` only (not `xchk`, `vfy` which are one-shot) |

So `codex-iter-P1-1-2` means **"Codex's second inner iteration of the iterating phase, on primitive P1, in outer cycle 1."**

The model slug is NOT in the filename — it's in the per-call `.md` header (`**Model actual**:`). This avoids filename/header drift during fallback chains.

### The number patterns

| Pattern | Numbers | Notes |
|---|---|---|
| `<call-started>-<cli>-iter-<P>-<O>-<N>.md` | outer + inner | Iterating reviewer's role: re-runs until stable, both numbers present |
| `<call-started>-<cli>-xchk-<P>-<O>.md` | outer only | Cross-check reviewer: invoked once per outer cycle, no inner number |
| `<call-started>-<cli>-vfy-<P>-<O>.md` | outer only | Verify pass: invoked once per outer cycle (skipped if no cross-check configured; skipped in report mode) |
| `<call-started>-host-mpre-<P>-<O>-<N>.md` | outer + inner | Mechanical pre-check (deterministic, host-run) |
| `<call-started>-host-mpost-<P>-<O>-<N>.md` | outer + inner | Mechanical post-check |
| `<written-at>-disposition-<O>.md` / `<written-at>-growth-<O>.md` | outer only | Per-cycle metrics; written at start of cycle ≥ 2 (per primitive). Layer + primitive recorded in file headers, not filenames. |
| `<written-at>-final-self-critique.md` | — | One per layer at clean termination (apply mode only; skipped in report mode). |
| `<written-at>-propagation.md` | — | One per inter-layer transition; records the host's mechanical updates to downstream-layer docs after the upstream layer settles. |

Rule of thumb: **two numbers** = an iterating-style call; **one number** = a one-shot per-outer-cycle call (or a per-cycle metric file).

### Walking through a real sequence

A typical successful single-layer review with one primitive (P1) where outer cycle 1 took 2 Codex iterations to stabilize, then ran Gemini cross-check and verify, then needed outer cycle 2:

```
20260430T223050-codex-iter-P1-1-1.md         outer cycle 1, iterating iter 1 — 12 findings, applied 11, 1 invalid
20260430T223200-codex-iter-P1-1-2.md         outer cycle 1, iterating iter 2 — set-stable (no novel findings), break
20260430T223315-gemini-xchk-P1-1.md          outer cycle 1, cross-check — 3 cross-vendor issues, applied
20260430T223400-codex-vfy-P1-1.md            outer cycle 1, verify — 1 regression Gemini introduced, applied
20260430T223510-disposition-2.md             start of outer cycle 2 (P1) — classifies cycle 1 findings vs current state
20260430T223520-growth-2.md                  start of outer cycle 2 (P1) — line/finding count delta vs cycle 1
20260430T223530-codex-iter-P1-2-1.md         outer cycle 2, iterating iter 1
20260430T223700-codex-iter-P1-2-2.md         outer cycle 2, iterating iter 2 — set-stable, break
20260430T223800-gemini-xchk-P1-2.md          outer cycle 2, cross-check
20260430T223900-codex-vfy-P1-2.md            outer cycle 2, verify — verdict=approve
20260430T224000-final-self-critique.md       per-layer self-check
review-summary.md                            top-level summary you'd open first
```

If the project also declares P5 (validation hooks), each cycle would additionally include `host-mpre-P5-...` and `host-mpost-P5-...` files for the deterministic pre and post checks.

### What's inside each file

Per-call files contain: a header block with call metadata (timestamp, CLI/host, layer + primitive + phase + role + output mode + thinking level; plus optional restart-epoch + status headers when an upstream-conflict restart occurred), a snapshot (verdict, finding counts), the reviewer's summary, every finding with the host's per-finding decision and reasoning, the addressed-context that was sent to the reviewer, the halt event if any, and the raw stderr.

The decision-state taxonomy depends on output mode:

- **Apply mode**: `applied` (host edited the artifact), `skipped` (valid but not actionable, e.g. kind=pass), `already-addressed` (issue was resolved by a prior finding's edit, OR a P6 waiver pre-populates the addressed-context), `upstream-conflict-deferred` (valid but contradicts an upstream-layer authority — defers per the restart flow), `withheld-class-e` (Class E silent-fallback halt — finding kept for audit but not applied), or `invalid` + reason.
- **Report mode**: `reported-valid` (host adjudication says valid; user is expected to act on it) or `reported-invalid` (host adjudication says invalid; reasoning logged).

Per-cycle files (`disposition-O.md`, `growth-O.md`) contain a small markdown table comparing this cycle to the prior one. Per-primitive: layer + primitive in headers.

`review-summary.md` is the user's main entry point — it cross-references everything else, summarizes per-cycle counts, and lists notable findings.

### For the full spec

The canonical spec for these formats — including the re-parsing rules Claude uses to walk prior files in subsequent iterations — is in `~/.claude/cross-ai-review-methodology.md` § Audit artifact formats. The README description above is a user-friendly summary; the methodology file is authoritative.

## Example runs

Two abbreviated runs to set expectations for what you see when you invoke the cycle. Both come from real validation traces of 2026-04-30; only formatting and length are tightened for the README. The model names (`gpt-5.5`, `gemini-3.1-pro-preview`) are the ones used then. Your config line shows the models your own config and accounts use; Gemini CLI stops working in January 2027, so a new install would normally show Grok or agy as the cross-check reviewer.

For a complete record of a real run (every call, finding and decision), see the case study [`examples/case-study-grok-cursor-schema.md`](examples/case-study-grok-cursor-schema.md).

### Example A — apply mode (default)

You invoke `/cross-ai-review docs/architecture.md` against a single architecture document. Chat output:

```
[config] /Users/<user>/.claude/cross-ai-review-config.json (global)
         host=claude(orchestrator)
         iterating=codex(gpt-5.5, thinking=deep)
         cross-check=gemini(gemini-3.1-pro-preview, thinking=deep)
         reviewers: codex=available, gemini=available, grok=not-installed
         scope=single-artifact  output_mode=apply  mode=cross-AI
[L=0 P1 mpre] (skipped — P1 has no mechanical pre-check)
[L=0 P1 O=1 N=1 codex] 9 findings (1 fail, 2 inconsistency, 2 gap, 1 ambiguity, 3 pass)
  novel=9 applied=6 verdict=request_changes
[L=0 P1 O=1 N=2 codex] 6 findings (3 inconsistency, 1 ambiguity, 2 pass)
  novel=4 applied=4 verdict=request_changes
[L=0 P1 O=1 N=3 codex] 4 findings (1 gap, 1 inconsistency, 2 pass)
  novel=2 applied=2 verdict=request_changes
[L=0 P1 O=1 N=4 codex] 3 findings (1 gap, 2 pass) → cap reached
  novel=1 applied=1 verdict=request_changes
[L=0 P1 O=1 cross-check gemini] 6 findings (1 fail, 1 incon, 1 amb, 2 gap, 1 risk)
  novel=6 applied=6 verdict=approve_with_suggestions
[L=0 P1 O=1 verify codex] 3 findings (2 inconsistency, 1 gap) ← regressions from cross-check
  novel=3 reg=3 applied=3 verdict=request_changes
[L=0 P1 mpost] (skipped — P1 has no mechanical post-check)
[L=0 P1 O=1 done] edits_applied=22 growth=+54 lines (cycle 1, expected) → continuing to L=0 P1 O=2
[L=0 P1 O=2 disposition] prior=22 → resolved=18 still_open=0 changed=2 n/a=2
... (additional outer cycles + per-layer final self-critique) ...
[review-summary] all layers settled → tmp/cross-ai-review/<RUN_ID>/review-summary.md written
```

What to read:

- **`[L=0 P1 O=<O> N=<N>]`** is the location: layer 0, primitive P1, outer cycle O, inner iteration N. Counts on the second line: `novel` = new content tuples this iteration; `applied` = host-edited findings; `reg` = regressions (a prior-iteration `pass` flipped to non-pass).
- The trend `9 → 6 → 4 → 3` (only `1 actionable` left at N=4) is **set-stability convergence**: the iterating reviewer returned 9 findings on first pass (6 actionable, 3 pass) and the host applied the 6; iter-2 found 4 net-new issues introduced or surfaced by those fixes; iter-3 found 2; iter-4 found 1 actionable (applied) + 2 pass observations confirming the prior fixes. The cap of 4 was reached without a clean approve, so the cycle force-progressed to cross-check.
- **Cross-check (Gemini)** found 6 distinct issues Codex missed — the cross-vendor second opinion's main value. The host applied all 6 as valid.
- **Verify (Codex)** caught 3 regressions the cross-check fixes introduced — exactly the case the verify phase exists to catch.
- The cycle then runs outer cycle 2 (with a disposition pass first, comparing prior findings to the current artifact state), continuing until set-stability or the 3-outer-cycle cap.
- The final line points to `review-summary.md` — your main entry point for what happened.

After this run, your `docs/architecture.md` has been improved by the applied edits, and `tmp/cross-ai-review/<RUN_ID>/` contains the full audit trail (per-call `.md`s + per-cycle artifacts + summary).

### Example B — report mode (no edits)

You invoke `/cross-ai-review --report docs/architecture.md`. Chat output:

```
[config] /Users/<user>/.claude/cross-ai-review-config.json (global)
         host=claude(orchestrator)
         iterating=codex(gpt-5.5, thinking=deep)
         cross-check=gemini(gemini-3.1-pro-preview, thinking=deep)
         reviewers: codex=available, gemini=available, grok=not-installed
         scope=single-artifact  output_mode=report  mode=cross-AI
[L=0 P1 mpre] (skipped — P1 has no mechanical pre-check)
[L=0 P1 iterate codex] 12 findings (3 fail, 2 amb, 1 gap, 1 risk, 5 pass)
  source=reviewer  reported-valid=10 reported-invalid=2 downgraded=1
[L=0 P1 cross-check gemini] 8 findings (2 fail, 1 inconsistency, 5 pass)
  source=reviewer  reported-valid=6 reported-invalid=2
[L=0 P1 mpost] (skipped — P1 has no mechanical post-check)
[L=0 P1 done] single-pass complete → 16 findings recorded in findings-summary.md
[findings-summary] all primitives complete → tmp/cross-ai-review/<RUN_ID>/findings-summary.md written
```

The artifact is **unchanged**. The cycle ran each phase **once** (no inner-iteration loop, no verify pass, no per-layer final self-critique — all skipped in report mode per methodology § Output modes). The host's adjudication still runs (validity rubric + severity baseline), so findings come back already filtered.

`findings-summary.md` excerpt — this is what the user opens to decide what to fix:

```markdown
# Findings — 20260430T223050-36134

**Date**: 2026-04-30T22:30:50Z
**Mode**: cross-AI
**Output mode**: report
**Artifact(s)**: docs/architecture.md
**Termination**: single-pass complete
**Configured primitives**: P1

## Per-primitive findings

### P1 — Authority adherence

#### Authority document references stale ADR — fail / high
- **File**: `docs/architecture.md`
- **Location**: `§ Decision Log`
- **Origin**: iterating-reviewer
- **Source**: reviewer
- **Origin detail**: The "Decision Log" section references `ADR-007` for the
  caching strategy, but no `ADR-007` exists in the docs/adr/ directory; the
  caching ADR is `ADR-009`.
- **Origin suggestion**: Update reference to `ADR-009` and verify any other
  ADR references against docs/adr/.
- **Host adjudication**: ✓ valid · reported-valid
- **Host reasoning**: factually verifiable (the reviewer named the missing
  file); actionable; matches existing ADR file naming.
- **Host severity adjustment**: none

#### Coupling between Auth and Billing modules underspecified — gap / medium
... (more findings) ...

## Aggregate counts
- Total findings: 16
- By severity: 2 critical, 5 high, 6 medium, 3 low
- By kind: 5 fail, 1 inconsistency, 1 gap, 2 ambiguity, 1 risk, 6 pass
- By primitive: 16 (P1)
- By origin: 10 iterating-reviewer, 6 cross-check-reviewer
```

Same reviewer infrastructure, same audit-trail format — just no edits. Pick this mode when you want the second opinion without authorizing autonomous edits, or when the artifact is in a system you don't want Claude editing through this cycle.

## Multi-artifact reviews and the dependency DAG

When the review covers more than one artifact, the cycle works best when the artifacts have a declared review scope. Most projects with a hierarchy have a single "highest authority" document (architecture, spec, charter) that everything else derives from, with one or more layers of derived documents below — those use **layered-DAG** mode. Projects whose artifacts are genuinely peers (no inherent hierarchy) use **peer-mode**. Both are first-class scope forms in v1.

Three ways the cycle resolves the scope (in precedence order):

1. **Declared in your project's extension** — the most reliable. Add an `### Authority documents` block to your project's `## Cross-AI Review Extension` section. The block supports two canonical forms:
   - **Layered-DAG form** — declare `Layer 0 (root authority): <doc>` plus subsequent `Layer N (derives from Layer M): <docs>` lines. The optional `Scope: layered-dag` discriminator makes the choice explicit.
   - **Peer-mode form** — declare `Scope: peer-mode` plus `Layer 0 peers: <docs>` plus optional `Peer compatibility constraints: <P4 rules>`.

   Both forms are documented in `project-extension-template.md`. The cycle uses whichever the user declared, no questions asked.

2. **Heuristic detection** — when no extension exists, the cycle infers a candidate scope from naming conventions, cross-references, and directory structure, then proceeds without asking if it's confident (printing the assumed scope in the `[config]` block so you can correct).

3. **Interactive wizard** — when heuristics aren't confident, the cycle asks you a few focused questions to construct the scope (including the "is one of these the highest authority?" question that disambiguates layered-DAG from peer-mode), then offers it back as a project-extension snippet you can paste in (so future reviews don't re-ask). Both layered-DAG and peer-mode wizard outputs are offerable.

**Layered mode** iterates the root authority to stability first. Between layers, Claude runs a **propagation step** — mechanical updates to derived docs to reflect the now-stable upstream (renames, reference updates, literal-value example syncs; context-dependent examples are flagged for substantive review rather than mechanically synced). Each derived layer's cross-AI review then focuses on substantive adherence rather than catching copy-paste drift. The cycle continues layer-by-layer.

**Peer mode** runs P1 as **per-artifact internal consistency** for each peer (no cross-peer P1 comparison). Peer-to-peer compatibility is handled by **P4 with peer-compatibility rules** when the project declares them — keeping the convergence cost localized. (P1 in peer mode is per-artifact, not N-1 dimensional; only P4 peer-compatibility checks are N-1 dimensional, and only when explicit constraints are declared.)

See `cross-ai-review-methodology.md` § Layered review pattern (including § DAG identification → Peer mode and § P1 → No-upstream case) for the full methodology, including the propagation step contract and per-layer iteration sequencing.

## Limitations

Know these before relying on a review:

- **Claude following the methodology is part of correctness.** The cycle is written as instructions, not code. Set-stability detection, deduplication, the call counters, phase order and the validity judgment are things Claude does by following `cross-ai-review.md` and a ~233k-character methodology. Only the helpers (read-only flags, halt classification, the model check) are code. A host that skips or misreads a step produces a weaker review, and the audit trail is where to check.
- **Caps bound the work, not the result.** Set-stability and the iteration caps (3 outer × 4 inner per primitive) decide when the cycle stops. Stopping with no open findings means the reviewers found nothing more, not that the artifact is correct.
- **Silent model fallback is caught only where it can be seen.** Every helper compares the model it can identify with the one requested and halts on a mismatch (Class E), but the evidence differs: Gemini, Grok under an xAI sign-in, and OpenRouter report the serving model; Codex, and Grok under a cursor.com sign-in, only show the requested or configured model; agy's own conversation record names the model and tier, with a weaker self-report call when that record is missing or names no model. A substitution made behind the CLI cannot be detected (methodology § Halt-signal taxonomy and the per-CLI "Actual-model extraction" sections).
- **Read-only covers the reviewer model, not hooks or MCP servers.** Hooks and MCP servers configured for a reviewer CLI itself (and, for agy, a `.agents/hooks.json` in the reviewed repository) still load during a review (see Prerequisites; methodology § Read-only is non-negotiable → Known residual risk). The agy gate tests file writes and shell commands, not MCP, and it tests one agy version on one machine: re-run it after every agy update.
- **Cost and quota are per provider.** Each review spends the quota or credit of the reviewer accounts, and the worst case grows with the number of primitives and layers (with two reviewers, up to 18 reviewer calls per primitive per layer, before recovery retries). Only OpenRouter calls are priced by the pack, and those need approval per run.
- **Different providers are not always different vendors.** The value of a cross-check comes from a reviewer that thinks differently. agy can serve Claude models, and OpenRouter can serve any vendor's, so check that the cross-check reviewer's model is not from the same vendor as the iterating reviewer's, or from Anthropic, the host.
- **The Gemini CLI receives its prompt on the command line**, so a very large prompt can hit argument-length limits (the artifact itself goes on stdin). This will not be fixed, since the Gemini CLI stops working in January 2027; use agy, which takes everything on stdin.
- **Reviewers see what you send.** Artifacts and prompts go to each configured provider under that provider's terms. Do not review content you are not allowed to share with them.
- **No automated test suite ships with the pack.** The helpers were tested with local stub and fault-injection suites and live calls during development (recorded in the methodology and `helpers/README.md`), but those suites depend on the development machine and are not in this repository. The smoke tests in `smoke-test/` check an install, not every code path.

## Related projects

These are separate repositories by the same author:

- **[aimesh](https://github.com/Tim-Butterfield/aimesh)** (Go). Governed, provider-diverse orchestration for multiple AI models: a reusable library and two applications (review, explore) behind one binary.
  aimesh grew out of this command. I wanted review rules that didn't depend on which model ran them, which became ReviewMesh, and once exploration use cases showed the design was broader than review, it became aimesh. The full story is in [I Started as the Orchestration Layer](https://timbutterfield.com/post/how-my-cross-ai-workflow-became-aimesh/).
- **[modelcall](https://github.com/Tim-Butterfield/modelcall)** (Go). Runs one model call through a provider CLI, HTTP API or ACP agent and records which model the executor reports served it. It is the source of the shared Grok and OpenRouter rules this pack follows (model-name handling, evidence strength, timeouts, error wording); the Grok helper is tested against its recorded replies (methodology § Grok CLI → Shared Grok rules).
- **[aikit](https://github.com/Tim-Butterfield/aikit)** (Rust). A local CLI for deterministic AI-assisted repository workflows; its README lists this pack among related projects.

## Where to learn more

- **`cross-ai-review-methodology.md`** is the canonical reference for the `/cross-ai-review` cycle: methodology, halt taxonomy, validity rubric, severity baseline, configuration, layered review pattern, audit artifact formats, per-CLI recipes. After install it's at `~/.claude/cross-ai-review-methodology.md` and is loaded on demand by the slash command's Step 0 (not auto-loaded into every Claude session — that keeps `CLAUDE.md` lean). `/clarify` keeps its rules inline in `clarify.md` and loads this file only when a non-claude analyst is used — and then only the audit-format and halt-taxonomy sections it needs (§ Per-call markdown file, § `halt-classification.md` format, § Halt-signal taxonomy).
- **`cross-ai-review-claude-section.md`** is the slim stub that gets merged into `~/.claude/CLAUDE.md`. It carries the when-to-offer triggers for both `/cross-ai-review` and `/clarify`, the read-only summary, and pointers to the methodology and slash-command files — just enough to make Claude proactively suggest the right command without auto-loading the full methodology.
- **`cross-ai-review.md`** is the `/cross-ai-review` slash command — the procedural script that orchestrates the verification cycle. Reads short; loads the methodology file in Step 0 and refers to its sections by name throughout.
- **`clarify.md`** is the `/clarify` slash command — hard rules, workflow, and decision-packet format are all inline. No companion methodology file of its own (the cycle is much simpler than `/cross-ai-review`'s — no iteration loop). With the default claude analyst it needs nothing else; with a non-claude analyst it also reads the methodology's per-call audit template, `halt-classification.md` format, and halt taxonomy (classes A–G).
- **`project-extension-template.md`** is what you'd add to a specific project's `CLAUDE.md` to declare `/cross-ai-review`-specific severity rules, evaluation criteria, authority-document DAG (layered or peer-mode), and (optionally) override the global provider config. Not used by `/clarify`.
- **`smoke-test/cross-ai-review/sample-artifact.md`** + **`smoke-test/clarify/sample-mobile-app-requirements.md`** are the install-verification fixtures for `/cross-ai-review` and `/clarify` respectively. Each subfolder has its own `README.md`; the top-level `smoke-test/README.md` is an index.

## Questions or issues

If something doesn't work, open an issue on the GitHub repo (or a discussion). The pack is shared as-is — bug reports and use-case feedback are welcome.
