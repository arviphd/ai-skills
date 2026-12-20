<!--
Per-phase executor prompt template (for Claude Code or similar).
Fill the {braces}. Paste after /clear (or into a fresh executor session).
The prompt must be self-sufficient: it plus the on-disk files are all the executor has.
Keep it scoped to ONE phase and end with a hard stop so the review loop stays intact.
-->

{FEATURE} Phase {N} = {one-line goal — what this phase adds}. {One line on what it does NOT touch.}

Re-prime by reading: {SPEC}.md (sections: {the relevant ones}), INVARIANTS_{feature}.md (esp. #{live invariants this phase}), PROGRESS_{feature}.md ({any carry-forward note from the last phase}).

Do:
1. {Scoped step, phrased in terms of the spec — point to spec sections, don't restate them.}
2. {…}
3. {…}

Do NOT: {what is explicitly out of scope this phase — the next phase's work, anything that would tempt scope creep}.

Honor INVARIANTS {#…} {and any wiring landmines W# that apply}. Keep {#… — the correctness invariants that must stay intact} intact.

Code style: write for a researcher who will maintain this, not a professional developer. Plain full-word names or an exact mirror of the spec's notation; simple, explicit control flow (no clever one-liners or needless abstraction); small single-purpose functions; comments that explain why and map code to spec sections and constraint numbers; no new libraries without asking; match the existing codebase. Simplicity never overrides correctness or numerical determinism: flag any conflict instead of resolving it silently.

Self-review before running: before any run, solve or measurement, review your own diff for bugs and report what you found and fixed. The run may not start before this review.

Sign-off gate ({instance / config to run}):
- {Concrete, checkable pass criterion 1 — ideally something you can independently re-derive.}
- {Criterion 2 …}
- {A crux check: force the case the normal path would dodge, or match a zero-confound reference exactly.}
- {Prior-phase regression still holds — name the specific number/behavior.}

Finish: update PROGRESS_{feature}.md (Phase {N} status, files touched, gate result, the key numbers). If you found a new cross-phase hazard, append it to INVARIANTS_{feature}.md (numbered, with symptom + resolution).

COMMIT POLICY: {Build phase: do not commit until the reviewer signs off; then commit code and the PROGRESS/INVARIANTS updates together. | Experiment or probe: stop uncommitted and give a diff summary (files touched, line counts).}

Then STOP — do not start Phase {N+1}. End your final message with this block, filled in, so it can be passed back for review verbatim:

```text
PHASE REPORT — {FEATURE} Phase {N}
Built: {what this phase added, in a few lines}
Files touched: {paths}
Self-review: {bugs found and fixed before running, or "none found"}
Gate: {each criterion — PASS/FAIL with the actual numbers}
Regression: {prior-phase check and its numbers}
New invariants / landmines: {numbered, or "none"}
Open questions: {or "none"}
Commit state: {committed <sha> | uncommitted, diff summary}
Outputs for review: {the specific outputs you want reviewed}
```
