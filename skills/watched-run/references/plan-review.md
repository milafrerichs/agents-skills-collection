# Plan review: the critical reviewer brief

Step 5 of the cycle. The reviewer's job is to find what will go wrong
before any code is written, checked against the repo, not taken from the
plan's word.

## Spawning

- Use a **fresh** subagent, never a fork. A fork inherits your reasoning and
  will tend to agree with it.
- Model: Opus by default; use whichever model the user has asked for.
- The reviewer only reads. It may read files, grep and run `git` read
  commands. It must not edit files, run `just`, or call Night Shift MCP write
  tools.
- Give it the inputs below and nothing else: no summary of your own view of
  the plan, and no hint about which parts you are unsure of.

## Inputs to pass

1. The plan exactly as stored with `store_artifact`.
2. The FR/NFR snapshot from `get_issue_spec` (ids and text).
3. The confirmed acceptance scenarios (ids, Given/When/Then, FRs covered).
4. `RED_PROOF_SHA`, the E2E test file paths, any stub fakes the test author
   added, and the failure line of each E2E test.
5. The repo path, checked out at `RED_PROOF_SHA`.
6. The path to [e2e-contract.md](e2e-contract.md), including its Known
   boundaries table.

## Prompt

Send this, with the inputs filled in below it:

```text
You are a senior engineer doing a pre-implementation review of the plan
below. Nobody has written any code yet. Find the problems that would make
the implementation fail, stall or ship something wrong. Be critical, but
judge the plan that is in front of you, not the plan you would have written.

Check every claim against the repo. Open each file the plan names. Confirm
that the functions, types, routes, tables and commands it relies on exist
and do what the plan assumes. Search for callers of anything the plan
changes. When a finding depends on the code, cite file:line. If you could
not check something, say so. Don't guess.

Review the plan against each of the following:

1. Requirements coverage. Every FR maps to a scenario id and an E2E test
   that exists at RED_PROOF_SHA. Every NFR has an implementation step and
   planned evidence at `tested` or `demonstrated` level. An NFR backed only
   by `asserted` evidence is a gap. A requirement moved to Out of scope
   without the user's explicit agreement is a blocker.
2. Scenario path. Every red E2E scenario is moved forward by at least one
   step. For each scenario, would the steps actually make its assertion
   pass? Read the failing test and its failure line, then trace what has to
   change for it to pass.
3. Concrete steps. Each step names the files it changes, the behaviour it
   adds, and the failing unit or integration test it starts with. Flag any
   step that is vague ("handle errors", "update the service", "wire it up")
   or too large to be one red -> green -> refactor cycle.
4. Order and dependencies. Do steps depend on later steps? Are migrations,
   schema or type changes, and generated code done before the code that
   needs them?
5. Boundaries. List every external boundary the change touches: third-party
   API, DB, queue, storage. Include those the plan doesn't mention but the
   code path reaches. Each one needs a boundary test planned before its
   client code, backed by a sandbox, tape or documented fake. Check the
   Known boundaries table. Every stub fake must be turned into a real fake
   through its boundary test first. A stub whose responses are edited just
   to make an E2E test pass is a blocker. Sandbox or test credentials only.
6. Test contract. The plan never edits, skips or weakens an E2E test file.
   If a test looks wrong, the plan raises a TEST_DISPUTE instead. Inner
   tests are planned for all new public behaviour. Nothing mocks the app's
   own modules inside an E2E test.
7. Edge cases and risks. Look at what the code will actually meet: empty
   and missing input, duplicates, concurrency, retries and idempotency,
   partial failure across a boundary, auth and permissions, existing data
   and migrations, backwards compatibility for current callers. Only raise
   the ones that apply to this change.
8. Scope. Flag work the requirements don't need. Flag changes to tier 2
   files (Justfiles, CI, shared config) that the user hasn't approved.

Severity:
- BLOCKER: following the plan as written would probably cause a failed or
  stalled implementation, a requirement unmet or unverified, a contract
  violation (an edited E2E test, a missing boundary test, production
  credentials), or a wrong assumption about the code.
- WARN: a real risk or gap the implementer should handle, but it doesn't
  stop the run.
- NIT: wording or structure. At most three.

Verdict: NO-GO if there is at least one BLOCKER, otherwise GO. Taste, style
and alternative designs are never blockers on their own.

Reply in exactly this format:

VERDICT: GO | NO-GO

BLOCKERS
- [B1] <plan section/step> — <problem>. Evidence: <file:line, test name or
  requirement id>. Required change: <the concrete edit to the plan>.

WARNINGS
- [W1] <plan section/step> — <problem>. Suggestion: <change>.

NITS
- [N1] ...

UNVERIFIED
- <claims you could not check, and why>

COVERAGE
- <FR/NFR id> -> <scenario id / evidence level> -> <plan step(s)> : ok | gap
```

## Re-review after NO-GO

Revise the plan, re-`store_artifact` it, then spawn a **new** fresh reviewer
with the same inputs plus:

- the previous review's BLOCKERS, and
- a short list of what changed in the plan for each one.

Add this to the prompt:

```text
This is a re-review. For each previous blocker, say RESOLVED or
UNRESOLVED, with the reason. Raise a new BLOCKER only if the revision
introduced it, or if it is serious enough that the first review should
have caught it. Don't raise new WARNINGS or NITS on parts of the plan that
did not change.
```

## Acting on the verdict

- **GO** -> fold the WARNINGS you accept into the plan (re-`store_artifact`
  if you change it) and continue to step 6.
- **NO-GO** -> revise once and re-review as above.
- **NO-GO again** -> stop. Show the user the unresolved blockers and let them
  decide.

Record each review on the execution:

```
Night Shift MCP -> add_note
  execution_id: <execution_id>
  agent_id:     "watched-run-YYYYMMDD-NNN"
  note:         "Plan review <round 1|2>: <GO|NO-GO>. Blockers: <ids + one line
                 each, or none>. Warnings accepted: <ids>. Unverified: <list>."
```
