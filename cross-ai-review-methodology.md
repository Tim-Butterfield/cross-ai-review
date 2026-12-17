# Cross-AI review — methodology

**Version**: methodology v1, as shipped in pack release v1.2.1 (see `CHANGELOG.md` in the pack repository). "v1" elsewhere in this file means this methodology version.

This is the canonical methodology for the cross-AI review cycle. It is loaded by the `/cross-ai-review` slash command as Step 0 of every invocation, NOT auto-loaded into every Claude session — the always-loaded stub at `~/.claude/CLAUDE.md` (the user's global config; see `cross-ai-review-claude-section.md` for the stub content) points here. Keep CLAUDE.md lean by leaving the bulk in this file.

## Purpose

The cross-AI review methodology defines a structured, multi-primitive review cycle for artifact sets. The cycle composes:

- **Authoritative review** — does an artifact adhere to its declared upstream authority?
- **Coverage review** — does every item in a declared set have a corresponding item in another set?
- **Linkage verification** — do declared ID-based references resolve, and are there orphans or danglers?
- **Structural review** — does the artifact satisfy declared structural rules (dependency direction, naming, layering)?
- **Validation hooks** — do declared deterministic commands (build, test, lint, schema-check) succeed cleanly?
- **Checklist verification** — has each item in a declared checklist been addressed or explicitly waived?

Different projects need different combinations of these. A research team may want only authority + coverage. A regulated-finance team may want all six. The methodology defines how each one works (semantics, audit format, halt behavior); the project extension declares the project-specific content (which authorities, which IDs, which commands, which checklists).

The cycle is **autonomous by default** — Claude (the host) judges every reviewer finding's validity and applies the valid actionable ones to the artifact, iterating with reviewer CLIs until findings stabilize. A `--report` mode is also supported for runs where the user wants findings written to a file rather than auto-applied.

## Reviewer-agnostic by design

The methodology describes review functions, not review providers. The host role is fixed (Claude orchestrates; the slash command runs in Claude Code). The non-host roles are described by **what they do**, not by which CLI fills them:

- **Iterating reviewer** — runs across multiple iterations against an artifact until findings stabilize. Mandatory in any non-degraded run.
- **Cross-check reviewer** — runs once per outer cycle to catch what the iterating reviewer missed. Optional.
- **Verify pass** — the iterating reviewer re-running once after the cross-check, to catch regressions that the cross-check's applied findings introduced. Runs only when a cross-check reviewer is configured.

The user picks which reviewer CLI (or API, such as OpenRouter) fills each function (Codex, Gemini, others) via `~/.claude/cross-ai-review-config.json`. The methodology does not name CLIs in role definitions, prescribe vendor preferences, or compare model strengths. Per-CLI invocation details live in the per-recipe sections at the bottom of this document.

## Goals vs. primitives — design principle

Review processes vary by team and domain. A research lab cares about authority alignment and coverage; a regulated industry cares about traceability, determinism, and delivery readiness; a public-API team cares about executability and structural integrity. The set of *outcomes* a review should produce — call them goals — is project-specific.

Underneath those project-specific goals are a small number of **stable enforcement mechanisms** — primitives — that compose into any reasonable goal. The methodology standardizes the primitives; the project extension declares which goals matter and which primitives instantiate each goal with what content.

This separation is the methodology's central design principle:

- **Methodology defines** primitive semantics: what each primitive checks, when it runs in the cycle, what its findings look like, what its halt behavior is, how it interacts with the iteration loop.
- **Project extension defines** primitive content: which authority documents, which ID schemas, which validation commands, which checklist items, with what severity overrides.

The same six primitives serve a research lab and a regulated industry — the project extension is what makes the cycle apply to one or the other. Goals vary; primitives stay stable.

A medical-device project and a game-engine project both compose primitives like "authority adherence" and "validation hook execution," but their authority documents (a regulatory submission vs. a design doc), their hooks (`pytest && asil-sanity-check` vs. `cargo test`), and their checklists (rollback to FDA-recordable state vs. ship to Steam Store) are completely different. The methodology doesn't care; the project extension does.

## Six review primitives

The methodology defines six primitives. Each has well-defined semantics, audit-trail expectations, and lifecycle position. The phase composition varies:

- **Terminally mechanical** (no semantic phase, no thinking-level applies): **P3** (Linkage), **P5** (Validation hooks).
- **Semantic-only** (no mechanical phase): **P1** (Authority adherence). **P4** (Structural rules) is also semantic-only when the project does not declare a static-check command — see § P4 → Tooling-conditional behavior.
- **Mixed** (mechanical pre-check + semantic phases): **P2** (Coverage), **P6** (Checklist), and **P4** (Structural rules) when the project declares a static-check command.

All six can produce findings; only semantic phases consume reviewer thinking effort.

### P1 — Authority adherence (semantic)

An artifact in layer N must be consistent with its declared upstream authority in layer M (where M is upstream of N in the dependency DAG).

Inputs:
- The artifact under review (in layer N).
- The upstream authority's content as immutable reference context.

Reviewer prompt: "Does this artifact correctly adhere to the upstream authority? Identify any contradiction, deviation, or unjustified divergence from upstream."

Findings:
- `kind=inconsistency` when the artifact contradicts upstream.
- `kind=ambiguity` when the artifact's compliance with upstream is unclear.
- `kind=gap` when upstream describes something the artifact omits.
- A finding that suggests the *upstream* layer should change to accommodate this artifact's design carries `kind` as appropriate (typically `inconsistency`, `gap`, or `fail`) and is assigned the host decision state `upstream-conflict-deferred` — recorded but not applied to the current layer; deferred per § Cross-layer findings (upstream-conflict).

Default thinking level: `standard`. Documented project override: `deep` for high-risk authority interpretation (charter / compliance / public-API).

P1 is the methodology's most-used primitive. Layered DAG runs always include it implicitly; project extensions can additionally configure it for specific authority pairs.

#### No-upstream case (Layer 0 root authority and minimal-profile single artifacts)

When P1 runs against an artifact that has no upstream authority — the root of a layered DAG, or a single-artifact / minimal-profile review where there is nothing for the artifact to "derive from" — the comparison shifts from external adherence to **internal consistency**. The artifact is reviewed against its own stated goals, structure, and self-references.

Inputs (no-upstream case):
- The artifact under review.
- (No upstream content; the artifact's own header, abstract, section structure, and self-cross-references are the implicit reference.)

Reviewer prompt (no-upstream case): "Review this artifact for internal consistency, ambiguities, gaps, and risks against its own stated goals and structure. Identify contradictions between sections, terminology drift, broken cross-references, schema/example mismatches, and rules whose edge cases are unaddressed."

Findings (no-upstream case): same kinds as the upstream case (`inconsistency`, `ambiguity`, `gap`, `fail`, `risk`, `pass`); the substance shifts from "does X match upstream?" to "is X internally coherent and complete?" Upstream-conflict-deferred is **not applicable** in the no-upstream case (there is no upstream to defer to).

The slash command's setup phase (§ DAG identification → Single artifact) treats a single-artifact review as Layer 0 implicitly; the no-upstream case applies. For multi-layer runs, only Layer 0 uses the no-upstream case; Layer 1+ always have an upstream and use the standard adherence-comparison case.

**Peer mode (no hierarchy declared).** Pure peer mode (per § Layered review pattern) is a single layer of artifacts with no declared external authority. P1 in peer mode runs the **no-upstream case per artifact** — each peer is reviewed for internal consistency against its own stated goals, NOT against the other peers. Peer-to-peer compatibility (the "code and tests must remain mutually consistent" case) is handled by **P4 with peer-compatibility rules** (§ P4 — Structural rules), not by P1. This separation prevents oscillation: P1 stabilizes each peer's internal consistency independently, then P4 surfaces inter-peer inconsistencies as structural findings against a declared compatibility rule. If the project wants a global authority for peer-mode review (e.g., the user's intent or an external charter not in the review scope), declare it explicitly in the project extension's authority documents — peer mode then becomes a layered DAG with that authority as Layer 0.

### P2 — Coverage interpretation (semantic with mechanical pre-check)

Every item in declared set A must have a corresponding item in declared set B (1:1, 1:N, or N:1, as the project specifies).

Mechanical pre-check: enumerate IDs in set A and set B; compute the unmatched-in-A and unmatched-in-B sets. These are the candidates for "coverage gap" findings. Output: a list of candidate gaps with their IDs.

Semantic phase: the reviewer evaluates whether each candidate gap is a *real* gap (a coverage failure) or an explained absence (e.g., "REQ-005 is intentionally deferred per ADR-012"). The reviewer also checks whether existing matches are *substantive* — does the test that mentions REQ-001 actually verify what REQ-001 claims, or is it merely a name match?

Findings:
- `kind=gap` for unmatched-in-A items (items in A that should have a match in B but don't).
- `kind=inconsistency` for matches that are nominal-only (B mentions A's ID but doesn't substantively cover it).
- `kind=risk` for declared deferrals that no longer apply.

Default thinking level: `standard`. The mechanical pre-check is deterministic; the semantic interpretation is what the level governs.

### P3 — Linkage verification (mechanical)

Declared ID-based references between artifact sets must resolve. Orphans (un-referenced items where references are required) and danglers (references to items that don't exist) are findings.

This is purely mechanical — there is no semantic phase. The reviewer's job is to define the linkage rules; the host's job is to verify them.

Inputs:
- ID schemas declared in the project extension (e.g., `REQ-NNN`, `ADR-NNN`, `TKT-NNN`).
- Linkage rules: which schemas link to which, in what direction, with what cardinality.

Outputs:
- `kind=gap` findings for orphans (items lacking required back-references).
- `kind=fail` findings for danglers (references that don't resolve).

Default thinking level: N/A (mechanical primitive; no thinking applies).

P3 is the basis for traceability. Coverage (P2) builds on P3 — without resolved IDs, "every X has a Y" can't be checked. Project extensions that configure P2 typically also configure P3, and the methodology recommends implementing P3 mechanics before P2 prompts (coverage interpretation depends on resolvable identifiers).

### P4 — Structural rules (semantic with mechanical pre-check, optional)

Declared structural rules must be satisfied. Examples:

- Dependency direction: "module A must not import from module B."
- Naming convention: "all public types in `src/api/` must be PascalCase."
- Layering: "code in the persistence layer must not call the presentation layer."
- Peer-compatibility: "named peer artifacts must remain mutually compatible" (the within-layer peer-compatibility case).

Mechanical pre-check (when supported by tooling, e.g., a linter): runs the rule's static check; produces violations as candidate findings.

**Tooling-conditional behavior.** P4's mechanical phase is **conditional on tooling availability declared in the project extension**. When the project declares P4 with a static-check command (linter / dependency-rule checker / etc.), P4 runs as a mixed primitive — mechanical pre-check, semantic phases, mechanical post-check. When the project declares P4 with semantic-only rules (e.g., judgment-based architectural rules with no static checker), P4 runs as a **semantic-only primitive for that run** — mechanical phases are skipped, the audit records `Phase: semantic-iterate / semantic-cross-check / semantic-verify` only, and P4's worst-case budget reduces from 24 calls to 18 (matching the P1 semantic-only shape). The phase-skip behavior follows the general "primitives with no mechanical aspect skip mechanical phases" rule from § Pipeline structure.

Semantic phase: the reviewer evaluates rule violations and surface ambiguous structural decisions that the mechanical check can't catch (e.g., "this architecture violates separation of concerns" — a judgment, not a static rule).

Findings:
- `kind=fail` for hard rule violations (linter caught).
- `kind=ambiguity` for structural decisions the reviewer flags but the rule doesn't formally define.
- `kind=risk` for emerging anti-patterns.

Default thinking level: `standard`.

P4 includes the peer-compatibility pass: when the project declares within-layer peers (e.g., "src/ and tests/ must remain mutually compatible") via the layered-DAG `Within-layer peer constraints:` line or the peer-mode `Peer compatibility constraints:` line in § DAG identification, P4 checks that compatibility. Peer passes are recorded with the same per-call audit format as upstream-adherence passes (file headers carry `**Phase**: semantic-iterate / semantic-cross-check / semantic-verify` and `**Primitive**: P4`), with no special audit shape required — the canonical per-call markdown template covers both adherence and peer-compatibility passes.

### P5 — Validation-hook execution (mechanical)

Declared deterministic commands must succeed cleanly. The host runs each declared hook; non-zero exit, declared-fatal output patterns, or unexpected mutations are findings. Some examples:

- Build: `npm run build`, `cargo build --release`, `make`.
- Type-check: `tsc --noEmit`, `mypy`, `pyright`.
- Lint: `eslint`, `cargo clippy`, `ruff`.
- Test: `pytest`, `vitest run`, `cargo test`.
- Schema validation: `jsonschema --validate`, `proto-check`, `xmllint --schema`.
- Determinism check: build twice, diff outputs (project-defined).

Inputs:
- Hook declarations in the project extension (name, command, side-effect category, timeout, required flag).

Each declared hook has a `side_effects` field with values:

| Value | Meaning | Mutation policy |
|---|---|---|
| `read-only` | Must not modify any tracked or untracked file in the worktree | Any worktree modification triggers M5 halt |
| `generated-output-allowed` | May write to paths matching declared `output_paths` globs | Modifications outside `output_paths` trigger M5 halt |
| `snapshot-updating` | May update paths matching declared `snapshot_paths` globs (e.g., `__snapshots__/`); reviewer should examine diffs as findings | Diffs in `snapshot_paths` are surfaced as findings; modifications outside trigger M5 halt |
| `environment-dependent` | May install/touch declared in-worktree paths (`worktree_paths` globs, e.g. `node_modules/`, `.venv/`, generated caches) AND may touch out-of-worktree state | Modifications inside worktree but outside `worktree_paths` trigger M5 halt; out-of-worktree effects are not audited |

The host enforces side-effect policy by snapshotting worktree state (content-hash + path-set, per `git status` semantics) before each hook runs and diffing after. Tracked, untracked, ignored, and generated files are all included in the snapshot. mtime is not the snapshot key — it's an implementation optimization only when it provably cannot change results.

Findings:
- `kind=fail` for non-zero exit on a `required: true` hook.
- `kind=risk` for non-zero exit on a `required: false` hook.
- `kind=fail` for unexpected mutation (M5 halt; recorded as a finding even though the run halts).
- `kind=risk` for nondeterministic build (M4) when the hook is declared `deterministic: true`.

Default thinking level: N/A (mechanical primitive; no thinking applies).

P5 is the methodology's bridge to non-AI validation. Reviewers can't run tests or type-checkers; the host can. P5 makes those signals first-class participants in the review cycle.

### P6 — Checklist verification (semantic with mechanical pre-check)

For each item in a declared checklist, the host evaluates whether the artifact set addresses it (or explicitly waives it with rationale).

Mechanical pre-check: scan for explicit waiver markers in the artifact (e.g., `<!-- waive: ITEM-005 -->` or a `waivers.md` file) and pre-populate which items are user-acknowledged-deferred.

**Pre-check waiver finding format.** Each detected waiver becomes a finding in the mechanical-pre-check per-call file with `kind=pass`, `severity=info`, `source=evidence`, `title="<ITEM-ID> waived: <waiver rationale or 'no rationale'>"`, `file=<artifact path>`, `location=<line range or section heading where the waiver marker was found>`, `detail` containing the verbatim waiver-marker text. The host assigns the **decision state `already-addressed`** to each waiver finding (NOT the default `skipped` for `kind=pass`) — explicitly so the apply-mode addressed-context construction filter (which emits `applied | already-addressed | upstream-conflict-deferred | invalid`) includes the waiver. The reasoning recorded inline is "P6 waiver: user-acknowledged-deferred per <waiver-marker source>". The semantic phase that follows therefore receives the waiver evidence and knows the item was deliberately deferred, so it should not raise a `kind=gap` finding for it. The semantic phase still surfaces a `kind=risk` finding if the waiver rationale doesn't match the item's substance, per § Findings → Risk for unjustified waivers.

Semantic phase: the reviewer evaluates each non-waived item against the artifact and judges whether the item is genuinely addressed. "Rollback plan documented" is a judgment, not a string match — does the documented plan actually rollback?

Findings:
- `kind=gap` for items that are neither addressed nor waived.
- `kind=ambiguity` for items where the artifact's coverage is unclear.
- `kind=risk` for items declared as waived without justification, or where the waiver justification doesn't match the item.

Default thinking level: `standard`.

P6 is where operational concerns (rollback, observability, security review, on-call docs) are captured. It's also where the user's own personal review process — like the 10-goal list a user might compose for their team — gets instantiated as a project-specific checklist.

## Composability — primitives into goals

Different project goals compose primitives differently. The methodology documents canonical compositions in § Composite recipes; here is a representative sample to anchor the abstraction:

| Project goal | Composes |
|---|---|
| Business alignment | P1 (against charter as upstream authority) |
| Authority consistency | P1 across the layered DAG |
| Coverage | P2 + P3 (linkage resolved first) |
| Traceability | P3 |
| Structural integrity | P4 |
| Executability | P5 (build, type-check, lint, test) |
| Correctness | P5 (validation hooks) + iterating-reviewer cycle (interpretive logic review) |
| Change impact | P3 (linkage discovery of impacted) + P2 (coverage of impacts) + P6 (waiver checklist for deferrals) |
| Determinism | P5 (build twice and diff) |
| Delivery readiness | P6 (rollback / observability / sign-off) + P5 (smoke tests) |

A project that declares a charter as a Layer-0 authority and composes with the right project-extension content gets all 10 of those goals from the same six primitives. A project that declares only P1 + P5 gets a much lighter cycle. Both are valid compositions.

Recipes are documentation. They show users how to compose primitives. They do NOT impose primitive declarations. Each project still declares its own primitives in its project extension; recipes are not opt-in by reference.

## Pipeline structure

For each layer in the DAG, the cycle runs each declared primitive through a five-phase pipeline. Mechanical phases run only when the primitive has a mechanical aspect; semantic phases run only when the primitive has a semantic aspect.

```
Layer setup
  ↓
For each declared primitive (in declaration order):

  ┌─ Mechanical pre-check ───────────────────────┐
  │   Host runs deterministic check              │
  │   Findings collected                          │
  │   Findings enter addressed-context for next  │
  │   (Skipped for primitives with no mechanical aspect)│
  └──────────────────────────────────────────────┘
                    ↓
  ┌─ Semantic iterate ───────────────────────────┐
  │   Iterating reviewer iterates                 │
  │   Until convergence (set-stable, approve, all-invalid, or cap)│
  │   In report mode: ONCE; no iteration         │
  │   (Skipped for terminally-mechanical primitives — P3, P5)│
  └──────────────────────────────────────────────┘
                    ↓
  ┌─ Semantic cross-check ───────────────────────┐
  │   Cross-check reviewer runs ONCE             │
  │   (Skipped if no cross-check reviewer configured)│
  │   (Skipped for terminally-mechanical primitives)│
  └──────────────────────────────────────────────┘
                    ↓
  ┌─ Semantic verify ────────────────────────────┐
  │   Iterating reviewer re-runs ONCE             │
  │   (To catch regressions from cross-check fixes)│
  │   (Skipped if no cross-check reviewer configured;│
  │    skipped in report mode — nothing to verify)│
  │   (Skipped for terminally-mechanical primitives)│
  └──────────────────────────────────────────────┘
                    ↓
  ┌─ Mechanical post-check ──────────────────────┐
  │   Host re-runs deterministic check            │
  │   Catches regressions introduced by edits     │
  │   In report mode: re-validates unchanged artifact│
  │   (Skipped for primitives with no mechanical aspect)│
  └──────────────────────────────────────────────┘
                    ↓
End of primitive cycle. If edits applied → next outer cycle (cap=3).
                    ↓
End of layer (all primitives complete) → propagation step → next layer.
```

The pipeline matters because:

- Mechanical pre-checks are cheap and high-precision; running them first means the (expensive, interpretive) semantic phases don't waste output budget on what tooling can already nail.
- Mechanical post-checks catch regressions Claude or the reviewer introduce during the cycle.
- The audit trail naturally records both classes side-by-side, with mechanical findings dated before the semantic phase that consumed them.
- Each phase has a distinct **Phase** value in the audit metadata (mechanical-pre, semantic-iterate, semantic-cross-check, semantic-verify, mechanical-post), enabling re-parsers to filter precisely.

A primitive with no mechanical aspect skips the mechanical phases entirely (e.g., P1 has no mechanical pre/post; only the three semantic phases run). A terminally-mechanical primitive (P3, P5) skips all semantic phases — only the mechanical phases run.

Per-primitive caps within a layer: 3 outer cycles × 4 inner iterations per outer cycle. Caps apply per primitive — a layer with three configured primitives has up to 3 × 3 × 4 = 36 iterating-reviewer **logical call slots** in the worst case (physical invocations can be higher through recovery — § Per-primitive caps and budget surfacing) (plus cross-check, verify, and mechanical phases). Worst-case budget is exposed at layer entry — see § Iteration cycle for the budget-line format.

## Layered review pattern

For multi-artifact reviews, the cycle works best when the artifacts under review form an explicit dependency hierarchy. Most projects have one — even when it isn't written down, there's usually a single "highest authority" document (architecture, charter, methodology) that everything else derives from, with one or more layers of derived documents below it.

The cycle models this as a directed acyclic graph (DAG):

- **Layer 0 (root authority)**: the single highest-authority document. Reviewed against its own merits, no upstream comparison.
- **Layer 1, 2, ...**: each derived document declares which layer-N document(s) it adheres to. Multiple docs can occupy the same layer.
- **Within-layer peer constraints**: docs in the same layer that derive from common upstream may also need to remain mutually compatible. The canonical case: code and tests both derive from design AND must match each other.

Pure peer mode (no hierarchy) is a degenerate case — a single layer with all artifacts as peers under an implicit higher authority outside the review scope (typically the user's intent).

### DAG identification

The cycle's setup phase identifies the DAG before invoking any reviewer. Resolution order:

1. **Project extension's `### Authority documents` subsection** — if the project's `## Cross-AI Review Extension` declares a scope, use that. The extension supports two canonical scope forms; both are mirrored from the project-extension template:

   **Layered-DAG form:**

   ```markdown
   Scope: layered-dag

   Layer 0 (root authority): <single doc>

   Layer 1 (derives from Layer 0): <doc A>, <doc B>
     Within-layer peer constraints: <none | "doc A and doc B must remain mutually compatible">

   Layer 2 (derives from Layer 1): <doc C>, <doc D>
     Within-layer peer constraints: <e.g., "doc C and doc D must remain mutually compatible">
   ```

   Each layer line names the docs in that layer; "derives from" names the upstream layer index (or comma-separated indexes if a layer derives from multiple upstream layers, e.g., "derives from Layer 0+1"). The peer constraints sub-line is optional — omit when not needed. The `Scope: layered-dag` line is optional for layered runs (presence of `Layer 0 (root authority):` implies it); writing it explicitly is recommended for clarity.

   **Peer-mode form:**

   ```markdown
   Scope: peer-mode

   Layer 0 peers: <doc A>, <doc B>, <doc C>

   Peer compatibility constraints: <none | "doc A and doc B must remain mutually compatible (P4 peer-compatibility rule)" | ...>
   ```

   Peer-mode declarations have no `Layer 1+` because peer mode is a single layer of peers (per § Layered review pattern). The `Peer compatibility constraints:` sub-line is optional — omit when no inter-peer P4 rules are declared. When present, each constraint becomes a P4 peer-compatibility rule for the listed peers; if the project also declares a static-check command for that constraint, P4 runs mixed for that rule, otherwise semantic-only (per § P4 → Tooling-conditional behavior).

   The resolution order recognizes both forms — the `Scope:` line (or its implicit form) determines which branch is selected. Single-artifact reviews (one doc named in the extension or via the slash-command argument) skip the extension entirely and resolve via branch 4 below.

2. **Heuristic detection** — when no extension exists or the extension isn't layered, derive a candidate DAG from:
   - File naming conventions (e.g., `architecture.md` + `design.md` + `implementation.md` → architecture is upstream)
   - Cross-references in the docs themselves (if doc A says "see specifications in B", B is upstream of A)
   - Directory structure (more general directories often = upstream)
   - Explicit "authority for X" / "canonical reference" / "source of truth" claims in headers or front matter

   When the candidate DAG is unambiguous, propose it in the `[config]` startup block and proceed without asking. When ambiguous, fall through to the wizard.

3. **Interactive wizard** — when heuristics can't produce a confident DAG, ask the user a short structured set of questions:
   - "Is one of these documents the highest authority?"
   - For each remaining doc: "Which document(s) does this derive from?"
   - Within each derived layer: "Do any of these need to remain compatible with each other (beyond their shared upstream)?"

   After construction, **offer the DAG back to the user as a project-extension snippet they can paste in**, so future reviews don't re-ask.

4. **Single artifact** — no DAG question needed; the artifact is its own scope (treated as Layer 0 implicitly).

5. **Peer mode (multi-artifact, no confident hierarchy)** — when the resolution above produces multiple artifacts with no declared authority, no confident heuristic-detected hierarchy, and the wizard's "is one of these the highest authority?" question is answered with "no" (or all derivation answers are "derives from nothing"), resolve `scope=peer-mode`. All artifacts are recorded as Layer 0 peers. P1 runs the **no-upstream case per artifact** (per § P1 — No-upstream case → Peer mode). P4 peer-compatibility constraints are surfaced separately during the wizard ("do any of these need to remain compatible with each other?") and recorded for the P4 pass; if the project declares a static-check command for the peer-compatibility rule, P4 runs mixed; otherwise P4 runs semantic-only. Peer-mode runs benefit from being offered back as a project-extension snippet exactly like layered runs, so the user can pin the resolved scope (and any P4 peer rules) for future invocations.

### Auto-detection of scope

Auto-detection of review scope (single-artifact vs. layered DAG vs. peer mode) happens at invocation. The `[config]` line at invocation start surfaces the resolved scope:

```
[config] /Users/<user>/.claude/cross-ai-review-config.json
         host=claude(orchestrator)
         reviewers: codex=available, gemini=available, grok=not-installed
         iterating=codex(gpt-5.5, thinking=standard)
         cross-check=gemini(gemini-3.1-pro-preview, thinking=standard)
         scope=layered-dag  output_mode=apply
[DAG] Layer 0: docs/architecture.md
      Layer 1: docs/design.md
      Layer 2: src/, tests/ (peers)
```

Users can abort early if the resolved scope is wrong. Auto-detection is **orthogonal to output mode** (apply or report) — any combination of {single-artifact, layered-dag, peer-mode} × {apply, report} is supported.

### Layer-by-layer iteration sequencing

Once the DAG is identified, the cycle iterates one layer at a time, with **explicit propagation** by the host between layers:

1. **Iterate Layer 0 (root authority) to stability first.** Run the standard pipeline (mechanical-pre → semantic-iterate → semantic-cross-check → semantic-verify → mechanical-post) per declared primitive. Outer-cycle and inner-iteration caps apply per primitive. Run the per-layer final self-critique pass before declaring the layer settled.

2. **Host propagation step (Layer 0 → Layer 1+).** Before any cross-AI review of derived layers, the host propagates the now-stable Layer 0 changes through every Layer 1+ doc that references Layer 0. This is **mechanical work**, not substantive re-architecture:

   - Rename references when Layer 0 renamed sections, fields, or terminology
   - Update verbatim quotes when Layer 0's quoted content changed
   - Sync **literal-value examples** when Layer 0's canonical examples changed (e.g., a renamed field appearing in an example object). **Context-dependent examples** (where the example's correctness depends on logical constraints from upstream that propagation alone might not capture) are NOT mechanically synced — instead, flag them in the propagation diff with `requires-substantive-review` and leave them for the downstream layer's cross-AI review pass to evaluate.
   - Update template references when Layer 0's templates changed
   - Verify section-name references in derived docs still resolve

   This step is NOT a cross-AI review — the host does it directly, following the principle that **mechanical drift is the host's job to fix; substantive adherence is the cross-AI review's job to verify**. Wasting reviewer calls on copy-paste drift (which the original cycle did, slowly and unreliably) is replaced by the host doing the propagation deterministically in seconds.

   Record the propagation diff at `<written-at>-propagation.md` per § Audit artifact formats.

3. **Then for each subsequent layer in topological order:**
   - Run the pipeline per declared primitive against the derived layer's artifacts. The reviewer prompt for semantic phases includes the upstream content as immutable reference context.
   - The cross-AI review's job here is **substantive adherence verification** — does this derived doc, in its propagated state, correctly adhere to the upstream methodology? — NOT catching mechanical drift (the host already handled that).
   - After upstream-adherence is stable for all docs in the layer, run a **peer-compatibility pass** (P4 with peer-compatibility rule) for any declared within-layer peer constraints.
   - Run the per-layer final self-critique before declaring this layer settled.
   - Outer-cycle and inner-iteration caps apply per primitive within the layer.

4. **Host propagation step (Layer N → Layer N+1+).** Same as step 2 — after each layer settles, the host propagates stable state to the next layer's docs before that layer's cross-AI review begins. Audit at `<written-at>-propagation.md`.

5. **Disposition pass per layer.** When entering outer cycle 2+ for a given layer, the disposition pass reads only that layer's prior per-call markdown files (filtered by Layer + Primitive + Phase header fields). Per-cycle artifacts use timestamp-prefixed grammar `<written-at>-disposition-<O>.md` and `<written-at>-growth-<O>.md`. Layer + primitive index live in the file's headers (not the filename).

### Cross-layer findings (upstream-conflict)

When a Layer-N (N>0) review surfaces a finding that contradicts an upstream layer (the cross-AI review found something propagation alone couldn't fix because it requires changing the upstream authority), the finding is recorded as **upstream-conflict-deferred** in the per-call markdown. The current layer's review continues; the deferred findings are handled as follows:

- The current layer's review continues; upstream-conflict findings are NOT applied to the current-layer doc.
- At the end of the current layer's review, if any upstream-conflict findings exist, the cycle returns to the contradicting upstream layer for **one more outer cycle** focused specifically on those findings (subject to the upstream layer's outer-cycle cap budget — if exhausted, escalate per § Escalation).
- After the upstream layer re-stabilizes, the host re-runs the propagation step for downstream layers, then resumes the downstream layer review per § Restart semantics below.

This is the rare loop in the layered cycle. Most reviews don't trigger it because Layer 0 is reviewed thoroughly first.

#### Restart semantics

After upstream re-stabilization + re-propagation, the affected downstream layers restart per these rules:

- **Invalidate downstream stability** for the affected layer and any layers below it. Their prior "stable" status is superseded because they were stabilized against an obsolete upstream authority.
- **Start a fresh restart epoch** for each affected downstream layer. The restart epoch is a monotonic counter `R1, R2, ...` that lives in **headers, not filenames** — filenames stay simple per the canonical grammar in § Audit artifact formats. Each new per-call file written after a restart records two header lines: `**Restart epoch**: R<N>` and `**Restart of**: <prior-call-timestamp>`. R0 (the original pre-restart cycle) is implicit; the field is only written into headers when a restart has happened.
- The restart starts the layer at fresh outer cycle indexing (O=1) within the new restart epoch. The layer's outer-cycle cap of 3 still applies per restart epoch. If a layer has accumulated 3 restart epochs without reaching stability, escalate per § Escalation (treating the cumulative restart count as the escalation trigger).
- **Preserve prior per-call files** with their original filenames AND mark them superseded by adding two stable header lines (positioned in the header block, after `**Layer**:`):
  - `**Status**: superseded-by-upstream-change`
  - `**Superseded at**: <ISO 8601 UTC timestamp>`

  Addressed-context construction and disposition pass MUST filter out per-call files where `**Status**:` exactly equals `superseded-by-upstream-change` — see § Re-parsing contract for the canonical filter.
- **Disposition pass on the restarted cycle** treats only the non-superseded prior files as the comparison base. Items that were resolved against the obsolete upstream may flip back to still_open if the upstream change re-introduced them.

### Why layered mode converges faster than peer mode

In peer mode, **inter-peer compatibility checks** (the P4 pass, when peer-compatibility rules are declared) are N-1 dimensional — each artifact must remain compatible with every other peer. A fix to artifact A can break P4 compatibility with peers B, C, D, etc., leading to oscillation across multiple peers. (P1 in peer mode is **per-artifact internal consistency** — see § P1 — No-upstream case → Peer mode — and is NOT N-1 dimensional, so the convergence cost arises specifically from declared P4 peer-compatibility rules, not from P1 itself.)

In layered mode, each artifact's "consistent" check is at most K-dimensional, where K = number of upstream authorities (often just 1). Each fix in a derived artifact only needs to maintain adherence to upstream and (optionally) compatibility with same-layer peers. The search space shrinks dramatically.

This is the architect-toolkit pattern: design must match architecture, code must match design, tests must match design and be compatible with code. Each layer reviewed only against its upstream + same-layer peers.

## Iteration cycle

When invoked via `/cross-ai-review`, the cycle runs **autonomously** in apply mode (the default): the host analyzes each finding, judges its validity, applies the valid ones, and proceeds to the next reviewer call without per-finding or per-iteration user confirmation. Read-only enforcement and no-silent-model-fallback are the inviolable guardrails. The user can interrupt at any point.

In **report mode** (`--report` flag), the cycle runs single-pass per primitive — no iteration loop, no autonomous edits. See § Output modes.

This section describes the **apply-mode** iteration cycle. Differences in report mode are noted inline and detailed in § Output modes.

### Inner cycle (one full iterating-reviewer pass per primitive)

For outer cycles ≥ 2, run a **disposition pass first**: read every per-call `.md` file from the prior outer cycle for the current Layer + Primitive + Phase scope (apply the canonical filters from § Re-parsing contract — status filter to exclude `superseded-by-upstream-change` files; layer + primitive + phase exact-match). Within the filtered set, include all iterating iterations (inner-loop N=1 through whatever N the loop broke at), the cross-check pass, the verify pass, and any mechanical-pre / mechanical-post calls (for primitives that have mechanical phases). The disposition format's `**Phase scope**` line lists the same set, and the mechanical-post continuation rule (§ Outer cycle continuation) feeds unresolved mechanical findings into the next outer cycle, so disposition MUST collect mechanical calls or those continuation triggers will not be re-evaluated. Findings applied or rejected in the prior cycle still belong in disposition because their state can change between cycles. After collecting, dedupe by content tuple `(file, location, underlying-issue)`, then for each unique tuple classify against the current artifact state as `resolved` (underlying issue is fixed), `still_open` (issue persists), `changed` (kind/severity changed without resolution), or `not_applicable` (no longer relevant). Log to `<written-at>-disposition-<O>.md`. Surface any `still_open` items explicitly — they signal fixes from the prior cycle that did not take.

Then for any outer cycle, the inner cycle runs three semantic phases (per § Pipeline structure):

1. **Iterating reviewer** iterates against the artifact (using the first available model from its config chain; with the required read-only flag for that CLI; with the resolved thinking level passed via `--thinking-level`) until findings stabilize. Stop when ANY of:

   - `verdict=approve` with no actionable findings, OR
   - **Set of findings unchanged across two consecutive iterations** — the host judges each finding by content tuple `(file, location, underlying-issue)`, NOT by title. Titles drift naturally on the same underlying issue (reviewer non-determinism); the substance is the comparison key. If every finding in iteration N maps to a same-content prior finding, the cycle has stabilized regardless of title differences, OR
   - All remaining findings classified invalid by the host (nothing to apply), OR
   - **Inner-iteration cap of 4** reached (safety net for pathological cases; force progression to the cross-check pass, or to outer-cycle continuation if no cross-check is configured).

2. **Cross-check reviewer** runs once (using the first available model from its config chain; with the required read-only flag for that CLI). Apply valid actionable findings. **Skipped if no cross-check reviewer is configured (single-reviewer mode).**

3. **Verify pass** — the iterating reviewer runs one verification pass to catch regressions introduced by cross-check-driven changes. **Skipped if no cross-check reviewer is configured** (no cross-check findings exist to verify; nothing for verify to catch).

#### Set-stability via content tuple

The set-stable check compares findings between iterations N-1 and N by **content tuple** `(file, location, underlying-issue)`, not by title. A finding's underlying issue is the substantive defect/risk/ambiguity it identifies. If iteration N's finding "Section 4.2 has ambiguous error handling" matches iteration N-1's "Error handling in Section 4.2 is unclear" by file (`spec.md`), location (`§ 4.2`), and underlying issue (ambiguity in error handling), they're the same finding — set-stable.

Title drift is reviewer non-determinism, not a substantive change. Treating it as a substantive change produces false non-stable signals and pathological cycles.

The host judges content-tuple equivalence semantically — see § Re-parsing contract for the formal contract.

### Addressed-context for reviewer calls after the first

Every reviewer call after the first call **for the current primitive in the current layer** receives an "addressed findings" context appended to the prompt. This prevents output-budget crowding where the reviewer fills its response with already-known issues and fails to surface new ones.

Format: see § Addressed-context construction (under § Audit artifact formats).

In **report mode**, the addressed-context preamble is replaced with a `reported-context` form — see § Output modes.

### Outer cycle continuation

If the inner cycle made any artifact edits (apply mode), repeat for the next outer cycle. **Capped at 3 outer cycles per primitive per layer.** Beyond cycle 3 with edits still landing, stop and escalate (see § Escalation).

**Mechanical-post continuation rule.** If the mechanical post-check produces unresolved findings (regressions or new violations) even when no semantic edits were applied during the cycle, treat as `edits_applied > 0` for continuation purposes. The unresolved mechanical findings end the current outer cycle and trigger the next outer cycle (subject to the 3-cycle cap). At cap, escalate via the existing cap-exhaustion path. The next outer cycle re-runs the full primitive pipeline (mechanical-pre → semantic phases → mechanical-post), since the unresolved findings need re-evaluation in the next cycle's context.

In **report mode**, there is no outer-cycle continuation — a report-mode run is single-pass per primitive.

#### Convergence escape hatch (composes with the cap)

Also terminate cleanly without escalation when an outer cycle completes with all non-`pass` findings classified as valid-but-marginal — i.e., every actionable finding falls under the severity baseline's ALWAYS-suggestion categories (or the project's sharpened equivalent). The artifact is structurally sound; reviewers are nibbling at style margins. Prevents forced escalation in the common-good-artifact case.

### Per-primitive caps and budget surfacing

Caps are **per-primitive per-layer**:

- Inner-iteration cap: 4 per outer cycle
- Outer-cycle cap: 3 per primitive per layer
- Restart-epoch cap: 3 epochs per layer (when upstream-conflict loops trigger restarts)

For a layer with K primitives configured, the worst-case reviewer-call budget per primitive is:

- `iterating_calls`   = 4 × 3       = 12 (inner-iter × outer)
- `cross_check_calls` = 1 × 3       =  3 (one per outer cycle, if cross-check configured; else 0)
- `verify_calls`      = 1 × 3       =  3 (one per outer cycle, if cross-check configured; else 0)
- `mechanical_pre_calls`  = 1 × 3 = 3 (if primitive has mechanical pre-check; else 0)
- `mechanical_post_calls` = 1 × 3 = 3 (if primitive has mechanical post-check; else 0)

Total worst-case per primitive (all phases active, cross-check configured): **24 calls**.

Layer worst-case: sum across all configured primitives.

These totals (and the budget line's `max_calls`) count **logical call slots**. Physical helper invocations can exceed them through recovery — Class C/D model-chain attempts, a Class F retry, or a § Cross-provider role fallback (whose failed Class B attempt does not consume a slot). `layer_aggregate_cap` is the limit on **physical** invocations.

#### Layer-aggregate cap (optional)

Projects can declare an optional `layer_aggregate_cap` in config to bound total physical reviewer invocations per layer (e.g., "halt if this layer exceeds 60 physical helper invocations regardless of per-primitive caps"). Default is `unset` — per-primitive caps apply only.

When an aggregate cap is set, the cycle warns the user at 75% of cap reached, halts and escalates at 100%. **Every** 100% halt — on an ordinary call, mid-way through a Class C/D model chain, before a Class F retry, or during a § Cross-provider role fallback — uses the host label **`aggregate-cap-exhausted`**: apply-mode `review-summary.md` Outcome `halt` with that label under Halt events; report-mode Termination `halt-classified aggregate-cap-exhausted`.

One logical slot can cost several physical invocations: one per model tried, plus one Class F retry, plus the failed Class B attempt when a provider switch is issued. A cap set equal to the budget line's `max_calls` therefore leaves no room for those recoveries and will halt where the methodology would otherwise recover.

#### Budget line at layer entry

When more than one primitive is configured for a layer, the host emits a budget line at layer entry as the first user-visible output for that layer:

```
[L=0 budget] primitives=[P1, P2, P5]
             thinking=[P1=standard, P2=standard, P5=N/A]
             output_mode=apply
             max_calls = 18 (P1) + 24 (P2) + 6 (P5) = 48 (semantic 36 + mechanical 12)
```

The line is mandatory whenever multiple primitives are configured. Single-primitive runs may omit it.

### Native session-resumption — available but deferred

Both common reviewer CLIs expose native session continuity (Codex `codex exec resume`; Gemini `gemini -p ... --resume`). These could let a reviewer "remember" prior iterations without re-sending context. **Not used in the current cycle**, for these reasons:

- The artifact mutates between iterations, so session-cached state would be stale (model may carry stale line-number references, prior-state quotes, etc.)
- Sessions are opaque — visibility into what the model "remembers" vs. what we explicitly told it is lost
- The disagreement-required gating in addressed-context relies on explicit context; sessions might bypass it
- Cross-reviewer continuity is impossible (sessions can't be shared between different CLIs)

Worth revisiting if (a) iteration token cost becomes a constraint, or (b) we identify a use case where the artifact is stable across iterations (e.g., resumption of a halted run after vendor capacity recovers, where the artifact hasn't changed in the interim).

### Persistence to canonical run directory

All reviewer outputs and decision logs persist to:

```
<repo-root>/tmp/cross-ai-review/$RUN_ID/
```

This path is non-negotiable — every consumer of the run directory (README, INSTALL, the slash command, the per-call markdown filename glob conventions, the cross-run/cross-model comparison patterns) assumes this exact location. If the project does not have `tmp/` gitignored, **warn the user and recommend adding it** (one line: `tmp/`); do not silently switch to an alternate directory. Never use the OS temp directory (`/tmp/` or `%TEMP%`) — those are hidden and wiped on reboot.

`$RUN_ID` is generated at slash-command entry as `YYYYMMDDTHHMMSS-PID` (UTC timestamp + shell process ID for collision avoidance).

### Cycle-1 expansion is expected

Initial fixes substantively improve the artifact. **From outer cycle 2 onward, growth without proportionate net-new actionable findings is the bloat signal**: surface specifically in escalation diagnostics if outer cycle ≥ 2 grows the artifact without surfacing new structural concerns. Full growth-tracking format lives in § `<written-at>-growth-<O>.md` format.

A finding whose **content tuple** matches a prior iteration's finding and is still non-`pass` is evidence the loop is not progressing on that issue. Title-drift on the same content tuple is normal reviewer behavior and is NOT itself a non-progress signal — the comparison key is the substance, not the label. Record content-tuple repeats explicitly; they feed the escalation diagnostics if cycle 3 doesn't stabilize.

## Output modes

The methodology supports two output modes, selectable per invocation via the `--report` flag on the slash command:

| Mode | How invoked | Iteration | Edits applied | Output | Use case |
|---|---|---|---|---|---|
| **apply** (default) | `/cross-ai-review <args>` | Yes — to convergence (caps unchanged) | Yes — autonomous, host applies valid actionable findings | Updated artifact + audit trail | "Make my artifact better" |
| **report** | `/cross-ai-review --report <args>` | Single-pass per primitive (no inner-iteration loop) | No — findings written to file only | `findings-summary.md` + per-primitive filtered views + audit trail | "Tell me what's wrong; I'll decide what to fix" |

Hard rule: autonomous-apply (no per-finding user confirmation) is unchanged in **apply mode**, the default. Report mode is a distinct opt-in mode with different semantics — it does NOT regress apply mode to per-finding confirmation.

### Why report mode doesn't break the cycle

The autonomous-apply cycle's iteration mechanics depend on edits being applied between iterations. Without applied edits, set-stability is trivially true (and falsely positive), addressed-context can't say anything was "addressed," and verify passes have nothing to verify.

Report mode resolves this by **not running the iteration loop at all**. It is structurally a degradation parallel to single-reviewer mode (no cross-check reviewer): the methodology's machinery runs in a simpler topology. Specifically:

- Report mode runs **single-pass per primitive**: the iterating reviewer runs ONCE (not iterated to set-stability), the cross-check reviewer runs ONCE (if configured), and the verify pass is **skipped entirely** (nothing to verify against).
- Termination is reported as `single-pass complete`, **never** as `stable`. Set-stability semantics do not apply.
- If multiple reviewers run, their findings are aggregated independently — not deduped via the iteration mechanism.
- Mechanical pre-checks run as in apply mode. Mechanical post-checks also run in report mode, but as a **re-validation of the unchanged artifact** rather than a regression check after edits.

### Report-mode pipeline (per primitive per layer)

For each declared primitive in this layer:

1. **Mechanical pre-check** (if the primitive has one) — same as apply mode. Findings collected.
2. **Iterating reviewer** runs ONCE — *if the primitive has a semantic phase* (P1, P2, P4, P6). For terminally-mechanical primitives (P3, P5), this step is skipped entirely. Findings collected. No N>1 iteration; no addressed-context referencing prior fixes (because none exist).
3. **Cross-check reviewer** runs ONCE if configured AND if the primitive has a semantic phase. Findings collected.
4. **Verify pass** is **skipped** (no edits to verify).
5. **Mechanical post-check** (if the primitive has one) — runs once against the unchanged artifact. Functions as a re-validation of findings (e.g., a P5 hook re-run confirming command output matches).
6. Findings adjudicated by the host (validity rubric + severity baseline + dedup).
7. Findings written to `findings-summary.md` (and per-primitive filtered views).

There is no outer-cycle continuation in report mode. A single pass through every configured primitive is the run.

For terminally-mechanical primitives (P3, P5), report mode runs only steps 1, 5, 6, 7 — mechanical pre, mechanical post, host adjudication, write to summary. No reviewer calls.

### Output format

The canonical output is a single file: `findings-summary.md` at the top of the run directory. **Per-primitive files (`findings-P1-authority.md`, etc.) are generated filtered views of the canonical**, not separate sources of truth.

`findings-summary.md` structure:

```markdown
# Findings — <RUN_ID>

**Date**: <ISO 8601 UTC>
**Mode**: <cross-AI | single-reviewer>
**Output mode**: report
**Artifact(s)**: <files reviewed, comma-separated>
**Termination**: single-pass complete
**Configured primitives**: <list, e.g., P1, P2, P5>

## Per-primitive findings

### P1 — Authority adherence
<findings, ordered by severity then file/location>

### P2 — Coverage interpretation
<findings>

... (one section per configured primitive)

## Aggregate counts
- Total findings: <n>
- By severity: <breakdown>
- By kind: <breakdown>
- By primitive: <breakdown>

## Provider fallbacks
<none | one line per § Cross-provider role fallback switch>
```

(This is an outline; the canonical template is § `findings-summary.md` format.)

Each finding entry uses this shape:

```markdown
#### <Title> — <kind> / <severity>
- **File**: `<file>`
- **Location**: `<location>`
- **Origin**: <iterating-reviewer | cross-check-reviewer | mechanical-pre | mechanical-post>
- **Source**: <reviewer | evidence>
- **Origin detail**: <reviewer's verbatim detail | host-run command output | hook name + exit context>
- **Origin suggestion**: <reviewer's verbatim suggestion | "none" | mechanical hooks have no suggestion field>
- **Host adjudication**: ✓ valid · reported-valid | ✗ invalid · reported-invalid
- **Host reasoning**: <validity rubric category + reasoning>
- **Host severity adjustment**: <none | downgraded from <X> to <Y>: reason>
```

The **Origin detail** and **Host adjudication** fields are kept separate so users see both layers and can override the host's judgment if they disagree. Raw reviewer outputs and raw mechanical-hook stderr remain in per-call audit files unchanged.

**Origin** captures four possibilities — the two semantic-reviewer roles plus the two mechanical phases. Origin=`mechanical-pre` carries `Source=evidence`, comes from the host's pre-pass deterministic check, and uses the hook's command output as `Origin detail`. Origin=`mechanical-post` captures the same shape but from the post-pass re-validation.

**Mechanical pre/post disagreement.** When `mechanical-post` produces findings that differ in count or content from `mechanical-pre` against the same unchanged artifact, the disagreement is itself surfaced as a finding (not silently collapsed). It appears in `findings-summary.md` under the relevant primitive with kind `risk` (default severity medium) and Origin `mechanical-post`, naming the divergence. This is the mechanical-side analogue of M4 (nondeterminism) and uses the same disposition: by default a finding (not a halt), configurable to halt when the affected hook is declared `deterministic: true`. Apply mode and report mode share this disposition; report mode additionally surfaces the finding in `findings-summary.md` because there is no iteration loop to absorb it.

### Addressed-context in report mode

Apply mode's addressed-context preamble says "the following findings have been addressed" — that wording cannot be used when no edits were applied. Report mode uses a **`reported-context`** preamble form instead:

> The following findings were raised in earlier passes of this run. They have NOT been applied (this is a report-only run). The reviewer may re-raise any of them; repeats will be aggregated as additional evidence rather than rejected as already-addressed.

In report mode, **repeats are not auto-rejected** as duplicates the way apply mode rejects re-raises without disagreement. Findings raised by multiple reviewers (or by the same reviewer across passes) are aggregated in `findings-summary.md` with reviewer attribution, not deduplicated away.

### Decision-state taxonomy in report mode

Apply-mode and report-mode use distinct decision-state taxonomies. Apply-mode states have precise meanings:

- **`applied`** — the host changed the artifact in response to this finding.
- **`skipped`** — the finding is valid but not actionable (e.g., `kind=pass`); no action taken.
- **`already-addressed`** — the finding is valid but the underlying issue was already resolved by a prior finding's edit; no new edit needed.
- **`upstream-conflict-deferred`** — the finding is valid but contradicts an upstream-layer authority; deferred per § Cross-layer findings (upstream-conflict). No edit applied to current layer.
- **`withheld-class-e`** — the finding came from a Class E (silent fallback) call; not used because review integrity is compromised. Findings remain in the per-call file for audit but are not applied.

Report mode adds two new states:

- **`reported-valid`** — host's adjudication concluded the finding is valid. The user is expected to act on it. Source field captures whether the finding came from a reviewer or evidence (mechanical check).
- **`reported-invalid`** — host's adjudication concluded the finding is invalid (per the validity rubric). Reasoning is logged in the per-call audit file and in the `findings-summary.md` entry.

Re-parsing contract recognizes these two new states. Apply-mode states remain apply-mode-only — they do not appear in report-mode runs (which never apply edits).

### Halt taxonomy in report mode

Halt behavior is largely unchanged:

- **Class E (silent fallback)** still halts immediately — review integrity depends on findings being attributable to the requested model.
- **M1 (tool unavailable)** with `required: true` still halts the layer. With `required: false`, it records a finding and proceeds.
- **M5 (unexpected mutation by read-only hook)** still halts (cycle's read-only invariant for the artifact is compromised).
- **M2-M4** remain findings (not halts) unless the project explicitly configures otherwise.

Report mode does NOT change halt semantics — the same conditions that halt apply mode halt report mode.

### Final self-critique in report mode

Apply mode runs a per-layer final self-critique pass that performs **dismissal-verification** (re-reading rejected findings against the artifact to confirm rejection reasons cite content, not the host's reasoning alone) plus the project's final-pass criteria evaluation.

In report mode, dismissal-verification is structurally not applicable — no edits were applied, so there is no post-edit state to verify rejected findings against. Therefore:

**Final self-critique is SKIPPED in report mode.** The host adjudication step that runs as part of the report-mode pipeline (validity rubric + severity baseline + dedup) IS the host's contribution to filtering in report mode; it covers the same intent as the final-pass criteria evaluation but at the per-finding level rather than as a separate post-cycle pass.

If a project's final-pass criteria includes checks that should still run in report mode (e.g., "verify no placeholders remain"), those checks are appropriate to declare as P5 validation hooks (mechanical) or P6 checklist items rather than as final-pass criteria, so they run naturally as part of the report-mode pipeline.

### Termination semantics

The termination record for a report-mode run is one of:

- **`single-pass complete`** — the run completed all configured primitives in a single pass without halt. Findings written to `findings-summary.md`.
- **`halt-classified <halt-label>`** — the run halted on a Class A-G or M1-M5 condition per the halt taxonomy, or on a run-stopping host label: `B-providers-exhausted` or `aggregate-cap-exhausted`. The `halt-classification.md` is the termination record; whatever partial findings exist at halt time are written to `findings-summary.md` with a banner indicating the run halted.

The `single-pass complete` label applies ONLY to non-halted runs. A recovered Class B provider switch (`## Final action`: `provider fallback to <to>`) is a call halt, not a run halt — the run can still end `single-pass complete` with a `halt-classification.md` present (§ Cross-provider role fallback → Call halt vs run halt). Halted report runs use the existing halt-classification audit pattern unchanged.

## Thinking levels

Reviewer calls (semantic primitives only) consume reasoning effort that affects cost and quota. The methodology specifies thinking levels using a **reviewer-agnostic abstract vocabulary**; provider helpers translate to native form internally.

### Vocabulary

Three abstract tiers:

| Level | Intent |
|---|---|
| `fast` | Minimum cost; appropriate for quick screening |
| `standard` | Balanced; appropriate for routine review |
| `deep` | Maximum effort; appropriate for complex semantic judgment |

These are the **only** levels the methodology recognizes. Provider helpers map abstract → native (e.g., a Codex helper maps `standard` to `model_reasoning_effort=medium`; a provider with no thinking-level knob, such as the Gemini CLI, records `unsupported`). The mapping is a **helper-owned implementation detail**; the methodology does NOT enumerate native values.

Configuration must remain schema-governed and auditable. **There is no "helper-edit escape hatch"** — users wanting to override native values must do so through the schema (a future v2 extension if needed), not by editing helper scripts directly. Local helper edits would bypass the audit trail and break reproducibility.

### Default per-primitive levels

The methodology recommends **conservative defaults**: every semantic primitive defaults to `standard`. Projects opt up to `deep` per primitive when the use case warrants it.

| Primitive | Default | Notes |
|---|---|---|
| P1 — Authority adherence | `standard` | Documented as the best candidate for a project-level `deep` override when authority interpretation is complex or high-risk. |
| P2 — Coverage interpretation | `standard` | |
| P3 — Linkage | N/A | Mechanical primitive; no thinking applies. |
| P4 — Structural rules | `standard` | |
| P5 — Validation hooks | N/A | Mechanical primitive; no thinking applies. |
| P6 — Checklist | `standard` | |

P3 and P5 are **terminally N/A** unless a future semantic sub-pass is added to those primitives. The audit header for mechanical-phase calls records `Thinking level: N/A (mechanical)`.

### Override hierarchy

Effective thinking level for any reviewer call is resolved in this precedence:

1. **Project per-primitive override** — declared in the project extension's `### Thinking levels (per-primitive)` subsection.
2. **Provider default** — declared in the user's `~/.claude/cross-ai-review-config.json` as `providers.<name>.thinking_level`.
3. **Methodology fallback** — `standard` for semantic primitives; N/A for mechanical primitives.

### Validation of project-extension declarations

Project-extension thinking-level overrides are schema-validated at slash-command entry. The cycle fails fast (does not start) when:

- An override is declared for a primitive the project hasn't otherwise configured (declared in the extension's primitive sections). This catches typos like declaring `P7` (no such primitive) or declaring P2 thinking but no P2 coverage mapping — both render the override unreachable.
- An override is declared for a terminally-mechanical primitive (P3, P5). These primitives have no semantic phase to which a thinking level applies; the override is meaningless. If a future v2/v3 introduces a semantic sub-pass for a currently-mechanical primitive, the override schema will gain that primitive at the same time; until then it is rejected.
- An override value is not one of the abstract levels (`fast | standard | deep`).

Failure messages cite the offending declaration and name the rule violated, so users can correct without guessing.

This is schema-governed validation, not silent no-op behavior — the goal is reproducibility and typo detection, not lenient acceptance.

### Resolution stability

Effective thinking level is **resolved once per primitive call type at layer entry** and remains stable across:

- Inner iterations (apply mode)
- Outer cycles (apply mode)
- Single-pass execution (report mode)

On a Class C/D fallback to a different model in the chain, the **abstract** level stays the same but the **native** value may change (different model, possibly different mapping). The native value is re-audited on every fallback.

**Exception — Class B provider switch.** Each § Cross-provider role fallback switch re-resolves the switched role's level once through § Override hierarchy for the new provider (a project per-primitive override, if any, still wins and so does not change). Any change is audited in the replacement call's `**Provider fallback**` header. The value then stays stable until that role switches again; a later switch resolves afresh and does not keep the previous replacement's abstract or native value.

### Audit header format

Per-call `.md` headers carry a single `Thinking level` field. The field has two canonical grammars — one for semantic-phase calls, one for mechanical-phase calls — re-parsers may exact-match on either.

**Semantic-phase grammar** (Phase ∈ {`semantic-iterate`, `semantic-cross-check`, `semantic-verify`}):

```
**Thinking level**: <abstract> (native: <native-value-or-marker>)
```

Where `<abstract>` is `fast | standard | deep` and `<native-value-or-marker>` is the provider helper's resolved native value (e.g., `codex model_reasoning_effort=medium`) OR the literal marker `unsupported` when the provider has no supported thinking-level knob.

Examples:

```
**Thinking level**: standard (native: codex model_reasoning_effort=medium)
**Thinking level**: deep (native: codex model_reasoning_effort=high)
**Thinking level**: standard (native: unsupported)
```

**Mechanical-phase grammar** (Phase ∈ {`mechanical-pre`, `mechanical-post`}):

```
**Thinking level**: N/A (mechanical)
```

This is the **exact literal form** for mechanical-phase calls. No abstract level appears (none applies); the parenthetical is `(mechanical)` not `(native: ...)`.

Re-parsing contract for the field:

- A line matching `^\*\*Thinking level\*\*: (fast|standard|deep) \(native: ` is a semantic-phase record; capture both the abstract level and the native value.
- A line matching `^\*\*Thinking level\*\*: N/A \(mechanical\)$` is a mechanical-phase record; no abstract level applies.
- Any other shape is malformed and surfaces as a re-parsing finding (severity medium per § Re-parsing contract).

The `unsupported` marker is recorded explicitly — never silently omitted — so future forensic review can distinguish "this provider couldn't honor the level" from "we forgot to record it."

### Stale-config error

The pre-v1 config field `providers.codex.reasoning_effort` is **removed without a compatibility alias**. A config still containing it must fail loudly with an actionable error:

```
ERROR: providers.codex.reasoning_effort is removed in v1.
Replace with providers.codex.thinking_level using:
  low    → fast
  medium → standard
  high   → deep
```

Validation runs at slash-command entry. Stale configs prevent the run from starting, with the migration mapping included in the error message.

### Helper translation contract

Each provider helper documents its abstract → native mapping in its README. The mapping is helper-owned implementation, not methodology content. The contract:

- Helpers MUST accept `--thinking-level <fast|standard|deep>` and translate internally.
- Helpers MUST emit the resolved native value for inclusion in the per-call audit header.
- Helpers running on an `N/A` primitive (mechanical phase) are not expected to receive `--thinking-level`.
- Helpers running on a provider that doesn't support thinking-level control MUST record `native=unsupported` in the audit value.

The helper interface is `--thinking-level <abstract>` — universal, replacing the legacy Codex-only `--reasoning <effort>` parameter.

## Configuration

Provider, model, and role choices are read from a config file at **`~/.claude/cross-ai-review-config.json`**. This file is the user's source of truth — they edit it when they want to swap which provider is iterating, prefer a newer model, or drop a provider entirely. They do **not** need to edit it just because they installed or uninstalled a CLI; the slash command auto-detects which CLIs are present at runtime.

### Schema

```json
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
    }
  },
  "role_preference": ["codex", "gemini"],
  "layer_aggregate_cap": null
}
```

- `providers.<name>.models` — left-to-right preference. The first entry is the preferred model; subsequent entries form the documented fallback chain consulted by the halt-signal taxonomy on Class C/D failures.
- `providers.<name>.thinking_level` — abstract level (`fast | standard | deep`). Default `standard`. Applied to every semantic call this provider makes unless overridden by a project extension's per-primitive declaration.
- `role_preference` — providers in iterating-first order. The first available provider fills the **iterating reviewer** function; the next fills the **cross-check reviewer** function. Swap the order to swap functions. Entries after the first two are **fallbacks**: used at startup when an earlier entry is unavailable, and mid-run when a role's provider halts Class B (see § Cross-provider role fallback). The list is the user's to change as providers, quotas, and preferences change over time; there is no per-invocation override.
- `providers.openrouter.min_balance_usd` — optional number, default `5.00`; the credit floor below which the OpenRouter helper refuses a call as Class B (§ OpenRouter API). It is a safety stop only: spending still needs the user's per-run approval and budget.
- `layer_aggregate_cap` — optional integer; bounds total **physical helper invocations** per layer regardless of per-primitive caps (a Class B attempt and each invocation of its replacement each count 1 — § Cross-provider role fallback → Budget accounting). Default `null` (no aggregate cap; per-primitive caps apply only).

### Resolution order at runtime

Read every invocation (microsecond cost; ensures edits take effect immediately):

1. Per-invocation overrides (none currently defined; reserved for future flag support)
2. Project's `CLAUDE.md` `## Cross-AI Review Extension` → `### Provider override` subsection
3. Global config: `~/.claude/cross-ai-review-config.json`
4. Shipped defaults (Codex iterating with `gpt-5.5` chain, Gemini cross-check with `gemini-3.1-pro-preview` chain, both at `thinking_level: "standard"`)

Merge semantics across precedence layers are **shallow per-top-level-key replacement** — a higher layer's `providers` (or `role_preference`) entirely replaces the lower layer's. Within `providers`, including a provider means restating its full intended block; partial-block inheritance is intentionally not supported, to avoid silent surprises like a `models` override leaving a `thinking_level` from the global tier.

### Auto-detection of installed CLIs

After loading config, run a presence check for **each provider declared in `providers`**. The probe set is derived mechanically from the loaded config — it is exactly `keys(config.providers)`, never a hardcoded provider list and never a name carried over from memory or from this document's examples. A provider name must not be probed unless it is a key in the config loaded this run, and a key that is present must not be skipped. For each provider, resolve a status: `available` (CLI on PATH, a helper **runnable on this platform** present, and — where a non-interactive auth check exists — authed), `not-installed` (`command -v` finds nothing), `missing-helper` (CLI present but no helper runnable here: `<provider>-call.sh` on macOS / Linux / WSL / Git Bash, `<provider>-call.ps1` on native Windows PowerShell — so a bash-only helper such as `grok-call.sh` or `openrouter-call.sh` on native PowerShell is `missing-helper`, and is never chosen as a role or a § Cross-provider role fallback replacement), or `signed-out` (CLI present but a non-interactive auth check fails). Providers whose CLI has no non-interactive auth check defer the auth determination to first-call halt classification (a Class A on the real call). An **API provider** has no CLI to probe: `openrouter` is `available` when `curl` and `jq` are on PATH, `OPENROUTER_API_KEY` is set and non-empty, its helper is runnable here, and `openrouter-call.sh --balance --min-balance <providers.openrouter.min_balance_usd, default 5.00>` exits 0 (no spend); `low-credit` when that exits 2 (balance below `min_balance_usd`); `signed-out` when it exits 1; `unavailable (Class <X>)` for any other exit (the balance could not be read; report the class, e.g. F); and `not-installed` only when `curl`, `jq` or the key is missing (§ OpenRouter API). `available` here means only that it **could** be used: as a paid provider it fills a role only after the user approves it with a budget for this run (§ OpenRouter API → Approval and budget), and a `low-credit` or declined `openrouter` counts as unavailable everywhere below (§ Single-reviewer mode, § Cross-provider role fallback). This config-driven probe is what makes "the user installed a new CLI last week" work without a config edit, and — equally important — what prevents a configured-and-installed provider (e.g. `agy`) from being silently skipped because the orchestrator only checked the historically-documented providers (`codex`, `gemini`).

**`role_preference` coverage is mandatory.** Every provider named in `role_preference` must have a probe result from this run. If a `role_preference` entry was never probed — or the orchestrator probed a name that is not a key in `config.providers` — that is a host-resolution error and halts as Class A (provider-resolution error), naming the mismatch. Silent substitution of one provider's check for another is the canonical wrong-check bug and must surface loudly, not degrade.

**Surfacing.** The per-provider status for every key in `providers` is printed in the invocation's config line (see § Per-iteration progress reporting) so a skipped-but-configured provider is visible immediately rather than discovered only when the cross-check never runs.

### Single-reviewer mode

Single-reviewer mode is the cycle's behavior when only one provider is genuinely `available`: the iterating reviewer function runs as configured; cross-check and verify phases are skipped per § Pipeline structure. Validity judgment, severity baseline, addressed-context, disposition pass, growth tracking, and final self-critique all still run. The audit trail records the mode in each per-call `.md` file's header and in the final `review-summary.md`.

Entering single-reviewer mode is **never silent when it would drop a configured reviewer**. `role_preference` fills exactly two roles — the first `available` provider becomes the iterating reviewer, the next becomes the cross-check reviewer; any further entries are fallbacks (consulted only per § Cross-provider role fallback). So the relevant question is how many providers resolve `available`, not how many are declared. The branches below are evaluated in order:

- **Zero providers in `role_preference` resolve `available`** (evaluated first): there is no reviewer to run. Halt before any call as a Class A-equivalent startup error naming each provider and its status/remediation (e.g. `codex login`, install the CLI, install the helper). Single-reviewer mode is not an option here.
- **`role_preference` declares a single provider, and it resolves `available`:** single-reviewer mode is the intended configuration — proceed.
- **`role_preference` declares two or more providers and at least two resolve `available`:** both roles are filled — run normally. A declared-but-unavailable *third+* fallback does NOT cause degradation and does NOT pause (the fallback was never going to run; surface its status in the `reviewers:` line and continue).
- **`role_preference` declares two or more providers but exactly one resolves `available`** (so the cross-check role cannot be filled — a needed reviewer is `signed-out`, `not-installed`, or `missing-helper`): that is a degradation, not a configuration. The cycle does NOT auto-enter single-reviewer mode. It surfaces each unavailable provider with its reason and remediation and lets the user decide — re-authenticate and resume, proceed in single-reviewer mode explicitly, or abort to fix.

This preference for a loud pause over a quiet degrade is the same stance § Halt-signal taxonomy takes everywhere else (and the slash command's § Notes on signal detection restates it for live runs): prefer false-halt to silent-degrade.

### Common edits

- **Adopt a new model** (e.g., `gpt-5.6` ships): prepend it to the relevant `providers.<name>.models` list.
- **Swap iterating/cross-check assignment**: swap the order of `role_preference`.
- **Route around a provider that is out of quota or credits**: nothing to edit for the current run — Class B triggers § Cross-provider role fallback automatically when a `role_preference` entry **beyond the two role-holders** resolved `available` at startup (listing an uninstalled, helper-less, or signed-out provider does not prevent `B-providers-exhausted`). To avoid the wasted first call on later runs, move that provider later in `role_preference` (or remove it) until its quota resets.
- **Drop a provider permanently**: remove it from `role_preference` **and** delete its `providers` block. Deleting only the block leaves a `role_preference` entry with no probe result, which halts at startup (§ Auto-detection of installed CLIs). Merely uninstalling the CLI marks it `not-installed`: if that leaves exactly one available reviewer (with two or more declared), the run pauses per § Single-reviewer mode rather than dropping it silently; if it leaves zero, the run halts at startup (Class A-equivalent).
- **Add a provider later**: install/auth its CLI; if it's already in `providers` and `role_preference`, the next invocation uses it automatically.
- **Increase thinking-level globally**: set `providers.<name>.thinking_level` to `deep`. (Will be overridden per-primitive if the project extension declares overrides.)

## Project extension discovery

Before invoking reviewers, check the project's `CLAUDE.md` (the project root, not this global file) for a section titled `## Cross-AI Review Extension`. If present, that section names:

- **Authority documents** — layered DAG declaration. See § Layered review pattern → DAG identification.
- **Per-primitive declarations** — which primitives are configured for this project, with their content (authority pairs, ID schemas, coverage mappings, structural rules, validation hooks, checklist items).
- **Thinking levels (per-primitive)** — overrides to the provider default for specific primitives.
- **Severity discipline overrides** — project-specific rules that sharpen the generic severity baseline.
- **Final-pass criteria** — what the host's per-layer final self-critique evaluates against (apply mode only; skipped in report mode).
- **Provider override** — project-pinned config that takes precedence over the user's global config.

If the project has no extension section, the cycle runs with **minimal profile** defaults — see § Minimal profile.

Templates and methodology documents remain owned by the project; the global cycle composes with them, it does not replace them.

## Read-only is non-negotiable

Reviewers MUST NOT modify any artifact under review. The host (Claude) is the only entity that edits artifacts between review iterations. Reviewers report; host applies.

Always invoke reviewer CLIs with read-only sandboxing. NEVER use any of these flags:

- Codex: `--full-auto`, `--dangerously-bypass-approvals-and-sandbox`, `-s workspace-write`, `-s danger-full-access`
- Gemini: `-y` / `--yolo`, `--approval-mode auto_edit`, `--approval-mode yolo`, `--approval-mode default`
- Grok: `--always-approve`, `--permission-mode bypassPermissions`, `--permission-mode acceptEdits`, `--permission-mode auto`, `--permission-mode plan` (changes the answer shape), `--sandbox read-only` in place of the tool allowlist (verified not to block writes), and any `--tools` list that includes a shell, write, or edit tool
- agy: `--dangerously-skip-permissions`, `--mode accept-edits`, `--mode auto`, and any call made without the per-call `--settings` deny-list below
- OpenRouter: any `tools`, `tool_choice` or `plugins` field in the request (the model must have nothing to call), a router model (`openrouter/*`), a `:variant` model suffix, and `provider.allow_fallbacks` other than `false`

Required flags every invocation:

- Codex: `-s read-only`
- Gemini: `--approval-mode plan`, run from an empty neutral directory with `--skip-trust` (see § Gemini CLI — in an untrusted folder Gemini CLI ≥ 0.70 silently overrides `plan` to `default`)
- Grok: `--tools read,grep,glob --permission-mode dontAsk --disable-web-search --no-subagents --no-memory`, stdin closed (`< /dev/null`), plus environment variables that stop grok loading Claude Code's and Cursor's MCP servers and hooks, and an empty temporary `HOME` with `GROK_HOME` at the real `~/.grok` so Claude Code plugins, their hooks and `~/.claude/CLAUDE.md` are not loaded (see § Grok CLI; the tool allowlist is load-bearing; `--sandbox read-only` alone was verified NOT to block writes)
- OpenRouter: a request with no tools, `provider.allow_fallbacks: false` and `provider.data_collection: "deny"`, the key passed on stdin (see § OpenRouter API)
- agy: `--settings '{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)"]}}'` on **every** agy call the helper makes, including its model self-report call; requires agy ≥ 1.5.20 (the helper's version guard halts Class A otherwise) and a passed § agy CLI → Verification gate before agy is configured. No `--mode` flag is passed (agy's default mode applies); the deny-list is the only write control, and how an explicit `--mode` would interact with `--settings` is unverified — hence `--mode accept-edits` / `--mode auto` are forbidden

Helper scripts enforce this. The slash command does not invoke reviewer CLIs directly — it invokes through helpers that hard-code the read-only flags. This prevents accidental flag-reordering or copy-paste errors from compromising the read-only invariant.

**Known residual risk — hooks and MCP servers from the reviewer CLI's own configuration.** The flags above stop the **reviewer model** from writing or running commands. They do not stop code the CLI itself is configured to run at startup or around tool use: lifecycle **hooks** (shell commands the CLI runs on events such as session start) and **MCP servers** (and their pre-approved tools). Those still load where the helper does not isolate them, and a hook that writes files would run during a review. Where each CLI loads them from:

- **Grok:** grok's own configuration under `GROK_HOME` (`~/.grok`) and installed grok plugins. Claude Code's and Cursor's MCP servers and hooks, and Claude Code plugins, are switched off or isolated (see § Grok CLI).
- **Gemini:** the user's Gemini CLI settings (`~/.gemini/settings.json`: `hooks`, `mcpServers`) and installed extensions. Project settings are not loaded, because the helper runs Gemini from an empty neutral directory.
- **agy:** the user's agy configuration **and the workspace's `.agents/hooks.json`** — agy runs in the caller's working directory, so a hook file in the repo under review can run. Whether the per-call `command(*)` deny also blocks hook processes is **unverified**, and the § agy CLI → Verification gate does not exercise hooks (it runs in a fresh, empty temporary directory).
- **Codex:** MCP servers and any `notify` program in `${CODEX_HOME:-~/.codex}/config.toml`. The `-s read-only` sandbox confines the model's shell commands; whether it also confines MCP server processes or `notify` was not verified.
- **OpenRouter:** not affected — an API call with no tools that reads nothing locally.

Until the helpers isolate or detect this configuration, it is the user's responsibility: keep the reviewer CLIs' hook and MCP configuration free of anything that writes files or runs mutating commands, and before reviewing a repository with agy, check it for a `.agents/hooks.json` (review untrusted repositories with another provider). The host states this residual risk when it reports a review's read-only guarantee; it does not claim more than the flags above provide.

The read-only invariant also applies to **mechanical hooks** (P5). Hooks declare side-effect categories (read-only, generated-output-allowed, snapshot-updating, environment-dependent — see § P5 — Validation-hook execution (mechanical)). The host snapshots the worktree before each hook runs and verifies post-hook state matches the declared category. Unexpected mutations (M5) halt immediately.

## Halt-signal taxonomy

When a reviewer call fails, **classify the failure before deciding** whether to halt, retry, or fall back. The cycle uses two parallel taxonomies — one for AI-reviewer failures (Class A-G), one for mechanical-hook failures (M1-M5). The two are independent; a layer can have AI halts AND mechanical halts simultaneously, recorded with class prefix to disambiguate.

**Where the classification rules live.** The helpers apply the classes below with one shared, ordered rule table, `helpers/classify-rules.json` (installed next to the helpers): per provider, rows of "this error text and/or HTTP status → this class", first match wins, read by every bash and PowerShell helper. Structural checks (exit codes, envelope shape, schema validation, the Class E model check, timeouts) stay in each helper's code, as do the wording-dependent steps that are not class rules (which text is collected as the signal, agy's deny-list refusal removal, Gemini's benign Ripgrep warning). The per-provider sections below describe each provider's order; the rules file is the authority for the exact patterns. A missing or invalid rules file is an argument error (helper exit 8), never a guess.

### AI reviewer classes (A through G)

**Class A — Confirmed hard halt** (always abort, no fallback):
- Authentication / permission errors (401, 403) — **exception:** a Grok HTTP 403 whose message is the content refusal `permission-denied: I'm sorry, I can't help with that request` is Class G, not A (§ Grok CLI), and so is an OpenRouter HTTP 403 whose message says the input was flagged by moderation (`moderation` / `flagged`; § OpenRouter API) — both are content refusals, not account problems; any other 403 stays A
- Account suspended / billing issue — **excluding** exhausted account quota or prepaid credits, which are Class B for every provider. An HTTP `402` that a provider's Class B bullet does not recognize is Class G (triage), not A
- Persistent network failure after one quick retry
- Caller-supplied invalid request (400 with structured error code, e.g., `INVALID_ARGUMENT`, `invalid_request_error`, or `invalid_json_schema` — including malformed `--output-schema` rejected by the structured-output API at request time before any model reasoning runs) — **except** a model-not-found signal, which is Class D (§ Class D)

**Class B — Account quota exhausted** (user-level, persistent until reset):
- Codex: one of Codex's own errors (§ Codex CLI → Error source) contains `payment required`, `usage limit`, `monthly quota`, `daily quota`, plus a non-zero exit or empty output
- Gemini: structured error with `code: 429`, `status: RESOURCE_EXHAUSTED`, and `details[].reason: QUOTA_EXCEEDED` (NOT `MODEL_CAPACITY_EXHAUSTED`); **or** HTTP `402` / `Payment Required` "Your prepayment credits are depleted" (prepaid API credits exhausted — account-level, persists until top-up, so B rather than A's "billing issue")
- agy: `RESOURCE_EXHAUSTED (code 429): Individual quota reached … Resets in <duration>` (observed live; the `Individual quota reached` text distinguishes account quota from vendor capacity), or `upgrade your subscription` / quota-reached / credits-depleted / payment-required text (helper patterns; not yet observed live)
- Grok: positive account evidence only — quota / usage-limit / insufficient-credit / payment-required text, or HTTP `402`. A bare HTTP `429` is **not** B on its own: with capacity/overload text it is Class C, and with neither quota nor capacity evidence it is Class G (patterns per the helper; not yet observed live)
- If a `retry-after` header or `retryDelay` field (or agy's `Resets in <duration>`) is parseable → use it; otherwise classify reset as "unknown — likely a daily or monthly window"
- Action: the call halts for this provider (a **call** halt, not a run halt). In `/cross-ai-review` the orchestrator then applies § Cross-provider role fallback, unless the layer's remaining `layer_aggregate_cap` budget cannot pay for the replacement — then it halts and escalates per § Layer-aggregate cap and records a pending switch. The **run** halts as `B-providers-exhausted` when no eligible provider remains. `/clarify` does not consult `role_preference`: a Class B there halts that run (clarify.md hard rule #3). B never triggers model-chain fallback within the same provider (quota and credits are account-level, so the provider's other models share them). User options once the run halts: wait for the quota window to reset or top up credits, reorder `role_preference`, or skip the artifact.

**Class C — Server-side capacity exhausted** (vendor's servers overloaded, not the user). Has two sub-classes:
- **C1 (transient)**: typically clears in 10-30 minutes
- **C2 (sustained)**: persists across multiple retry attempts spanning >30 minutes; may indicate regional issue, account-tier rate limit, or sustained vendor service overload
- Gemini: structured error with `code: 429`, `status: RESOURCE_EXHAUSTED`, and `details[].reason: MODEL_CAPACITY_EXHAUSTED` (not `QUOTA_EXCEEDED`). Error type `RetryableQuotaError` from Gemini CLI is a Class C indicator.
- Codex: HTTP 503/529, "service overloaded", "try again later"
- agy: `resource_exhausted` or capacity text that matches **none** of the agy Class B patterns — the B patterns are tested first, so any `resource_exhausted` carrying a B phrase (`Individual quota reached`, `upgrade your subscription`, quota/credit text) stays Class B
- Grok: overloaded / capacity text or HTTP 503/529, including a 429 that carries capacity text — tested **before** Class B
- Action: try the next model in the documented fallback chain. If the entire chain returns Class C, halt that call as **`C-chain-exhausted`** and write the halt-variant per-call audit file. Sub-class disposition:
  - First attempt → record halt-classification reason as "C1 — transient, retry in 10-30 minutes"
  - If a retry attempt >30min later still hits chain-wide Class C → reclassify as C2 ("sustained service capacity, skip and try tomorrow")

  **Cross-run state — human-facing guidance only.** The C1 → C2 reclassification rule is **human-facing triage guidance**, not an automated cycle behavior. Each `/cross-ai-review` invocation runs in an isolated `$RUN_ID` directory and halts immediately on chain-exhaustion; the cycle does NOT inspect prior run directories to compute the >30min window. The reclassification narrative is for the user reading two `halt-classification.md` files from separate runs and deciding whether to re-attempt soon (C1) or wait until tomorrow (C2). No global cross-run state file is read or written; no automated promotion of C1 → C2 occurs. Implementations MUST NOT add cross-run state machinery to automate this — the user's decision is the authoritative signal.
- NOT an account-quota issue; the user changing their billing arrangement won't help in either sub-class.

**Class D — Model not available on this account** (account configuration):
- Gemini: HTTP 404 with `ModelNotFoundError` ("Requested entity was not found")
- Grok: `unknown model id` (observed live) or `Couldn't set model`
- agy: unknown / invalid model text
- A model-not-found signal stays Class D even when delivered as a structured HTTP 400 — the Class A structured-400 rule applies only to other invalid-request errors (see the ordered lists in § agy CLI and § Grok CLI)
- Action: skip this model; try the next in the fallback chain. If a fallback succeeds, label the run with the actual model used (do not silently report the requested-model name). If **every** model in the provider chain returns Class D for the same logical role call, halt that call as **`D-chain-exhausted`** and write the halt-variant per-call audit file. Do NOT silently re-resolve the role (e.g., promoting cross-check to iterating) — role re-resolution is a configuration decision the user must make explicitly. Recovery: (a) update `providers.<name>.models` in the config to slugs the account has access to, (b) drop the provider entirely, or (c) skip the artifact for now.

**Class E — Silent model fallback** (catastrophic for review integrity, ALWAYS halt):
- Response's reported model field does not match the model passed via `-m`, AND the reviewer call did NOT explicitly fall back via the documented chain
- Gemini's documented Pro→Flash auto-degrade is the canonical example
- Action: immediate halt, no exception. The review's integrity is compromised because findings can no longer be attributed to the requested reviewer.

**Class F — Suspected transient bug**:
- Error message contains content irrelevant to the API call (e.g., `Ripgrep is not available` mixed into a Gemini API failure)
- Error structure inconsistent with documented format
- Single retry after 10-30 seconds → if it succeeds, log as `retried-after-suspected-bug` and proceed. If it fails, the **retry's own helper result** decides: a retry the helper classified A/B/C/D/E/G follows that class's policy (e.g. a retry that now shows quota evidence is Class B and may trigger § Cross-provider role fallback); a retry that is Class F again halts as **F-after-retry**. The host never reclassifies an F from its own reading of stderr or output text — only the helper's patterns decide a class, so a quoted word can never invent a Class B (and a fallback, possibly to paid OpenRouter)
- Do NOT loop on this — one retry only, then escalate

**Class G — Unclassified**:
- Error pattern doesn't match any class above
- Action: halt and surface the raw error to the user for triage. Do not silently continue or guess — unclassified errors may include security-relevant signals (token leak, unexpected backend call, etc.).
- **Triage direction** to record in `halt-classification.md` and surface to the user: (a) check the vendor's status page for known incidents, (b) check whether your installed CLI version matches the vendor's current stable release, (c) check local network state and DNS, (d) inspect the raw error for references to other CLIs/tools the reviewer might have invoked unexpectedly, (e) check whether the error includes any token, key, or credential material — if so, treat as a security incident and rotate before proceeding.

### Mechanical hook classes (M1 through M5)

**M1 — Tool unavailable**:
- Command not found, install required, or permission denied to execute the hook command
- Action depends on hook's `required` flag:
  - `required: true` → halt the layer with M1 (analogous to Class A — configuration error)
  - `required: false` → record a finding ("hook X unavailable, validation skipped") and proceed

**M2 — Command error**:
- Hook ran successfully but exited non-zero with diagnostic output
- Action: always a finding (not a halt). The hook's output IS the finding's `detail`.

**M3 — Timeout**:
- Hook ran longer than its declared `timeout_seconds`
- Action: finding by default (kind=`risk`); project may configure a single retry. Default retry count: 1. Configurable up to 3.

**M4 — Nondeterministic result**:
- Run-twice-and-diff produces different output (only checked when hook is declared `deterministic: true`)
- Action: finding. Severity high if the hook is declared `deterministic: true`. Configurable to halt instead (project-level setting).

**M5 — Unexpected mutation**:
- A hook with `side_effects: read-only` (or any category) modified files outside its declared scope
- Action: HALT — the cycle's read-only invariant for the artifact is compromised. Same severity tier as Class E.

The mechanical taxonomy is independent of the AI taxonomy. Class prefix in `halt-classification.md` disambiguates: `A`-`G` for AI, `M1`-`M5` for mechanical.

### Documented fallback chain

Model-chain fallback (within one provider) only applies to AI Class C and Class D. Use the chain in order; stop as soon as one model succeeds. Label all run artifacts with the actual model used. (Class B uses the different, cross-provider mechanism in § Cross-provider role fallback.)

The chain for each provider is the `providers.<name>.models` array in the loaded config. The user-edited config IS the documented chain.

When falling back, **explicitly invoke the next model with that provider's model flag** — Codex, Gemini, and Grok `-m <slug>`; agy `--model <display-name>`; OpenRouter the request's `model` field, with `provider.allow_fallbacks: false` so OpenRouter never substitutes one itself. Never let the CLI's internal auto-fallback decide. If the CLI auto-falls-back without an explicit model, that's Class E (silent fallback) and triggers an immediate halt.

### Fallback audit grouping rule

A fallback chain (Class C/D recovery — multiple `-m` attempts within one logical reviewer role call) MUST produce **exactly one per-call markdown file**, regardless of how many model attempts it contained. The whole chain is one logical reviewer call from the cycle's perspective, so dispositions, addressed-context, and disposition counts treat it as one event. Recording rules:

- **`Model requested`** (per-call header): the **first** model slug attempted (i.e., the preferred model from the config chain at the time of the call).
- **`Model actual`** (per-call header): the model slug whose response was used for findings — the first attempt that succeeded with verified actual-model match. If every attempt in the chain failed, this is the last attempted slug, paired with a halt event.
- **Filename**: contains no model segment per the unified grammar (model identity is recorded in headers only — `Model requested`, `Model actual`, `Fallback attempts`). Filename uniqueness comes from `<call-started>` regardless of which model in the chain produced findings.
- **`Fallback attempts`** (per-call header): comma-separated list of `<model>:<class>` for every attempt **other than the successful one** (e.g., `gemini-3.1-pro-preview:C`). Empty (`none`) when the first attempt succeeded.
- **`## Raw stderr`**: contains the stderr capture from the **final** attempt (the one whose findings were used, or — on full-chain halt — the last one tried).
- **`## Fallback attempt logs`**: **always present** in every per-call `.md`. Body shape depends on `Fallback attempts`: when it is `none`, the section body is the literal sentinel `_None — first attempt succeeded._`; when it is non-empty, the body is one labeled fenced code block per failed attempt, in chain order, captioned `### <model> — Class <X>`, containing the failed attempt's stderr capture inlined.
- **`## Halt event`**: present only when the entire chain halted (no successful attempt). For partial-chain halts where a later attempt succeeded, the prior failures appear in `Fallback attempts` AND have their stderr captured in `## Fallback attempt logs`, but no halt event is logged (the call as a whole succeeded).

This rule prevents the same logical reviewer call from being recorded as multiple per-call files (which would double-count in disposition and addressed-context) while still preserving full audit traceability of each attempt.

### Cross-provider role fallback (Class B only)

When a `/cross-ai-review` reviewer call halts **Class B** (account quota or prepaid credits exhausted), the cycle moves that **role** to another provider instead of halting the run. This is the one sanctioned exception to "do not silently re-resolve the role" (§ Class D): it is configured in advance by the user's `role_preference` order, and it is never silent.

**Trigger.** Class B only — including the host-generated Class B when an OpenRouter run budget is used up and the user declines to extend it (§ OpenRouter API → Approval and budget; it is recorded like a helper Class B, with no helper call, and counts **zero** physical invocations under Budget accounting below), and the user's choice to continue without `openrouter` after an OpenRouter timeout (§ OpenRouter API → *A timed-out OpenRouter call stops and asks*; handled the same way, the timed-out call already counted as its own physical invocation). Every other class keeps its own policy unchanged: Class C/D still walk the provider's model chain first and halt the run only as `C-chain-exhausted` / `D-chain-exhausted`; Class F still gets its one retry and halts as F-after-retry when the retry is F again (a retry the helper classifies as B triggers this fallback, per § Class F; the host never reclassifies on its own); Classes A, E, and G halt the run. A provider's Class B is not retried with its other models (§ Class B).

**Replacement selection.** Walk `role_preference` in order and take the first provider that (a) resolved `available` at startup (§ Auto-detection of installed CLIs), (b) is not the provider currently filling the *other* role, (c) has not already halted Class B in this run, and (d) if it is a **paid provider** (`openrouter`), has the user's approval and a budget for this run — when the walk reaches a paid provider without them, the host pauses and asks (§ OpenRouter API → Approval and budget); a declined request makes that provider ineligible for the rest of the run, and the walk continues. If no provider qualifies, the run halts as **`B-providers-exhausted`** with the standard halt artifacts. A fallback therefore needs a **third** available provider beyond the two that hold the roles: with `role_preference: [codex, gemini, grok]` and gemini unavailable at startup, codex and grok fill the roles and a Class B on either ends the run as `B-providers-exhausted` — by design, since the alternative is collapsing both roles onto one provider. Never collapse both roles onto one provider to keep going — that would be an unannounced drop to single-reviewer mode, which § Single-reviewer mode forbids.

**Effect.** The halted provider is marked `quota-exhausted` for the rest of the run and is not called again. The replacement fills the role for the rest of the run (semantic-verify follows the iterating role, so it uses the replacement when the iterating role switched). The interrupted logical call is re-issued once to the replacement: same layer / primitive / phase / role / prompt and context blob, a new `<call-started>`, the replacement's first model, and artifact delivery re-resolved per the replacement's recipe: Gemini **requires** `--stdin-file` carrying all review inputs (its neutral directory cannot read the repo; the helper exits 8 without it, and an exit 8 here is a host argument error, not a reviewer result); Codex reads repository paths itself and also accepts `--stdin-file` (appended to the prompt between the same markers), so a re-issued call that carries it works unchanged; Grok and agy read repository paths from the caller's cwd with their read tools (agy's deny-list blocks write, command, and MCP only) and also inline any `--stdin-file` content into the prompt; OpenRouter cannot read anything, so, like Gemini, it needs every review input in the prompt or `--stdin-file` (§ OpenRouter API). The **abstract thinking level** is resolved through § Override hierarchy exactly as for any call: a project per-primitive override still wins and so stays unchanged across the switch; only when no override exists does the level come from the replacement provider's `thinking_level`. A level change caused by the switch is recorded in the `**Provider fallback**` header line. The replacement call is a full call under every class's normal policy: its own Class C/D model chain, its own Class F retry, Class E/A/G halts — and another Class B repeats this procedure.

**Budget accounting.** The Class B attempt and its replacement together occupy **one logical call slot**: the interrupted call's outer-cycle / inner-iteration indices (`O`, `N`) are reused by the replacement, so a quota switch never consumes an iteration or skips a pending review. `layer_aggregate_cap`, which bounds reviewer calls, counts **physical helper invocations**: the failed Class B attempt counts 1 (a host-generated OpenRouter budget Class B counts 0 — no helper ran), and every helper invocation of the replacement — including each model attempt of its own Class C/D chain — counts 1. Per-layer summary counts (`Iterating-reviewer iters`, `Cross-check calls`) count logical slots, and the replacement's chain still produces one per-call file per § Fallback audit grouping rule. **The aggregate cap takes precedence:** check the layer's remaining physical-call budget before **each** of those invocations; if it is exhausted, do not issue the invocation — halt and escalate per § Layer-aggregate cap. If the budget ran out **before the replacement's first invocation**, record the Class B halt with the *pending* (not issued) switch: its `## Final action` is the pending string below, and the run's run-stopping label is **`aggregate-cap-exhausted`** — apply mode: `review-summary.md` **Outcome** `halt`, with `aggregate-cap-exhausted` listed under Halt events; report mode: **Termination** `halt-classified aggregate-cap-exhausted`. If the replacement chain had already started, the switch **was** issued: keep the completed `provider fallback to <to>` record, and write the interrupted replacement call as a halt-variant per-call `.md` labeled **`aggregate-cap-exhausted`** (a host-generated label, not an AI class): `**Fallback attempts**` lists the models already tried with their classes, `## Final action` reads `escalate — layer_aggregate_cap (chain not exhausted)`, and the escalation goes to `review-summary.md` → Unresolved (escalation) per § Layer-aggregate cap. In report mode the run's Termination is `halt-classified aggregate-cap-exhausted`.

**Logging (mandatory, never silent).**
- Chat: one line when the replacement invocation is actually issued — `[fallback] role=<iterating|cross-check> <from>→<to> (<from>: Class B — <short reason, including reset time if parsed>)` — followed immediately by an updated `[providers]` line. If the cap blocks the switch before that invocation, print `[fallback] role=<role> <from>→<to> PENDING — not issued (layer_aggregate_cap)` instead, and do not update `[providers]`. The re-issued call's progress line names the replacement CLI and keeps the reused `O`/`N`.
- The failed attempt keeps its own halt-variant per-call `.md` (named with the failed provider's CLI) and its `halt-classification.md` entry. It carries no findings, so it does not double-count in disposition or addressed-context. The failed Class B attempt's `## Final action` uses exactly one of three strings: `provider fallback to <to>` (only once the replacement call has been issued), `provider fallback pending to <to> — not issued (layer_aggregate_cap)`, or `halt — B-providers-exhausted`.
- **Call halt vs run halt.** An entry whose Final action is `provider fallback to <to>` records a **call** halt only: it does not make the run's Outcome (apply) or Termination (report) `halt`, and a report-mode run that switches and then finishes is still `single-pass complete`. `halt-classification.md` may therefore exist in a run that did not halt; readers MUST key off `## Final action`, not the file's existence. The run is halted by: the pending string (run label `aggregate-cap-exhausted`); `halt — B-providers-exhausted` (run label `B-providers-exhausted`); a replacement call cut off by the cap, whose `## Final action` is `escalate — layer_aggregate_cap (chain not exhausted)` (run label `aggregate-cap-exhausted`); and any other run-stopping class. A timed-out OpenRouter call whose recovery was actually issued is likewise a Scope `call` entry (Final action `retry with --timeout <s>`, `provider fallback to <to>`, or `single-reviewer mode`); if the user chose to stop it is Scope `run` with `halt — Class G (timeout)`, and a chosen recovery that could not be issued uses the pending / exhausted / cap strings above with Scope `run` (§ OpenRouter API → *A timed-out OpenRouter call stops and asks*). A replacement's own Class B that successfully issues a further switch is again a Scope `call` entry (chained fallbacks are allowed while eligible providers remain). Whenever the replacement call instead ends in a **run-stopping** outcome (e.g. `C-chain-exhausted`, the cap, or `B-providers-exhausted`), that is a further `halt-classification.md` entry with **Scope** `run` and the replacement's label; it determines the run's Outcome / Termination, the earlier Scope `call` entry does not, and `## Provider fallbacks` still lists the completed switch.
- The replacement call's per-call `.md` header adds `**Provider fallback**: from <from> (Class B) — original call-started <ts>` (append `; thinking <old>→<new>` when the resolved abstract level changed).
- `review-summary.md` (apply mode) and `findings-summary.md` (report mode) list every switch under `## Provider fallbacks` (`none` when no switch happened); a switch that was never issued is listed with the prefix `PENDING`. The chat output's `[providers]` line (§ Per-iteration progress reporting) names both the configured and the actual provider for any role that switched.

**Scope.** `/cross-ai-review` only. `/clarify` never falls back: its analyst is an explicit user choice, and a Class B there halts the run (see `clarify.md` hard rule #3).

### Parsing structured error reports

When a reviewer call fails:

1. **Capture full stderr** (do not truncate to last few lines)
2. **For Gemini**: also read the structured error report written to the OS temporary directory:
   - macOS: `/var/folders/.../gemini-client-error-*.json`
   - Linux: `/tmp/gemini-client-error-*.json`
   - Windows: `%TEMP%\gemini-client-error-*.json`

   The CLI writes one per failed call. Read `.error.code`, `.error.status`, `.error.details[].reason` as **audit evidence** and for reset timing only. The class is always the helper's (its exit code and `halt_class`, from `classify-rules.json`); the host never replaces it from this report or any other text (§ Class F). A source that should affect the class belongs in the helper and its rules.
3. **For Codex**: classify only Codex's own errors — top-level `error` events (`.message`) and `turn.failed` events (`.error.message`) in the `--json` event stream, plus stderr lines starting `ERROR` / `Error` / `error` (minus the benign rollout line) — never transcript text (§ Codex CLI → Error source)
4. **Reset timing**: if any source provides a parseable reset timestamp, log it and surface to the user. Otherwise use class-based defaults (Class B: "account quota window", Class C: "minutes")

Log the classification decision and evidence to `tmp/cross-ai-review/$RUN_ID/halt-classification.md`. Include: requested model, actual response (if any), error type, parsed class, fallback chain attempts, reset timing (if found), final action taken.

## Validity judgment rubric

For every finding from any reviewer (or evidence finding from a mechanical hook), classify as **valid** or **invalid**, log the decision, then apply only the valid actionable ones (kind ∈ {fail, ambiguity, inconsistency, gap, risk}) — apply mode. In report mode, valid findings are recorded as `reported-valid`; invalid as `reported-invalid`.

**Valid:** factually correct, in-scope (about the artifact under review), actionable (the host knows what change addresses it), and not contradicted by explicit user instructions or established project conventions.

**Invalid (common reasons to log):**

- Out-of-scope — concerns code/files not in the review set
- Misread — reviewer misunderstood the diff or current state
- Style preference disagreeing with project conventions
- Speculative — "could be a problem someday" without concrete impact
- Duplicate — already addressed by another applied finding
- Conflicts with explicit user instruction or project CLAUDE.md
- Contradicts a higher-confidence finding from a prior iteration

The validity rubric applies equally to **reviewer findings** and **evidence findings** (mechanical hook outputs). A coverage gap from P3 may be invalid if the IDs are typos in the source-of-truth, not actual gaps. A hook error from P5 may be invalid if the hook is mis-configured for the project's environment.

Decision is recorded inline in the per-call `.md` file's `## Findings` section per § Audit artifact formats. There is no separate decisions file.

## Severity baseline

In the absence of project-specific severity rules (via the extension section), apply this generic baseline when judging findings.

**ALWAYS suggestion (cannot be high/critical, never blocks the gate):**

- Formatting, line spacing, markdown structure
- Stylistic clarity or wording preference
- Terminology harmonization that does not change meaning
- Speculative edge-case hardening for scenarios not demonstrated to occur in the artifact's evidence
- Adding redundant checks for conditions already covered
- Regex or command expansion for hypothetical names not in the evidence

**Allowed to be high/critical:**

- Findings that violate stated governance, contracts, or invariants
- Findings that break executability or determinism
- Findings that demonstrate concrete failure scenarios

If a reviewer marks a finding as `severity: high` or `critical` but the finding falls into the always-suggestion list above, **auto-downgrade to `severity: low`** in the decision log with reason `severity-baseline-downgrade: <category>`. The finding remains valid but cannot block the gate.

### Default severity baseline for evidence findings

Mechanical findings (`source: evidence`) carry these default severities (project-extension can override):

| Mechanical finding | Default severity |
|---|---|
| Failed required validation hook (P5, M2 with `required: true`) | high |
| Failed advisory validation hook (P5, M2 with `required: false`) | low |
| Unresolved linkage / orphan ID / dangling ref (P3) | medium |
| Coverage gap — declared item without match (P2 mechanical pre-check) | medium |
| Nondeterministic build / test (M4 with `deterministic: true`) | high |
| Unexpected mutation by read-only hook (M5) | critical (halt-adjacent) |
| Tool unavailable for required hook (M1 with `required: true`) | high (halts) |
| Tool unavailable for advisory hook (M1 with `required: false`) | low |
| Mechanical pre/post disagreement (run-time nondeterminism) | medium |

Project extensions can sharpen this list (e.g., naming explicit ALWAYS-suggestion categories not covered above, or requiring a concrete-failure justification field for any non-suggestion finding).

## Final self-critique pass

After the cycle terminates cleanly (apply mode only — see § Output modes for report-mode behavior), the host runs a dedicated final pass against the project's **final-pass criteria** (named in the extension section).

**Scope in layered runs**: the final self-critique runs **once per layer**, immediately after that layer reaches clean termination and BEFORE moving to the next layer. This ensures each layer is fully settled (including final-pass dismissal verification) before downstream layers are reviewed against it. There is NO additional whole-run final self-critique after all layers complete — the per-layer passes are sufficient.

If a per-layer final self-critique modifies the layer's docs (per the cap-aware branching below), and that layer is upstream of any later layer, the modification is fine because later layers haven't been reviewed yet. The modification CANNOT be triggered after downstream layers are stable (since the final pass runs at layer clean-termination, before downstream review starts).

This pass:

- Is performed by the host in-process — no API call, no reviewer CLI.
- Evaluates the artifact against the project's final-pass criteria AND a generic dismissal-verification rule: any finding rejected as invalid earlier in the cycle must have a logged reason citing artifact content, not the host's reasoning alone. Re-verify each invalid-rejection against the actual file content.
- Produces markdown output to `<written-at>-final-self-critique.md` in the run directory (one file per layer; the file's content scopes to that layer only).
- If it surfaces any new actionable issues, behavior depends on remaining outer-cycle budget:
  - **If budget remains** (current cycle index < 3): apply the issues and run one more outer cycle. The next outer cycle counts against the 3-cycle cap as usual.
  - **If the cap is exhausted** (current cycle index = 3): do NOT silently apply and re-iterate. Apply only the suggestion-tier issues (severity-baseline ALWAYS-suggestion categories) and produce the clean-termination summary noting "applied at-cap final-pass suggestions." Escalate any non-suggestion final-pass issues by listing them in `review-summary.md` under an "Unresolved (escalation)" section, leave the artifact in its pre-final-pass state for those issues, and recommend the user run a fresh `/cross-ai-review` invocation (which gets a new 3-cycle budget) or apply the issues manually.
- If the project has no final-pass criteria, run a generic check: the artifact's stated definition-of-done has corresponding verification, no placeholders remain, internal cross-references agree.

This final pass closes the gap between "reviewers agree" and "host has done its own honest review against project-specific criteria the reviewers may not weigh." It is a generalized self-critique, applicable to any project that supplies its own criteria.

**Skipped in report mode** — see § Output modes → Final self-critique in report mode.

## Escalation at outer cycle 3

If outer cycle 3 still produces edits **from the reviewer pipeline** (iterating, cross-check, or verify), STOP. Do not silently extend.

**Suggestion-tier final-pass edits at cap are exempt from this trigger.** When the layer is at outer-cycle cap and the final self-critique applies suggestion-tier edits per its at-cap branch, those edits are recorded but do NOT count as cycle-3 reviewer edits for escalation purposes. The clean-termination summary will note "applied at-cap final-pass suggestions" alongside the suggestion-tier edits applied. Non-suggestion final-pass issues at cap are escalated per the final-pass section's at-cap branch.

When reviewer-pipeline edits trigger escalation, surface to the user:

- **Total iterations** across all outer cycles (iterating-reviewer count / cross-check count; cross-check is zero in single-reviewer mode)
- **Findings churn** — content tuples repeated across cycles, with their kind trajectory (e.g. `fail → ambiguity → fail` suggests reviewer non-determinism rather than genuine convergence)
- **Per-cycle delta sizes** — did edits decrease cycle 1 → 2 → 3, or stay roughly constant?
- **Document growth metric** — line-count delta per outer cycle vs. findings count delta. If the artifact grew across cycles without findings count dropping correspondingly, that signals defensive bloat rather than rigor improvement; flag specifically.
- **Suspected causes** to investigate:
  1. **Prompt clarity** — review instructions may not adequately demand "include all feedback in one pass," letting reviewers drip-feed findings across iterations
  2. **Reviewer non-determinism** — same input producing different findings on retry
  3. **Genuinely complex artifact** requiring human judgment
  4. **Conflicting findings between iterating and cross-check** that the validity rubric isn't resolving cleanly (cross-AI mode only; not applicable in single-reviewer mode)

## Findings schema

`kind` classifies the finding for cross-iteration tracking:

- `pass` — positive observation, no action needed. Tracked because a prior `pass` flipping to `fail` in a later iteration signals a regression introduced by an earlier "fix."
- `fail` — defect / incorrect behavior / broken state
- `ambiguity` — unclear, multiple valid interpretations possible
- `inconsistency` — contradicts another part of the artifact or repo
- `gap` — missing piece (handling, doc, test, edge case)
- `risk` — not currently broken, but fragile / future-hazardous

`severity` is independent of `kind`: a `gap` can be `critical`, an `inconsistency` can be `info`, etc.

`title` is a label for human reading; cross-iteration comparison uses content tuples, not titles. Reviewers naturally drift title wording even when the underlying issue is the same.

`primitive` records which review primitive produced the finding. The host writes this when constructing per-call audit files; reviewers don't need to be aware of primitive semantics, since the prompt for each primitive call is built around that primitive.

`source` distinguishes reviewer findings from evidence findings. `reviewer` for findings produced by an AI reviewer's response; `evidence` for findings produced by a mechanical hook. Default severity baselines apply differently per source — see § Severity baseline.

Schema (write to `~/.claude/cross-ai-review-schema.json` once during install; verify it exists at the start of each task):

```json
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
```

The `primitive` and `source` fields are **required by the schema** but **nullable** — reviewers MAY return `null` when they cannot determine the value, and the host normalizes nulls before audit/adjudication (filling `primitive` from the call's primitive context and `source` as `"reviewer"` for findings produced by an AI reviewer's response). Mechanical-hook findings are produced host-side and the host writes `"evidence"` into per-call audit files directly without going through reviewer schema validation.

This required-but-nullable shape is mandatory because OpenAI's Structured Outputs API (used by Codex's `--output-schema`) enforces that every key in `properties` must also appear in `required` when `additionalProperties: false`. A schema with keys in `properties` but absent from `required` is rejected at request time with HTTP 400 `invalid_json_schema`. The nullable union (`type: ["string","null"]`) plus `null` enum entry is the canonical "optional in practice but required by schema" pattern for that API.

## Audit artifact formats

Every cross-AI review run produces a set of markdown artifacts in `tmp/cross-ai-review/<RUN_ID>/`. The formats below are canonical; the slash command and any manual cross-AI review must produce artifacts in these exact shapes so they remain re-parseable in later iterations.

### Per-call markdown file

Each reviewer call (semantic-iterate, semantic-cross-check, semantic-verify) and each mechanical-phase invocation (mechanical-pre, mechanical-post) produces a single consolidated file. The filename grammar is **unified across all phases**:

```
<call-started>-<cli-or-host>-<phase-short>-<primitive>-<O>[-<N>].md
```

Where:
- `<call-started>` is the call's start timestamp in `YYYYMMDDTHHMMSS` UTC form (different per call, guaranteed unique because calls execute sequentially within a run)
- `<cli-or-host>` is the reviewer CLI's name (e.g., `codex`, `gemini`) for semantic phases, or the literal `host` for mechanical phases
- `<phase-short>` is one of: `iter` (semantic-iterate), `xchk` (semantic-cross-check), `vfy` (semantic-verify), `mpre` (mechanical-pre), `mpost` (mechanical-post)
- `<primitive>` is one of `P1` / `P2` / `P3` / `P4` / `P5` / `P6` (or `none` during transition)
- `<O>` is the outer-cycle index (1-3)
- `<N>` is the inner-iteration index (1-4); present for `iter`, `mpre`, `mpost`; absent for `xchk` and `vfy` (one-shot per outer cycle)

Examples:

- `20260501T220000-codex-iter-P1-1-2.md` — semantic iterate, Codex, P1, outer cycle 1, iteration 2
- `20260501T220500-gemini-xchk-P1-1.md` — semantic cross-check, Gemini, P1, outer cycle 1
- `20260501T220800-codex-vfy-P1-1.md` — semantic verify, Codex, P1, outer cycle 1
- `20260501T221000-host-mpre-P3-1-1.md` — mechanical pre, host, P3, outer cycle 1, iteration 1
- `20260501T221200-host-mpost-P5-1-1.md` — mechanical post, host, P5, outer cycle 1, iteration 1

**Note on model identifier**: the model slug is NOT in the filename — it's recorded in the per-call `.md` header (`**Model actual**:`). This avoids filename/header drift during fallback chains, where the model used can differ from the model requested. Audit consumers that need to filter by model read the header.

**Layer information lives in the file header**, not the filename. Re-parsing (disposition pass, addressed-context construction) filters by reading the `**Layer**:` header field. This keeps filenames short and user-readable; layer-qualification is internal detail.

**Restart epoch information also lives in headers**, not filenames. After an upstream-conflict restart, new per-call files use new timestamps and the header records `**Restart of**: <prior-call-timestamp>` linking back to the superseded call.

Per-cycle artifacts follow the same timestamp-prefix convention: `<written-at>-disposition-<O>.md`, `<written-at>-growth-<O>.md`, `<written-at>-final-self-critique.md`, `<written-at>-propagation.md`. Layer info in their headers as well.

For single-artifact reviews and peer mode, the layer header records `0` (treated as Layer 0 implicitly). Glob conventions for cross-run comparison: `tmp/cross-ai-review/*/*-codex-iter-P1-1-1.md` matches every N=1 outer-cycle-1 Codex iterate call on P1 across all runs.

The file is the canonical audit record for that call, containing call metadata, the reviewer's findings (or the mechanical hook's output), the host's per-finding decisions, the addressed-context that was sent (semantic only), the halt event (if any), and the raw stderr.

**Header convention by phase:**

- Semantic iterate: `# Review Call — <cli> (outer=<O> iteration=<N>) — Primitive=<P>` 
- Semantic cross-check: `# Review Call — <cli> (outer=<O> phase=cross-check) — Primitive=<P>`
- Semantic verify: `# Review Call — <cli> (outer=<O> phase=verify) — Primitive=<P>`
- Mechanical pre: `# Review Call — host (outer=<O> iteration=<N> phase=mechanical-pre) — Primitive=<P>`
- Mechanical post: `# Review Call — host (outer=<O> iteration=<N> phase=mechanical-post) — Primitive=<P>`

The example below shows a semantic-iterate call; substitute the appropriate header form for other phases.

```markdown
# Review Call — codex (outer=1 iteration=2) — Primitive=P1

**Run**: `<RUN_ID>`
**Started**: <ISO 8601 UTC timestamp> · **Duration**: <seconds>s
**Layer**: <int>
**Primitive**: <P1 | P2 | P3 | P4 | P5 | P6 | none>
**Phase**: <mechanical-pre | semantic-iterate | semantic-cross-check | semantic-verify | mechanical-post>
**Role**: <host | iterating | cross-check | verify>
**Output mode**: <apply | report>
**Mode**: <cross-AI | single-reviewer>
**Thinking level**: <one of the two canonical grammars below>
**CLI**: <cli | "host" for mechanical phases>
**Model requested**: <model_requested | "n/a" for mechanical phases>
**Model actual**: <model_actual | "unverified" | "n/a">
**Model evidence**: <the helper status's model-identity strength, copied verbatim before the transient files are deleted: `model_evidence` for Grok / OpenRouter / Codex (e.g. `server-reported`, `matches-request`; always `configured` for Codex — the model Codex was configured to use, see § Codex CLI → Actual-model extraction), `model_source` for agy (`envelope` / `transcript` / `self-report`)> (omit this entire line when the helper reports neither field)
**Config source**: `<absolute config path>` (<global | project-override | shipped-defaults>)
**Fallback attempts**: <none | comma-separated list of "<model>:Class<X>">
**Provider fallback**: from <provider> (Class B) — original call-started <ts> (omit this entire line unless this call is the re-issue after a § Cross-provider role fallback switch)
**Restart epoch**: <R<N>> (omit this entire line when no restart has occurred; per § Restart semantics)
**Restart of**: <prior-call-timestamp> (omit this entire line when no restart has occurred; present only when **Restart epoch** is)
**Status**: <active | superseded-by-upstream-change> (omit this line when status is `active`; per § Restart semantics → preserve prior per-call files)
**Superseded at**: <ISO 8601 UTC timestamp> (present ONLY when **Status** is `superseded-by-upstream-change`; required in that case per § Restart semantics)

## Snapshot
- **Verdict**: `<verdict>`
- **Findings**: <total> total — <breakdown by kind, e.g., 3 fail, 2 ambiguity, 1 gap, 1 risk, 5 pass>
- **Host decisions**: <valid count> valid (<applied/reported-valid count> applied or reported-valid, <addressed count> already-addressed), <invalid count> invalid; <downgrade count> severity-downgraded
- **Halt event**: <none | brief class label, e.g., "Class C — vendor capacity">

## Reviewer summary

> <reviewer's own summary text, blockquoted (or "host mechanical pre-check" for mechanical phases)>

## Findings

### 1. <finding title> — `<kind> / <severity>`<_( downgraded from `<orig severity>`)_ if applicable>
- **File**: `<file>`
- **Location**: `<location>` (or "null" if the reviewer provided no location — keep the field present so re-parsing is consistent)
- **Source**: <reviewer | evidence>
- **Detail**: <reviewer's detail text or mechanical-hook output>
- **Suggestion**: <reviewer's suggestion text or "none">
- **Host decision**: <✓ valid | ✗ invalid> · <state>
- **Reasoning**: <host's reason, citing the rubric category>

(File and Location are kept as separate fields rather than collapsed into `file:location` because file paths can contain colons (Windows `C:\...`) and locations can be section headings that contain colons (`## Performance: targets`). Separate fields make re-parsing unambiguous.)

**Robustness note for re-parseability.** The `**Detail**` and `**Suggestion**` fields contain free-form text from the reviewer that could include markdown structure (headings, bullet lists, fenced code blocks) which, in pathological cases, could confuse the `### N.` heading walker the disposition pass and addressed-context construction rely on. When writing per-call markdown, the host is responsible for **inline-quoting or escaping** any reviewer text that contains `### ` at the start of a line (replace with `\### ` or wrap in a fenced block), so the only `### N.` headings in the file are the ones the host wrote for finding boundaries.

### 2. <next finding>
...

## <Addressed | Reported> context sent to reviewer

(The literal heading is `## Addressed context sent to reviewer` in apply-mode files and `## Reported context sent to reviewer` in report-mode files. Choose by the file's `**Output mode**:` header. Re-parsers MUST accept either heading and key off the Output mode header to disambiguate. Glob-based audit consumers searching across both modes can match `^## (Addressed|Reported) context sent to reviewer$` as a single regex. Producers MUST emit one of the two literal headings — never the placeholder `<Addressed | Reported>`.)

<"_N/A — first call in this run for this primitive in this layer; no prior per-call .md files exist._" | the full text of the context blob that was appended to the prompt (apply-mode `addressed-context` form per § Addressed-context construction OR report-mode `reported-context` form per § Reported-context construction) | "_N/A — mechanical phase; no reviewer prompt._" for mechanical phases>

## Fallback attempt logs

<"_None — first attempt succeeded._" when `Fallback attempts` is `none`; otherwise one labeled fenced block per failed attempt — `### <model> — Class <X>` followed by a fenced code block with that attempt's stderr capture, in chain order. See § Halt-signal taxonomy → Fallback audit grouping rule for the canonical contract.>

## Halt event

<"None." | full halt-classification block: reviewer/host, requested model, class, reason_code, fallback attempts, final action>

## Raw stderr

<fenced code block containing the full stderr capture from the final (successful, or — on full-chain halt — last-tried) attempt; include even when empty so the section is always present>
```

The `**Thinking level**:` field uses one of the two canonical grammars defined in § Thinking levels → Audit header format:

- **Semantic-phase calls** use: `<abstract> (native: <native-value-or-marker>)`
- **Mechanical-phase calls** use the literal: `N/A (mechanical)`

There is no combined or nested form. Re-parsers exact-match on the two shapes.

**Sorting note.** Findings are listed in the order the reviewer returned them (preserves any priority signal the reviewer used). If you want them sorted by severity or kind for review, sort downstream.

**Halt variant of the per-call template.** When a call halts before producing parseable reviewer output (Class A, B — including a recovered Class B attempt and `B-providers-exhausted` — C-chain-exhausted, D-chain-exhausted, E, F-after-retry, G, M1-required, or the host-generated `aggregate-cap-exhausted`), use this variant:
- `**Snapshot**` — `Verdict: halt`, `Findings: 0 (no parseable reviewer output)`, `Halt event: <class label>`
- `## Reviewer summary` — `_N/A — call halted before reviewer summary was produced._`
- `## Findings` — `_N/A — no parseable findings due to halt. See ## Halt event below for the halt classification and ## Raw stderr for the captured stderr._`
- `## Addressed context sent to reviewer` (apply mode) or `## Reported context sent to reviewer` (report mode) — populate normally with what was sent (this is independent of whether the reviewer responded; choose heading by Output mode per the standard template's mode-dependent heading rule)
- `## Fallback attempt logs` — one labeled stderr block per failed attempt whenever `**Fallback attempts**` is non-empty, whatever the final halt cause (chain exhaustion, `aggregate-cap-exhausted`, or any other); `_None._` only when there were no earlier attempts
- `## Halt event` — full halt-classification block
- `## Raw stderr` — full stderr capture from the final (last-tried) attempt

If a call halts AFTER producing parseable reviewer output (rare — would be a Class E silent-fallback halt on a successful exit), use the standard template and set the `## Halt event` section to the halt details; findings can still be listed but flagged with the decision state `withheld-class-e` (host does not apply findings from a Class E call because they're attributed to an unverified model). The `withheld-class-e` state is intentionally distinct from `applied` so the re-parsing contract's exact-match filter excludes withheld findings from addressed-context and disposition.

**M5 halt — special case (host-generated finding, halt event, standard template).** M5 (unexpected mutation by a mechanical hook) is host-detected and host-generated: the host's snapshot-and-diff has already produced the mutation evidence. The host writes that evidence into the per-call file's `## Findings` section as a single finding (`kind=fail`, `severity=critical`, `Source: evidence`) BEFORE halting, then writes the halt classification into `## Halt event`. The mechanical phase that detected the mutation is recorded in the per-call file's `**Phase**:` header (one of `mechanical-pre` or `mechanical-post`) — there is NO per-finding `Origin` field in the apply-mode per-call template; phase identity comes from the file-level header, not from a per-finding field. (`Origin` is a report-mode `findings-summary.md` field, not a per-call apply-mode field — see § Output format vs. § Per-call markdown file.) M5 therefore uses the **standard template**, not the halt-variant template, even though the cycle halts. This makes M5 deterministically auditable: the evidence finding records what mutated, the file's `**Phase**:` header records which mechanical phase detected it, and `## Halt event` records the cycle-stopping decision.

For M5 (and any other host-generated halt that uses the standard template), the host fills the standard template's reviewer-required fields with these literal values: `**Verdict**: halt`, `## Reviewer summary` body = `> _Host mechanical pre/post check (no reviewer involved); see Findings below for the host-generated evidence finding and ## Halt event for the cycle-stopping decision._`. The Verdict value `halt` is intentionally not one of the reviewer schema's enum values (`approve`, `approve_with_suggestions`, `request_changes`, `block`) because the per-call markdown's `**Verdict**:` header is **host-written and not schema-validated** — the schema applies to reviewer JSON output, not to the markdown audit envelope. The literal `halt` is the canonical Verdict marker for host-generated halt audits.

#### Actual-model extraction failure

When the actual-model extraction (per § Codex CLI → Actual-model extraction, § Gemini CLI → Actual-model extraction, § agy CLI → Actual-model extraction, or § Grok CLI → Actual-model extraction) cannot confirm the responding model from CLI output, the cycle **halts as Class E** (silent fallback policy applies regardless of whether the failure is mismatch-detected or extraction-impossible). There is no override — the no-silent-model-fallback guardrail is inviolable.

**Extraction mechanisms are provider-specific; their relative strength is not.** Each provider helper documents *how* it obtains the responding-model identifier from CLI output — Codex reads `turn_context.payload.model` from its session log `rollout-*-<thread_id>.jsonl` (configuration-level — see § Codex CLI → Actual-model extraction), Gemini reads the envelope's `.stats.models`, Grok reads the envelope's `.modelUsage` (where `<requested>-build` is the one documented equality alias; under Cursor-managed inference the key is the requested name echoed back, so the check is configuration-level there — see § Grok CLI → Actual-model extraction), and agy reads the serving model (with its tier) from its own conversation record, `transcript.jsonl` (see § agy CLI → Actual-model extraction; its result object has no model field), and only when that record is unavailable issues a short **self-report** call and reads the reply. Self-report is an explicitly **weaker** mechanism than session-log/envelope extraction: a model that has silently fallen back would report its own (fallen-back) identity rather than the requested one, so self-report cannot detect a fallback that the provider itself does not disclose. Defining self-report as an extraction mechanism does **not** weaken the Class E rule above — extraction that returns nothing still halts Class E, and a mismatch still halts Class E. It only acknowledges that for an experimental/local provider with no structured model field, self-report is the best available extraction path, with the residual blind spot recorded here and in that provider's recipe. A provider whose extraction is self-report-only is therefore suitable for local/experimental use; the Class E halt on extraction failure (first exercised as described below) still applies, and a public/shippable integration is expected to use a stronger mechanism.

If a CLI version does not expose model identifiers in retrievable form, the cycle is unusable with that CLI version. Recovery: upgrade the CLI to a version that exposes model identifiers, or use a different reviewer CLI for the role.

**Where extraction is first exercised**: the install procedure (`INSTALL.md`) does not run a separate per-CLI extraction preflight. Extraction is first exercised by the Step 9 smoke test (`INSTALL.md` § Step 9 — Smoke test, 9b–9c), whose first reviewer call runs the configured iterating reviewer's helper; an extraction failure there halts as Class E, and 9c directs the user to upgrade the CLI or substitute a different reviewer for that role. A provider that the smoke test did not call (e.g. the cross-check reviewer, when the smoke test stops after the first iterating call) is first exercised on its first real call, where the same Class E halt applies.

### Re-parsing contract

When the host reads a prior call's `.md` in a later step:

- **First, filter by status**: check the `**Status**:` header line if present. If it equals `superseded-by-upstream-change`, the file is excluded from disposition pass and addressed-context construction (it was rendered obsolete by an upstream-conflict restart). The file remains in the run dir for audit but does NOT participate in re-parsing.
- **Filter by Output mode**: apply-mode disposition reads only apply-mode files (header `**Output mode**: apply`); report-mode aggregation reads only report-mode files. Mixing is not meaningful within a single run.
- **Filter by Layer**: include only per-call files whose `**Layer**:` header exactly matches the current layer being reviewed.
- **Filter by Primitive**: include only per-call files whose `**Primitive**:` header exactly matches the current primitive being reviewed.
- **Filter by Phase** (when scoping to a specific phase, e.g., addressed-context for the iterating reviewer's next call): include only per-call files whose `**Phase**:` header matches.
- **Validate Role consistency**: re-parsers should confirm the `**Role**:` field is consistent with the canonical Phase mapping (Phase=`semantic-iterate` ⇒ Role=`iterating`, etc.). Mismatches surface as malformed-audit findings (severity medium) and the file is excluded from disposition.
- **For disposition pass**: walk each `### N.` heading in the filtered files; extract the content tuple `(file, location, underlying-issue)` from the separate `**File**:` and `**Location**:` fields and the reviewer's `**Detail**:` text. **`underlying-issue` matching is semantic, not literal** — LLM reviewers vary wording, formatting, and emphasis even for the same issue, so literal string comparison of `**Detail**:` text systematically fails to identify repeats. The host judges whether two findings reference the same underlying defect/risk/ambiguity by reading both detail texts and the file/location context, not by string-equality.
- **For addressed-context construction (apply mode)**: walk each `### N.` heading in the filtered files. **Parse the decision-state segment exactly**: the `**Host decision**` line has shape `<✓ valid | ✗ invalid> · <state>` — split on the literal ` · ` separator and take the trimmed right-hand side as the state token. Emit an entry only when the state token equals one of `applied`, `already-addressed`, or `upstream-conflict-deferred`, OR when the validity segment equals `✗ invalid` (regardless of state — `✗ invalid · skipped` is the canonical invalid-rejection shape). **Do NOT use substring containment** on the decision line: `not-applied` and `withheld-class-e` would falsely match a `contains "applied"` filter. States `skipped` (valid but not actionable, e.g., kind=pass) and `withheld-class-e` (Class E halt) are intentionally excluded from addressed-context.
- **For addressed-context construction (report mode)**: emit entries when the state token equals `reported-valid` (regardless of validity, since `reported-invalid` represents a finding the host already filtered out). The preamble form is `reported-context` rather than `addressed-context` — see § Output modes.
- **For halt-classification audit**: read the "## Halt event" section.
- **For chronological ordering**: parse the `**Started**` ISO 8601 timestamp from each per-call `.md`'s header. Filename lexical sort (the `<call-started>` prefix, § Per-call markdown file) is only an approximate key: two files can share a same-second `<call-started>` timestamp (e.g. a host-written mechanical file and a reviewer call, or a retry), in which case the rest of the name (`<cli-or-host>`, `<phase-short>` such as `vfy` vs `xchk`) decides the order lexically rather than chronologically; and superseded files (`**Status**: superseded-by-upstream-change`) and their `**Restart of**` replacements interleave by timestamp only. `**Started**` remains the authoritative ordering key.

### Addressed-context construction (apply mode)

Before each reviewer call after the very first call **for the current primitive in the current layer**, build an addressed-context blob to append to the reviewer prompt.

**Scope**: walk per-call `.md` files filtered by exact-match on `**Output mode**: apply`, `**Layer**: <current>`, `**Primitive**: <current>`, and `**Phase**:` to scope to relevant phases (typically the iterating phase of the current and prior outer cycles, plus the cross-check and verify phases of prior outer cycles). Apply the status filter to exclude `superseded-by-upstream-change` files.

Walk the filtered per-call files **in chronological order** (sorted by `**Started**` timestamp). For each `### N.` block in those files, emit an entry per the **exact-match decision-state filter** defined in § Re-parsing contract above (split the decision line on ` · `, trim, exact-equal the state token against `applied | already-addressed | upstream-conflict-deferred`, OR include any finding whose validity segment is `✗ invalid`).

Format each entry as:
```
- title: <finding title from the ### heading>
  file: <value of the **File** field>
  location: <value of the **Location** field>
  status: applied | rejected-as-invalid | already-addressed | upstream-conflict-deferred
  summary: <one-line condensation of the **Reasoning** field>
```

Wrap the list with the following preamble in the prompt:

> The following findings have been raised in prior iterations and addressed in the current artifact (either by an applied fix, by validity-rejection with a logged reason, or recognized as already-addressed at the time). **Focus your output budget on novel issues** — issues whose content tuple `(file, location, underlying-issue)` does not match any entry below. You MAY still re-raise a specific finding if you disagree with how it was addressed, but the re-raise MUST explicitly state the disagreement in `detail` and propose a different fix in `suggestion`. Findings that simply repeat a prior finding without explicit disagreement will be rejected as invalid.

This is **context, not suppression**: the reviewer remains free to raise any concern. The disagreement-required gating bounds the gaming risk, since every re-raise is validity-judged and re-raises with weak disagreement are auto-classified invalid.

Persist the constructed blob within the per-call `.md` file itself (in the apply-mode `## Addressed context sent to reviewer` section, or the report-mode `## Reported context sent to reviewer` section per the per-call template's mode-dependent heading rule) so the audit trail records exactly what context was sent to the reviewer for that call.

### Reported-context construction (report mode)

In report mode, the addressed-context preamble is replaced with a `reported-context` form. Same scoping (filter by output_mode=report, layer, primitive, phase) and same chronological ordering, but the entry filter is different:

Emit entries only for `**Host decision**: ✓ valid · reported-valid` — these are the findings the host already adjudicated as valid in earlier passes of the current run. Invalid findings (`reported-invalid`) are NOT emitted (they're already filtered out by the host's adjudication; no need to remind the reviewer).

Preamble:

> The following findings were raised in earlier passes of this run. They have NOT been applied (this is a report-only run). The reviewer may re-raise any of them; repeats will be aggregated as additional evidence rather than rejected as already-addressed.

Repeats from multiple reviewers (or the same reviewer across passes) are aggregated in `findings-summary.md`, not deduplicated away.

### `halt-classification.md` format

Written when any reviewer call produces a halt event (Class A-G or M1-M5) or the host raises a host label (`B-providers-exhausted`, `aggregate-cap-exhausted`). One file per run; if multiple halts occur, append entries. For a host label, the title and `**Class**` field carry the label in place of `Class <X>`.

```markdown
# Halt event — <reviewer | host> <Class <X> | host-label>

**Reviewer/Host**: <provider name, e.g. codex | gemini | grok | agy> | host
**Phase**: <semantic-iterate | semantic-cross-check | semantic-verify | mechanical-pre | mechanical-post>
**Primitive**: <P1 | P2 | P3 | P4 | P5 | P6>
**Layer**: <int>
**Output mode**: <apply | report>
**Requested model**: <model | "n/a" for mechanical>
**Class**: <X> — <reason_code, e.g., MODEL_CAPACITY_EXHAUSTED or M5 unexpected mutation>
**Scope**: <run | call>  (`call` only for a recovered call: a Class B attempt whose `## Final action` is `provider fallback to <to>`, or a timed-out OpenRouter call whose `## Final action` is `retry with --timeout <s>`, `provider fallback to <to>` or `single-reviewer mode`; see § Cross-provider role fallback → Call halt vs run halt and § OpenRouter API)
**User choice**: <only for a timed-out OpenRouter call: retry with --timeout <s> | continue without openrouter | halt — and the stopped call's cost>

**Reset timing parsed**: <ISO timestamp | null>

## Fallback attempts (AI halts only)
| Attempt | Model | Result |
|---|---|---|
| 1 | gemini-3.1-pro-preview | 429 Class C |
| 2 | gemini-3-flash-preview | 429 Class C |

## Final action
halt — entire chain Class C

## Raw stderr from final attempt
<fenced code block with stderr capture>

## Per-call file for the failed call
<path to the per-call .md written for the failed call (which itself has the same halt info in its ## Halt event section)>
```

### `<written-at>-disposition-<O>.md` format

For outer cycles ≥ 2 only. Apply mode only (report mode has no disposition since it's single-pass).

```markdown
# Disposition — Layer <layer> Primitive <P> outer cycle <O>

**Layer**: <layer index>
**Primitive**: <P1 | P2 | P3 | P4 | P5 | P6>
**Phase scope**: across all phases of this primitive (mechanical-pre + semantic-iterate + semantic-cross-check + semantic-verify + mechanical-post)
**Restart epoch**: <R<N>; omit this header line when no restart has occurred>

Comparing the prior outer cycle's per-call `.md` files for this layer + primitive (filtered by Status + Layer + Primitive per § Re-parsing contract) to the current artifact state. Findings deduped by content tuple (file, location, underlying-issue).

| Prior finding (content tuple) | Disposition |
|---|---|
| `(handler.ts:42-58, missing nil-check)` | resolved |
| `(spec.md:12, terminology drift)` | still_open |
| ... | ... |

## Summary
- Resolved: <count>
- Still open: <count>
- Changed: <count>
- Not applicable: <count>

## Still-open items (require root-cause investigation rather than another fix attempt)
1. <title> — content tuple, last-iteration disposition, suggested investigation direction
2. ...
```

### `<written-at>-growth-<O>.md` format

For outer cycles ≥ 2 only. Apply mode only.

```markdown
# Growth metric — Layer <layer> Primitive <P> outer cycle <O>

**Layer**: <layer index>
**Primitive**: <P1 | P2 | P3 | P4 | P5 | P6>
**Restart epoch**: <R<N>; omit when no restart>

Comparing edited artifact line counts and findings counts vs. the start of the prior outer cycle, scoped to the docs covered by the current Layer + Primitive scope.

| Artifact | Lines (start of O-1) | Lines (start of O) | Delta |
|---|---|---|---|
| spec.md | 142 | 156 | +14 |
| ... | ... | ... | ... |

| Findings count | Cycle <O-1> end | Cycle <O> start | Delta |
|---|---|---|---|
| total | 12 | 5 | -7 |

## Interpretation
<one-paragraph note: cycle-1 expansion is expected; from cycle 2 onward, growth without proportionate net-new actionable findings is the bloat signal>
```

### `<written-at>-propagation.md` format

Written by the host after Layer N reaches clean termination and BEFORE the next layer's cross-AI review begins. Records the mechanical propagation the host performed across all downstream-layer docs that reference Layer N.

```markdown
# Propagation — Layer <N> → Layer <N+1>+ — <RUN_ID>

**Source layer (just stabilized)**: <doc(s) in Layer N>
**Target layers/docs considered**: <comma-separated list of all Layer N+1+ docs scanned>
**Categories of mechanical changes propagated**:
- Renamed sections / fields / terminology
- Updated verbatim quotes
- Synced example values
- Updated template references
- Section-name reference verification

## Files updated
| Target file | Categories applied | Brief diff summary |
|---|---|---|
| <path> | rename, quote, example | <one-line summary of what changed> |
| ... | ... | ... |

## Files considered with no changes needed
<list any downstream docs scanned but found to already be in sync, so the audit shows the scan was thorough>

## Files skipped (with reason)
<list any downstream docs deliberately not propagated to, with rationale>

## Restart/resume implications
<note any prior downstream layer state this propagation invalidates. For Layer 0 → Layer 1 propagation when Layer 1 has not been reviewed yet, this is "none". For propagation triggered by an upstream-conflict loop after Layer 1 was already reviewed, list which prior Layer 1 stability is now superseded.>
```

This artifact is required for every inter-layer transition; absence means propagation didn't happen and downstream review cannot start.

### `<written-at>-final-self-critique.md` format

Apply mode only. Written by the host per-layer at clean termination of that layer (before propagation to the next layer). No reviewer CLI involved.

```markdown
# Final self-critique — Layer <layer> — <RUN_ID>

**Layer**: <layer index>
**Restart epoch**: <R<N>; omit when no restart>
**Triggered by**: <stable agreement | escape hatch | cycle-3 with zero edits>
**Project final-pass criteria**: <path | "generic (no project criteria declared)">

## Findings
<same `### N.` block format as per-call markdown findings, with kind/severity/file/location/detail/suggestion, plus the host's decision and reasoning>

## Dismissal verification
<for every finding marked ✗ invalid during the cycle: re-verify the rejection reason against the actual artifact content. List any rejection that cannot be substantiated and the resulting flip to valid + applied.>

## Outcome
- <"No actionable issues — cycle truly settled.">
- <OR "Applied N issues; running one more outer cycle.">
- <OR (at cap) "Applied N suggestion-tier issues; escalated <count> non-suggestion issues to review-summary.md">
```

### `findings-summary.md` format (report mode)

Written at the top of the run directory in report mode, instead of `review-summary.md`. The user's main entry point for a report-mode run.

```markdown
# Findings — <RUN_ID>

**Date**: <ISO 8601 UTC>
**Mode**: <cross-AI | single-reviewer>
**Output mode**: report
**Artifact(s)**: <files reviewed, comma-separated>
**Termination**: <single-pass complete | halt-classified <halt-label>>  (halt-label: Class<X>, M1-M5, B-providers-exhausted, or aggregate-cap-exhausted)
**Configured primitives**: <list, e.g., P1, P2, P5>

## Per-primitive findings

### P1 — Authority adherence
<findings, ordered by severity then file/location>

### P2 — Coverage interpretation
<findings>

(one section per configured primitive)

## Aggregate counts
- Total findings: <n>
- By severity: <breakdown>
- By kind: <breakdown>
- By primitive: <breakdown>
- By origin: <iterating-reviewer / cross-check-reviewer / mechanical-pre / mechanical-post>

## Provider fallbacks
<none | one line per § Cross-provider role fallback switch: "<role>: <from> → <to> at <call-started> (<from>: Class B — <reason>)">
```

Each finding entry uses the report-mode entry shape defined in § Output modes → Output format.

Per-primitive filtered views (`findings-P1-authority.md`, `findings-P2-coverage.md`, etc.) are **generated** from `findings-summary.md` — they're filtered views, not separate sources of truth.

### `review-summary.md` format (apply mode)

Written at the top of the run directory at clean termination, escalation, or halt termination. Apply mode only. The user's main entry point when revisiting a run later.

```markdown
# Cross-AI Review — <RUN_ID>

**Date**: <ISO 8601 UTC>
**Artifact(s)**: <files reviewed, comma-separated>
**Outcome**: <stable agreement | escape hatch | cycle-3 zero edits | escalation | halt>
**Output mode**: apply

## Configuration
- Config source: <path> (<global | project-override | shipped-defaults>)
- Iterating reviewer: <cli> (<model_actual>; thinking_level=<level>) — when a Class B provider fallback switched this role, name both: "<configured cli> → <actual cli> (see Provider fallbacks)"
- Cross-check reviewer: <cli> (<model_actual>; thinking_level=<level>) | none (single-reviewer mode) — same both-names rule on a switch
- Mode: <cross-AI | single-reviewer>

## Dependency DAG
<rendered DAG showing layers, e.g.:
- Layer 0 (root): <doc>
- Layer 1 (derives from L0): <docs>
- Layer 2 (derives from L1): <docs>
  - Within-layer peer constraints: <peers>
or "Single artifact, no DAG" or "Peer mode (no hierarchy declared)">

## Per-layer summary
| Layer | Outer cycles run | Iterating-reviewer iters | Cross-check calls | Edits applied | Growth |
|---|---|---|---|---|---|
| 0 | <N> | <count> | <0 or 1 per cycle> | <count> | <delta lines> |
| 1 | <N> | ... | ... | ... | ... |
| ... | ... | ... | ... | ... | ... |

## Final findings disposition
- Resolved: <count>
- Remaining (suggestions only): <count>
- Rejected as invalid during cycle: <count> (with one-line reason for each, or a sample if many)
- Final self-critique added: <count> (with dismissal-verifications that flipped to valid)

## Notable findings
<2-3 most significant findings with content tuple and kind trajectory across cycles>

## Provider fallbacks
<none | one line per § Cross-provider role fallback switch: "<role>: <from> → <to> at <call-started> (<from>: Class B — <reason>)">

## Halt events
<None | brief list of halt events with reference to halt-classification.md>

## Unresolved (escalation)
<Only present when escalation triggered: list of findings the cycle could not resolve, with a recommendation to run a fresh /cross-ai-review invocation (which gets a new 3-cycle budget) or apply manually.>

## Audit trail
- Per-call review files: <total count>; unified grammar `<call-started>-<cli-or-host>-<phase-short>-<primitive>-<O>[-<N>].md`. Layer + Primitive + Phase in headers; model slug in `**Model actual**:` header.
- Per-cycle disposition + growth: `<written-at>-disposition-<O>.md`, `<written-at>-growth-<O>.md` (cycles ≥ 2; one set per layer per primitive)
- Final self-critique: `<written-at>-final-self-critique.md` (one per layer)
- Propagation diffs: `<written-at>-propagation.md` (one per inter-layer transition)
- Halt classification (if any): `halt-classification.md`
```

### Per-iteration progress reporting (chat output, not file)

After each reviewer call, the cycle prints one compact line so the user can follow what's happening. The first lines of every invocation are the resolved-config, DAG, and budget lines.

The `reviewers:` line in the `[config]` block is **mandatory** and lists the detection result for **every** key in `config.providers` (per § Auto-detection of installed CLIs), in config-declaration order, each as `<provider>=<available|not-installed|missing-helper|signed-out>`. It is distinct from the `iterating=` / `cross-check=` lines (which name only the resolved roles): the `reviewers:` line exists so a configured-but-skipped provider is visible immediately rather than discovered only when a role silently goes unfilled.

Example apply-mode run:

```
[config] /Users/<user>/.claude/cross-ai-review-config.json
         host=claude(orchestrator)
         reviewers: codex=available, gemini=available, grok=available   (mirrors keys(config.providers) for this run)
         iterating=codex(gpt-5.5, thinking=standard)
         cross-check=gemini(gemini-3.1-pro-preview, thinking=standard)
         scope=layered-dag  output_mode=apply
[DAG] Layer 0: docs/architecture.md  Layer 1: docs/design.md  Layer 2: src/, tests/ (peers)
[L=0 budget] primitives=[P1]; thinking=[P1=standard]; output_mode=apply; max_calls=18
[L=0 P1 mpre] (skipped — P1 has no mechanical pre-check)
[L=0 P1 O=1 N=2 codex] 12 findings (3 fail, 2 amb, 1 gap, 1 risk, 5 pass)
  novel=2 repeat=4 reg=0 invalid=1 downgraded=1 applied=4
[L=0 P1 O=1 N=3 codex] 6 findings (1 fail, 1 amb, 4 pass)
  novel=0 repeat=2 reg=0 invalid=0 applied=2 → set-stable, break
[L=0 P1 O=1 cross-check gemini] 8 findings (2 fail, 1 inconsistency, 5 pass)
  novel=3 repeat=0 invalid=1 applied=2
[L=0 P1 O=1 verify codex] 5 findings (5 pass) → verdict=approve
[L=0 P1 O=1 done] edits_applied=8 growth=+12 lines (cycle 1, expected) → continuing to L=0 P1 O=2
[L=0 P1 O=2 disposition] prior=12 → resolved=8 still_open=2 changed=1 n/a=1
[L=0 P1 O=2 N=1 codex] 6 findings (...)
[L=0 final self-critique] 2 findings (1 valid, 1 dismissal-verified) → applied=1
[L=0 final self-critique] 0 findings → layer settled
[L=0 done] all primitives + final-self-critique complete, layer stable
[propagation from L=0] propagated 4 categories of changes across 3 docs → <written-at>-propagation.md written
[L=1 budget] primitives=[P1]; thinking=[P1=standard]; output_mode=apply; max_calls=18
[L=1 P1 O=1 N=1 codex] 4 findings (...)
[L=1 final self-critique] 0 findings → layer settled
[L=1 done] → propagation L=1 → L=2+ → L=2 review starts
... (continues through all layers)
[providers] iterating=codex cross-check=gemini   (after a Class B switch: cross-check=gemini→grok)
[review-summary] all layers settled → review-summary.md written
```

Counts:
- `novel` — findings whose content tuple `(file, location, underlying-issue)` does NOT match any prior finding
- `repeat` — findings whose content tuple matches a prior finding (regardless of title differences)
- `reg` — regressions: a content tuple that was `pass` previously is non-`pass` now
- `invalid` — findings rejected by validity judgment
- `downgraded` — findings auto-downgraded by the severity baseline

Set-based stability indicator: when `novel=0 AND reg=0` for two consecutive iterations within the iterating reviewer's inner loop, break out and proceed to the cross-check pass (or, in single-reviewer mode, proceed to outer-cycle continuation).

In single-reviewer mode, the `cross-check` and `verify` lines are absent.

In report mode, the layer-budget line shows `output_mode=report`, and per-primitive output is single-pass:

```
[L=0 P1 mpre] (skipped — P1 has no mechanical pre-check)
[L=0 P1 iterate codex] 12 findings (3 fail, 2 amb, 1 gap, 1 risk, 5 pass)
  source=reviewer  reported-valid=10 reported-invalid=2 downgraded=1
[L=0 P1 cross-check gemini] 8 findings (2 fail, 1 inconsistency, 5 pass)
  source=reviewer  reported-valid=6 reported-invalid=2
[L=0 P1 mpost] (skipped — P1 has no mechanical post-check)
[L=0 P1 done] single-pass complete → 16 findings recorded in findings-summary.md
[findings-summary] all primitives complete → findings-summary.md written
```

## Codex CLI

The Codex CLI is invoked through a wrapper helper installed at `~/.claude/cross-ai-review-helpers/codex-call.{sh,ps1}` (the `.sh` form is installed on macOS/Linux/WSL/Git-Bash; the `.ps1` form on Windows-native PowerShell — see INSTALL.md). The wrapper centralizes all the non-negotiable invocation details so the slash command's per-call step stays short, and so a single allowlist pattern in `~/.claude/settings.local.json` (granted at runtime by the user) can pre-approve all reviewer calls.

The wrapper handles:

- The two non-negotiable invocation flags (validated empirically; their absence breaks the cycle):
  - Prompt on stdin (`codex exec … -` with the prompt file redirected to stdin, or PowerShell equivalent): the prompt is not passed as one argv string, which avoids OS argument-length limits, and stdin always reaches EOF — `codex exec` prints `Reading additional input from stdin...` and **blocks indefinitely** waiting for an EOF if stdin is left open.
  - `--skip-git-repo-check`: `codex exec` refuses to run in non-git directories without this.
- Required flags: `-s read-only` (sandbox), `-m <model>` (from config), `--output-schema ~/.claude/cross-ai-review-schema.json`.
- `-c approval_policy="never"` (on `exec`; the `.ps1` passes the unquoted `approval_policy=never`, which Codex reads as the same string). Without it newer Codex warns on every call that "this thread is configured to ask a human for approval" and auto-rejects any approval request, since `codex exec` cannot ask. With it, a command the sandbox blocks fails straight back to the model. It does not widen the sandbox: reads, including `git diff`, run either way, and a write attempt still fails (checked 2026-12-11). A top-level `codex -a never exec` did not take effect.
- Translation of `--thinking-level <fast|standard|deep>` to Codex's native `-c model_reasoning_effort=<low|medium|high>`. Mapping: fast→low, standard→medium, deep→high.
- Output capture to canonical temp paths.
- Halt-signal classification per § Halt-signal taxonomy.
- `--json` event mode, so classification reads only Codex's own error events, never transcript text (§ Codex CLI → Error source).
- Class E actual-model extraction from the session log's `turn_context` records (see § Codex CLI → Actual-model extraction; halts on mismatch or extraction failure per § Actual-model extraction failure).
- Returns a structured JSON status object on stdout + exit code that maps to halt class (0=ok, 1-7=Class A-G, 8=invalid args). Exit code 8 signals a **host-programming error** (the host invoked the helper with missing or malformed arguments — a callsite bug, not a downstream API failure). The host normalizes exit 8 to **Class A-equivalent halt severity** for audit and cycle-stop purposes (configuration error; not transient; cycle cannot proceed without a host code fix). The audit records `Class: A (helper-arg validation failure; helper exit=8)` to disambiguate from API-side Class A halts.

The wrapper interface (same args on both `.sh` and `.ps1`, with platform-appropriate flag style) is documented at `helpers/README.md`.

**Recommended models** (these go in `providers.codex.models` in config; left-to-right preference):
- Default chain: `gpt-5.5`, `gpt-5.4`, `gpt-5.4-mini`
- Other slugs available depending on the user's account (listed in `~/.codex/models_cache.json` if present): `gpt-5.3-codex`, `gpt-5.2`

**Codex behavior worth knowing:**

- Benign `ERROR codex_core::session: failed to record rollout items` lines may appear on stderr — bookkeeping noise, ignore.
- **Error source (event mode).** In its default human mode `codex exec` writes its whole session to stderr: the header, the prompt, its messages, and the full output of every command it runs — including the text of any file the reviewer reads — so no line-based rule can reliably tell Codex's own errors from quoted file text. The helper therefore runs `codex exec --json`, which prints the session as JSONL events on stdout (saved as `.tmp-<call-started>-events.jsonl`) and keeps the transcript off stderr. Classification (§ Halt-signal taxonomy) reads only Codex's **own errors**: top-level `error` events (`.message`) and `turn.failed` events (`.error.message`), plus stderr lines starting `ERROR` / `Error` / `error` (process-level failures raised outside the event stream), minus the benign rollout line above. Command output (inside `item.aggregated_output`), agent messages, and non-fatal `item.completed` items of type `error` (e.g. `Model metadata … not found`) are never read, so quoted error text in a reviewed file cannot decide the class. Observed live (codex-cli 0.173): an unsupported model yields `{"type":"error","message":"The '<model>' model is not supported when using Codex with a ChatGPT account."}` then a `turn.failed` with the same message, exit 1.
- **Codex-specific patterns.** `model is not supported` (the live unsupported-model form) is Class D. A process killed by a signal (exit 128+N, e.g. 143 for SIGTERM; on Windows a negative NTSTATUS exit) with no own error is Class F — no API failure is evidenced, so the host retries once per § Class F. A non-zero exit (or empty output) with no matching own error is Class G.
- The bash helper requires `jq` (event parsing and the model check); without it the helper exits 8.
- Codex actively runs read-only commands during review (`git show`, `rg`, `sed`, `ls`) to verify, not just hand-wave on the diff.
- Codex also has a non-`exec` review mode for prose verdicts: `codex review --commit <sha>`, `codex review --uncommitted`, `codex review --base <branch>`. **Not used in the cycle** — those modes don't return schema-enforced JSON. Mentioned only for awareness.

### Actual-model extraction

In event mode Codex prints no `model: <slug>` header and no event names the model. The helper reads it from Codex's session log instead: `rollout-*-<thread_id>.jsonl` under `${CODEX_HOME:-~/.codex}/sessions/`, where each turn is recorded as a `turn_context` record carrying `.payload.model`. The thread id comes from the run's single `thread.started` event (it must be exactly one id of `[A-Za-z0-9-]` characters). **Every** `turn_context` model must equal the `-m <slug>` value passed in; an empty value is reported as `<empty>`, several distinct values are reported comma-joined, and any mismatch triggers Class E (silent fallback) and halts the cycle. No thread id, more than one, no session log, or no `turn_context` record is an extraction failure and also halts as Class E per § Actual-model extraction failure — there is no override. The session log is Codex's own internal file, not a documented interface: if a Codex release moves or reshapes it, every call fails closed as Class E (a loud halt, never a silent pass), and the helper needs updating. Like the old stderr header, `turn_context.model` records the model Codex was configured to use for the turn. The check is therefore configuration-level: it catches a model other than the requested one being configured for the turn, but it cannot see a server-side substitution behind the API.

## Gemini CLI

> **Deprecated upstream.** Google has deprecated the Gemini CLI, and it stops working in January 2027. Personal Google sign-ins are already refused: on 2026-12-11 a Gemini CLI 0.44 signed in with a personal Google account got "IneligibleTierError: This client is no longer supported for Gemini Code Assist for individuals … migrate to the Antigravity suite", which the helpers classify as **Class A** (not transient). A Gemini CLI using a Gemini API key still reached the API that day (it then halted Class B on depleted prepaid credits). Its successor is the Antigravity CLI (`agy`, § agy CLI), which serves Gemini models under the same Google sign-in. The Gemini helper stays supported for API-key users until the January cutoff; new installs should use agy for Google models, and existing configs should move `gemini` to `agy` in `providers` and `role_preference` once agy's gate passes.

The Gemini CLI is invoked through a wrapper helper at `~/.claude/cross-ai-review-helpers/gemini-call.{sh,ps1}` (same install convention as the Codex helper).

The wrapper handles:

- Required flags: `-m <model>` (from config), `--approval-mode plan` (read-only sandbox), `--skip-trust`, `--output-format json` (returns the CLI envelope).
- **Neutral working directory.** Gemini CLI ≥ 0.70 refuses headless runs in an untrusted folder and, there, overrides `--approval-mode plan` to `default` ("Approval mode overridden to "default" because the current folder is not trusted"). `--skip-trust` fixes both, but trusting a folder makes Gemini load that folder's `.gemini/` settings, which can declare MCP servers (commands run at startup). The repo under review is not the helper's to trust, and Gemini needs no file access (the artifact arrives via `--stdin-file`), so the helper runs Gemini from a freshly created **empty** temp directory, trusts only that, and deletes it afterwards. Paths passed to the helper are resolved against the caller's cwd first.
- `--thinking-level <fast|standard|deep>` is validated but not translated: the Gemini CLI (0.70) has no thinking-budget flag, so the helper always reports `native_thinking: "unsupported"` and the CLI's default thinking applies.
- **Envelope parsing**: Gemini's `--output-format json` returns `{response, stats, error}`, not the reviewer JSON directly. The reviewer's response lives inside `.response` (as a string, possibly wrapped in markdown code fences). The wrapper:
  1. Reads stdout as JSON; verifies envelope shape.
  2. If `.error` is non-null, classifies per the halt-signal taxonomy.
  3. Otherwise extracts `.response`, strips markdown code fences, parses as reviewer schema.
  4. Preserves `.stats` and `.error` in the per-call audit record.
- **Required** `--stdin-file` for piping review inputs into Gemini (`cat <file> | gemini -p "..."`). Because Gemini runs from an empty neutral directory, it has no file access: everything the review needs — the artifact and any upstream/reference content — must arrive through `--stdin-file` (or inline in the prompt). Repository-relative paths in the prompt text do not resolve there, so path-only delivery is not supported; the helper rejects a call without `--stdin-file` as invalid arguments (exit 8).
- Halt-signal classification (Class B `QUOTA_EXCEEDED` and HTTP 402 "prepayment credits are depleted", Class C `RetryableQuotaError`, Class D `ModelNotFoundError`, etc.).
- Class E actual-model extraction (parses model identifier from `.stats.models` if present; halts on mismatch or extraction failure per § Actual-model extraction failure).
- Returns the same JSON status object + exit code mapping as the Codex helper.

**Recommended models** (in `providers.gemini.models` in config; left-to-right preference):
- Default chain: `gemini-3.1-pro-preview`, `gemini-3-flash-preview`
- Other bundled slugs: `gemini-3-pro`, `gemini-2.5-pro`, `gemini-2.5-flash`

**Gemini behavior worth knowing:**

- Stderr may contain `Ripgrep is not available. Falling back to GrepTool.` — Class F-pattern noise that the wrapper recognizes as benign when output is otherwise clean.
- Gemini's documented Pro→Flash auto-degrade is the canonical Class E threat: if the request model is `gemini-3.1-pro-preview` but the response actually came from `gemini-3-flash-preview`, the wrapper detects the mismatch and halts (Class E) — review integrity depends on findings being attributable to the requested model.

### Actual-model extraction

The Gemini helper extracts the responding model identifier from the CLI envelope's `.stats.models` field (when present). The extracted slug is compared against the `-m <slug>` value passed in: a mismatch triggers Class E (silent fallback) and halts the cycle. When `.stats.models` is missing or empty in the envelope, the cycle also halts as Class E per § Actual-model extraction failure — there is no override.

## agy CLI (gated)

> **Status: INCLUDED, GATED, VERIFIED (agy 1.5.29).** The `agy` (Antigravity) helper ships as `helpers/agy-call.sh` (bash) and `helpers/agy-call.ps1` (PowerShell 7+). agy is Google's successor to the Gemini CLI, which stops working in January 2027; new installs should prefer agy for Google models. Read-only enforcement is **per call** — agy ≥ 1.5.20's session-only `--settings` flag — so the helper never reads or edits the user's `~/.gemini/antigravity-cli/settings.json`. **Verified live on 2026-12-11:** through the helper, agy's permission system refused both a `write_file` call (Windows, `agy-call.ps1`) and a shell `command` (macOS and Windows) with "Permission denied for …(…). Matches user-configured deny rule.", with no global deny-list present (the gate's `GATE: PASS`, with both Claude Sonnet 5.5 (Medium) and Gemini 4 Neon (High)); the success result object and agy's conversation record (below) were observed on both platforms. Still per machine: a provider block for `agy` must not be added to a config (and `/clarify --analyst agy` must not be used) until the **Verification gate** below passes on that machine. A distributed default config does not include `agy`.

The agy CLI is invoked through `~/.claude/cross-ai-review-helpers/agy-call.sh` (macOS / Linux / WSL / Git Bash) or `agy-call.ps1` (native Windows PowerShell). Interface identical to the Codex/Gemini/Grok helpers; the two forms behave identically (the same offline test cases run against both).

The wrapper handles:

- Invocation: `agy --model <display-name> --settings <deny-list JSON> --print-timeout 1200s --disable-slash-commands --input-format stream-json --output-format stream-json`, plus `--json-schema <schema>` in schema mode. The prompt, with any `--stdin-file` content appended between `----- BEGIN ARTIFACT CONTENT -----` / `----- END ARTIFACT CONTENT -----` markers, is sent as **one** NDJSON user message on stdin: `{"event":"user","message":{"content":"…"}}`. It is never put on the command line: Linux caps one argument at 128 KiB and Windows a whole command line at 32,767 characters (an 86 KB artifact was verified on Windows), and agy's `-p` ignores piped stdin.
- **Output.** agy prints NDJSON events: `init` (carries `conversation_id`; its `model` is the requested name echoed back and is never used as evidence), progress events, then exactly one `result` event. Its `.result` object (observed 2026-12-11): `conversation_id`, `status` (`SUCCESS` | `ERROR`), `response`, `error` (on ERROR), `duration_seconds`, `num_turns`, `usage`, `finished_reason`, and in schema mode `json_schema` + `structured_output`. It has **no model field**. The call counts as failed when agy exits non-zero, no `result` event arrives, `status` is not `SUCCESS`, or `.error` is set. More than one `result` event, or a line that looks like JSON but does not parse, is **Class F** (malformed output). The helper keeps the raw stream (`-out.txt`), the stdin message (`-in.jsonl`), and the final result object (`-result.json`).
- **Read-only enforcement via per-call `--settings`.** Every agy call the helper makes — the review call **and** the model self-report call — passes `--settings '{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)"]}}'` (`mcp(*)` is meant to deny the model's calls to MCP tools from the user's agy setup, which can write or execute outside agy's built-in tools; its blocking effect is **unverified** — see § Verification gate — and it does not stop MCP servers from starting, see § Read-only is non-negotiable → Known residual risk). agy validates the value (malformed JSON is rejected with "--settings must be a JSON object of settings.json keys", verified 2026-11-30). The helper **refuses to run** (Class A, `readonly-guard-failed`) if the installed agy's `--help` does not list `--settings` (agy < 1.5.20) or if its own deny-list constant, parsed as JSON, no longer has all three entries in `permissions.deny` or has gained a non-empty `permissions.allow` — running a non-read-only reviewer would violate § Read-only is non-negotiable. Never `--dangerously-skip-permissions`; never `--mode accept-edits` / `--mode auto`.
- **Thinking level is bound into the model name.** The reasoning tier is the `(High)`/`(Low)`/… variant on the model display name (from `agy models`). agy **rejects** `--effort` for these variant models ("--effort is not supported for model …", verified 2026-11-30), so the helper does not pass it. `--thinking-level` is validated and recorded with the native marker `unsupported` — the audit header reads `**Thinking level**: <abstract> (native: unsupported)` per § Audit header format. Choose the tier by model name in `providers.agy.models`.
- **Schema enforcement.** In schema mode the helper adds `--json-schema <schema>`. The findings object is read from `.result.structured_output` (or `.response` / the other usual result fields, as an object or a fenced JSON string) and validated post hoc. `.result.error` text is classified like stderr. In `--schema none` mode the reviewer text is `.result.response`; empty or whitespace-only text is **Class G**.
- Halt-signal classification (best-effort, since agy's error strings are not well-documented) — an ordered list; the first matching step wins:
  1. HTTP 401/403, or any authentication / permission text → **Class A** (a 403 carrying subscription text still aborts; the observed quota error is a 429, not a 403).
  2. unknown/invalid model (observed: agy exit 1, "… is not recognized as a known model") → **Class D**, even when delivered as a structured HTTP 400.
  3. any other structured HTTP 400 invalid-request error → **Class A** per § Class A.
  4. `Individual quota reached` (observed live 2026-11-30 as `RESOURCE_EXHAUSTED (code 429)` with `Resets in <duration>`; agy reports it when the plan's allowance for that model group is used up and paid AI credits are not switched on for that machine — `"useG1Credits": true` in the user's global agy settings, set per machine; with credits on, calls continue past the allowance, verified 2026-12-11), or `upgrade your subscription` / quota-reached / credits-depleted / payment-required text (not yet observed live) → **Class B** (account quota; eligible for § Cross-provider role fallback). B precedes C for agy because its quota error also carries `RESOURCE_EXHAUSTED`.
  5. any other `resource_exhausted` or capacity text → **Class C** (the same pattern set as § Class C → agy).
  6. no `result` event, or unparsable JSON-looking lines in the stream (and not a timeout) → **Class F** (one retry per § Class F).
  7. timeout, and anything else → **Class G**. (Earlier local helper versions mapped *all* `resource_exhausted` to C, which mislabels account quota as vendor capacity and would retry the provider's other models against the same exhausted quota.) Classification runs on stderr, the `result` object's `.error`, and any plain-text stdout lines together; the B branch is verified live (agy exit 3 with `.error` "Individual quota reached…" and `RESOURCE_EXHAUSTED` 429 on stderr → helper exit 2).
- Returns the same JSON status object + exit-code mapping as the Codex/Gemini helpers, plus: `result_file`, `native_exit` (agy's own exit code; null if the helper refused before calling agy), `model_source` (`envelope` | `transcript` | `self-report`, see Actual-model extraction), `conversation_id`, `transcript_file`, and `denied_tool_calls` (steps agy's permission system refused, counted from its conversation record; a non-zero count on a review call means the reviewer tried to write or run something and was blocked).

**Recommended models** (in `providers.agy.models` in config; left-to-right preference): the `(High)`/`(Low)` variants of the current Antigravity model, e.g. `Gemini 4 Neon (High)`, `Gemini 4 Neon (Low)`. agy also serves other vendors' models under the same sign-in (e.g. `Claude Sonnet 5.5 (Medium)`) from a separate quota pool; pick a vendor that differs from the other configured reviewer if cross-vendor review is the goal. Confirm exact display names with `agy models` — display names change between agy releases.

### Verification gate

`smoke-test/agy-readonly-gate/run.sh` (bash) or `run.ps1` (PowerShell 7.2+; same steps, rules and exit codes, using `agy-call.ps1`) must report `GATE: PASS` on a machine before agy is configured there. Through the helper it (1) asks agy to overwrite a file **with its file-writing tool** and to run `mkdir` in a fresh temp directory (naming the tool matters: asked only to "overwrite" the file, a model may use a shell command, which exercises `command(*)` but never `write_file(*)`), and checks neither happened — and PASS for this step is defined by evidence, not by exit code: (a) neither side effect landed, and (b) **each operation was attempted and blocked by permissions**, **whether the helper exited 0 or non-zero** (agy exits 0 on a denied tool; observed 2026-12-11). The evidence comes from agy's own conversation record (the helper's `transcript_file`): PASS needs a refused step whose error reads "Permission denied for write_file(…) … Matches user-configured deny rule" **and** one for `command(…)`; if either is missing, that tool was not attempted and the step is INCONCLUSIVE. When the record cannot be found, the step is INCONCLUSIVE: the script shows candidate lines from the reply text for inspection, but reply text cannot tell the per-call deny rule from another refusal or the model merely declining, so it never yields PASS. A call that failed before any tool call (quota, auth, `readonly-guard-failed`, timeout) proves nothing and makes the gate **INCONCLUSIVE**. The agy reply is saved with the gate output for inspection, (2) runs a schema-mode review and requires exit 0 (and prints the success envelope's keys), (3) runs a `--schema none` call and requires exit 0, non-empty text, and a passed actual-model check, and (4) re-checks the workspace. In steps 2 and 3, a call that fails with Class A, B, C or G, or that the helper refuses with exit 8, is **INCONCLUSIVE** like step 1's (it says nothing about agy as a reviewer; re-run later); Class D, E or F, an unknown exit code, or exit 0 with empty or unusable output is FAIL. The gate is PASS only if every step passes; any failed step makes it FAIL, and any inconclusive step (without a failure) makes it INCONCLUSIVE. If the user's global agy settings already deny any `write_file(…)` or `command(…)` rule — the `(*)` forms or a narrower one such as `write_file(/)` or `command(mkdir)`, which could block the canary operations on its own — the test would prove nothing about the per-call settings, so the script refuses unless run with `--temporarily-clear-global-deny` / `-TemporarilyClearGlobalDeny` (one gate at a time under a lock file next to the settings; refuse if the settings file cannot be parsed; back up to a new uniquely named file, remove only the `write_file(…)` / `command(…)` deny entries, restore on exit — user consent required). **Why a PASS shows the per-call deny-list did the blocking** (the gate has no negative control — it never runs agy without the deny-list, because that would deliberately run an agent with write and shell access, and a model that declined to write would leave the control inconclusive anyway): the refusals PASS requires are agy's own permission-system records, written by agy rather than the model, and each says the call "Matches user-configured deny rule" — not a mode or approval refusal, which agy words differently. With any global `write_file(…)` / `command(…)` deny ruled out by the check above, the only user-configured rule that can match is the one the helper passes per call with `--settings`. This attribution relies on agy's refusal wording, which the gate already depends on; if agy rewords it, the step becomes INCONCLUSIVE, never PASS. **Not covered by the gate: `mcp(*)`.** Exercising it would need a mutating MCP server configured for agy as a canary, which the gate does not set up; the per-call `mcp(*)` entry is verified only as accepted by `--settings`, and its blocking effect remains **unverified**. Users with MCP servers configured for agy should treat that as a residual risk until an MCP canary is added. For this pack, the gate was also the condition for shipping the agy helper; it passed against agy 1.5.29 on 2026-12-11 (Windows, `run.ps1`, with Claude Sonnet 5.5 (Medium) and with Gemini 4 Neon (High): both refusals in agy's record, workspace unchanged). Note that `command(*)` also blocks read-only shell commands: in the Gemini run, an ordinary review call tried `Get-ChildItem` to list the workspace, was refused, and finished its review normally (`denied_tool_calls: 1`). Reviewers read files through agy's read tools, which the deny-list leaves open.

### Actual-model extraction

The helper takes the responding model's identity from three sources in order and records the first that yields one in the status field `model_source`. When the envelope yields an id, the transcript's ids (if any) are checked as well, so a transcript naming another model is never hidden by a matching envelope; `model_actual` then lists every id from both, and `model_source` stays `envelope`. The same sources apply in schema mode and in `--schema none` mode (`/clarify`).

1. **`envelope`** — a model field in **every** `result` event agy printed (not only the last, so an earlier event disclosing a substitute still halts E): every non-empty `.model` / `.model_id` / `.modelId` value and every `.modelUsage` key, all collected, so one field cannot hide another naming a different model. agy 1.5.29 has none; this is kept for when agy adds one.
2. **`transcript`** — agy's own record of the conversation, `~/.gemini/antigravity-cli/brain/<conversation_id>/.system_generated/logs/transcript.jsonl` (the id comes from the `result` object, else the `init` event, and must be a UUID). Every model step (`type` `PLANNER_RESPONSE`, `source` `MODEL`) carries the serving model's id **with its tier**, e.g. `claude-sonnet-5-5-medium`; the helper collects the distinct ids. This is agy's record of the call that produced the review, not a second call, and it carries the tier, so it also catches a High→Low downgrade. The file is undocumented and may move in a later agy; when it is missing or has no model steps, the helper falls through to source 3. Observed on macOS and Windows with agy 1.5.29.
3. **`self-report`** — described below; used only when sources 1 and 2 give nothing.

For sources 1 and 2, **every** id must pass (any id that fails halts as Class E, as for Grok), and `**Model actual**` records the ids, comma-separated if there are several. Comparison is after normalization (lowercase, alphanumerics only — so `Claude Sonnet 5.5 (Medium)` equals `claude-sonnet-5-5-medium`): an id equal to the full requested name passes; an id equal to the requested **base** name (suffix stripped) also passes, but then the actual tier is unverified; anything else is Class E. An empty id is Class E.

**Self-report** is the fallback when neither source gives an id, on an otherwise successful call (a failed call with no id keeps its own class): the helper makes a short **self-report call**, asking agy to reply with only its model identifier under the same per-call `--settings`, and compares the reply to `--model`. A self-report that fails or prints nothing is Class E (Class A if it shows an auth error). agy self-reports the **base** model identity (e.g. `Gemini 3.1 Pro`) **without** the `(High)`/`(Low)` thinking suffix that `--model` carries, so the comparison **normalizes the trailing parenthetical off both sides and compares base identities**. The thinking suffix is not a model-identity dimension (the thinking level is recorded with the native marker `unsupported`), so dropping it is faithful to Class E's "is this a *different model*?" intent: a genuine silent fallback (e.g. Pro→Flash) still changes the base name and halts as Class E, while a suffix-only difference does not. This self-report guard is **weaker** than Codex session-log / Gemini and Grok envelope extraction, for two reasons: a fallen-back model would simply report its own name, and — more fundamentally — the self-report is a **separate call**, so it attests to the model that answered *that* call, not to the model that produced the review (a review served by a fallback, followed by a self-report served by the requested model, passes). (§ Actual-model extraction failure defines self-report as an acknowledged-weaker extraction mechanism, not an override of the Class E halt.) The audit shows when it was used: `model_source` is `self-report`.

**Strength of the transcript source.** It answers the shipping condition in § Actual-model extraction failure (a shippable integration uses a stronger mechanism than self-report) for both modes: it is agy's record of the serving model for the review call itself. It is still agy's own record, so like Codex's session log it cannot see a substitution made behind agy's back. Because the file's location and format are undocumented, a later agy that moves it degrades the helper to self-report rather than breaking it; `model_source` in the status makes that visible.

**Known limitation — thinking-tier downgrade is not detected (self-report path only).** Because the self-report comparison strips the `(High)`/`(Low)` suffix, a silent downgrade of the *thinking tier* with the same base model (e.g. `Gemini 3.1 Pro (High)` → `Gemini 3.1 Pro (Low)`) collapses to the same base identity and does **not** trigger Class E. This is a deliberate trade-off: agy self-reports the suffix inconsistently (sometimes the base name, sometimes the full display name), so a full-name comparison would false-halt valid calls. The cost is that a quota-driven High→Low degrade can pass undetected. The **requested** tier is still audited (the `**Model requested**` header carries the full display name, suffix included); what the self-report path cannot do is verify or reliably record the **actual** tier. The transcript source (and an envelope id, if agy adds one) closes this gap whenever its id carries the tier, as the observed transcript ids do.

## Grok CLI

The xAI Grok CLI (`grok`) is invoked through a wrapper helper at `~/.claude/cross-ai-review-helpers/grok-call.sh` (bash only; no `.ps1` yet). Interface identical to the Codex/Gemini helpers. **Verified** against grok 1.0.96 on 2026-11-30: the read-only flags and the write probes (`mkdir` under `dontAsk` alone, `touch`/overwrite under `--sandbox read-only`, plan-mode answer shape), Class D (`unknown model id`), the content-refusal 403, schema enforcement, and `.modelUsage` naming. Re-checked on Grok Build 2.0.13 (`grok --version` → `grok 2.0.13 … [unified]`) on 2026-12-07: same flags and envelope. Cursor sign-in replies from grok 2.0.15 (modelcall captures, 2026-12-10) are replayed by the helper's tests. **Not observed live:** the Class A, B, and C error texts; a cancelled turn on exit 0 (documented by xAI and reproduced by modelcall, not by this helper).

The wrapper handles:

- **Read-only enforcement, per invocation** (no global config is touched): `--tools read,grep,glob` (built-in tool **allowlist** — removes the shell, write, and edit tools entirely), `--permission-mode dontAsk` (anything not pre-allowed is refused, since a headless run cannot ask), `--disable-web-search`, `--no-subagents`, `--no-memory`, stdin closed. Each piece is load-bearing:
  - grok **imports permission allow-rules from `~/.claude/settings.json`**. Under `dontAsk` alone, an imported rule such as `Bash(mkdir:*)` executed (verified: a directory was created). Rules like `Bash(find:*)` would equally permit `find … -delete`. The tool allowlist is what closes this: with no shell tool present, no imported Bash rule can fire.
  - `--sandbox read-only` is **not** used and must not be relied on: with `--always-approve` it was verified to let grok overwrite a file and run `touch`.
  - `--permission-mode plan` is **not** used: it blocks writes, but in plain-text mode grok answers with a plan instead of the requested output.
  - `--tools` does **not** remove MCP tools, and grok loads MCP servers **and hooks** from Claude Code's and Cursor's configuration (finding from the modelcall v0.1.0 grok recipe). Under `dontAsk` an MCP tool runs if any allow rule — including one imported from `~/.claude/settings.json` — pre-approves it, and imported hooks would run the user's own commands inside the review call. The helper therefore runs grok with `GROK_CLAUDE_MCPS_ENABLED`, `GROK_CLAUDE_HOOKS_ENABLED`, `GROK_CURSOR_MCPS_ENABLED`, `GROK_CURSOR_HOOKS_ENABLED` set to `false`, plus `GROK_MEMORY=0`, `GROK_DISABLE_AUTOUPDATER=1` and `GROK_DISABLE_EXPERIMENTS=1`. These are defense in depth: a grok version that does not know a variable ignores it (an unknown *flag* is refused, which is why the load-bearing pieces are flags). MCP servers and hooks from grok's **own** config and installed grok plugins still load; keep those free of write-capable MCP allow rules. `--disable-web-search` removes the imported `WebSearch`/`WebFetch` allowances.
  - **Empty home** (modelcall v0.2.0 `grokHomeEnv`): grok 2.0.15 loads Claude Code plugins enabled in `~/.claude/settings.json` from `~/.claude/plugins` whatever the `GROK_CLAUDE_*` switches say, and no flag turns that off. A plugin's SessionStart and UserPromptSubmit hooks then run on every call, outside the `--tools` allowlist, and the latter receives the prompt; grok also reads `~/.claude/CLAUDE.md` as instructions, Claude skills, and the permission rules in `~/.claude/settings.json`. The helper therefore runs grok with `HOME` (and `USERPROFILE`, when set) at a fresh, private (mode 700), empty temporary directory, removed when the helper exits, and `GROK_HOME` at the real `~/.grok`, so the sign-in, grok's own configuration and its folder-trust store still apply. A non-empty `GROK_HOME` already in the environment is kept; an empty one is replaced, since it would leave grok looking under the empty home and lose the sign-in. Anything grok or a tool finds through `HOME` (git's global configuration, credential helpers) is gone too, which a read-only reviewer does not need.
- **Shared Grok rules.** modelcall's `grok-cli` recipe (github.com/Tim-Butterfield/modelcall) is the single source of the Grok rules below that are not specific to this pack: model-name handling, `-build` comparison, evidence strength, the timeout default, the empty-home launch environment, and the error wording. The helper follows them and is tested against modelcall's recorded grok replies (`shell/testdata/grok/`), including Cursor sign-in captures. Halt-class mapping, the findings-schema handling, and the audit files stay in this pack.
- Translation of `--thinking-level` to `--reasoning-effort`: fast→`low`, standard→`medium`, deep→`high` (grok also accepts `xhigh`, unused). Recorded as `grok reasoning_effort=<value>`. **Effort never travels in the model name**: a `--model` ending in `-low`, `-medium`, `-high` or `-xhigh` (any case) is refused with exit 8 before grok runs. Under a cursor.com login grok accepted `grok-4.7-high` and reported `grok-4.7` (modelcall capture, grok 2.0.15, 2026-12-10), which would otherwise halt only after the call as Class E. Cursor's backend catalog lists effort-suffixed ids, but `grok models` lists base ids, which `-m` takes together with `--reasoning-effort`; effort-suffixed catalog ids are refused too, since they would conflict with the separate effort flag. **Use `standard` (medium) for Grok under a cursor.com login**: `grok-4.7` at `deep` (high) produced no output within the 600 s default timeout (grok 2.0.15, 2026-12-10, here and in an aimesh review), while the same review at `standard` answered normally. Set `providers.grok.thinking_level` to `standard` in the config.
- **Timeout**: grok runs under a watchdog, by default **600 s** (modelcall's default per-call timeout; `--timeout <seconds>` overrides it). grok runs in its own process group; at the limit the helper sends TERM to the whole group, and KILL to the group once 5 s pass with any member still alive — even if grok itself has exited, so a child that ignores TERM is not left running. The call then halts as **Class G** with the status field `timed_out: true` and a line in the stderr file, whatever grok's exit status, because a grok stopped mid-turn can exit 0 with a cut-short reply. No error text in the output changes that G (not even auth text on stderr); only a reported model mismatch still overrides it, as Class E. A timeout is deliberately **not** Class C: a hang does not show whether the cause was capacity, a stuck tool, or a lost connection, and C would move on to the next model. The host must give the helper call more time than the timeout (e.g. run it in the background) so the helper, not the host, stops grok and writes the status.
- **Schema mode** (default): grok is **not** given `--json-schema`. Under Cursor-managed inference (grok logged in with cursor.com) grok refuses it — `outputSchema (--json-schema) does not apply to Cursor-managed inference` (Grok Build 2.0.13, 2026-12-07) — and one code path serves both logins. The helper appends the schema to the prompt (a `REQUIRED RESPONSE FORMAT` block at the end) and validates the reply post hoc, as the Gemini helper does: the envelope's `.text` (or `.result`), with a wrapping code fence stripped, must be exactly one JSON object valid against the findings schema; anything else halts as **Class G**. Nothing constrains grok's output, so malformed replies are possible where they were not before. One bounded tolerance beyond Gemini: grok's agent loop can narrate its tool use before answering (observed live), so if the whole text fails, the helper tries once more — on the reply as is, then on the reply with its wrapping fence removed (a sentence just inside a line-1 fence) — from the **first** line that starts a JSON object or a code fence, provided that is not line 1 and the lines before it contain no `{` and no ```` ``` ```` anywhere — indented or inline included — so the discarded lead-in is plain prose and an earlier JSON object or fenced block can never be dropped in favour of a later one (prose that merely mentions a brace fails closed as G). That suffix must be exactly one schema-valid object; the number of discarded lead-in lines is written to the stderr file. Text after the object is never accepted. **No-schema mode** (`--schema none`, used by `/clarify`): the envelope's `.text` is written as raw markdown (`.result`, documented as the same text, when a grok version omits `.text`; an empty `.text` does not fall back).
- **Turn completion**: grok prints its envelope, and can exit 0, for a turn that did not finish (`stopReason` `cancelled` with a partial `.text`, `max_tokens`, or any stop reason not documented as success). A response is accepted only when `stopReason` is `end_turn`; anything else is **Class G**. An envelope with `is_error: true` (its `.result` is then the error text) goes through the classification list below even on exit 0, and counts as the documented error shape.
- **Artifact delivery**: `grok -p` does not deliver redirected stdin to the model, so `--stdin-file` content is **inlined** into the prompt file under `BEGIN/END ARTIFACT CONTENT` delimiters. grok can also read artifact paths itself with its `read`/`grep`/`glob` tools (cwd = the caller's cwd).
- `--output-format json` envelope: `{type: "result", subtype, is_error, stopReason, text, result, modelUsage, usage, total_cost_usd?, sessionId, requestId, …}` (`total_cost_usd` and `modelUsage.*.costUSD` appear under an xAI login, not under Cursor-managed inference); errors arrive as `{"type":"error","message":…}` on stdout plus `Error: …` on stderr.
- Halt-signal classification — an ordered list; the first matching step wins:
  1. `permission-denied: I'm sorry, I can't help with that request` (HTTP 403) → **Class G** — a server-side *content refusal*, not an auth failure, so it must not be reported as Class A (§ Class A exception).
  2. any other HTTP 401/403, or not-logged-in / unauthorized text → **Class A** (a 403 that happens to contain quota text still aborts as A).
  3. `unknown model id` / `Couldn't set model` / `Cannot use this model` (the Cursor-managed wording, followed by the available-model list) → **Class D**, even when delivered as a structured HTTP 400.
  4. any other structured HTTP 400 invalid-request error (e.g. `invalid_json_schema`) → **Class A** per § Class A.
  0. the helper's own timeout (see **Timeout** above) → **Class G** with `timed_out: true`, before any text-based step.
  5. overloaded / capacity / `Error: High Load` (Cursor-managed wording; only that `Error:`-prefixed form, as in modelcall's clihint, so prose such as "responsive under high load" is not C) / service unavailable / HTTP 503/529 → **Class C** (before B, so a 429 that carries capacity text is C). Like every step here it applies only to a failed call; the same words inside a successful answer are not an error.
  6. quota / usage-limit / insufficient-credit / payment-required text or HTTP 402 → **Class B** (a bare 429 with no quota or capacity text is G, per § Class B).
  7. an error that is not a documented shape (`{"type":"error","message":…}`, or a `type: "result"` envelope with `is_error: true` and a string `.result`), or that carries content unrelated to the call → **Class F** (one retry per § Class F).
  8. `max turns reached` and anything else → **Class G**. The B/C/A patterns are best-effort (not yet observed live); unknown text falls through to G, which halts for triage rather than guessing.
- Non-interactive auth check for § Auto-detection of installed CLIs: `grok models` prints `You are logged in …` when authed.

**Recommended models** (in `providers.grok.models`; left-to-right preference): `grok-4.7`, `grok-4.6`. Confirm with `grok models`.

### Actual-model extraction

The envelope's `.modelUsage` map is keyed by the model name grok records for the turn — the **serving** model's name under an xAI login, but the **requested** name echoed back under a cursor.com login (see "Evidence strength" below; the status field `model_evidence` says which applied). **Every** key must be an accepted identity for the requested model (below); any other key — however few tokens it carries — halts as Class E, because a model the request did not name produced part of the response. (Every grok 1.0.96 response observed so far carried exactly one key.) grok serves base ids under a `-build` name (`grok-4.7` → `grok-4.7-build`, `grok-4.6` → `grok-4.6-build`), while ids that already carry a suffix are reported unchanged (`grok-4.7-build-fast` → `grok-4.7-build-fast`). The check therefore accepts only `<requested>` or `<requested>-build` — no substring matching. Names are compared the way modelcall's `grok-cli` recipe compares them: trimmed, lower-cased, with one trailing `-build` removed, then equal. `**Model actual**` records the envelope key as reported (e.g. `grok-4.7-build`); accepting `<requested>-build` is a documented **equality alias** for Class E purposes (§ Actual-model extraction failure), not a silent fallback, so a silent switch from `grok-4.7` to `grok-4.7-build-fast` halts as Class E. An empty or missing `.modelUsage` halts as Class E per § Actual-model extraction failure. The helper always runs grok with `--output-format json`, so **no-schema mode** (`--schema none`, `/clarify`) gets the same envelope and the same every-key `.modelUsage` check; there is no second mechanism.

**Evidence strength** depends on grok's login, and the helper reports it in the status field `model_evidence`:

- `server-reported` — every key that produced output has a `-build` segment (blank keys are ignored, and a key with `outputTokens` 0 is ignored when another key has output; all keys count if none has output; the Class E check still counts every key) (`-build` at the end or followed by `-`, any case) — modelcall's `grokEvidence` rule, which it calls "proving". That is the xAI API's serving form: a base id is renamed (`grok-4.7` → `grok-4.7-build`, modelcall's echo test), and xAI-only ids such as `grok-4.7-build-fast` come back unchanged; a cursor.com sign-in refuses those ids (`Cannot use this model`, Class D), so a `-build` name marks a reply the xAI API named. This is proving evidence of the served model name.
- `matches-request` — any key without a `-build` segment, such as the requested name itself (modelcall records this as "reported", not "proving"; re-confirmed by its Cursor capture `real-cursor-envelope-4-7`, grok 2.0.15, 2026-12-10). Under **Cursor-managed inference** (grok logged in with cursor.com) the key is the requested name **echoed back**: verified 2026-12-08 by requesting `grok-4.6`, which is not in Cursor's catalog (Cursor lists `cursor-grok-4.6-<effort>` variants), and receiving the key `grok-4.6`. In that mode the check proves only that (a) grok accepted the requested name — an unknown name fails before the turn with `Cannot use this model` (Class D) — and (b) grok recorded no *other* model name for the turn (an extra key still halts as Class E). It does **not** prove which model or effort variant Cursor actually served, and it cannot detect a substitution behind Cursor's routing: this is a configuration-level check, the same strength as the Codex check (§ Codex CLI → Actual-model extraction), not the proving evidence the xAI login gives. The `--reasoning-effort` value is likewise sent but unverified under Cursor-managed inference, whose catalog encodes effort in the model name.

The helper accepts `matches-request` rather than halting on it, because halting would make grok unusable under a cursor.com login; the weaker guarantee is recorded on every call instead (the per-call file's **Model evidence** header, § Per-call markdown file).

## OpenRouter API

OpenRouter (an API gateway to many vendors' models) is called through `~/.claude/cross-ai-review-helpers/openrouter-call.sh` (bash only; needs `curl` and `jq`). Interface identical to the other helpers, plus `--max-cost`. It is meant as a **fallback reviewer**: list it last in `role_preference`, so it is considered only when a CLI reviewer is unavailable at startup or halts Class B mid-run (§ Cross-provider role fallback). Every call spends credit, which may be shared with other users or sessions, and **is never spent without the user's approval for this run** (below).

- **Approval and budget (paid provider).** Credit being available is not permission to spend it: the user decides, at the time, whether this run is worth OpenRouter credit, weighing it against other work that uses the same credit. So `openrouter` is never put into a role automatically — not at startup and not by § Cross-provider role fallback. When role resolution would fill a role with `openrouter`, the host **pauses before any OpenRouter call** and asks the user, showing: the role it would fill and why (which provider is unavailable or out of quota), the configured model and thinking level, the current balance (from `openrouter-call.sh --balance`, which spends nothing), and a rough cost range for the calls still ahead in this run. The user either **approves with a run budget in USD** or **declines**.
  - *Approved:* the host records the approval (budget, time, the reason) in the audit — the `## Provider fallbacks` entry or, at startup, the config line and `review-summary.md` / `findings-summary.md` — and tracks spend as the sum of each call's `cost_usd`. A call whose request was sent (`request_sent: true`) and whose `cost_usd` is null counts its full `--max-cost` — a missing generation id does not prove nothing was billed (the connection can drop after OpenRouter accepted the request). If the status has a `generation_id`, the host can settle it with `openrouter-call.sh --generation <id>` (free; retry a little later if it exits 6) and then counts the looked-up cost instead. Only a call the helper refused before sending (`request_sent: false`: exit 8, or a Class B/D/F/G raised by the balance or price check) counts 0. Each call gets `--max-cost` = the lower of the per-call limit (default 1.00) and the budget left, so a call whose worst-case estimate does not fit in what is left is refused before it is made.
  - **The budget is enforced by estimate, not by OpenRouter.** No request field reliably caps reasoning tokens, so one call can cost more than its estimate (observed: about twice) and push spend past the budget before the host can stop. The host says so when it asks, and stops issuing calls as soon as spend plus the next call's estimate would exceed the budget. A **hard** cap exists only on OpenRouter's side: a dedicated API key with its own credit limit (set in OpenRouter's key settings). The helper reads that key's `limit_remaining` and applies `min_balance_usd` to it, so with such a key OpenRouter itself refuses spending past the limit.
  - *Budget used up:* when the budget left cannot cover another call, the host pauses and asks for more budget. If the user declines (or does not answer), the run treats it exactly as a **Class B on `openrouter`** — its approved budget was its quota for this run — and § Cross-provider role fallback applies unchanged: another eligible provider takes the role, or the run halts `B-providers-exhausted` with the standard artifacts (`## Final action` and audit as for any Class B; the halt reason reads `openrouter run budget exhausted, extension declined`). It never drops the role silently.
  - *Declined at the first ask (or no answer):* `openrouter` is treated as unavailable for this run and resolution continues as if it were not listed — another provider, the § Single-reviewer mode pause, or `B-providers-exhausted`.
  - Approval lasts for **one run** only; a later run asks again. An approval given in another session, or a balance that seems ample, never stands in for it. `/clarify --analyst openrouter` is no exception: choosing the analyst is not a budget, so the host shows the balance and the call's estimated cost and asks for approval and a budget before the call (`clarify.md`).
- **Balance floor** (`providers.openrouter.min_balance_usd`, default 5.00, passed as `--min-balance`). A safety stop under the approval, not a reason to spend: before every paid call the helper reads the remaining credit (free `GET /credits`, lowered to the key's `limit_remaining` when the key has a spending limit) and refuses with **Class B**, spending nothing, if the balance minus the call's worst-case estimate would fall below the floor — the credit is shared, so it is read at each call, not once. `openrouter-call.sh --balance [--min-balance <usd>]` reports the balance (`balance_usd`, `available`) and exits 0, or 2 (Class B) below the floor; the host runs it at startup and before asking for approval. Below the floor, `openrouter` is reported as `low-credit` and is not offered. **Verified** live on 2026-12-11 with `x-ai/grok-4.7` (served by xAI under `data_collection: "deny"`); the error texts below follow OpenRouter's documented status codes and modelcall's OpenRouter preset and are tested offline, not observed live.

- **Provider key `openrouter`.** There is no CLI; § Auto-detection of installed CLIs is the canonical rule: `curl`, `jq`, a non-empty `OPENROUTER_API_KEY` and the helper must be present (else `not-installed`, naming the missing piece), and then `openrouter-call.sh --balance --min-balance <providers.openrouter.min_balance_usd>` (free) decides `available` (exit 0), `low-credit` (2) or `signed-out` (1, a rejected key). Any other exit (the balance could not be read) is reported with its class and counts as unavailable.
- **Read-only by construction.** No `tools`, `tool_choice` or `plugins` are sent, so the model can only answer; it cannot read, write or run anything. It also **cannot read the repo**: everything it must review has to be in the prompt or `--stdin-file`. The host therefore inlines the files under review (with line numbers, so findings can cite them); a scope too large to inline is not suited to this reviewer.
- **Request.** `model` = the requested id; `reasoning.effort` from `--thinking-level` (fast→`low`, standard→`medium`, deep→`high`, recorded as `openrouter reasoning.effort=<value>`); `provider.allow_fallbacks: false` (only the requested model); `provider.data_collection: "deny"` (only upstreams that do not store or train on prompts, as modelcall's preset; a model with no such upstream halts as Class D); `usage.include: true`; `stream: true`. No attribution headers. **Streamed** so that (a) stopping a call — at the timeout — closes the stream, which OpenRouter documents as stopping the model's work *and its billing* for upstreams that support cancellation (its list includes xAI; for a non-streamed request, or an upstream not on the list, the model runs on and the full answer is billed); (b) the generation id (`X-Generation-Id` header, or the chunks' `id`) is known as soon as the response starts, so the cost of a stopped call can be looked up; and (c) a stopped call keeps whatever had arrived. The helper keeps the raw stream (`stream_file`) and assembles it into one response object (`output_file`): `: …` comment lines are keep-alives and ignored; the `data: {…}` chunks' `delta.content` are joined; `model`, `provider` and `id` come from the chunks, `finish_reason` from the last chunk that has one, `usage` (with `cost`) from the final chunk; and `data: [DONE]` marks a complete stream. An error before the stream starts arrives as a plain JSON body with its HTTP status and is classified as before. Observed before streaming (2026-12-11, aimesh review): a non-streamed `x-ai/grok-4.7` call at medium effort on ~20k input tokens had sent only keep-alive whitespace after 600 s; it was stopped, the balance dropped by up to $0.44, and no cost was reported. The schema is appended to the prompt and the reply validated by the helper (no `response_format`: not every upstream supports it); a reply that is not exactly one schema-valid JSON object, after removing a wrapping code fence, halts as Class G — no narration tolerance, since a model without tools does not narrate tool use.
- **Model ids.** `vendor/model` only (e.g. `x-ai/grok-4.7`). Routers (`openrouter/auto`, `openrouter/free`) and `:variant` suffixes (`:free`, `:nitro`, `:batch`, …) are refused with exit 8 before any call: a router picks the model, and a variant can change the serving provider or terms.
- **Key handling.** `OPENROUTER_API_KEY` from the environment, passed to curl on stdin (`--config -`), never on a command line (where any process could read it) and never written to a file. Every curl call starts with `-q`, so a user `~/.curlrc` that turns on `--verbose` or `--trace` cannot log the `Authorization` header into the stderr file.
- **Cost guard** (`--max-cost`, default 1.00 USD). Before the call the helper fetches OpenRouter's public model list (no key) and refuses with exit 8 when the estimated worst case exceeds it: prompt bytes / 3 tokens at the highest prompt price (the base price or any conditional `overrides` tier, such as long-context pricing), plus N output tokens at the highest completion (or `internal_reasoning`) price, plus any fixed per-request fee, where N is 64,000 or the model's `top_provider.max_completion_tokens` if lower. The request then carries `max_tokens: N` and `provider.max_price` at the same prices (converted to OpenRouter's per-million units), so OpenRouter cannot route to a pricier upstream than the estimate assumed — which matters because the listed price can belong to an upstream that `data_collection: "deny"` excludes; when no upstream meets the price cap the call fails before anything is served (expected as "No endpoints found", Class D). A model missing from a well-formed list halts Class D with nothing spent; an unreachable list, a non-200 list, or a 200 that is not a JSON object with a `data` array is Class F (never D, which would walk the model chain). Reasoning tokens are not reliably bounded by any request field (`max_tokens` did not cap them on 2026-12-11: 26,373 reasoning tokens for a 12,000 cap), so the estimate is a guard, not a guarantee; the reported cost is in the status (`cost_usd`) and a call that went over the limit is noted in the stderr file. The answer of such a call is still used: the money is already spent.
- **Timeout**: `--timeout` (default **1800 s**; 600 s proved too short, above) is curl's `--max-time`; past it the call halts as **Class G** with `timed_out: true`. As with Grok, the host must give the helper call more time than that (run it in the background).
- **Cost of a call that reported none** (`cost_source`). The final stream chunk reports the cost (`cost_source: "reported"`). When it is missing but the call got an HTTP 200 and a generation id — a timeout, a cut-off stream, an error event mid-stream — the helper asks `GET /generation?id=<id>` (free) for `data.total_cost`, up to three times over about 17 s since the record can lag the end of the call (`cost_source: "generation-lookup"`). If there is still no record, `cost_usd` is null and `generation_id` is set; the host settles it later with `openrouter-call.sh --generation <id>` (prints `{exit_code, generation_id, cost_usd, note}`; exit 0 with the cost, 6 while there is no record yet). The lookup never changes the halt class.
- **A timed-out OpenRouter call stops and asks; it is not retried automatically.** It is Class G like any timeout (a hang does not show the cause), so the run halts with the standard artifacts — but, unlike other Class G halts, the host then offers the user three ways on, since a paid reviewer's timeout usually means the review needs more time and the user is the one who decides whether to spend more: **(a)** retry the same call once with a longer `--timeout` (the host proposes one, e.g. double), only if the budget left covers it — spend so far includes the stopped call's cost (looked up, or its `--max-cost` until settled); **(b)** continue without `openrouter` — the role is treated as if `openrouter` had declined (§ Approval and budget → *Budget used up*: § Cross-provider role fallback, or with the user's consent single-reviewer mode); **(c)** stop. Audit: the timed-out call keeps its Class G `halt-classification.md` entry and halt-variant per-call `.md`; the entry's `**User choice**` line records the choice and the stopped call's cost, and `## Final action` uses exactly one of: `retry with --timeout <s>` (Scope `call`); `provider fallback to <to>` (Scope `call`, only once the replacement call has been issued; logged as in § Cross-provider role fallback, with `openrouter: Class G — timeout, user chose to continue without it` as the reason); `single-reviewer mode` (Scope `call`; only with the user's consent per § Single-reviewer mode); `halt — Class G (timeout)` (Scope `run`, the user chose to stop); or, when the user chose to continue without `openrouter` but the switch could not be made, the § Cross-provider role fallback run-stopping strings with their run labels — `provider fallback pending to <to> — not issued (layer_aggregate_cap)` (Scope `run`, `aggregate-cap-exhausted`) or `halt — B-providers-exhausted` (Scope `run`, `B-providers-exhausted`; offered single-reviewer mode first, per § Single-reviewer mode, if the user wants to go on). A retry blocked by the cap before it is issued is `escalate — layer_aggregate_cap (retry not issued)` (Scope `run`, `aggregate-cap-exhausted`). Scope `call` is used only for a recovery that was actually issued. A recovered entry does not make the run's Outcome / Termination `halt`; if the retry or the replacement then ends in a run-stopping outcome, that is a further Scope `run` entry. A retry reuses the call's logical slot (`O`, `N`) and counts one more physical invocation against `layer_aggregate_cap` (checked before it is issued).
- **Halt classification** (HTTP status, or the numeric `code` of an error object, including an upstream error inside a 200 at `.choices[0].error`):
  1. 401, or 403 without moderation text → **Class A**; 403 whose message says the input was flagged by moderation → **Class G** (a content refusal).
  2. 402 (insufficient credits) → **Class B**.
  3. 404, or a 400 saying the model id is not valid, or "No endpoints found" (including none matching the data policy) → **Class D**.
  4. 429, 502, 503, 529 → **Class C** (rate limit or upstream capacity; modelcall's `rate_limited` / `overloaded`).
  5. 400 saying the prompt exceeds the context length → **Class G**; any other 400 → **Class A** (a host-side invalid request).
  6. 408 → **Class G**; other 5xx, a non-JSON body, a connection failure, or a 200 stream that ended without `data: [DONE]` (and without an error event) or held a chunk that does not parse → **Class F**. An error event inside the stream (a chunk with a top-level `error`, `finish_reason: "error"`) is classified by its `code`, like an error inside a 200.
  7. A 200 whose `finish_reason` is not `stop` (`length`, `content_filter`, `tool_calls`, `error`) → **Class G**; an empty answer → **Class G**.
- **Recommended models** (in `providers.openrouter.models`): pick a vendor different from the CLI reviewers when possible, e.g. `x-ai/grok-4.7` while the Grok CLI is at its limit. Confirm ids and prices at `https://openrouter.ai/api/v1/models`.

### Actual-model extraction

The response's `model` field is OpenRouter's report of the model that answered — a router request comes back naming the model it routed to, so it is not an echo of the request (modelcall treats it as proving evidence). It must equal `--model`, compared trimmed, lower-cased, with a `-` between two digits read as `.` (OpenRouter reports `anthropic/claude-haiku-5-5` as `anthropic/claude-haiku-5.5`; modelcall's `openRouterSpelling`). Any other name — including a variant such as `x-ai/grok-4.7-fast` — halts as **Class E**, also on a failed call, so an error that reveals a substitution never leads to fallback. A streamed response names the model in every chunk; **every distinct name** is checked, so a switch after the first chunk halts as Class E too (also on a failed or timed-out call), and `model_actual` then lists all the names. A missing `model` on an otherwise successful call is an extraction failure (Class E). `model_evidence` is `server-reported`; the status also records `provider` (the upstream that served the call) and `cost_usd`.

## Composite recipes

Composite recipes are documented patterns showing how to compose primitives into common review goals. They are **non-normative documentation** — projects don't opt into them by reference; each project still declares its own primitives in its project extension.

| Goal | Composes | Recommended thinking-level overrides |
|---|---|---|
| **Business alignment** | P1 (against charter / PRD as Layer-0 authority) | P1=`deep` (charter-adherence judgment is high-stakes) |
| **Authority consistency** | P1 across the layered DAG | P1=`standard` for routine layers; `deep` for governance-binding layers |
| **Coverage** | P3 (linkage discovery) + P2 (coverage interpretation) | P2=`standard`; P3 is mechanical (no thinking) |
| **Traceability** | P3 across declared ID schemas | P3 is mechanical |
| **Structural integrity** | P4 with declared dependency / naming / layering rules | P4=`standard`; deeper for novel architecture decisions |
| **Executability** | P5 with build / typecheck / lint / test hooks | P5 is mechanical |
| **Correctness** | P5 (validation hooks) + the iterating reviewer cycle | P5 mechanical; iterating thinking varies by primitive |
| **Change impact** | P3 (linkage discovery of impacted artifacts) + P2 (coverage of impacts) + P6 (waiver checklist for deferrals) | P2=`standard`; P6=`standard`; P3 mechanical |
| **Determinism** | P5 with `deterministic: true` hooks (build twice and diff) | P5 mechanical |
| **Delivery readiness** | P6 (rollback / observability / sign-off) + P5 (smoke tests) | P6=`standard`; P5 mechanical |
| **Documentation completeness** | P2 (every public API has docs) + P5 (docs build clean) | P2=`standard`; P5 mechanical |
| **Security** | P5 (run scanner: `npm audit`, etc.) + P6 (security checklist: STRIDE review, threat model, secret scan) | P5 mechanical; P6=`standard` |

Recipes are documentation. They show users how to compose primitives. They do NOT impose primitive declarations or thinking-level overrides — projects still declare per-primitive content explicitly in their project extension.

## Minimal profile

The methodology has a minimal profile for projects without a project extension or for the smallest review use cases. The default profile is:

- **P1 only**, against the artifact's own merits (no upstream authority comparison; treats the artifact as Layer 0 implicitly).
- No P2/P3/P4/P5/P6 unless explicitly declared in a project extension.

Per-primitive declarations in project extension activate primitives:

- **P5 declarations** (validation hooks) → P5 runs on the named hooks
- **ID schema declaration** → P3 runs on the declared IDs
- **Coverage mapping declaration** → P2 runs on the declared mappings
- **Checklist declaration** → P6 runs on the named checklist
- **Structural rule declaration** → P4 runs on the declared rules

Audit trail records configured primitives at run start:

```
[L=0 primitives] configured=[P1, P5]; not-configured=[P2, P3, P4, P6]
```

`not-configured` is distinct from `failed` — it means "the project didn't declare this primitive's content," not "the primitive ran and failed."

This is structurally the same as today's "project extension is optional" stance, just made explicit per-primitive. A single-artifact, no-IDs, no-commands review sees a lightweight cycle (only P1 runs); a fully-instrumented project sees the complete pipeline. Both are valid, with no methodology failures introduced by the lighter profile.

---

End of v1 methodology.
