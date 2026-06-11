# Autonomy — the Consigliere

Most "AI assistants" either wait to be asked or spam you. The Consigliere is an attempt at a third thing: an advisor that **uses your own past decisions** to reason at decision points, **measures whether its advice actually moves you**, and **learns to shut up** about the classes of advice you ignore.

It's built as cooperating *organs*, each a small script, glued by files and crons.

## The commitment graph

The foundation is a graph of your **ratified commitments** — assertions you chose to fix in the world. They're harvested, not asked for:

- `decision-harvest.sh` — mines decisions from your commits.
- `doc-harvest.sh` — mines ratified decisions from committed docs (architecture, ADRs, READMEs).

Each commitment carries text, a citation, a date, a strength, and a validity. *Ratified* (committed) weighs more than *exploratory* (thought out loud) or merely *declared*.

## Reasoning at a decision point

- `consigliere-check.sh` — given a decision, returns **your own thinking with the seams showing**: CONNECTIONS to your commitments, TENSIONS where it conflicts, and a STEELMAN of the option you seem to be discarding — grounded with citations, not flattery.
- `consigliere-brain.sh` — the batch organ: takes new decisions and emits *decision-deltas* against the graph.

## Cheap-first, frontier-last

Calling a frontier model on every decision×commitment pair is wasteful. So:

- `decision-prefilter.sh` + `semantic-recall.sh` — a **local embedding** model prunes the candidate pairs (same-domain matches) so the expensive model only judges a shortlist. The mapped limit is honest: embeddings catch same-domain links but not the analogical bridge (e.g. infra ↔ philosophy) — that's left to the frontier model.

## Attention-aware delivery

- `focus-guard-state.sh` — computes your **attention state** from real activity (which machines/sessions are hot, time of day).
- `focus-gate.sh` — given an incoming notification + that state, decides **PASS / DEFER / GROUP**. A FLOW session under N minutes is never interrupted; contact only within waking hours; no repeats.

## The learning loop

This is what keeps it from dying in two weeks:

- `consigliere-verdict.sh` / `consigliere-verdict-drain.sh` — you mark a delta `useful | noise | neutral`; that **calibrates** the future priority of that *class* of cross-reference. A class marked noise twice gets capped to GROUP — it stops interrupting you.
- `consigliere-impact.sh` — instead of relying on you pressing 👍/👎 forever, it **measures whether the advice moved you** (tracks actionable metrics like unpushed commits closing), so impact is observed, not begged for.

## The daily surface

- `consigliere-pulse.sh` — the recurring pass that runs the organs and routes the output through the focus-gate.
- A morning card summarizes infra + one doctrine insight, without spamming.
- `graduation-shot.sh` — composes the single highest-confidence, *gradable* intervention and sends it (via the bot API) so the feedback loop closes against real attention for the first time.
