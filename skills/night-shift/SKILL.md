---
name: night-shift
description: >
  Autonomous overnight agent that works through open tasks pulled from the
  Night Shift MCP queue (Linear "Ready for Night Shift" issues), implementing
  each task in an isolated git worktree, and reporting worktree locations for
  human review in the morning. Use this skill whenever the user wants to: run
  the night shift, process their todo list overnight, work through tasks
  autonomously, batch-implement open tasks for review, or says anything like
  "work through my todo", "handle these tasks overnight", "set up the night
  shift", or "work through my backlog". Also triggers for phrases like "while I
  sleep", "for morning review", "work through these issues", or "autonomous task
  agent".
---

# Night Shift Agent

An autonomous agent that fetches the task queue from the **Night Shift MCP
Server**, claims each task atomically, works through it in an isolated git
worktree, broadcasts real-time phase updates, and records the plan, review,
and critic findings into the execution so the morning dashboard review looks
the same as any other Night Shift MCP run (see `watched-run` / `work-shift`).
It pushes the finished branch (never opens a PR — the human does that after
review) so the morning reviewer and any feedback-shift session can reach the
work from a different machine.

---

## MCP Tools Reference

All Night Shift coordination goes through the MCP server. Never fall back to
reading a local todo.md for the queue — always use get_queue first.

| Tool | When to call |
|---|---|
| get_queue | Once at startup — fetches ready executions from Linear |
| claim_execution | Before touching any task — atomic lock |
| get_issue_spec | Immediately after claiming — loads full Linear issue + the FR/NFR requirements snapshot (`requirements_source`, `spec_drift`). Also reports `is_rework` + reviewer `feedback` + the previous branch/worktree when the item was re-queued — see "Feedback Iteration Mode" (3a-rework) |
| record_requirement_status | In 3e, once per FR/NFR id **as you verify it** — never batched at the end. Ids must come from the snapshot |
| spec_ticket | Under-specified ticket, interactive mode only — starts a Socratic spec session and returns the session link |
| get_spec_skill | To load the ticket-to-spec methodology before calling spec_ticket |
| update_progress | At every phase transition |
| add_note | To log observations, plan review results, test summaries |
| store_artifact | Plan, red-proof / G3 outputs, combined Clean Code + Sandi Metz review markdown, and validation evidence (3e) |
| store_review_report | Self-review: hunk-annotated hand-off for the dashboard |
| store_critic_report | Independent critic pass: risk-flagged annotations |
| block_execution | Task cannot proceed due to external dependency, or the push failed |
| skip_execution | Task is ambiguous or out of scope for tonight |
| complete_execution | Task fully implemented, tests green, committed, and pushed |
| get_execution | To inspect state of a specific execution if needed |
| get_instructions | To (re)load this manual |

agent_id convention: `night-shift-YYYYMMDD-NNN` (e.g. `night-shift-20250126-001`).
The critic pass uses a distinct id: `night-shift-critic-YYYYMMDD-NNN` — same
reason as `watched-run`/`work-shift`: same id makes it a self-review wearing a
costume, and the dashboard can no longer tell the two apart.

`create_execution`, `derive_requirements`, `submit_spec`, `add_review_comment`,
`mark_feedback_applied`, `get_review_skill`, and `get_feedback_skill` belong to
adjacent roles (watched-run/work-shift's ad-hoc recording, the spec-session
flow, morning review, and feedback-shift) — night-shift itself never calls them.

Field shapes for `store_review_report` / `store_critic_report` / `summary_html`
are in [`references/review-report.md`](references/review-report.md) — read it
before Step 3f. It is the same payload shape `watched-run` and `work-shift`
send, so a reviewer sees one consistent format regardless of which skill
produced the execution.

---

## High-Level Flow

```
1. INTAKE      - get_queue → display plan → confirm scope with user
2. FOR EACH TASK (in queue order):
   a. CLAIM    - claim_execution (atomic); get_issue_spec (incl. FR/NFR)
                 → resolve repo context for THIS task (queue may span repos)
                 → if is_rework, take the FEEDBACK ITERATION path (3a-rework)
                   instead of b–d: address feedback on the prior branch, do
                   NOT re-plan or reimplement
                 → if no spec / empty acceptance criteria: skip_execution
                   (autonomous mode never specs unattended)
   b. BRANCH   - Create git worktree on a fresh branch (rework: reuse prior
                 branch/worktree instead); BASELINE: just e2e / just boundary /
                 just verify all pass on the base, else block_execution
   b2. E2E RED - scenarios (ticket's, or agent-derived and flagged); fresh
                 test author (spec + base only, never the plan) commits one
                 E2E test per scenario; each fails on an assertion → RED_PROOF_SHA
   c. PLAN     - Scenario-organised plan (incl. requirements coverage),
                 store_artifact(plan), critical plan review against the repo
                 (references/plan-review.md) → update_progress(planning) +
                 add_note(plan review result)
   d. IMPLEMENT- TDD per plan step toward the red E2E scenarios; boundary test
                 per touched boundary; never edit E2E files (dispute → block)
                 → update_progress(tdd) then update_progress(implement)
   e. VERIFY   - G3: just e2e / just boundary / just verify on the final SHA,
                 reported separately + hand checks; walk every FR/NFR against
                 evidence levels; iterate if failing → update_progress(verify)
                 → validation evidence: API requests + responses, UI
                   screenshots/video → store_artifact(summary_notes)
                 → record_requirement_status per FR/NFR id as it is verified
                 → add_note(test summary + requirements tally)
   f. REVIEW   - Clean Code + Sandi Metz review; implement all findings;
                 store_artifact(review) + store_review_report (self);
                 Codex + Claude CLI reviews (skip Claude if producer)
                 → store_critic_report with attributed findings
                 → update_progress(review)
   g. COMMIT   - Commit, PUSH the branch (no PR), record the pushed ref
                 → update_progress(commit) → complete_execution(branch,
                   commit_sha, worktree_path, remote, pushed_ref, pushed_sha,
                   summary_html incl. validation evidence) → check the
                   returned requirement_gaps is empty
3. REPORT      - Print morning summary: branches pushed, validation evidence,
                 tasks skipped/blocked
```

Read [`references/worktree-ops.md`](references/worktree-ops.md) for git
worktree command patterns.

### Testing contract and unattended overrides

Testing follows [`references/e2e-contract.md`](references/e2e-contract.md) —
the same contract `watched-run` uses: E2E acceptance scenarios define the
work, organise the plan and verify the result; a separate test author writes
them as a red proof before implementation; implementation is TDD; boundary
tests validate every external boundary. The plan review follows
[`references/plan-review.md`](references/plan-review.md). Both references are
shared verbatim with `watched-run` and are written for a human-present run.
Nobody is here tonight, so wherever they say to ask, tell or show the user,
apply this table instead:

| Reference says | Night shift does |
|---|---|
| Ticket has no scenarios → write them, wait for the user's confirmation | Write them from the FR/NFR snapshot (or the acceptance criteria), `store_artifact(summary_notes)` them, `add_note("scenarios agent-derived, unconfirmed")`, and proceed. Say so in the review report's `outro`, `summary_html` and the morning report |
| An FR can't be expressed as a scenario → tell the user | `skip_execution(reason "needs spec: <FR id> not expressible as a scenario")` |
| Baseline command fails → stop and report | `block_execution(reason "base is red: <command> — <failure>")`. Reuse that result for other tasks on the same repo + base SHA |
| `e2e` / `boundary` recipe missing → ask before adding (tier 2) | Never add it. Run the repo's own test/lint commands (see "Detecting Project Conventions") as `verify`, skip the red-proof and boundary stages, and flag the task "E2E contract not applied: no `just e2e`/`boundary` recipe" in `add_note`, `outro`, `summary_html` and the morning report. Evidence levels still apply |
| A scenario test passes on the base → stop and tell the user | `skip_execution(reason "scenario <id> already passes on base — satisfied or weak test")` |
| `TEST_DISPUTE` → stop, user agrees, author revises once | Store the dispute (all fields from the contract) with `store_artifact(summary_notes)`, `block_execution(reason "TEST_DISPUTE: <scenario id>")`. No unattended revision |
| Fix loop stalls (two rounds without a drop) → show the user | Commit what works, `add_note` the failing tests, `block_execution` (see 3e) |
| Plan review NO-GO twice → show the user | `block_execution` with the unresolved blockers (see 3c) |
| Unsure whether a sandbox/test account exists (Known boundaries) → ask | Assume it doesn't: use the docs-based hand-written fake and list the gap |
| Reviewer model: "whichever model the user has asked for" | Opus unless the night-shift invocation named one |

---

## Step 1 — Intake

### Fetch the queue

Call the Night Shift MCP: get_queue (no parameters needed)

This syncs the "Ready for Night Shift" Linear issues, resolves repo labels to
local paths, and returns an ordered list of executions. Each execution has:
- execution_id (UUID) — used for all subsequent MCP calls
- linear_issue_id — e.g. TECH-123
- title — issue title
- local_path_hint, repo_label, default_branch, github_url — repo context,
  resolved per execution (Step 2) since the queue may span repos
- priority — processing order

### Display plan and confirm scope

```
Night Shift Plan
================
Agent:   night-shift-<timestamp>
Tasks:   <N> ready in queue

Queue:
  1. [TECH-123] Add user search endpoint  (repo: /path/to/repo)
  2. [TECH-124] Fix pagination off-by-one (repo: /path/to/repo)
  3. [TECH-127] Refactor auth middleware   (repo: /path/to/repo)

Proceed? (y / subset list / n)
```

If running non-interactively (night shift mode), proceed with the full queue
automatically. Note any skips/blocks in the final report.

---

## Step 2 — Per-task environment check

Run this at the **start of every task**, inside the Step 3 loop right after
claiming and loading the spec — **not once for the whole queue**. The queue
may span multiple repos, so repo context must be resolved per execution from
the `local_path_hint` / `repo_label` / `default_branch` / `github_url` that
`get_queue` / `get_issue_spec` return for that execution:

```bash
cd <local_path_hint from the execution>
git status --short
# Prefer the execution's default_branch; fall back to the checked-out HEAD:
BASE_BRANCH="${default_branch:-$(git symbolic-ref --short HEAD)}"   # usually main or master
```

---

## Step 3 — Per-Task Loop

For each execution returned by get_queue, follow this sequence:

### 3a. Claim + Load Spec

Claim the execution first — this is an atomic lock preventing concurrent agents
from picking up the same task:

```
Night Shift MCP → claim_execution
  agent_id:     "night-shift-<timestamp>"
  execution_id: <execution_id>
```

If claim returns an error (already claimed by another agent), move to next task.

Then load the full issue spec:

```
Night Shift MCP → get_issue_spec
  execution_id: <execution_id>
```

Returns the full Linear issue (title, description, parent issue, labels,
linked sub-issues) plus parsed `functional_requirements` /
`non_functional_requirements` (each `{id, text}`). **That FR/NFR list is the
authoritative contract for this task** — it drives the plan's requirements
coverage section (3c), the verify checklist (3e), and the `requirements` field
of the review report (3f). Only fall back to the description's acceptance
criteria when the spec has no FR/NFR sections.

The list is a **snapshot** the server took when you claimed, so it stays fixed
for the run — its ids are the only ones `record_requirement_status` (3e)
accepts. If the ticket was edited since, `spec_drift` lists the added /
removed / reworded ids: keep working against the snapshot and call the drift
out in the review report's `outro`. A bullet without an id gets a generated
one (`FR-U1`, `NFR-U1`); use it exactly as returned.

If `requirements_source` is `"none"`, the ticket has no FR/NFR sections and
the snapshot is empty — there is nothing to record per id. Do **not** call
`derive_requirements` (it is for attended, record-only runs). Verify against
the description's acceptance criteria and say in the 3e `add_note` that no
requirements snapshot existed.

Read [references/cli-reviews.md](references/cli-reviews.md) for the required
CLI reviews. Identify the producer and check required CLI availability/auth
inside this task's repository after resolving its environment.

Now run the **per-task environment check (Step 2)** — `cd` into this
execution's `local_path_hint` and resolve `BASE_BRANCH` before planning. Do
this for every task; the queue may span repos.

**Under-specified ticket (no spec / empty acceptance criteria):**
`skip_execution(reason "needs spec")`. Do NOT spec it unattended — a spec
written without the human is a guess. (An interactive session can instead call
`spec_ticket`, loading the methodology via `get_spec_skill`, and re-queue for
the next shift — but never spec-then-implement in the same unattended run.)

`get_issue_spec` also returns rework state:
- `is_rework` — `true` when a reviewer left feedback and the item was re-queued.
- `feedback` — the current round of feedback, newest first: `[{ content, author, at }]`.
- `previous_branch` / `previous_worktree_path` — where the prior run's work lives.

**If `is_rework` is true, STOP and switch to "3a-rework. Feedback Iteration
Mode" below instead of running 3b–3d.** The task was already implemented
once; the job now is to address the feedback on the existing work, not to
re-plan or reimplement it.

### 3a-rework. Feedback Iteration Mode

Enter this mode only when `get_issue_spec` returned `is_rework: true`.
Otherwise skip this section and continue with 3b.

1. **Do not re-plan or reimplement.** The prior implementation is the
   starting point. Change only what the feedback asks for; leave everything
   else intact.
2. **Read the feedback.** The `feedback` array (newest first) is the
   authoritative to-do list for this round. Restate each item as a concrete
   change before touching code.
3. **Reuse prior work, else recreate** — recover the previous branch so the
   edit lands on the existing implementation rather than a blank slate:

```bash
SLUG=$(echo "<issue title>" | tr '[:upper:]' '[:lower:]' \
       | sed 's/[^a-z0-9]/-/g' | sed 's/--*/-/g' | cut -c1-50)
WORKTREE_PATH="/tmp/worktrees/${SLUG}"

if [ -n "$previous_worktree_path" ] && [ -d "$previous_worktree_path" ]; then
  WORKTREE_PATH="$previous_worktree_path"       # still on disk — iterate in place
  cd "$WORKTREE_PATH"
elif [ -n "$previous_branch" ] && git rev-parse --verify "$previous_branch" >/dev/null 2>&1; then
  BRANCH="$previous_branch"                      # branch exists, no worktree —
  git worktree add "$WORKTREE_PATH" "$previous_branch"   # recreate FROM THE BRANCH, not base
  cd "$WORKTREE_PATH"
else
  BRANCH="night-shift/${SLUG}"                   # prior work is gone — recreate from base,
  git fetch origin                                # scoped to the feedback only
  git worktree add "$WORKTREE_PATH" -b "$BRANCH" "origin/$BASE_BRANCH"
  cd "$WORKTREE_PATH"
fi
```

Set `BRANCH` to `$previous_branch` when reused, so 3g completes against the
same branch.

4. **Lightweight plan (no Opus review).** Skip the full 8-part plan and the
   GO/NO-GO review — those are for greenfield work. Instead store a short
   feedback response mapping each item to the specific change:

```
Night Shift MCP → update_progress
  substatus: "planning"
  notes: "Feedback iteration: addressing <N> feedback item(s)"

Night Shift MCP → store_artifact
  artifact_type: "plan"
  content: "## Feedback response\n- Feedback: <quote> → Change: <what you'll do>\n..."
```

5. **Verify + review + complete** (3e, 3f, 3g as
   normal). In 3f: `planCheck` gets one entry per feedback item (`step` = a
   short quote of the feedback, `status` = `match` if addressed or
   `diverged` if not); note in `selfReview` that this round addressed
   feedback rather than the original plan; annotate `diff` lines that
   directly resolve a feedback item. In 3e, run G3 against the prior run's
   `RED_PROOF_SHA` (from its notes) — feedback never licenses silently
   editing an E2E test. If a feedback item explicitly asks to change an E2E
   test, the reviewer's request is the human agreement a `TEST_DISPUTE`
   needs: have a fresh test author make only that change in its own commit
   and record it as the new `RED_PROOF_SHA`. If the prior run has no
   `RED_PROOF_SHA` (it predates the contract, or its repo has no `e2e`
   recipe), don't invent one: skip the E2E-diff check, cover the feedback
   with tests written first, and flag "no red proof from the prior run" in
   `outro` and the morning report. In 3e, also record **every** snapshot id
   again with `record_requirement_status` — statuses are read per round,
   so ids left unrecorded in this round show up as `missing`. In 3g, push
   the same branch/worktree you worked in — **a rework that is never pushed cannot be reviewed or picked
   up for feedback from another machine.** Report the item under "REWORKED"
   in the morning report.

### 3b. Create worktree + baseline

Signal planning started (baseline and red proof run under the `planning`
substatus — no code is written until the plan is reviewed):

```
Night Shift MCP → update_progress
  substatus: "planning"
  notes: "Worktree, baseline and E2E red proof"
```

```bash
SLUG=$(echo "<issue title>" | tr '[:upper:]' '[:lower:]' \
       | sed 's/[^a-z0-9]/-/g' | sed 's/--*/-/g' | cut -c1-50)
BRANCH="night-shift/${SLUG}"
WORKTREE_PATH="/tmp/worktrees/${SLUG}"

git fetch origin
git worktree add "$WORKTREE_PATH" -b "$BRANCH" "origin/$BASE_BRANCH"
cd "$WORKTREE_PATH"
BASE_SHA=$(git rev-parse HEAD)
```

All work for this task happens inside WORKTREE_PATH. Never commit to main.
(Rework: skip this — 3a-rework already created or reused the worktree/branch.)

**Baseline.** On the base, run `just e2e`, `just boundary` and `just verify`
and record each result separately (`add_note`). All three must pass — otherwise
new failures can't be told from old ones: `block_execution` (see "Testing
contract and unattended overrides"). Missing `e2e`/`boundary` recipe: never add
one (tier 2); take the fallback in that table. See
[references/e2e-contract.md](references/e2e-contract.md#baseline-before-work-starts).

### 3b2. E2E red proof (separate test author)

Follow [references/e2e-contract.md](references/e2e-contract.md) with the
unattended overrides:

1. Take the acceptance scenarios (Given/When/Then, ids, FRs covered) from the
   ticket, or derive and flag them. Every FR needs at least one scenario.
2. Spawn a **fresh** test-author subagent (never a fork) that sees only the
   spec, the scenarios and the repo at `BASE_SHA` — never a plan (none exists
   yet, keep it that way) — plus the contract's test-writing rules and the
   repo's stack guide (e.g. [references/encore-e2e.md](references/encore-e2e.md)
   for an Encore repo). It writes one E2E test per scenario, named by scenario
   id, and commits them by themselves (stub fakes allowed as the contract
   describes).
3. Run `just e2e`. Every scenario test must fail on an assertion, not on
   setup (setup failures go back to the author). Record `RED_PROOF_SHA`, the
   E2E test file list, any stub fakes and each failure line (`add_note` +
   `store_artifact(summary_notes)`).

From here on the implementer never edits, skips or weakens an E2E test file.
If one looks wrong it is a `TEST_DISPUTE` → block (see the overrides table).

### 3c. Plan

```
Night Shift MCP → update_progress
  substatus: "planning"
  notes: "Red proof at <RED_PROOF_SHA>; writing plan"
```

Cross-reference the issue spec against the codebase:
- Relevant spec sections (search by keyword in the issue description)
- Existing code structure (find, grep, ls)
- Related files the task mentions
- Project docs: README.md, any files under docs/, openapi.yml

#### Write the plan

Organise the plan around the acceptance scenarios: each step names the
scenario(s) it moves toward green. Cover:
1. Goal — one-sentence restatement of what "done" looks like
2. Affected files — every file expected to change or be created
3. Data / type changes — schema, interface, or model changes required
4. Test strategy — which red-proof E2E scenario each step moves forward; the
   TDD unit/integration tests each step starts with; the boundaries the change
   touches and the boundary test, fake or tape for each
5. Implementation steps — numbered, fine-grained, in execution order
6. Edge cases & risks — anything that could go wrong; how to handle it
7. Out of scope — explicit list of what will NOT be touched
8. Requirements coverage — every FR → scenario id → E2E test; every NFR →
   implementation step and planned `tested` / `demonstrated` evidence. All
   functional and non-functional ticket requirements must be met before
   completion; do not mark any out of scope without an explicit scope change
   from the user. Record any requirement that cannot be met or verified as a
   blocker.

Keep the numbered step labels from item 5 stable — they become the
`planCheck` rows in 3f.

Store it on the execution — never write the plan into the target repo, it
would ride into whatever the human eventually pushes and pollute their diff:

```
Night Shift MCP → store_artifact
  execution_id:   <execution_id>
  agent_id:       "night-shift-<timestamp>"
  artifact_type:  "plan"
  content:        <full plan markdown>
```

#### Critical plan review (subagent)

Run the review in [references/plan-review.md](references/plan-review.md):
a **fresh** read-only reviewer (never a fork; Opus by default) gets the plan,
the FR/NFR snapshot, the scenarios, the red-proof E2E tests and the repo at
`RED_PROOF_SHA` — but not your own view of the plan — checks every claim
against the repo, and replies with blockers, warnings, unverified claims and
a coverage table.

- GO → fold accepted warnings into the plan (re-store if changed), go to 3d
- NO-GO → revise once, re-`store_artifact`, re-review with a **new** reviewer
  that checks the earlier blockers
- Still NO-GO → `block_execution` with the unresolved blockers; next task

Log each round (use the `add_note` format in plan-review.md with
`agent_id: "night-shift-<timestamp>"`):

```
Night Shift MCP → add_note
  note: "Plan review <round 1|2>: <GO|NO-GO>. Blockers: <ids or none>.
         Warnings accepted: <ids>. Unverified: <list>."
```

### 3d. Implement (TDD)

Signal TDD phase:

```
Night Shift MCP → update_progress
  substatus: "tdd"
  notes: "Writing failing tests for: <first requirement>"
```

Load the `tdd` skill before writing any code.
Follow Red → Green → Refactor with unit/integration tests for every plan step:
1. Red — Write a failing test for the next plan step
2. Green — Write the minimum code to pass
3. Refactor — Clean up without breaking the test
4. Run `just e2e` to see which scenarios now pass — they are the outer
   target, never a replacement for the inner tests
5. Repeat for each plan step

- Build each external boundary the diff touches (third-party API, DB, queue,
  storage) test-first too: its boundary test checks the exact request against
  a sandbox, fake or tape, and the E2E tests use those same fakes and tapes.
  A stub fake from the red proof grows into a real fake only through its
  boundary test.
- Sandbox or test-mode credentials only — never production keys.
- Never edit, skip or weaken an E2E test file (`TEST_DISPUTE` → block).
- **Fix loop:** after each round, `add_note` the failing-test count across
  `just e2e`, `just boundary` and the unit suite. Keep going while it drops;
  after two rounds in a row without a drop, stop and take the block path at
  the end of 3e.

Once tests are written and implementation begins:

```
Night Shift MCP → update_progress
  substatus: "implement"
  notes: "Tests written; implementing: <current step>"
```

For large tasks (L), commit at each Green milestone:
```bash
git add -p
git commit -m "feat: <what> — <why>"
```

### 3e. Verify

Signal verify phase:

```
Night Shift MCP → update_progress
  substatus: "verify"
  notes: "Running full test suite"
```

**G3.** On the final SHA, run each of these and record its result separately
(command, exit status, pass/fail counts): `just e2e` (acceptance),
`just boundary` (validation), `just verify` (lint, build, unit). All three must
pass. (No-recipe fallback: the repo's own test + lint commands from "Detecting
Project Conventions", flagged as such.) Then do the hand checks in
[references/e2e-contract.md](references/e2e-contract.md#verify-g3):
- `git diff "$RED_PROOF_SHA"..HEAD -- <E2E test files>` is empty (stub fakes
  excluded, but each must now be backed by a boundary test);
- each E2E test still exercises its full scenario;
- new behaviour has its TDD unit/integration tests;
- every boundary the diff touches has a boundary test;
- no production credentials in tests, tapes or config.

Store the three outputs and the hand-check results with `store_artifact`
(`artifact_type: "summary_notes"`).

Green tests are necessary, not sufficient: walk the FR/NFR list from 3a
explicitly against evidence levels. **Done means** every FR is covered by a
passing E2E test, and every NFR has `tested` or `demonstrated` evidence. An
NFR resting only on `asserted` evidence (code reading or a manual claim) is
recorded `partial` and is not done. (No-recipe fallback: an FR needs a passing
automated test that exercises it instead of an E2E test.)

**Validation evidence.** Follow
[`references/validation-evidence.md`](references/validation-evidence.md). If
the diff changes a backend API, run the service with every external service
replaced by a local mock that records what it receives (never the real service
or its test sandbox). Record the real requests you send, the responses you get
back, and the outbound requests the mocks recorded. If it changes frontend or
browser behaviour, take screenshots, and a video for interactive flows. Redact
secrets. A response or screen that does not match the ticket is a failed
check. Store the evidence:

```
Night Shift MCP → store_artifact
  execution_id:  <execution_id>
  agent_id:      "night-shift-<timestamp>"
  artifact_type: "summary_notes"
  content:       "<## Validation evidence markdown, ready to paste into a PR>"
```

No PR is opened tonight, so the evidence must reach the human who opens one:
it goes into `summary_html` (3g) and the morning report (Step 4) as a
ready-to-paste `## Validation evidence` section.

For every associated ticket, all functional and non-functional requirements
must be verified as met, including during feedback iterations.

**Record each requirement on the server as you verify it** — one call per
id, straight after checking it, never batched at the end. A run that dies
mid-verify then leaves a true partial record instead of nothing:

```
Night Shift MCP → record_requirement_status
  agent_id:       "night-shift-<timestamp>"
  execution_id:   <execution_id>
  requirement_id: "FR-001"          # an id from the get_issue_spec snapshot
  status:         met | partial | unmet | not_verifiable | descoped
  note:           "<why — required for anything but met>"
  commit_sha:     "$(git rev-parse HEAD)"
  anchors:        [ { file: "src/search.ts", newRange: [12, 30] } ]
  evidence:       [ { kind: test | command | code | manual,
                      ref: "tests/search.test.ts › paginates past 100 rows",
                      note?: "<optional>" } ]
```

- `anchors` point at where the code satisfies it (new-file line ranges);
  `evidence` is what proves it. For an FR, use the passing E2E test
  (`kind: test`, `ref: "<scenario id>: <test name>"`). For an NFR, put the
  evidence level in `note`: `tested` = `test`, `demonstrated` = `command`,
  `asserted` = `code` / `manual` (→ `partial`).
- `partial` / `unmet` / `not_verifiable` are honest records, not failures to
  hide — record them before acting on them (fix attempts or block below).
- `descoped` only when the ticket itself puts the requirement out of scope.
  It needs human approval and counts as a gap until then; never use it to
  get past a requirement you could not meet.
- Calls are appended; the latest call per id in the current round wins, so
  re-record an id after a fix changes its status or evidence. The server
  marks every snapshot id with no status as `missing`.

Only once every id is recorded `met`, explicitly add: "All functional and
non-functional requirements of <ticket ID> are met." Include the same
confirmation in `summary_html` and the morning report, and recheck it — and
re-record any id whose evidence moved — after review fixes.

Log the outcome:

```
Night Shift MCP → add_note
  note: "Tests: <PASS|FAIL>. <N> passed, <M> failed.
         Requirements: <X>/<Y> FR met, <A>/<B> NFR met. <unmet ids>"
```

If tests fail, or a requirement stays unmet or cannot be verified, once the fix
loop stalls (two rounds in a row without fewer failures): commit what works, add_note with the details and unmet/unverified
requirement IDs, call `block_execution`, flag in the morning report under
Issues Encountered, and continue to the next task. Do not call
`complete_execution` or claim all requirements are met.

### 3f. Review — self and independent CLI reviews, all hunk-anchored

Signal review phase:

```
Night Shift MCP → update_progress
  substatus: "review"
  notes: "Running clean-code and Sandi Metz reviews"
```

Get changed files:
```bash
git diff origin/$BASE_BRANCH --name-only
```

Review 1 — Clean Code (load the `clean-code` skill first):
Focus on naming, function length, single responsibility, comments, error handling.

Review 2 — Sandi Metz OO Design (load the `sandi-metz-reviewer` skill first):
Focus on class responsibilities, Law of Demeter, message passing, flocking rules.

Implement ALL review findings. Re-run test suite to confirm nothing broke.

Store the combined review markdown as an artifact — not as files in the
worktree, same reasoning as the plan:

```
Night Shift MCP → store_artifact
  execution_id:  <execution_id>
  agent_id:      "night-shift-<timestamp>"
  artifact_type: "review"
  content:       <combined Clean Code + Sandi Metz review markdown>
```

Then store the structured self-assessment that powers the Focus Review and
Walkthrough dashboard modes — field shapes are in
[`references/review-report.md`](references/review-report.md):

```
Night Shift MCP → store_review_report
  execution_id, agent_id, confidence, intro, outro,
  requirements, planCheck, diff, selfReview, tests
```

```bash
git add -A
git commit -m "refactor: apply clean-code + Sandi Metz review findings"
```

**Independent CLI reviews** — follow
[references/cli-reviews.md](references/cli-reviews.md) for a
fresh Codex CLI review and a fresh Claude CLI review (skip Claude only when
Claude produced the code). These are additional to the self-review checks
above. Review the full task diff on an unchanged committed candidate, resolve
findings, and re-review the final candidate after fixes. Store full outputs
and dispositions as review artifacts. Consolidate attributed findings under
the distinct critic ID, anchored to the final reviewed commit:

```
Night Shift MCP → store_critic_report
  execution_id:  <execution_id>
  agent_id:      "night-shift-critic-<timestamp>"
  commit_sha:    "$(git rev-parse HEAD)"
  verdict:       approve | approve_with_nits | request_changes
  confidence:    <0-100>
  summary:       "<overall takeaway>"
  files:         [ ... ]   # empty array is a valid, honest clean review
```

### 3g. Commit & Complete

Complete only after every ticket FR/NFR is verified as met, the confirmation
is recorded, the required CLI reviews finish, and actionable findings are
resolved. **G3 must pass on the final SHA:** if anything was committed after 3e
(self-review fixes, CLI review fixes, final cleanup), re-run `just e2e`,
`just boundary`, `just verify` and the E2E-diff check, re-record any requirement
whose status or evidence changed, and recapture validation evidence for any
behaviour that changed. If final cleanup changes the reviewed candidate, repeat
final CLI reviews before pushing and use that reviewed SHA for completion.

Signal commit phase:

```
Night Shift MCP → update_progress
  substatus: "commit"
  notes: "Final commit; recording worktree"
```

```bash
cd "$WORKTREE_PATH"
git add -A
git diff --cached --quiet || git commit -m "chore: final cleanup"

# Capture the immutable HEAD SHA — anchors the critic findings and the
# morning hunk review to a commit that never drifts.
COMMIT_SHA=$(git rev-parse HEAD)
```

#### Push the branch

Push before completing. The morning reviewer and any feedback-shift session
both clone this branch from the remote, and neither can reach this worktree —
a feedback dispatch runs in a fresh cloud container on a different machine
entirely.

```bash
git push -u origin "$BRANCH"
# Re-read the tip AFTER pushing: if another commit landed between the two,
# these will disagree and the server should reject the completion.
PUSHED_SHA=$(git rev-parse HEAD)
```

**Anything not committed is lost to everyone but this session.** Uncommitted
work, stashes, and untracked files in the worktree are invisible to the
reviewer and to a feedback-shift executor — commit everything worth keeping
before this step.

**Do NOT open a PR** — the human opens one after review.

If the push fails, do **not** complete: call `block_execution` with the push
error as the reason. Never invent a ref to satisfy the schema — an execution
that claims to be pushed but isn't is discovered later by a session that
finds nothing to check out.

Generate a self-contained HTML summary (no external deps, inline CSS,
`prefers-color-scheme`, no relative links — there's no PR yet to link to)
covering: header with task title/date/Linear link, plan review verdict,
per-file change table, test results (`RED_PROOF_SHA`, baseline and final
`just e2e` / `just boundary` / `just verify` separately, anything resting on
`asserted`, whether scenarios were agent-derived or the E2E contract was not
applied), requirements coverage, validation
evidence (the API exchanges and/or uploaded screenshots and video from 3e, as
a ready-to-paste PR section), CLI reviewer statuses (including any
Claude-producer exception), known issues.
Template and exact expectations are in
[`references/review-report.md`](references/review-report.md). Pass it
directly to `complete_execution` — do not commit it into the worktree; a
human reading the pushed branch should get their own diff back, not
agent-authored docs riding along in it.

Mark the execution complete:

```
Night Shift MCP → complete_execution
  agent_id:      "night-shift-<timestamp>"
  execution_id:  <execution_id>
  branch:        "$BRANCH"
  commit_sha:    "$PUSHED_SHA"
  worktree_path: "$WORKTREE_PATH"
  remote:        "origin"
  pushed_ref:    "$BRANCH"
  pushed_sha:    "$PUSHED_SHA"
  summary_html:  <self-contained HTML — see references/review-report.md>
```

The response includes `requirement_gaps` — snapshot ids that are `missing`,
`unmet`, or `descoped`. It does not block completion, but since this skill
only completes once every requirement is met, it must come back empty apart
from ids the ticket itself descoped (awaiting human approval). If it does
not, you skipped a `record_requirement_status` call or recorded the
wrong status: record the missing ids now, `add_note` what happened, and list
the task under ISSUES ENCOUNTERED in the morning report.

---

## Step 4 — Morning Report

```
Morning Report
==============
Night Shift Complete
Agent:    night-shift-<timestamp>
Started:  <timestamp>
Finished: <timestamp>

TASKS COMPLETE (N)
  [TECH-123] add-user-search-endpoint
    branch:  night-shift/add-user-search-endpoint  (pushed → origin)
    path:    /tmp/worktrees/add-user-search-endpoint
    Linear:  complete_execution called - issue updated
    tests:   red proof a1b2c3d (3 scenarios) · e2e ✓ · boundary ✓ · verify ✓
    evidence: 4 API exchanges (FR-001, FR-002, NFR-001), shown below
    flags:   scenarios agent-derived (unconfirmed) | none

REWORKED — from feedback (R)
  [TECH-121] fix-date-formatting
    branch:  night-shift/fix-date-formatting  (iterated on prior work, pushed)
    feedback addressed: "use UTC, not local time"
    Linear:  complete_execution called - issue updated

SKIPPED (M)
  [TECH-126] "Migrate DB schema"
    reason: blocked by unmerged #98
    Linear: skip_execution called

BLOCKED (K)
  [TECH-130] "Add caching layer"
    reason: Redis not configured in this environment
    Linear: block_execution called

ISSUES ENCOUNTERED
  [TECH-124]: tests failing (redis mock); committed as-is, see worktree
  [TECH-125]: TEST_DISPUTE on SC-02 (asserts behaviour the spec doesn't state)
  [TECH-128]: E2E contract not applied — repo has no `just e2e` recipe

CLI REVIEWS
  [TECH-123]: Codex + Claude completed on <SHA>; findings resolved
  [TECH-121]: Codex completed on <SHA>; Claude skipped (producer)

VALIDATION EVIDENCE
  [TECH-123]: <## Validation evidence section: API requests and responses>
  [TECH-121]: <screenshots/video links> | not applicable — <reason>

Next steps for reviewer:
  1. Open the execution in the Night Shift dashboard for the plan, self-review,
     and critic findings (same views as watched-run / work-shift executions)
  2. git fetch && git checkout <branch> to inspect the code (already pushed)
  3. Open a PR from the pushed branch when satisfied, and paste the task's
     Validation evidence section into its description
  4. Linear issues already updated via MCP (status, notes, skip/block reasons)
```

Print each completed task's validation evidence in full under VALIDATION
EVIDENCE, in the format from
[`references/validation-evidence.md`](references/validation-evidence.md).
It is how the reviewer sees that the change works before reading any code.

---

## Error Handling & Guardrails

| Situation | MCP Action | Local Action |
|-----------|-----------|--------------|
| claim returns "already claimed" | — | Move to next execution |
| No spec / empty acceptance criteria | skip_execution(reason "needs spec") | Log in report |
| Baseline (`just e2e`/`boundary`/`verify`) red on base | block_execution("base is red: …") | Log in report; reuse for same repo + base SHA |
| `just e2e`/`boundary` recipe missing | add_note(contract not applied) | Fallback verify; never edit the Justfile; flag in report |
| FR not expressible as a scenario | skip_execution("needs spec: …") | Log in report |
| Scenario test passes on base | skip_execution("already passes on base") | Log in report |
| E2E test looks wrong (TEST_DISPUTE) | store_artifact(dispute) + block_execution("TEST_DISPUTE: …") | Never edit the test; flag in report |
| Plan review NO-GO twice | block_execution(unresolved blockers) | Log in report |
| Tests still fail after fix loop stalls (2 rounds without a drop) | add_note(failure details) + block_execution(reason) | Flag in report; do NOT complete |
| Requirement unmet or unverified after the fix loop stalls | record_requirement_status(unmet / partial / not_verifiable + note) + add_note(requirement ids + evidence gaps) + block_execution(reason) | Flag in report; do NOT complete |
| record_requirement_status rejects an id | — | Re-read the snapshot from get_issue_spec; use its ids verbatim, never ids from the live ticket |
| complete_execution returns non-empty requirement_gaps | record the missing ids + add_note | Flag under ISSUES ENCOUNTERED |
| Required CLI review unavailable or incomplete | block_execution(review failure) | Record reviewer/error; do NOT complete |
| Push fails | block_execution(push error) | Do NOT complete; never invent a ref |
| Rate limits / timeouts | add_note("retrying") | Pause 30s, retry once |
| Worktree dir already exists | — | git worktree remove --force, recreate |

Never:
- Push directly to main/master
- Force-push a branch a reviewer may already be reading
- Open a PR — the human opens one after review
- Delete or modify unrelated files
- Expose secrets or credentials in commits
- Run destructive DB migrations
- Write plan/review/summary files into the target repo (use store_artifact /
  summary_html instead — they end up in whatever the human eventually reviews)
- Spec an under-specified ticket unattended and then implement it in the same run
- Edit, skip or weaken an E2E test file after the red proof (raise `TEST_DISPUTE` → block)
- Show the plan to the E2E test author, or let it touch non-test files
- Use production keys or credentials in tests, tapes or fakes
- Add or change a Justfile recipe (tier 2 — needs a human)

---

## Detecting Project Conventions

Prefer the repo's `just e2e` / `just boundary` / `just verify` recipes. Only
when they don't exist (the flagged fallback) use the stack's own commands:

```bash
[ -f package-lock.json ] && echo "npm"
[ -f yarn.lock ]         && echo "yarn"
[ -f pnpm-lock.yaml ]    && echo "pnpm"
[ -f pyproject.toml -o -f setup.py ] && echo "python"
[ -f go.mod ]    && echo "go"
[ -f Cargo.toml ] && echo "rust"
[ -f encore.app ] && echo "encore test ./..."
```

Fallback verify commands:

```bash
[ -f package.json ]   && npm test 2>&1 | tail -30
[ -f pyproject.toml ] && python -m pytest --tb=short 2>&1 | tail -30
[ -f encore.app ]     && encore test ./... 2>&1 | tail -30
[ -f .eslintrc* ]     && npx eslint . --max-warnings=0 2>&1 | tail -20
```

---
