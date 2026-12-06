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

Testing follows the **same contract as `watched-run`**:
[references/e2e-contract.md](references/e2e-contract.md). Acceptance scenarios
define the work, organise the plan and verify the result; a separate test
author commits one red E2E test per scenario before any implementation;
implementation is TDD (red → green → refactor with unit/integration tests);
boundary tests validate every external boundary the diff touches. The contract
and the plan-review brief are shared verbatim with `watched-run` — wherever
they say "ask / tell / show the user", apply
[Unattended adaptations](#unattended-adaptations-of-the-shared-contract)
instead, because nobody is awake to answer.

---

## MCP Tools Reference

All Night Shift coordination goes through the MCP server. Never fall back to
reading a local todo.md for the queue — always use get_queue first.

| Tool | When to call |
|---|---|
| get_queue | Once at startup — fetches ready executions from Linear |
| claim_execution | Before touching any task — atomic lock |
| get_issue_spec | Immediately after claiming — loads full Linear issue + the FR/NFR requirements snapshot (`requirements_source`, `spec_drift`). Also reports `is_rework` + reviewer `feedback` + the previous branch/worktree when the item was re-queued — see "Feedback Iteration Mode" (3a-rework) |
| record_requirement_status | In 3f, once per FR/NFR id **as you verify it** — never batched at the end. Ids must come from the snapshot |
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
before Step 3g. It is the same payload shape `watched-run` and `work-shift`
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
   b. BASELINE - Create git worktree on a fresh branch at base; just e2e /
                 just boundary / just verify all pass on the base (rework:
                 reuse prior branch/worktree instead)
   c. E2E RED  - scenarios from the ticket (else derived 1:1 from the FR
                 snapshot and stored); fresh test-author subagent (spec + base
                 only, never the plan) commits one E2E test per scenario; each
                 fails on an assertion → RED_PROOF_SHA → update_progress(tdd)
   d. PLAN     - Scenario-organised plan (incl. requirements coverage),
                 store_artifact(plan), critical plan review (fresh reviewer)
                 → update_progress(planning) + add_note(plan review result)
   e. IMPLEMENT- TDD per plan step toward the red E2E scenarios; boundary test
                 per touched boundary; never edit E2E files; fix loop stops
                 after 2 rounds without fewer failures → update_progress(implement)
   f. VERIFY G3- just e2e / just boundary / just verify on the final SHA,
                 reported separately; hand checks → update_progress(verify)
                 → record_requirement_status per FR/NFR id as it is verified
                 → add_note(G3 results + requirements tally)
   g. REVIEW   - Clean Code + Sandi Metz review; implement all findings;
                 store_artifact(review) + store_review_report (self);
                 Codex + Claude CLI reviews (skip Claude if producer)
                 → store_critic_report with attributed findings
                 → update_progress(review)
   h. COMMIT   - Commit, PUSH the branch (no PR), record the pushed ref
                 → update_progress(commit) → complete_execution(branch,
                   commit_sha, worktree_path, remote, pushed_ref, pushed_sha,
                   summary_html) → check the returned requirement_gaps is empty
3. REPORT      - Print morning summary: branches pushed, tasks skipped/blocked
```

The per-task order (baseline → red proof → plan → TDD → G3 → reviews → ship)
is the same as `watched-run` steps 3–9. The intended differences are only:
queue/claim instead of `create_execution`; a worktree instead of a checkout;
no PR or CI loop (the human opens the PR); and every human decision point is
replaced by a recorded `block_execution` / `skip_execution` (below).

---

## Unattended adaptations of the shared contract

`references/e2e-contract.md` and `references/plan-review.md` are identical to
the `watched-run` copies. Where they expect a human answer, do this instead —
never guess, and never wait:

| Shared contract says | Night shift does |
|---|---|
| Baseline (`just e2e` / `just boundary` / `just verify`) fails on the base — "stop and report" | `add_note` (each command's result) + `block_execution("baseline red on <base SHA>: <command>")`; next task |
| `e2e` or `boundary` recipe missing — "ask before adding it (tier 2)" | Never add or change a Justfile recipe. `block_execution("missing just <recipe>; needs human approval (tier 2)")` |
| Ticket has no scenarios — "derive them and get the user's confirmation" | Derive exactly one scenario per snapshot FR (ids `SC-01…`, Given/When/Then, FR ids named), `store_artifact(summary_notes)` them, and list them for the morning reviewer. Do not invent behaviour beyond the FR text; if an FR can't be expressed as a scenario, `skip_execution("needs spec: FR-x not testable as a scenario")` |
| An E2E test **passes** on the base — "stop and tell the user" | `block_execution("scenario <id> already passes on base — weak test or already done")` |
| `TEST_DISPUTE` — "stop and tell the user; author may revise once after the user agrees" | No revision unattended. `add_note` the full `TEST_DISPUTE` message + `block_execution("TEST_DISPUTE <scenario id>")` |
| Plan review NO-GO twice — "show the user the blockers" | `block_execution` with the unresolved blocker ids + one line each |
| Fix loop: 2 rounds with no drop, or budget out — "show the user the failures" | Commit what works, `add_note` failing tests + output, `block_execution`; do not complete |
| Requirement only `asserted` — "list it for the user" | Record `partial` with the reason; it is a gap, so `block_execution` rather than complete |
| Model choice — "whichever model the user has asked for" | Opus, unless the shift was launched with another model named |

`derive_requirements` stays out of scope: it needs a human to confirm the
list. A ticket with no FR/NFR sections still runs against its acceptance
criteria (3a), but its scenarios come from those criteria and the 3f note
must say no requirements snapshot existed.

Read [`references/worktree-ops.md`](references/worktree-ops.md) for git
worktree command patterns.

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
coverage section (3d), the verify checklist (3f), and the `requirements` field
of the review report (3g). Only fall back to the description's acceptance
criteria when the spec has no FR/NFR sections.

The list is a **snapshot** the server took when you claimed, so it stays fixed
for the run — its ids are the only ones `record_requirement_status` (3f)
accepts. If the ticket was edited since, `spec_drift` lists the added /
removed / reworded ids: keep working against the snapshot and call the drift
out in the review report's `outro`. A bullet without an id gets a generated
one (`FR-U1`, `NFR-U1`); use it exactly as returned.

If `requirements_source` is `"none"`, the ticket has no FR/NFR sections and
the snapshot is empty — there is nothing to record per id. Do **not** call
`derive_requirements` (it is for attended, record-only runs). Verify against
the description's acceptance criteria and say in the 3f `add_note` that no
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
Mode" below instead of running 3b–3e.** The task was already implemented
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

Set `BRANCH` to `$previous_branch` when reused, so 3h completes against the
same branch.

4. **Lightweight plan (no plan review).** Skip the full 8-part plan and the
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

5. **Implement the changes with TDD (3e rules).** The E2E test files from
   the original red proof stay locked: recover `RED_PROOF_SHA` and the E2E
   file list from the prior round's notes (`get_execution`). Feedback that
   adds new behaviour gets a new scenario and red-proof commit from a fresh
   test author first (3c), scoped to that behaviour only. Feedback that asks
   to change an existing E2E test is a `TEST_DISPUTE`: `add_note` +
   `block_execution` — never edit the test. If the prior round predates the
   contract (no `RED_PROOF_SHA` recorded), say so in the 3f note and run the
   rest of G3.
6. **Verify + review + complete** (3f, 3g, 3h as
   normal). In 3g: `planCheck` gets one entry per feedback item (`step` = a
   short quote of the feedback, `status` = `match` if addressed or
   `diverged` if not); note in `selfReview` that this round addressed
   feedback rather than the original plan; annotate `diff` lines that
   directly resolve a feedback item. In 3f, record **every** snapshot id
   again with `record_requirement_status` — statuses are read per round,
   so ids left unrecorded in this round show up as `missing`. In 3h, push
   the same branch/worktree you worked in — **a rework that is never pushed cannot be reviewed or picked
   up for feedback from another machine.** Report the item under "REWORKED"
   in the morning report.

### 3b. Create worktree + baseline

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

On the base, run each gate and record each result **separately**:

```bash
just e2e        # acceptance
just boundary   # validation
just verify     # lint, build, unit/integration
```

```
Night Shift MCP → add_note
  note: "Baseline on <BASE_SHA>: just e2e <PASS|FAIL> · just boundary <PASS|FAIL> · just verify <PASS|FAIL>"
```

All three must pass on the base, or new failures can't be told from old
ones. A failing gate or a missing `e2e` / `boundary` recipe →
`block_execution` per [Unattended adaptations](#unattended-adaptations-of-the-shared-contract).
Details: [references/e2e-contract.md](references/e2e-contract.md#baseline-before-work-starts).

### 3c. E2E red proof (separate test author)

```
Night Shift MCP → update_progress
  substatus: "tdd"
  notes: "Red proof: test author writing <N> scenario tests"
```

Follow [references/e2e-contract.md](references/e2e-contract.md) for the
details:

1. **Scenarios.** Use the ticket's acceptance scenarios (Given/When/Then, with
   ids, each naming the FRs it covers) as written. If it has none, derive them
   per the Unattended adaptations table and store them with `store_artifact`
   (`artifact_type: "summary_notes"`). Every FR must be covered by at least
   one scenario.
2. **Fresh test author.** Spawn a fresh subagent (the `Agent` tool with a
   non-fork type such as `general-purpose` — never a fork, which inherits
   your plan) that sees **only** the spec (title, description, FR/NFR
   snapshot, scenarios), the worktree at `BASE_SHA`, the contract's
   "Separate test author" + "Writing E2E tests that hold up" rules, the
   repo's stack guide if any (e.g.
   [references/encore-e2e.md](references/encore-e2e.md) for `encore.app`),
   the names of existing fakes/tapes, and how to run `just e2e`. Never the
   plan, the plan review or the execution record. It writes one E2E test per
   scenario, named by scenario id, and commits them by themselves (plus any
   **stub fake** a scenario needs to reach its assertion).
3. **Red proof.** Run `just e2e`. Every scenario test must fail **on an
   assertion**. A setup failure goes back to the author to fix (not a dispute
   revision). A test that passes on the base → `block_execution`. Then:

```bash
RED_PROOF_SHA=$(git rev-parse HEAD)
```

```
Night Shift MCP → add_note
  note: "Red proof <RED_PROOF_SHA>: <E2E test files>; stub fakes: <list|none>;
         failures: <scenario id>: <failure line> ..."
Night Shift MCP → store_artifact
  artifact_type: "summary_notes"
  content: <full just e2e output at RED_PROOF_SHA>
```

From here on the implementer never edits, deletes, renames, skips or weakens
an E2E test file. It owns stub fakes and grows each into a real fake only
test-first, through that boundary's boundary test. A test that looks wrong is
a `TEST_DISPUTE` → `add_note` + `block_execution` (no unattended revision).

### 3d. Plan + critical plan review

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
- The red-proof E2E tests and their failure lines

#### Write the plan

Organise the plan around the acceptance scenarios: each step names the
scenario(s) it moves toward green. Cover:
1. Goal — one-sentence restatement of what "done" looks like
2. Affected files — every file expected to change or be created
3. Data / type changes — schema, interface, or model changes required
4. Test strategy — which red-proof E2E scenario each step moves forward; the
   TDD unit/integration tests each step starts with; the external
   boundaries the change touches and the boundary test, fake or tape for each
5. Implementation steps — numbered, fine-grained, in execution order, each one
   red → green → refactor cycle
6. Edge cases & risks — anything that could go wrong; how to handle it
7. Out of scope — explicit list of what will NOT be touched
8. Requirements coverage — every FR → scenario id → E2E test; every NFR →
   implementation step and planned `tested` / `demonstrated` evidence. All
   functional and non-functional ticket requirements must be met before
   completion; do not mark any out of scope without an explicit scope change
   from the user. Record any requirement that cannot be met or verified as a
   blocker.

Keep the numbered step labels from item 5 stable — they become the
`planCheck` rows in 3g.

Store it on the execution — never write the plan into the target repo, it
would ride into whatever the human eventually pushes and pollute their diff:

```
Night Shift MCP → store_artifact
  execution_id:   <execution_id>
  agent_id:       "night-shift-<timestamp>"
  artifact_type:  "plan"
  content:        <full plan markdown>
```

#### Critical plan review (fresh subagent)

Run the review exactly as briefed in
[references/plan-review.md](references/plan-review.md) — the same brief
`watched-run` uses. Spawn a **fresh**, read-only reviewer (never a fork;
default model Opus). Give it only: the stored plan, the FR/NFR snapshot, the
scenarios, `RED_PROOF_SHA` + E2E test paths + stub fakes + failure lines, the
worktree at `RED_PROOF_SHA`, and the path to `references/e2e-contract.md` —
not your own view of the plan. It replies with VERDICT / BLOCKERS / WARNINGS /
NITS / UNVERIFIED / COVERAGE.

- GO → fold in accepted WARNINGS (re-`store_artifact` if the plan changes),
  proceed to 3e
- NO-GO → revise once, re-`store_artifact`, spawn a **new** reviewer with the
  previous BLOCKERS and what changed (re-review prompt in the brief)
- NO-GO again → `block_execution` listing the unresolved blocker ids; next task

Log each round via MCP:

```
Night Shift MCP → add_note
  note: "Plan review <round 1|2>: <GO|NO-GO>. Blockers: <ids + one line each,
         or none>. Warnings accepted: <ids>. Unverified: <list>."
```

### 3e. Implement (TDD)

Read /mnt/skills/user/tdd/SKILL.md before writing any code.

```
Night Shift MCP → update_progress
  substatus: "implement"
  notes: "Implementing plan step 1 toward <scenario ids>"
```

Work through the plan step by step. Follow Red → Green → Refactor for every
step with unit/integration tests; the red-proof E2E scenarios are the outer
target, not a replacement for the inner tests:
1. Red — write a failing unit/integration test for the step
2. Green — write the minimum code to pass
3. Refactor — clean up without breaking the test
4. Run `just e2e` to see which scenarios now pass; repeat for the next step

- Build each external boundary the diff touches (third-party API, DB, queue,
  storage) test-first too: its boundary test asserts the exact request
  (method, path, headers, body) against a sandbox, fake or tape — the same
  fakes/tapes the E2E tests use. Never change a stub's responses just to make
  an E2E test pass.
- Sandbox or test-mode credentials only — never production keys, not even to
  record a tape.
- Never edit, skip or weaken an E2E test file (→ `TEST_DISPUTE`, block).
- Commit in small steps at each Green milestone:
  ```bash
  git add -p
  git commit -m "feat: <what> — <why>"
  ```
- **Fix loop:** after each fix round, count failing tests across `just e2e`,
  `just boundary` and the unit/integration suite and `add_note` the count.
  Keep going while it drops. After **two rounds in a row with no drop**, or
  when the per-task wall-clock budget runs out: commit what works, `add_note`
  the failing tests with output, `block_execution`, flag under ISSUES
  ENCOUNTERED, and move to the next task. Do not complete.

### 3f. Verify (G3)

Signal verify phase:

```
Night Shift MCP → update_progress
  substatus: "verify"
  notes: "Running G3: just e2e / just boundary / just verify"
```

On the final SHA run each gate and report each **separately** (command, exit
status, pass/fail counts). All three must pass:

| Command | Stage |
|---|---|
| `just e2e` | acceptance |
| `just boundary` | validation |
| `just verify` | lint, build, unit/integration (the TDD tests) |

Then the hand checks from
[references/e2e-contract.md](references/e2e-contract.md#verify-g3):
- `git diff "$RED_PROOF_SHA"..HEAD -- <E2E test files>` is empty (stub fakes
  excluded, but each must now be a real fake backed by a boundary test);
- each E2E test still exercises its full scenario through the public entry
  point with a real DB;
- new behaviour has its TDD unit/integration tests;
- every boundary the diff touches has a boundary test checking the exact
  request;
- no production credentials in tests, tapes or config.

Store the three outputs and the hand-check results with `store_artifact`
(`artifact_type: "summary_notes"`).

Green gates are necessary, not sufficient: walk the FR/NFR list from 3a and
point at concrete evidence for each one. **Done means** every FR is covered
by a passing E2E test, and every NFR has `tested` or `demonstrated` evidence.
An NFR resting only on `asserted` evidence (code reading or a manual claim) is
recorded `partial` — a gap, not done. This holds in feedback iterations too.

**Record each requirement on the server as you verify it** — one call per
id, straight after checking it, never batched at the end. A run that dies
mid-verify then leaves a true partial record instead of nothing:

```
Night Shift MCP → record_requirement_status
  agent_id:       "night-shift-<timestamp>"
  execution_id:   <execution_id>
  requirement_id: "FR-001"          # an id from the get_issue_spec snapshot
  status:         met | partial | unmet | not_verifiable | descoped
  note:           "<why — required for anything but met; NFR evidence level>"
  commit_sha:     "$(git rev-parse HEAD)"
  anchors:        [ { file: "src/search.ts", newRange: [12, 30] } ]
  evidence:       [ { kind: test | command | code | manual,
                      ref: "SC-02: paginates past 100 rows",
                      note?: "<optional>" } ]
```

- `anchors` point at where the code satisfies it (new-file line ranges);
  `evidence` is what proves it. For an FR, the passing E2E test (`kind:
  test`, `ref: "<scenario id>: <test name>"`). For an NFR, put the level in
  `note`: `tested` = `test`, `demonstrated` = `command`, `asserted` = `code`
  / `manual`.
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
  note: "G3 on <SHA>: just e2e <n/m> · just boundary <n/m> · just verify <PASS|FAIL>.
         E2E diff since red proof: <empty|files>.
         Requirements: <X>/<Y> FR met, <A>/<B> NFR met. Asserted-only: <ids|none>. <unmet ids>"
```

If a gate fails, a hand check fails, or a requirement stays unmet, `asserted`
only, or unverifiable after the fix loop (3e): commit what works, add_note
with the details and unmet/unverified requirement IDs, call
`block_execution`, flag in the morning report under ISSUES ENCOUNTERED, and
continue to the next task. Do not call `complete_execution` or claim all
requirements are met.

### 3g. Review — self and independent CLI reviews, all hunk-anchored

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

Review 1 — Clean Code (read /mnt/skills/user/clean-code/SKILL.md first):
Focus on naming, function length, single responsibility, comments, error handling.

Review 2 — Sandi Metz OO Design (read /mnt/skills/user/sandi-metz-reviewer/SKILL.md):
Focus on class responsibilities, Law of Demeter, message passing, flocking rules.

Implement ALL review findings (never by editing an E2E test file). Re-run
G3 (`just e2e` / `just boundary` / `just verify`) to confirm nothing broke.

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

### 3h. Commit & Complete

Complete only after G3 passes on the final SHA (all three gates plus the hand
checks), every ticket FR/NFR is verified as met, the confirmation is
recorded, the required CLI reviews finish, and actionable findings are
resolved. If review fixes or final cleanup change the candidate, re-run G3
(including the E2E-diff check) and the final CLI reviews before pushing, and
use that reviewed SHA for completion.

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
per-file change table, test results, requirements coverage, CLI reviewer
statuses (including any Claude-producer exception), known issues.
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

RED PROOF / G3
  [TECH-123]: red proof <SHA> (3 scenarios); e2e 3/3 · boundary 2/2 · verify PASS; asserted-only: none
  [TECH-127]: blocked — TEST_DISPUTE SC-02 (see execution notes)

CLI REVIEWS
  [TECH-123]: Codex + Claude completed on <SHA>; findings resolved
  [TECH-121]: Codex completed on <SHA>; Claude skipped (producer)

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
| Baseline gate red on base, or `just e2e` / `just boundary` recipe missing | add_note(each gate result) + block_execution(reason) | Never add/change a Justfile recipe; log in report |
| E2E scenario test passes on base, or `TEST_DISPUTE` | add_note(dispute / evidence) + block_execution(reason) | Never edit the E2E test; log in report |
| Plan review NO-GO twice | block_execution(unresolved blocker ids) | Log in report |
| Fix loop: 2 rounds with no drop in failing tests, or budget out | add_note(failing tests + output) + block_execution(reason) | Flag in report; do NOT complete |
| G3 gate or hand check fails | add_note(command, exit status, counts) + block_execution(reason) | Flag in report; do NOT complete |
| Requirement unmet, unverified or `asserted`-only after the fix loop | record_requirement_status(unmet / partial / not_verifiable + note) + add_note(requirement ids + evidence gaps) + block_execution(reason) | Flag in report; do NOT complete |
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
- Edit, skip or weaken an E2E test file after the red proof (block with `TEST_DISPUTE`)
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
[ -f encore.app ] && echo "encore test ./..."
```

---
