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

Testing follows the same contract as `watched-run`:
[references/e2e-contract.md](references/e2e-contract.md) (kept identical to
`watched-run/references/e2e-contract.md`). E2E acceptance scenarios define the
work, organise the plan and verify the result; a separate test author commits
one red E2E test per scenario before implementation; implementation is TDD;
every touched external boundary gets a boundary test. Because nobody is
watching, every point where that contract says "ask / tell / stop and report
to the user" is replaced by the MCP action in
[Unattended overrides](#unattended-overrides-for-the-testing-contract).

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
| store_artifact | Plan and combined Clean Code + Sandi Metz review markdown |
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
                 → fix the acceptance scenarios (ticket's own, else derived
                   from the FRs and stored as agent-derived for the morning)
   b. PLAN     - Read docs + spec, write a scenario-organised plan (incl.
                 requirements coverage), store_artifact(plan), Opus review
                 → update_progress(planning) + add_note(plan review result)
   c. BRANCH   - Create git worktree on a fresh branch (rework: reuse prior
                 branch/worktree instead); BASELINE just e2e / just boundary /
                 just verify all pass on the base
      c-red.   - Separate test author (spec + base only, never the plan)
                 commits one E2E test per scenario; each fails on an
                 assertion → RED_PROOF_SHA
   d. IMPLEMENT- TDD per plan step (red → green → refactor) toward the red E2E
                 scenarios; boundary test per touched boundary; never edit E2E
                 files; fix loop stops after 2 rounds without fewer failures;
                 start CodeRabbit CLI at the first coherent implementation diff
                 → update_progress(tdd) then update_progress(implement)
   e. VERIFY   - G3: just e2e / just boundary / just verify on the final SHA,
                 reported separately + hand checks; walk every FR/NFR against
                 evidence → update_progress(verify)
                 → record_requirement_status per FR/NFR id as it is verified
                 → add_note(test summary + requirements tally)
   f. REVIEW   - Clean Code + Sandi Metz review; implement all findings;
                 store_artifact(review) + store_review_report (self);
                 CodeRabbit + Codex + Claude CLI reviews (skip Claude if producer)
                 → store_critic_report with attributed findings
                 → update_progress(review)
   g. COMMIT   - Commit, PUSH the branch (no PR), record the pushed ref
                 → update_progress(commit) → complete_execution(branch,
                   commit_sha, worktree_path, remote, pushed_ref, pushed_sha,
                   summary_html) → check the returned requirement_gaps is empty
3. REPORT      - Print morning summary: branches pushed, tasks skipped/blocked
```

Read [`references/worktree-ops.md`](references/worktree-ops.md) for git
worktree command patterns.

---

## Unattended overrides for the testing contract

[references/e2e-contract.md](references/e2e-contract.md) is written for a
watched run and wins over anything below that conflicts with it — **except**
these points, where a human would have been asked. Night shift never waits
for an answer and never guesses one:

| Contract says (watched-run) | Night shift does instead |
|---|---|
| Scenarios missing → derive them, show the user, wait for confirmation | Derive them from the FR snapshot / acceptance criteria, store them (`store_artifact`, `artifact_type: "summary_notes"`, headed `Agent-derived scenarios — unconfirmed`), and list them under AGENT-DERIVED SCENARIOS in the morning report. If an FR can't be expressed as a scenario: `skip_execution` ("needs scenarios") |
| Baseline (`just e2e` / `just boundary` / `just verify`) fails on the base → stop and report | `block_execution` ("baseline red: <command>"), no implementation |
| `e2e` or `boundary` recipe missing → ask before adding it (Justfile is tier 2) | Never add or change a Justfile recipe. `block_execution` ("missing just <recipe> — needs human, Justfile tier 2") |
| A scenario test **passes** on the base → stop and tell the user | `block_execution` ("scenario <id> already green on base — weak test or already satisfied") |
| A test fails on setup → back to the author | Same: send it back to the author (`SendMessage`) up to 2 times, then `block_execution` |
| `TEST_DISPUTE` → stop, user agrees, author may revise once | Record the full `TEST_DISPUTE` (fields per the contract) with `add_note`, then `block_execution` ("TEST_DISPUTE: <test>"). Never revise or work around the test unattended |
| Fix loop: 2 rounds without fewer failures / budget out → show the user | `add_note` the failing tests + output, commit what works, `block_execution`, continue to the next task |
| Lemlist (or any boundary) test account status unknown → ask the user | Assume it doesn't exist: docs-based hand-written fake, never record against production |
| `asserted`-only NFR → `partial`, list for the user | Same, and it blocks completion (see 3e) |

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
coverage section (3b), the verify checklist (3e), and the `requirements` field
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

**Acceptance scenarios.** Fix the Given/When/Then scenarios (stable ids like
`SC-01`, each naming the FR ids it covers) per
[references/e2e-contract.md](references/e2e-contract.md#scenarios). Use the
ticket's own if it has them. Otherwise derive them and store them as
agent-derived (see [Unattended overrides](#unattended-overrides-for-the-testing-contract)).
Every FR must be covered by at least one scenario.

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

   Recover the prior run's `RED_PROOF_SHA` and E2E test file list from its
   notes (`get_execution`). The E2E tests stay frozen across rework rounds;
   the 3e diff check still runs against that SHA. If the prior run predates
   the red-proof contract (no `RED_PROOF_SHA` recorded), say so in `add_note`
   and the morning report rather than inventing one. A feedback item that
   asks to change an E2E test came from the human reviewer, so it counts as
   the agreed `TEST_DISPUTE`: give it to a fresh test author (spec + feedback
   item only), commit the revision on its own, record the new
   `RED_PROOF_SHA`, and re-run the red proof for that test.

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

5. **Start CodeRabbit CLI on the first coherent feedback diff** per
   [references/cli-reviews.md](references/cli-reviews.md), then collect findings
   while continuing the changes. Changes are TDD as in 3d. **Verify + review
   + complete** (3e incl. the full G3 run and E2E-diff check, 3f, 3g as
   normal). In 3f: `planCheck` gets one entry per feedback item (`step` = a
   short quote of the feedback, `status` = `match` if addressed or
   `diverged` if not); note in `selfReview` that this round addressed
   feedback rather than the original plan; annotate `diff` lines that
   directly resolve a feedback item. In 3e, record **every** snapshot id
   again with `record_requirement_status` — statuses are read per round,
   so ids left unrecorded in this round show up as `missing`. In 3g, push
   the same branch/worktree you worked in — **a rework that is never pushed cannot be reviewed or picked
   up for feedback from another machine.** Report the item under "REWORKED"
   in the morning report.

### 3b. Plan

Signal planning started:

```
Night Shift MCP → update_progress
  substatus: "planning"
  notes: "Loading spec and codebase context"
```

Cross-reference the issue spec against the codebase:
- Relevant spec sections (search by keyword in the issue description)
- Existing code structure (find, grep, ls)
- Related files the task mentions
- Project docs: README.md, any files under docs/, openapi.yml

#### Write the plan

Organise the plan around the acceptance scenarios from 3a: each step names
the scenario(s) it moves toward green. Produce a detailed implementation plan
covering:
1. Goal — one-sentence restatement of what "done" looks like
2. Affected files — every file expected to change or be created
3. Data / type changes — schema, interface, or model changes required
4. Test strategy — which E2E scenario each step moves forward; the TDD
   unit/integration tests each step starts with; the external boundaries the
   change touches and the boundary test, fake or tape for each
5. Implementation steps — numbered, fine-grained, in execution order
6. Edge cases & risks — anything that could go wrong; how to handle it
7. Out of scope — explicit list of what will NOT be touched
8. Requirements coverage — every FR → scenario id → E2E test; every NFR →
   implementation step and `tested` / `demonstrated` evidence. All functional
   and non-functional ticket requirements must be met before completion; do
   not mark any out of scope without an explicit scope change from the user.
   Record any requirement that cannot be met or verified as a blocker.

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

#### Opus plan review (subagent)

Spawn a subagent (default model: Opus; use whichever the user has indicated
otherwise) with system prompt:
"You are a senior engineer doing a pre-implementation plan review. Be critical.
Flag vague steps, missing edge cases, incorrect file assumptions, anything
likely to break while turning the E2E tests green, and boundaries touched
without a boundary test."

User message: full plan content + "Review this plan. For each section note any
gaps, risks, or improvements. End with GO / NO-GO and required changes if NO-GO."

Parse response:
- GO → proceed to 3c
- NO-GO → apply required changes to the plan, re-store_artifact, re-run review once more
- Still NO-GO after one revision → call block_execution with reason; skip task

Log review result via MCP:

```
Night Shift MCP → add_note
  note: "Opus plan review: <GO|NO-GO>. <summary of key findings>"
```

### 3c. Create worktree

```bash
SLUG=$(echo "<issue title>" | tr '[:upper:]' '[:lower:]' \
       | sed 's/[^a-z0-9]/-/g' | sed 's/--*/-/g' | cut -c1-50)
BRANCH="night-shift/${SLUG}"
WORKTREE_PATH="/tmp/worktrees/${SLUG}"

git fetch origin
git worktree add "$WORKTREE_PATH" -b "$BRANCH" "origin/$BASE_BRANCH"
cd "$WORKTREE_PATH"
```

All work for this task happens inside WORKTREE_PATH. Never commit to main.
(Rework: skip this — 3a-rework already created or reused the worktree/branch.)

#### Baseline

```bash
BASE_SHA=$(git rev-parse HEAD)
```

On the base, run `just e2e`, `just boundary` and `just verify` and record each
result separately (`add_note`). All three must pass — otherwise you can't
tell new failures from old ones. A red baseline or a missing recipe blocks
the task (see [Unattended overrides](#unattended-overrides-for-the-testing-contract));
never add or edit a Justfile recipe. Details:
[references/e2e-contract.md](references/e2e-contract.md#baseline-before-work-starts).

### 3c-red. E2E red proof (separate test author)

Follow [references/e2e-contract.md](references/e2e-contract.md#separate-test-author-emulated):

1. Spawn a **fresh** test-author subagent (never a fork — a fork inherits the
   plan) that sees only the spec (title, description, FR/NFR snapshot, the
   scenarios from 3a), the worktree at `BASE_SHA`, the contract's
   test-writing rules and the repo's stack guide (e.g.
   [references/encore-e2e.md](references/encore-e2e.md) for an Encore repo).
   Never the plan, the plan review or the execution record. It writes one E2E
   test per scenario, named by scenario id, and commits them by themselves
   (plus minimal **stub fakes** for external services that have no fake on
   the base).
2. Run `just e2e`. Every scenario test must fail on an **assertion**, not on
   setup. Then:
   ```bash
   RED_PROOF_SHA=$(git rev-parse HEAD)
   ```
   Record `RED_PROOF_SHA`, the E2E test file list, the stub fakes and each
   failure line (`add_note` + `store_artifact`, `artifact_type:
   "summary_notes"`). A rework round reads these back, so they must be on
   the execution.

From here on the implementer never edits, deletes, renames, skips or weakens
an E2E test file. It takes over stub fakes and turns each into a real fake
test-first, through that boundary's boundary test. If a test looks wrong,
record a `TEST_DISPUTE` and block (overrides table).

### 3d. Implement (TDD)

Start CodeRabbit CLI at the first coherent implementation diff using
[references/cli-reviews.md](references/cli-reviews.md). Collect and address
findings while implementing; do not wait for full verification or a push.

Signal TDD phase:

```
Night Shift MCP → update_progress
  substatus: "tdd"
  notes: "Writing failing tests for: <first plan step / scenario id>"
```

Load the `tdd` skill (Skills MCP `get_skill tdd`, or
/mnt/skills/user/tdd/SKILL.md where mounted) before writing any code.
Follow Red → Green → Refactor with unit/integration tests for every plan step.
The red E2E scenarios are the outer target: run `just e2e` after each step to
see which now pass, but never use them instead of the inner tests.
1. Red — Write a failing unit/integration test for the next plan step
2. Green — Write the minimum code to pass
3. Refactor — Clean up without breaking the test
4. Repeat for each plan step

- Build each external boundary the diff touches (third-party API, DB, queue,
  storage) test-first too: its boundary test checks the exact request
  (method, path, headers, body) against a sandbox, fake or tape. The E2E
  tests use those same fakes and tapes.
- Sandbox or test-mode credentials only — never production keys, not even to
  record a tape.
- **Fix loop:** after each round, count the failing tests across `just e2e`,
  `just boundary` and the unit/integration suite and `add_note` the count.
  Keep going while it drops. After two rounds in a row without a drop, or
  when the wall-clock budget runs out, stop and block (overrides table).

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
  notes: "Running G3: just e2e / just boundary / just verify"
```

**G3** — on the final SHA, run each and report its result **separately**
(command, exit status, pass/fail counts):

| Command | Stage |
|---|---|
| `just e2e` | acceptance |
| `just boundary` | validation |
| `just verify` | lint, build, unit/integration (the TDD tests) |

All three must pass. Then do the hand checks in
[references/e2e-contract.md](references/e2e-contract.md#verify-g3):
- `git diff "$RED_PROOF_SHA"..HEAD -- <E2E test files>` is empty (stub fakes
  excluded, but each must now be a real fake backed by a boundary test);
- each E2E test still exercises its full scenario through the public entry
  point with a real DB;
- new behaviour has its TDD unit/integration tests;
- every boundary the diff touches has a boundary test;
- no production credentials in tests, tapes or config.

Store the three outputs and the hand-check results with `store_artifact`
(`artifact_type: "summary_notes"`).

Green tests are necessary, not sufficient: walk the FR/NFR list from 3a
explicitly and point at concrete evidence for each one. **Done means** every
FR is covered by a passing E2E test, and every NFR has `tested` or
`demonstrated` evidence. An NFR that rests only on `asserted` evidence (code
reading or a manual claim) is recorded as `partial` — it is not done.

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
  `asserted` = `code` / `manual`.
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

If tests fail, or a requirement stays unmet or cannot be verified, once the
fix loop stops (two rounds in a row without fewer failures): commit what works, add_note with the details and unmet/unverified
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

Review 1 — Clean Code (load the `clean-code` skill first — Skills MCP
`get_skill`, or /mnt/skills/user/clean-code/SKILL.md where mounted):
Focus on naming, function length, single responsibility, comments, error handling.

Review 2 — Sandi Metz OO Design (load the `sandi-metz-reviewer` skill the same way):
Focus on class responsibilities, Law of Demeter, message passing, flocking rules.

Implement ALL review findings (never by touching an E2E test file). Re-run
G3 to confirm nothing broke.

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
[references/cli-reviews.md](references/cli-reviews.md) for CodeRabbit plus a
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

Complete only after G3 passes on the final SHA (all three commands plus the
hand checks), every ticket FR/NFR is verified as met, the confirmation
is recorded, the required CLI reviews finish, and actionable findings are
resolved. If final cleanup changes the reviewed candidate, repeat final
CLI reviews before pushing and use that reviewed SHA for completion.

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
per-file change table, test results (red proof `RED_PROOF_SHA`; `just e2e` /
`just boundary` / `just verify` reported separately; boundaries touched →
boundary tests; anything resting on `asserted`; whether the scenarios were
agent-derived), requirements coverage, CLI reviewer statuses (including any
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
    red proof: <RED_PROOF_SHA> · baseline e2e/boundary/verify: pass/pass/pass
    final   e2e/boundary/verify: pass/pass/pass · asserted-only: none
    Linear:  complete_execution called - issue updated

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
  [TECH-131]: TEST_DISPUTE on SC-02 (asserts 201, spec says 200) — blocked

AGENT-DERIVED SCENARIOS (confirm or correct)
  [TECH-123]: SC-01..SC-03 derived from FR-001..FR-004 — see execution notes

CLI REVIEWS
  [TECH-123]: CodeRabbit + Codex + Claude completed on <SHA>; findings resolved
  [TECH-121]: CodeRabbit + Codex completed on <SHA>; Claude skipped (producer)

Next steps for reviewer:
  1. Open the execution in the Night Shift dashboard for the plan, self-review,
     and critic findings (same views as watched-run / work-shift executions)
  2. git fetch && git checkout <branch> to inspect the code (already pushed)
  3. Open a PR from the pushed branch when satisfied
  4. Linear issues already updated via MCP (status, notes, skip/block reasons)
```

---

## Error Handling & Guardrails

| Situation | MCP Action | Local Action |
|-----------|-----------|--------------|
| claim returns "already claimed" | — | Move to next execution |
| No spec / empty acceptance criteria | skip_execution(reason "needs spec") | Log in report |
| Opus plan review NO-GO twice | block_execution(reason) | Log in report |
| Baseline red, or `just e2e` / `just boundary` recipe missing | block_execution(reason) | Flag in report; never edit the Justfile |
| Scenario test green on base, or fails on setup after 2 author retries | block_execution(reason) | Flag in report |
| E2E test looks wrong (`TEST_DISPUTE`) | add_note(full dispute) + block_execution("TEST_DISPUTE: <test>") | Flag in report; never edit the test |
| Fix loop: 2 rounds in a row without fewer failures | add_note(failure details) + block_execution(reason) | Flag in report; do NOT complete |
| Requirement unmet or unverified when the fix loop stops | record_requirement_status(unmet / partial / not_verifiable + note) + add_note(requirement ids + evidence gaps) + block_execution(reason) | Flag in report; do NOT complete |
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
- Edit, skip or weaken an E2E test file after the red proof (record a
  `TEST_DISPUTE` and block instead)
- Show the plan to the E2E test author, or let it touch non-test files
- Use production keys or credentials in tests, tapes or fakes
- Add or change a Justfile recipe (tier 2 — needs a human)

---

## Detecting Project Conventions

```bash
[ -f package-lock.json ] && echo "npm"
[ -f yarn.lock ]         && echo "yarn"
[ -f pnpm-lock.yaml ]    && echo "pnpm"
[ -f pyproject.toml -o -f setup.py ] && echo "python"
[ -f go.mod ]    && echo "go"
[ -f Cargo.toml ] && echo "rust"
[ -f encore.app ] && echo "encore test ./..."   # also read references/encore-e2e.md
```

These tell you the stack (and which stack guide applies to the E2E tests).
They do **not** replace G3: the gate is always `just e2e` / `just boundary` /
`just verify`.

---
