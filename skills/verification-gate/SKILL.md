---
name: verification-gate
description: >
  The definition of "verified" for factory work: a deterministic gate script
  (base-branch baseline, verify with real exit codes, red proof that new tests
  fail without the change, test-tampering and secret tripwires, plan-scope and
  size checks, observed risk tier) followed by an independent requirement
  audit. Use at the verify step of night-shift, work-shift, watched-run, and
  shift-lead, before any claim that tests pass or requirements are met, when
  asked "is this ready for review", "run the gate", or "verify this branch",
  and again after every review fix.
---

# Verification Gate

"Tests pass and I walked the requirements" is the implementer's opinion of
its own work. This gate replaces that with two things the implementer cannot
influence: a script that reports exit codes and diff facts, and a verifier
that finds its own evidence for each requirement.

It answers four questions the existing verify steps cannot:

- Was the suite green **before** the change? (Otherwise red proves nothing.)
- Do the new tests fail **without** the change? (Otherwise TDD is a claim.)
- Did the diff touch what judges it — tests removed, skipped, focused, or the
  verify recipe itself?
- Did the work stay inside the plan and inside its risk tier?

## Running it

Use the script shipped beside this file, `scripts/gate.sh` — never a copy
inside the target repo, which the task could edit. It needs `git` and `jq`,
and the repo contract from `factory-readiness` (`just setup`, `just verify`,
`just test`; override with `FACTORY_*_CMD` for repos not yet onboarded).

```bash
export FACTORY_BASE="origin/$BASE_BRANCH"
export FACTORY_RUN_DIR="$RUN_DIR"            # outside the repo
export FACTORY_PLAN_FILES="$RUN_DIR/plan-files.txt"   # optional

gate.sh baseline     # once, right after creating the branch
gate.sh check        # after the build, and after every fix
gate.sh red-proof    # once the build is complete
gate.sh scan         # diff checks only, when you just want the flags
```

`check` writes `gate.json` and exits 1 on a hard failure. Logs stay in
`RUN_DIR`; read the JSON, not the log, unless something failed.

`scripts/implementer-stop-hook.sh` runs `check` when `factory-implementer`
stops, with its reports in `RUN_DIR/hook/`, and sends any hard failure back
to the implementer once before it returns. That saves a fix round. It is a
preview, not evidence: only the lead's own `check` run writes `gate.json`.
The hook finds the worktree from the `WORKTREE:`, `RUN_DIR:`, and `BASE:`
lines at the top of the brief (see `shift-lead`). It is wired two ways: the
`software-factory` plugin registers it as a `SubagentStop` hook (agents
shipped in a plugin cannot declare their own hooks), and a standalone install
relies on `factory-implementer`'s frontmatter, which finds the scripts
through `FACTORY_GATE_DIR`.

Never pipe a test command into `tail` or `head` to shorten it — the pipeline
then reports the exit status of `tail`, and a failing suite reads as success.

## Hard failures

Any of these means the gate did not pass. Fix and re-run; there is nothing to
weigh.

| Failure | Meaning |
|---|---|
| `verify_failed` | `just verify` exited non-zero |
| `dirty_tree` / `verify_dirtied_tree` | Uncommitted or untracked files; the reviewed SHA would not be the work |
| `no_changes` | Empty diff against the base |
| `focused_tests` | `.only` / `fit` added — the rest of the suite silently stopped running |
| `secret_suspected` | A token-shaped string or a key / `.env` file in the diff. Remove it **and treat the credential as leaked** if it was ever pushed |

## Flags

Flags do not change the exit code. Each needs a decision, and who decides
depends on whether a human is present.

| Flag | Unattended | Attended |
|---|---|---|
| `protected_paths`, `dependency_change` (observed tier 2) | If the predicted tier was below 2: stop, push the partial work, block `[tier]` | Ask the human; `security-reviewer` is mandatory either way |
| `tests_deleted`, `tests_skipped`, `tooling_config` | Each file must be declared in the plan and accepted by `acceptance-verifier`; otherwise treat as a hard failure | Same |
| `out_of_plan` | Implementer explains each file; verifier accepts or it goes back as a fix | Same |
| `oversized` | Continue; cap confidence below 70 and say so in the summary | Ask whether to split |
| `baseline_red` | Block `[baseline]`; the repo is broken before this ticket | Ask |
| `baseline_stale` | Base moved since the baseline; re-run it if verify fails | Same |
| `no_baseline` | Run `baseline` now | Same |
| red proof `not_red` | Fine only if the ticket is behaviour-preserving and the verifier agrees; otherwise the tests do not exercise the change — back to the implementer | Same |

`observed_tier` in `gate.json` is computed from the diff alone: 2 when a
protected path or dependency manifest changed, 0 when only docs and tests
changed, otherwise 1.

## The requirement audit

After `check` passes, spawn `acceptance-verifier` with the spec, the worktree
at the checked SHA, `gate.json`, and `red-proof.json`. Do not hand it the
plan's narrative or the implementer's requirement notes — it finds its own
evidence, which is the point.

It writes `acceptance.json` with one row per FR/NFR and a verdict:

- `PASS` — every requirement `demonstrated` or `tested`; the sentence "All
  functional and non-functional requirements of <ticket> are met." may now be
  written, by whoever is running the line, quoting this verdict.
- `FAIL` — at least one requirement unmet. The failing rows go to the
  implementer as a fix list; budget of two attempts, then block
  `[requirement]`.
- `INCONCLUSIVE` — something cannot be verified in this environment. That is
  a finding about the spec or the repo, not a pass: unattended, block
  `[requirement]` naming what would make it verifiable.

## Recording

Store the gate result with the execution so the dashboard shows why the work
was considered verified:

```
Night Shift MCP → store_artifact
  artifact_type: "summary_notes"
  content: gate verdict, flags and how each was resolved, observed tier,
           red-proof result, and the acceptance table (id, strength, evidence)
```

Re-run `check` and the audit after any change to the branch, including review
fixes. A gate result describes one SHA.

## Limits

The script reads paths and text. It will not notice an assertion rewritten to
expect the wrong value, a mock that makes a test vacuous, or a secret in a
shape it does not know. Those are what the verifier and the reviewers are
for; the script's job is to make the cheap failures impossible to miss.
