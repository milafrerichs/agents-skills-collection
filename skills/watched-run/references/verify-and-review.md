# Verify and review without grading your own work

How a watched run decides that work is verified (G3, step 7) and what
happens to reviewer findings (steps 8 and 10). It sits beside
[e2e-contract.md](e2e-contract.md): that contract says which tests prove the
work; this file says who gets to decide that they did. Two rules hold
throughout:

- **A producer never grades itself.** The session that wrote the code builds,
  fixes, and records. A script's exit code, the `acceptance-verifier`, and
  the `review-arbiter` decide whether the work passed. A separate `agent_id`
  on a report the producer wrote is not a second opinion.
- **Loops end.** Every fix and review loop has a budget. When it runs out,
  stop and ask the user. Never push a SHA the gate, the verifier, and the
  reviewers did not see.

The gate script and both agents also serve the factory's unattended shifts.
Where `skills/verification-gate/SKILL.md` gives an unattended and an attended
rule, a watched run follows the attended one.

## The gate

`gate.sh` runs deterministic checks on the branch and writes JSON reports to
`RUN_DIR`. It needs `git` and `jq`.

**Where it is.** Use the path in SKILL.md step 3: the copy that ships with
this skill's plugin, or `skills/verification-gate/scripts/gate.sh` in a
checkout of this skills collection. Never use a copy inside the target repo,
which the task could edit. If neither exists, tell the user and ask. Do not
replace the gate with your own test run.

**Setup, once per run.** Shell state does not carry between commands, so write
the settings to a file in `RUN_DIR` and source it in every gate call:

```bash
RUN_DIR=<literal RUN_DIR path>
cat > "$RUN_DIR/gate.env" <<EOF
export GATE="<path to gate.sh>"
export FACTORY_BASE="origin/<PR target branch>"   # the same REVIEW_BASE the CLI reviews use
export FACTORY_RUN_DIR="$RUN_DIR"
export FACTORY_PLAN_FILES="$RUN_DIR/plan-files.txt"
export FACTORY_VERIFY_CMD="just verify"           # the gate's default; lint, build, unit
export FACTORY_SETUP_CMD="<just setup if the recipe exists, else true>"
export FACTORY_TEST_CMD="<the unit/integration runner, e.g. just test>"
EOF
source "$RUN_DIR/gate.env" && "$GATE" baseline
```

The gate runs `just verify` only. `just e2e` and `just boundary` are run
separately, as the E2E contract requires, so each result is reported on its
own. `FACTORY_TEST_CMD` is what `red-proof` runs with the branch's changed
tests on top of the base source: point it at the unit/integration tests the
TDD loop wrote. Take any command the Justfile does not define from the repo's
`CLAUDE.md` / `AGENTS.md` / CI config, and show it to the user once. Never
add or change a Justfile recipe without asking (tier 2). Never pipe a test
command into `tail` or `head`: the pipeline then reports `tail`'s exit
status, and a failing suite reads as success.

**Commands.**

| Command | When | Writes |
|---|---|---|
| `baseline` | Once, in step 3, before the test author starts | `baseline.json`: was `just verify` green on the base? |
| `check` | After the build, and after every fix | `gate.json`; exits 1 on a hard failure |
| `red-proof` | In G3, and again if tests change | `red-proof.json`: do the branch's new tests fail on the base source? This is the TDD tests' red proof; the E2E red proof is `RED_PROOF_SHA` from step 4. |
| `scan` | When you only want the diff flags | `gate.json` without running verify |

Hard failures (`verify_failed`, `dirty_tree`, `verify_dirtied_tree`,
`no_changes`, `focused_tests`, `secret_suspected`) mean fix and re-run. In a
watched run, any change to an E2E test file since `RED_PROOF_SHA` is a hard
failure too: revert it and raise a `TEST_DISPUTE` if the test looks wrong. For a
suspected secret that was ever pushed, also tell the user to rotate it.

**Flags, with a human present.** Flags do not change the exit code. Each one
needs a decision before the audit:

| Flag | What to do |
|---|---|
| `protected_paths`, `dependency_change` (observed tier 2) | Tell the user which files, and get a yes to continue. |
| `tests_deleted`, `tests_skipped`, `tooling_config` | An E2E test file here is a hard failure (above). For any other file: it must be in the plan, with a reason. The verifier rules on it; an illegitimate one is a failure. |
| `out_of_plan` | Give a reason for each file, tied to a requirement. The verifier accepts it, or it goes back as a fix. |
| `oversized` | Ask the user whether to split the ticket. If they say continue, note it in the report and keep confidence below 70. |
| `baseline_red` | Stop and ask; the repo was broken before this ticket. |
| `baseline_stale` | The base moved. If verify fails, re-run `baseline` before you debug. |
| `no_baseline` | Run `baseline` now. |
| red proof `not_red` | Fine only if the ticket is behaviour-preserving and the verifier agrees. Otherwise the TDD tests do not test the change: go back to TDD. |

The script reads paths and text. It will not notice an assertion rewritten to
expect the wrong value, or a mock that makes a test vacuous. That is the
verifier's and the reviewers' job.

## The requirement audit

Spawn the `acceptance-verifier` subagent. As a plugin it is
`watched-run:acceptance-verifier`. Without plugin agents, start a fresh
subagent or process whose instructions are the body of
`agents/acceptance-verifier.md`. Start the brief with these lines:

```
RUN_DIR: <RUN_DIR>
WORKTREE: <repo path>
SHA: <the SHA gate.json describes>
TICKET: <TECH-123>
SPEC: <RUN_DIR>/spec.json
SCENARIOS: <the confirmed scenarios: ids, Given/When/Then, FRs covered>
RED_PROOF_SHA: <sha from step 4>
E2E_FILES: <the E2E test files from the red-proof commit>
STUB_FAKES: <stub fakes from the red-proof commit, or none>
GATE: <RUN_DIR>/gate.json
RED_PROOF: <RUN_DIR>/red-proof.json
E2E_RESULT: <RUN_DIR>/e2e.log       # just e2e output on SHA
BOUNDARY_RESULT: <RUN_DIR>/boundary.log
PLAN_FILES: <RUN_DIR>/plan-files.txt
CONTRACT: <path to references/e2e-contract.md>
OUTPUT: <RUN_DIR>/acceptance.json
```

Then add the watched-run rules, which are stricter than the agent's default:

- Do the hand checks in the contract's "Verify (G3)" section and add them to
  `acceptance.json` as `hand_checks`, one row per check with what you found.
  A failed hand check makes the verdict `FAIL`.
- An FR is `tested` only by a passing E2E test of a scenario that covers it.
  Cite it as `<scenario id>: <test name>`. Unit tests alone leave an FR at
  `asserted`.
- An NFR needs `tested` or `demonstrated`. Grade an NFR that only reads as
  done `asserted`, and say what would upgrade it.

Add the reason for each flagged file from the table above. Leave out your
own view of which requirements are met, your test results, and your
confidence. The verifier finds its own evidence, and that is the point.

**Verdicts.**

- `PASS`: copy its `statement` into the record, PR, and report.
- `FAIL`: its failing rows are the fix list. Fix, commit, re-run `check` (and
  `red-proof` if tests changed), then re-run the audit. Two attempts per
  failure, then stop and ask the user.
- `INCONCLUSIVE`: something cannot be checked in this environment. Ask the
  user how to verify it. A check the user runs and reports is `manual`
  evidence; record it with their words in `note`. Never count it as passed
  without that.

**From strength to recorded status.** This follows the contract's "Done
means" section:

| Verifier strength | `status` | `evidence.kind` |
|---|---|---|
| `tested`, FR (its scenario's E2E test passes) | `met` | `test`, `ref: "<scenario id>: <test name>"` |
| `tested`, NFR | `met` | `test` |
| `demonstrated`, NFR | `met` | `command`, or `manual` when the user observed it |
| `asserted` | `partial`; `note` says why and what would upgrade it | `code` / `manual` |
| `unmet` | `unmet`; `note` carries the verifier's fix | whatever it cited |
| `unverifiable` | `not_verifiable` | — |

Put the evidence level in the `note` of every NFR. List every `partial` in
the final report and the PR description.

## Review adjudication

The producer runs the required CLI reviews (see `cli-reviews.md`) and saves
each one's full output and exit status in
`$RUN_DIR/reviews/<REVIEW_SHA>/`, one file per reviewer (`coderabbit.txt`,
`codex.txt`, `claude.txt`, plus `<reviewer>.status`). The producer does not
read the findings and decide; it hands the directory to `review-arbiter`
(`watched-run:review-arbiter` as a plugin). Start the brief with:

```
EXECUTION_ID: <execution_id>
CRITIC_AGENT_ID: watched-run-critic-YYYYMMDD-NNN
WORKTREE: <repo path, checked out at REVIEW_SHA>
REVIEW_SHA: <sha>
BASE: <REVIEW_BASE>
SPEC: <RUN_DIR>/spec.json
REVIEWS: <RUN_DIR>/reviews/<REVIEW_SHA>/
ROUND: <n>
REQUIRED: coderabbit, codex, claude   # or "claude: skipped (producer)"
CRITIC_PAYLOAD: store_critic_report shape in watched-run SKILL.md step 8
```

It returns `INCOMPLETE` if a required review is missing, empty, or timed out.
Re-run that reviewer and arbitrate again; an incomplete set is never an
approval. Otherwise it writes `dispositions.json` and `fix-list.md` and
stores the raw outputs and the critic report.

| Disposition | What the producer does |
|---|---|
| `must_fix` | Fix it in this run. Disagree in `rebuttal.md`, not by skipping it. If the fix would change an E2E test, raise a `TEST_DISPUTE` instead. |
| `deferred` | Nothing now. Show the user the follow-up text and ask whether to file it. |
| `rejected` | Nothing. The arbiter quoted the code that disproves it. |
| `noted` | Nothing now. List it for the user. |

A disputed `must_fix` stays `must_fix`, tagged `disputed`, so the user sees
both sides.

## Budgets

| Loop | Limit | When it runs out |
|---|---|---|
| Plan review | 2 reviews (step 5) | Stop and ask |
| Implementation fix loop (step 6) | Two rounds in a row with no drop in failing tests | Stop and show the failures |
| Fix attempts per G3 or audit failure | 2 | Stop and ask, with the failure and what you tried |
| Review rounds, step 8 and PR bot findings together | 3; from round 2 only blockers are `must_fix` | Stop and ask, with the open findings |
| CI fix attempts per failing check (step 10) | 2 | Stop and ask |
| E2E test revision after a `TEST_DISPUTE` | 1 | Stop; fix the spec with the user |

Only `must_fix` items start a new round. Nothing else changes the SHA, so
nits cannot keep the loop going. Asking the user is how a watched run ends a
loop. The user can raise a budget for this run; you cannot.
