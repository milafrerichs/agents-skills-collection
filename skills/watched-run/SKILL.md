---
name: watched-run
description: >
  Default workflow for real implementation work in a watched (human-present)
  local session: ticket, baseline, red-proof E2E tests from a separate test
  author, scenario-based plan and critical plan review, TDD implementation,
  a deterministic verification gate with E2E + boundary-test verification and
  an independent requirement audit, early CodeRabbit CLI review, independent
  Codex/Claude CLI reviews adjudicated by a review arbiter in bounded rounds,
  hunk-anchored Night Shift MCP records, PR, and CI/review iteration. Trigger on build, implement, fix,
  add, or change-functionality requests and explicit watched-run invocations.
  Exclude standalone scripts and throwaway utilities not meant to ship as
  product functionality; if that boundary is unclear, ask once and follow
  the answer. Do not use for unattended overnight queues (night-shift /
  feedback-shift). Uses create_execution in record-only mode, never queue,
  claim, block, or skip operations.
---

# Watched Run

A watched (human-present) single-ticket development session. Ticket content
comes from Linear directly. Testing follows
[references/e2e-contract.md](references/e2e-contract.md). E2E acceptance
scenarios define the work, organise the plan and verify the result. They are
written and committed by a separate test author before implementation, one
test per scenario. Implementation itself is TDD (red -> green -> refactor with
unit/integration tests). Boundary tests validate every external boundary. That contract wins over anything below or in AGENTS.md that
conflicts with it. Start CodeRabbit CLI review during implementation;
require independent Codex and Claude CLI reviews before shipping (skip Claude
when Claude is the producer), then follow CI + CodeRabbit on the PR.
The Night Shift MCP is used only in its **record-only** mode
(`create_execution`) to capture the plan and hunk-anchored explanations of
what the code does and why — it never enters the autonomous queue.

The producer never grades its own work. Whether the change is verified is
decided by the gate script, the test commands' exit codes, and the
`acceptance-verifier` subagent, not by the session that wrote the code. What
happens to each reviewer finding is decided by the `review-arbiter` subagent.
The producer builds, fixes, and records. Procedures, flag handling, and
budgets are in [references/verify-and-review.md](references/verify-and-review.md).

## Scope — when this runs

This is the **default** for implementation work in this repo, not an
opt-in. Concretely:

- "Implement X" / "build Y" / "fix Z" / "add this feature" / a Linear
  ticket handed over → run this cycle.
- "Write a script that does X" / a one-off export, migration runner, or
  throwaway utility not meant to ship as part of the product → skip this
  skill, just write the script directly. No ticket, no plan, no PR.
- Genuinely unclear which bucket it's in → ask once: "Want me to run this
  through the full cycle (ticket/plan/review/PR), or just write it
  directly?" — then do whichever the user picks. Don't silently default
  either way when it's ambiguous.
- If no ticket has been given yet and this is real implementation work,
  ask for one (a Linear ID like `TECH-123`, or a description) before doing
  anything else — don't start implementing untracked.

## Cycle

```
1. TICKET    - Linear:get_issue(id) -> title, description, acceptance criteria, labels
2. RECORD    - create_execution(linear_issue_id) -> execution_id (record-only, never queued)
               -> get_issue_spec -> FR/NFR snapshot (derive_requirements if the ticket has none)
               -> RUN_DIR outside the repo, spec.json
3. BASELINE  - branch at base; gate.sh baseline (just verify) + just e2e / just boundary
               all pass on the base
4. E2E RED   - scenarios confirmed; separate test author (spec + base only, never the plan)
               commits one E2E test per scenario; each fails on an assertion -> RED_PROOF_SHA
5. PLAN      - write implementation plan + plan-files.txt; store_artifact;
               critical subagent review (GO/NO-GO)
6. IMPLEMENT - TDD per plan step (red -> green -> refactor) toward the red E2E scenarios;
               boundary test per touched boundary; never edit E2E files; fix loop stops
               after 2 rounds without fewer failures; CodeRabbit on first diff
7. VERIFY G3 - commit; gate.sh check (just verify + diff checks), just e2e, just boundary,
               reported separately; E2E diff empty; gate.sh red-proof (TDD tests);
               acceptance-verifier does the hand checks and audits every FR/NFR
               -> acceptance.json -> record_requirement_status per id from it
8. REVIEW    - self-review; store_review_report with hunk-annotated explanations;
               CodeRabbit + Codex + Claude CLI reviews (Claude skipped if producer)
               -> review-arbiter verifies findings, stores the critic report;
               fix only must_fix; at most 3 rounds
9. SHIP      - push the SHA that G3, the audit and the arbiter all describe; open a PR;
               complete_execution (record only, not a queue exit) -> check requirement_gaps
10. CI/REVIEW - wait for CI + CodeRabbit; bot findings go to the arbiter, human comments
               are requests, E2E change requests are TEST_DISPUTEs; 2 CI fix attempts,
               then ask
11. REPORT   - summarize what changed, link the PR + execution record, note open items
```

### 1. Get the ticket

```
Linear:get_issue(id: "TECH-123", includeRelations: true)
```
Treat the description + acceptance criteria as authoritative; the FR/NFR
contract you verify against comes from `get_issue_spec` in step 2. If they're
too thin to plan from, ask rather than guess — this is a watched run, a quick
question is cheap.

### 2. Record (not queue)

```
Night Shift MCP -> create_execution
  agent_id:        "watched-run-YYYYMMDD-NNN"
  linear_issue_id:  "TECH-123"
```
Gives you an `execution_id` everything below attaches to. This is a
history/reasoning record, never claimed by the overnight agent, with no
queue effect until `complete_execution` at the end.

Then load the requirements snapshot for the record:

```
Night Shift MCP -> get_issue_spec
  execution_id: <execution_id>
```

`functional_requirements` / `non_functional_requirements` (each `{id, text}`)
are the requirements contract for the run and the only ids
`record_requirement_status` (step 7) accepts. They are a snapshot, not the
live ticket: if `spec_drift` lists added / removed / reworded ids, keep working
against the snapshot, tell the user, and mention the drift in the review
report's `outro`. Use ids exactly as returned (unnumbered bullets get `FR-U1`
style ids).

Create the run directory and save the snapshot there. Everything the gate,
the verifier, and the arbiter read or write lives here, never in the repo:

```bash
RUN_DIR="${FACTORY_HOME:-$HOME/.factory}/runs/<execution_id>"
mkdir -p "$RUN_DIR"
# write the get_issue_spec response to "$RUN_DIR/spec.json"
```

Shell variables do not carry between commands, so write the literal
`RUN_DIR` path into later commands. Re-save `spec.json` whenever you re-call
`get_issue_spec`.

**No requirements on the ticket.** When `requirements_source` is `"none"`,
write them yourself from the acceptance criteria and description, show the
list to the user, and once they confirm, store them:

```
Night Shift MCP -> derive_requirements
  execution_id:   <execution_id>
  agent_id:       "watched-run-YYYYMMDD-NNN"
  functional:     [ "<testable behaviour the change MUST have>", ... ]
  non_functional: [ "<performance / security / persistence constraint>", ... ]
```

They are stored as `agent_derived` with ids `FR-U1…` / `NFR-U1…`; re-call
`get_issue_spec` to pick them up. The server rejects this when the ticket has
its own requirements — never use it to replace or extend those.

### 3. Baseline

Create the branch at the PR target (base) before anything else. No worktree is
needed for a watched local run:
```bash
git checkout -b <type>/<slug>   # e.g. feat/user-search-endpoint
BASE_SHA=$(git rev-parse HEAD)
```
The gate script ships with this plugin. Use this copy, never one inside the
target repo:

```
${CLAUDE_PLUGIN_ROOT}/skills/verification-gate/scripts/gate.sh
```

If that line still reads `${CLAUDE_PLUGIN_ROOT}` literally, the skill was not
loaded as a plugin: use `skills/verification-gate/scripts/gate.sh` in a
checkout of this skills collection, or ask the user where it is. Write
`<RUN_DIR>/gate.env` as described in
[references/verify-and-review.md](references/verify-and-review.md#the-gate).

On the base, run `source <RUN_DIR>/gate.env && "$GATE" baseline` (it runs
`just verify` on the base in a throwaway worktree and writes
`baseline.json`), then `just e2e` and `just boundary`. Record each result
separately (`add_note`). All three must pass. If one fails, stop and report
it. If the `e2e` or `boundary` recipe is missing, ask the user before
adding it (Justfiles are tier 2). See
[references/e2e-contract.md](references/e2e-contract.md#baseline-before-work-starts).

### 4. E2E red proof (separate test author)

Follow [references/e2e-contract.md](references/e2e-contract.md) for the
details:

1. Confirm the acceptance scenarios (Given/When/Then, with ids, each mapped
   to the FRs it covers). If the ticket has none, derive them and get the
   user's confirmation.
2. Spawn a **fresh** test-author subagent (never a fork) that sees only the
   spec and the repo at `BASE_SHA`, never the plan. Also give it the
   contract's test-writing rules and the repo's stack guide, e.g.
   [references/encore-e2e.md](references/encore-e2e.md) for an Encore repo. It writes one E2E test per
   scenario, named by scenario id, and commits them by themselves. If a
   scenario uses an external service that has no fake on the base, the
   author may add a minimal **stub fake** in the same commit, so the test
   fails on its assertion instead of on setup.
3. Run `just e2e`. Every scenario test must fail on an assertion, not on a
   setup error. Record `RED_PROOF_SHA`, the E2E test file list and each
   failure line on the execution.

From here on, the implementer never edits the E2E test files. It takes
over stub fakes and turns each into a real fake test-first, through that
boundary's boundary test. If one looks wrong,
raise a `TEST_DISPUTE` with evidence and stop. The author may revise it once.

### 5. Plan + plan review

Organise the plan around the acceptance scenarios: each step names the
scenario(s) it moves toward green.

Cover: 1. Goal · 2. Affected files · 3. Data/type changes · 4. Test strategy
(which red-proof E2E scenario each step moves forward; the TDD unit/integration
tests each step starts with; the boundaries the change touches and the
boundary test, fake or tape for each) ·
5. Implementation steps · 6. Edge cases & risks · 7. Out of scope ·
8. Requirements coverage (every FR -> scenario id -> E2E test; every NFR ->
implementation step and `tested` / `demonstrated` evidence).
Do not mark a ticket requirement out of scope without an explicit scope change
from the user.

```
Night Shift MCP -> store_artifact
  execution_id:   <execution_id>
  agent_id:       "watched-run-YYYYMMDD-NNN"
  artifact_type:  "plan"
  content:        <full plan markdown>
```
Don't write the plan into the repo — it lives on the execution record.
Write the affected files (test files and new files included) to
`<RUN_DIR>/plan-files.txt`, one path or git glob per line; the gate flags any
changed file outside it. Include the E2E test files and stub fakes from the
red-proof commit: the gate diffs against the base, so it sees them too.

Before writing code, run the critical plan review in
[references/plan-review.md](references/plan-review.md). Spawn a fresh
read-only reviewer (never a fork; default model Opus, or whichever model the
user has asked for). Give it the plan, the FR/NFR snapshot, the scenarios,
the red-proof E2E tests and the repo at `RED_PROOF_SHA`, but not your own
view of the plan. It checks the plan against the repo and replies with
blockers, warnings and a coverage table.

GO -> proceed. NO-GO -> revise once, re-store, re-review with a new reviewer
that checks the earlier blockers. Still NO-GO -> stop and flag to the user.
Record each verdict with `add_note`.

### 6. Implement (TDD)

Read [references/cli-reviews.md](references/cli-reviews.md) and check the
required CLIs before implementing. Start CodeRabbit CLI as soon as the first
coherent implementation diff exists; collect findings while continuing work.
Do not defer it until verification, push, or PR creation.

Work through the plan step by step on the branch from step 3. Use TDD:
red -> green -> refactor with unit/integration tests for each step. The
red-proof E2E scenarios are the outer target. Run `just e2e` after each step
to see which scenarios now pass, but don't use them instead of the inner
tests.

- Build each external boundary the diff touches (third-party API, DB, queue,
  storage) test-first too. Its boundary test checks the exact request against
  a sandbox, fake or tape. The E2E tests use those same fakes and tapes.
- Use sandbox or test-mode credentials only.
- Never edit, skip or weaken an E2E test file. Raise `TEST_DISPUTE` instead.
- **Fix loop:** after each round, log the number of failing tests. Keep going
  while it drops. After two rounds in a row without a drop, or when the
  wall-clock budget runs out, stop and show the user the failures.

### 7. Verify (G3)

"Tests pass and I walked the requirements" is the producer's opinion of its
own work. G3 is made of things the producer cannot influence: exit codes,
diff facts, and an independent audit. Full procedure:
[references/verify-and-review.md](references/verify-and-review.md).

1. **Commit the candidate.** The gate refuses a dirty tree; every result below
   describes one SHA.
2. **Run the checks and report each result separately** (command, exit
   status, pass/fail counts):
   - `source <RUN_DIR>/gate.env && "$GATE" check`: runs `just verify` (lint,
     build, unit) and the diff checks, and writes `gate.json`;
   - `just e2e` (acceptance) and `just boundary` (validation);
   - `git diff "$RED_PROOF_SHA"..HEAD -- <E2E test files>` must be empty
     (stub fakes are excluded);
   - `"$GATE" red-proof`: the TDD tests fail on the base source.

   All of `just verify`, `just e2e` and `just boundary` must pass. A gate
   hard failure (`verify_failed`, `dirty_tree`, `no_changes`,
   `focused_tests`, `secret_suspected`) or a non-empty E2E diff means fix and
   re-run; there is nothing to weigh. Gate flags need a decision: take each
   to the user as the reference describes. Read `gate.json`, not the logs,
   unless something failed.
3. **Run the audit.** Spawn `acceptance-verifier` with the spec, the
   scenarios, the E2E test files, stub fakes and `RED_PROOF_SHA`, the repo at
   the checked SHA, `gate.json`, `red-proof.json`, the `just e2e` / `just
   boundary` output, and `plan-files.txt`. Do not give it your plan
   narrative or your own view of which requirements are met. It does the
   hand checks in
   [references/e2e-contract.md](references/e2e-contract.md#verify-g3) (each
   E2E test still exercises its full scenario, stub fakes became real fakes
   backed by boundary tests, new behaviour has TDD tests, every touched
   boundary has a boundary test, no production credentials). It also finds
   its own evidence for every FR/NFR and writes `<RUN_DIR>/acceptance.json`
   with a verdict: `PASS`, `FAIL` (a fix list), or `INCONCLUSIVE` (something
   cannot be checked here: ask the user how to verify it, and never count it
   as passed). Two fix attempts per failure, then stop and ask the user.

Store the command outputs, the gate result, and the verifier's hand-check
results and acceptance table with `store_artifact`
(`artifact_type: "summary_notes"`).

**Done means** every FR is covered by a passing E2E test, and every NFR has
`tested` or `demonstrated` evidence. An NFR that rests only on `asserted`
evidence (code reading or a manual claim) is recorded as `partial` and listed
for the user. Fix anything unmet; if a requirement cannot be met or verified,
report the blocker and do not ship or mark the work complete.

Record each requirement from `acceptance.json` as soon as the verifier
returns: one call per id, using the strength-to-status mapping in the
reference. The verifier's file is the evidence; never record from memory or
from your own reading of the code:

```
Night Shift MCP -> record_requirement_status
  execution_id:   <execution_id>
  agent_id:       "watched-run-YYYYMMDD-NNN"
  requirement_id: "FR-001"          # an id from the get_issue_spec snapshot
  status:         met | partial | unmet | not_verifiable | descoped
  note:           "acceptance-verifier: <strength> — <why; required for anything but met>"
  commit_sha:     "<the SHA the verifier checked>"
  anchors:        [ { file: "<repo-relative path>", newRange: [start, end] } ]
  evidence:       [ { kind: test | command | code | manual,
                      ref: "<test name / command / code ref / manual check>",
                      note?: "<optional>" } ]
```

- `anchors` point at where the code satisfies it (new-file line ranges);
  `evidence` is the verifier's evidence for that row. For an FR, that is the
  passing E2E test (`kind: test`, `ref: "<scenario id>: <test name>"`). For
  an NFR, put the evidence level in `note`: `tested` = `test`,
  `demonstrated` = `command`, `asserted` = `code` / `manual`.
- Record `partial` / `unmet` / `not_verifiable` honestly before fixing or
  reporting the blocker — not instead of it.
- `descoped` needs human approval and counts as a gap until given; use it only
  when the ticket or the user explicitly puts the requirement out of scope,
  and say which in `note`.
- Calls are appended; the latest per id in the current round wins. Re-record
  every id after each re-audit. Every snapshot id left unrecorded is marked
  `missing`.

Also list the FR/NFR strings in the review report's `requirements` field
(step 8).

"All functional and non-functional requirements of <ticket ID> are met." is
written only when `acceptance.json` says `PASS` and every id is recorded
`met`, copied from the verifier's `statement`; the producer never writes it
on its own. Include it in the PR description and the final report. After
any later change to the branch, re-run G3 and the audit; the sentence
describes one SHA.

### 8. Review — self and independent CLI reviews, all hunk-anchored

This is where "what does this code do, what are the risk factors, explain
the critical pieces" gets captured — in the execution's review record,
anchored to actual lines, not in a scratch file.

**Self-review**: fix findings from your own read, re-run tests, then:
```
Night Shift MCP -> store_review_report
  execution_id: <execution_id>
  agent_id:     "watched-run-YYYYMMDD-NNN"
  confidence:   <0-100>   # >=85 safe, 70-84 skim, <70 scrutinize
  intro:        "<2-3 sentence first-person summary>"
  outro:        "<first-person closing recommendation / open judgement calls>"
  requirements: [ "<FR/NFR>", ... ]
  planCheck:    [ { step, status: match|partial|diverged, note, narration }, ... ]
  selfReview:   [ { rule, verdict: pass|warn|fail, note }, ... ]
  tests:        { passed, failed, added }
  diff:         [ { name, add, del, lines: [ { k: ctx|add|del, text,
                    annotation?: { summary, rationale?, confidence, tags? } }, ... ] }, ... ]
```
`diff.lines[].annotation` explains what a piece of code does and why —
attach it to 1-3 non-obvious lines per file, not every line.

**Independent CLI reviews:** follow
[references/cli-reviews.md](references/cli-reviews.md): CodeRabbit plus a fresh
Codex CLI review and a fresh Claude CLI review, unless Claude produced the
code. Commit the candidate, capture `REVIEW_SHA`, and save each reviewer's full
output and exit status under `<RUN_DIR>/reviews/<REVIEW_SHA>/`.

**Adjudication is not yours.** Spawn `review-arbiter` with the execution id,
the critic agent id `watched-run-critic-YYYYMMDD-NNN`, the repo at
`REVIEW_SHA`, the base ref, `<RUN_DIR>/spec.json`, the reviews directory, and
the round number. It checks every reviewer finished, verifies each finding
against the code, sets severity from consequence, and decides `must_fix` /
`deferred` / `rejected` / `noted`. It stores each raw output
(`store_artifact`, `artifact_type: "review"`) and the attributed critic report
anchored to `REVIEW_SHA`:
```
Night Shift MCP -> store_critic_report
  execution_id: <execution_id>
  agent_id:     "watched-run-critic-YYYYMMDD-NNN"
  commit_sha:   "<REVIEW_SHA>"
  verdict:      approve | approve_with_nits | request_changes
  confidence:   <0-100>
  summary:      "<overall takeaway>"
  files: [ { path, summary?, annotations: [
    { newRange: [start, end], summary, rationale?, severity: blocker|warn|nit, tags? }
  ] } ]
```
It also writes `dispositions.json` and `fix-list.md` beside the raw outputs.
Empty `files: []` is valid only when every required review completed and
nothing survived verification.

**Rounds end.** Fix only what `fix-list.md` says. Do not apply `noted` or
`deferred` items in this run: list them for the user, who can ask for them.
A finding that asks to change an E2E test is a `TEST_DISPUTE` for the user,
never a fix. If you disagree with a `must_fix`, write `rebuttal.md` in the
next round's reviews directory instead of ignoring it. After the fixes:
commit, re-run G3 and the audit (step 7), and run the full required reviews
and the arbiter on the new SHA. From round 2, only blockers can be
`must_fix`. At most three rounds; if round 3 still leaves a `must_fix`, stop
and ask the user. Never ship a SHA that the required reviewers and the
arbiter did not see.

### 9. Ship

Ship only when all of these describe the same SHA: G3 passed (`gate.json`
verdict `pass` with every flag resolved, `just e2e` and `just boundary`
green, empty E2E diff), `acceptance.json` verdict `PASS`, and
`dispositions.json` with no open `must_fix`. If the commit below changes that
SHA, go back to step 7 before pushing. After the push, check the remote branch
tip equals that SHA.

```bash
git add -A
git diff --cached --quiet || git commit -m "feat: <what> — <why>"
git push -u origin <branch>
gh pr create --title "<TECH-123> <title>" --body "$(cat <<'EOF'
## Summary
<1-3 sentences>

## Linear
TECH-123

## Test plan
- Red proof: <RED_PROOF_SHA> (E2E tests, one per scenario, failing on base)
- just e2e: <result> · just boundary: <result> · just verify: <result>
- Boundaries touched -> boundary tests: <list>
- Resting on `asserted`: <list or "none">
EOF
)"
```
Never force-push once the PR is open and someone (or CodeRabbit) may be reading it.

```
Night Shift MCP -> complete_execution
  execution_id:  <execution_id>
  agent_id:      "watched-run-YYYYMMDD-NNN"
  branch:        "<branch>"
  commit_sha:    "$(git rev-parse HEAD)"
  pushed_ref:    "<branch>"
  pushed_sha:    "$(git rev-parse HEAD)"   # re-read AFTER push
  worktree_path: "$(pwd)"
  summary_html:  <short self-contained HTML: what changed, link to PR>
```

The response includes `requirement_gaps` — snapshot ids that are `missing`,
`unmet`, or `descoped`. It does not block completion, but since this run only
ships once every requirement is met, it should be empty. A `missing` id means
a `record_requirement_status` call was skipped: record it now. Report any
remaining gap to the user rather than leaving it for the dashboard to surface.

### 10. Wait for CI + CodeRabbit, then address comments

```bash
gh pr checks <PR-number> --watch
gh api repos/:owner/:repo/pulls/<PR-number>/comments
gh api repos/:owner/:repo/pulls/<PR-number>/reviews
```
**CI.** For a failing check: read the log, make the smallest fix, repeat.
Two fix attempts per failing check, then stop and show the user the failure
and what you tried.

**Comments.** Sort them by author:

- **Review bots** (CodeRabbit on the PR): their findings are claims to check,
  not orders. Save them under `<RUN_DIR>/reviews/<pr-head-sha>/` and hand
  them to `review-arbiter` as a round; fix only its `must_fix`. These rounds
  count toward the three-round limit of step 8.
- **People** (the user or another collaborator): a request from the human
  side. Restate it as a concrete scoped edit and make the smallest fix.
- A comment from anyone asking to change an E2E test is a `TEST_DISPUTE`:
  take it to the user, don't edit the test.

When a fix touches something non-obvious, leave an inline explain note on the
execution record:
```
Night Shift MCP -> add_review_comment
  execution_id: <execution_id>
  author:       "watched-run-YYYYMMDD-NNN"
  type:         "explain"
  file:         "<repo-relative path>"
  newRange:     [start, end]
  body:         "<why this change / what it protects against>"
```
Commit naming the comment it resolves, then go back through step 7 (G3, the
audit, `record_requirement_status`) and step 8 (required reviews and the
arbiter on the new SHA) before pushing. Push (no force-push), re-run
`gh pr checks --watch`; loop until green, a budget runs out, or nothing is
addressable without a human decision. Stale/ambiguous comments: say so, don't
guess.

### 11. Report

What was built, PR link, CI status, `RED_PROOF_SHA`, the separate
`just e2e` / `just boundary` / `just verify` results (baseline and final),
anything resting on `asserted`, any `TEST_DISPUTE`, comments addressed, requirements tally
(`<X>/<Y> FR, <A>/<B> NFR met`, source ticket or agent_derived, any
`requirement_gaps`), gate result (flags and how each was resolved, observed
tier, TDD red proof), the verifier's verdict and hand-check results, CLI
reviewer statuses (and any Claude-producer exception), review rounds used and
the arbiter's counts per disposition, `deferred` and `noted` findings for the
user to decide on, pointer to the
execution record (plan + review + critic findings), anything left open.

## Guardrails (always)

| Never |
|---|
| Push directly to main/master |
| Force-push a branch someone (or CodeRabbit) may be reading |
| Delete or modify unrelated files |
| Expose secrets/credentials in commits |
| Run destructive DB migrations |
| Expand a review comment into unrequested scope |
| Call `claim_execution` / `get_queue` for this record (it must stay unqueued) |
| Edit, skip or weaken an E2E test file after the red proof (raise `TEST_DISPUTE`) |
| Show the plan to the E2E test author, or let it touch non-test files |
| Use production keys or credentials in tests, tapes or fakes |
| Add or change a Justfile recipe without asking (tier 2) |
| Grade your own work: write the "requirements met" sentence yourself, or decide which reviewer findings to reject |
| Weaken, skip, delete, or focus tests, or edit the verify command, to get the gate green |
| Run the gate from a copy inside the target repo |
| Start another fix or review round after the budget — ask the user |
