# Changelog

Release history of the cross-ai-review pack. Upgrade steps are in README.md → Upgrading.

## v1.2.1 — 2026-12-18

Documentation only. No helper, rules file or slash command changed.

- **INSTALL.md now matches the v1.2.0 code:**
  - Step 7d (agy read-only gate) no longer describes a human-confirmation path. Since v1.2.0 a write/command check without agy's own conversation record is INCONCLUSIVE, never PASS.
  - Step 7d grades the gate's review calls as `run.sh`/`run.ps1` do: auth, quota, capacity, unclassified (Class A, B, C, G) and exit 8 give INCONCLUSIVE; Class D, E, F, an unknown exit code or unusable output give FAIL. Earlier text said a quota failure was a FAIL.
  - Step 9c and Troubleshooting no longer call every helper exit 8 a host bug. A missing or invalid `helpers/classify-rules.json` is an install issue (re-run Step 7b); Grok's environment errors and OpenRouter's pre-call refusals have their own fixes.
  - Step 9c describes agy's model check as it works since v1.2.0 (agy's conversation record, with self-report as the fallback).
  - Step 1e always creates `~/.claude/commands`, not only when `~/.claude` is missing.
  - File sizes, the provider minimum (OpenRouter alone also counts), and a note that default model names go out of date.
- **README.md:** a short statement of why the pack exists; Gemini no longer presented as a default reviewer; `helpers/classify-rules.json`, the agy gate, `CHANGELOG.md` and `examples/` in the contents table; corrected sizes; PowerShell 7.2+ for the gate's `run.ps1`; dated model names in the example runs; new Upgrading, Limitations and Related projects sections.
- **examples/:** a case study of one real `/cross-ai-review` run (Grok helper under a cursor.com sign-in, 2026-12-08).
- **smoke-test/:** the worst-case call count (18, not 6–12) and no undated cost figure; the index lists the agy gate.
- **Methodology:** the version line now says methodology v1 as shipped in pack v1.2.1 (it said "v1.0 (draft)").

## v1.2.0 — 2026-12-13

Adds three reviewer providers next to Codex and Gemini, makes reviewer selection and fallback config-driven, and moves every helper's halt classification into one shared rules file.

- **New providers:**
  - **grok** (xAI Grok CLI, bash): read-only via a tool allowlist (read, grep, glob) with `dontAsk`; runs with an empty temporary `HOME` so Claude Code plugins, hooks and `CLAUDE.md` are not loaded; 600 s timeout.
  - **agy** (Antigravity CLI, Google's successor to the Gemini CLI; bash and PowerShell; optional): read-only via a per-call `--settings` deny-list (`write_file`, `command`, `mcp`); needs agy ≥ 1.5.20 and a passing `smoke-test/agy-readonly-gate/run.sh` (or `run.ps1`) before use. Model identity comes from agy's own conversation record.
  - **openrouter** (OpenRouter API, bash; paid, meant as the last fallback): never spends without per-run approval and a budget; `--max-cost` estimate before sending, `--min-balance` floor, free `--balance` and `--generation` modes; streamed responses with cost reported.
- **Reviewer selection and fallback:** `role_preference` in the config chooses the iterating and cross-check reviewers. On a quota or credit halt (Class B), a role moves to the next available provider in `role_preference`, logged in the audit and summary.
- **Gemini CLI deprecation:** the Gemini CLI stops working in January 2027. Gemini support stays until then; the docs steer Google users to agy.
- **Helper changes:**
  - Codex runs `codex exec --json` and classifies only Codex's own error events; reads the actual model from the session log; new `--stdin-file`; status reports `model_evidence: configured`; `jq` is now required.
  - Gemini runs from an empty temporary directory with `--skip-trust`.
  - PowerShell helpers (codex, gemini, agy): Windows npm-shim launch; every argument error is a JSON error with exit 8.
  - `helpers/classify-rules.json`: one ordered rule table per provider, read identically by all eight helpers. A CLI that rewords an error needs only a rules edit.
- **Classification changes since v1.1.0:**
  - Codex: auth/account signals first (an auth error that mentions payment is now Class A, was B); status numbers match only with an HTTP/status/code context; a signal-killed Codex with no error text is Class F.
  - Gemini: authentication first (including IneligibleTier); a structured 400 invalid request is A (model-not-found stays D); prepaid credits depleted / HTTP 402 is B; `MODEL_CAPACITY_EXHAUSTED` is C; `QUOTA_EXCEEDED` is B even with `RetryableQuotaError` (was C).
  - Class F: the retry's own helper result decides; a second F halts as F-after-retry.
- **Docs:** audit headers record **Model evidence** (server-reported, matches-request or configured); the known residual risk of hooks and MCP servers loaded by a reviewer CLI is documented.

## v1.1.0 — 2026-05-01

Adds `/clarify`, the pre-settlement companion to `/cross-ai-review`. It surfaces ambiguities, missing decisions, hidden assumptions and unresolved tradeoffs in an artifact before review or implementation, as a decision packet for the user; Claude never edits the artifact. The analyst defaults to Claude (the host), with `--analyst codex|gemini` for an alternative single-analyst perspective. Reuses the provider config and helper scripts of `/cross-ai-review`.

## v1.0 — 2026-05-01

Initial release: the methodology, the `/cross-ai-review` slash command, the Codex and Gemini helpers (bash and PowerShell), the project-extension template and the smoke test.
