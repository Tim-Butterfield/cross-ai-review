# Case study: making the Grok helper work under a cursor.com sign-in

One real `/cross-ai-review` run, from 2026-12-08, written up from its audit folder. It shows what the cycle looks like on a small code change: three iterating calls, a live cross-check by a second vendor, two verify calls, and what each one changed. Private details were removed (see "What was left out" at the end). The raw reviewer output files are not included.

## The problem

The pack's Grok helper (`helpers/grok-call.sh`) passed `--json-schema` to the Grok CLI so that Grok's reply would come back in the findings schema. The maintainer keeps Grok signed in with a cursor.com account, where Cursor runs the model ("Cursor-managed inference"). Under that sign-in, Grok Build 2.0.13 refused the flag:

```
outputSchema (--json-schema) does not apply to Cursor-managed inference
```

so every Grok review halted. The maintainer chose to keep the cursor.com sign-in, stop passing `--json-schema`, and validate the reply inside the helper, as the Gemini helper already does.

## The change under review

1. In schema mode, the helper appends the findings schema to the prompt as a `REQUIRED RESPONSE FORMAT` block. The schema file must be exactly one JSON object (otherwise exit 8).
2. The reply (`.text`, or `.result` when `.text` is absent) has a wrapping code fence stripped and must then be exactly one JSON object that is valid against the findings schema. Anything else is Class G (unclassified halt).
3. One tolerance beyond the Gemini helper: Grok had been seen narrating its tool use before answering, so plain-prose lines before the JSON may be dropped.
4. Cursor's "Cannot use this model" error maps to Class D (model not available).
5. A new status field, `model_evidence`, records how much the model check proves: `server-reported` (xAI sign-in) or `matches-request` (cursor.com sign-in).

Artifacts reviewed: `helpers/grok-call.sh`, plus the Grok text in the methodology (§ Grok CLI), `helpers/README.md` and `INSTALL.md`.

## The run

**Mode:** apply. **Iterating reviewer:** Codex (`gpt-6.1-sol`, deep). **Cross-check:** Grok (`grok-4.7`, deep) run through the very helper under review. **Verify:** Codex.

| # | Call | Verdict | Actionable findings | Outcome |
|---|------|---------|---------------------|---------|
| 1 | Codex, iterating 1 | request_changes | 2 (high, medium) | both applied |
| 2 | Codex, iterating 2 | request_changes | 1 (medium) | applied |
| 3 | Codex, iterating 3 | approve | 0 | inner cycle converged |
| 4 | Grok, cross-check (live) | approve_with_suggestions | 2 (low) | both applied |
| 5 | Codex, verify 1 | request_changes | 1 (medium) | applied |
| 6 | Codex, verify 2 | approve | 0 | closed |

No halts, no Class E (silent model fallback). Each call recorded `Model requested` = `Model actual`.

### Iterating 1: the narration tolerance could drop the real answer (high)

Codex showed that the first version of the narration tolerance could discard an earlier JSON answer and accept a later one. The fix: the dropped lead-in may contain no `{` and no ```` ``` ```` anywhere, indented or inline included, so anything that looks like JSON or a code block fails closed as Class G. New stub tests covered an indented earlier object, an inline earlier object and an indented fence (all G) and two prose lines before an object (accepted).

The second finding (medium) was documentation: INSTALL.md still said Grok reports the serving model. The text now says that depends on the sign-in.

### Iterating 2: a SIGPIPE could bypass the check (medium)

The lead-in scan read the reply through a pipeline. With `pipefail`, a reader that stopped early could make the scan's status unreliable, so a lead-in containing `{` could slip through. The fix: one `awk` pass over the whole reply, read from a here-string (no pipeline), and an `awk` failure counts as a bad lead-in. Regression test: an ~80 KB indented earlier review followed by a later "approve" object, run 10 times, always G.

### Iterating 3: converged

Codex confirmed the SIGPIPE fix and found no other early-reader pipeline in the extraction path. It noted, without raising a finding, that bash 3.2 here-strings need a writable temporary directory. The helper already relied on that elsewhere.

### Cross-check: Grok reviews the helper that is running it

The cross-check was the first live end-to-end schema-mode call under the cursor.com sign-in. Grok wrote two lines of narration before its JSON; the helper dropped them, noted `discarded 2 line(s) of narration before the JSON answer` in its stderr file, and the object validated against the schema. Grok raised two low findings that Codex had not:

1. Two lead sentences (methodology § Grok CLI → Actual-model extraction, and `helpers/README.md`) still said `.modelUsage` names the serving model, which is true only under an xAI sign-in. Both now say so.
2. A reply that opens a code fence on line 1 and puts a sentence inside the fence before the JSON was rejected, although the same sentence before the fence was accepted. The scan now runs on the reply as is and then on the reply with its fence removed.

### Verify: a function called from `if` hides failures (medium)

Codex checked only the cross-check's edits and found that the new function was called from an `if`/`elif`, where bash turns off `errexit`: a failed extraction or `mv` inside it could be read as success. Each step now checks its own status and returns 1 with cleanup. A fault-injection test forced an extraction failure and an `mv` failure: both returned 1 and left the reviewer output untouched. The second verify call approved.

## What the model check proves under a cursor.com sign-in

The run also settled a question of evidence. Requesting `grok-4.6`, a name absent from Cursor's catalog, returned a `.modelUsage` key of `grok-4.6`: the key is the requested name echoed back. So under a cursor.com sign-in the check shows that Grok accepted the name and recorded no other model, but not which model or effort variant Cursor served, and it cannot detect a substitution behind Cursor. The helper records this as `model_evidence: matches-request`, and the docs say what it does and does not prove.

## Tests at the end of the run

- Local stub suite for the Grok helper: 50 cases, all as expected.
- Fault-injection test of the new function: as expected.
- Cross-helper stub test: no mismatches.
- Live schema-mode calls under the cursor.com sign-in: a small typo review and the full cross-check (narration dropped, object validated).

These suites ran on the development machine and are not shipped in this repository (README → Limitations).

## What it shows

- **The second vendor found what the first missed.** Codex approved after three rounds; Grok then found a documentation overstatement and a valid reply shape that was wrongly rejected.
- **Verify exists for a reason.** The cross-check fix introduced a new bug (failures hidden inside a function called from `if`), which the verify pass caught.
- **Findings were concrete.** Each code finding named an input that would break the helper, and each code fix came with a regression or fault-injection test for that input. The two documentation findings named the sentences that overstated what the model check proves.
- **Evidence is recorded, not assumed.** The run downgraded its own claim about Grok's model check once a live call showed the name was only echoed.

## Later changes

The helper has changed since this run. The version shipped in v1.2.0 also runs Grok with an empty temporary `HOME` (so Claude Code plugins and hooks are not loaded), has a 600 s timeout, refuses effort-suffixed model names, and follows the shared Grok rules from modelcall. See `CHANGELOG.md` and methodology § Grok CLI for the current behaviour.

## What was left out

To keep this case study free of private details, the following were removed or not included:

- **Raw reviewer output and stderr captures** (six `.tmp-*-err` files, up to 370 KB each, and the `.tmp-*-out.json` files). They contain full CLI transcripts, which were not reviewed line by line for private content.
- **The prompts sent to each reviewer** (`.tmp-prompt-*.txt`). They are summarized above instead of quoted.
- **Local file names and paths** of the development machine's test scripts and audit folder.
- **The maintainer's local install state**: an "Open" note in the run summary about which copy of the helper was installed on the development machine at the time.
- **A pre-existing issue** noted in the run summary but not changed in this run (how a top-level `set -e` exit is reported). It was outside the change under review.
- **How the decision was recorded**: the summary quoted the maintainer's option letter from the chat; this write-up says only what was chosen.

Nothing was added that is not in the run's audit files. The raw captures left out above do contain private details (for example a home-directory path and session and request ids); this write-up quotes none of them, and it contains no paths, ids, account details or balances.
