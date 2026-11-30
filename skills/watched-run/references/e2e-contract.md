# Testing contract: E2E scenarios define and verify, TDD implements

This contract governs how a watched run tests its work. The work is split
into two loops:

- **Outer loop (E2E):** scenarios, planning and verification. The acceptance
  scenarios define what "done" means. The plan is organised around them, and
  the work counts as verified only when their E2E tests pass.
- **Inner loop (TDD):** implementation. Every plan step is built
  red -> green -> refactor with unit and integration tests, as AGENTS.md
  requires.

Where this conflicts with other parts of the skill or with AGENTS.md (for
example "Behaviour / E2E: use sparingly"), this contract wins. TDD for
implementation stays required.

## Roles

| Layer | Role | Rule |
|---|---|---|
| **E2E** | Acceptance: scenarios, plan, verification | One test per acceptance scenario (Given/When/Then), named by its scenario id. It runs through the app's public entry point (HTTP, CLI or UI) against a real database. External services are replaced by fakes or tapes. |
| **Boundary** | Validation stage | One test for each external boundary the change touches (third-party API, DB, queue, storage). It checks the exact request (method, path, headers, body) against a sandbox, fake or tape. |
| **Unit / integration** | Implementation (TDD) | Written first, red -> green -> refactor, for each plan step. Tests all new public behaviour. It never stands in for an E2E or boundary test. |

- E2E tests use the **same** fakes and tapes that the boundary tests verify,
  so a fake cannot drift away from the real API without a boundary test failing.
- Use sandbox or test-mode credentials only. Never use production keys, not
  even to record a tape.
- **Fake only what is external.** Replace third-party APIs, email providers,
  analytics and similar services. Use the real thing for everything the app
  owns: its own services, its database, its queues. Any outbound request the
  test hasn't faked must fail the test, not reach the internet.

## How external services are faked

Each layer has its own rule. Where the responses come from matters as much
as where the fake sits: a hand-written fake can be just as wrong as a mock.

| Layer | How the external service is replaced |
|---|---|
| **Boundary test** (one per external API) | The app's real client code runs. Interception happens at the HTTP level (`fetch`/HTTP client), and the test asserts the exact request: method, path, query, headers, body. Responses come from **tapes recorded against a sandbox or test account**, including the error responses the code depends on (e.g. duplicate or conflict errors). |
| **E2E scenario test** | The same HTTP-level fake, fed by the same tapes. Never mock a client module or any other part of the app. |
| **TDD unit/integration test** | Mocking the client module (e.g. `vi.mock`) is fine for business logic, as long as that boundary has the tape-backed boundary test above. |

**No sandbox or test account yet.** Use a hand-written fake built from the
provider's API docs. Every canned response a scenario depends on, error
responses included, must cite its source: a docs page or a recording. List
any behaviour the docs don't confirm as a known gap in the boundary test.
Replace the fake with recorded tapes once a test account exists.

### Known boundaries

Check this table before writing a boundary test. When the status of a
boundary changes, update it here.

| Service | Sandbox / test mode | Status | What to do now |
|---|---|---|---|
| Lemlist | None. Lemlist has no sandbox or test mode. | A dedicated test Lemlist account is **planned** for sandbox testing and recording tapes. | First check whether the test account exists; ask the user if unsure. Until it does, use a docs-based hand-written fake as described above, and never record against the production account. Document the duplicate rejection (`LEAD_ALREADY_IN_CAMPAIGN`) and the lead-lookup responses. |

## Stack guides

Some stacks have their own rules for where the public entry point is and
how to fake things. Before writing scenarios or tests, check the repo for
one of these and follow its guide alongside this contract:

| Repo marker | Guide |
|---|---|
| `encore.app` (Encore.ts) | [encore-e2e.md](encore-e2e.md) |

## Writing E2E tests that hold up

These apply to every E2E test, whoever writes it.

- **Assert the outcome, not just the status code.** After the When step,
  read the state back through another endpoint, or the DB, and check what
  actually changed. For an external boundary, check what the fake received.
- **Unique data per test.** Give each test its own random ids or prefixes
  (e.g. `TEST-${randomUUID()}`), so tests can run in parallel and never
  collide. Don't rely on cleanup alone. This matters most against shared
  preview or staging databases.
- **Poll for async outcomes, never sleep.** For queue, Pub/Sub, job or
  workflow effects, poll with a timeout (Vitest `expect.poll` / `vi.waitFor`,
  or the equivalent in the stack).
- **Test the job, not the schedule.** For a cron or periodic job, invoke the
  job or task the scheduler would run. Don't wait for the clock.
- **Cover the unhappy paths at the API boundary.** Where a scenario involves
  them, test the responses clients actually hit: 401/403, validation errors
  and not-found.
- **Keep the layer small.** One test per acceptance scenario and nothing
  more. Edge cases and variations belong in the TDD unit/integration tests,
  which are faster and less flaky.

## Scenarios

The E2E tests are written against acceptance scenarios with stable ids
(e.g. `SC-01`). Each scenario has Given/When/Then and names the FR ids it
covers.

- If the ticket already has them, use them as written.
- If it has none, write them from the acceptance criteria and FR/NFR snapshot.
  Show them to the user and wait for confirmation before the test author starts.
- Every FR must be covered by at least one scenario. If an FR can't be
  expressed as a scenario, tell the user. Don't drop it silently.

## Separate test author (emulated)

The `e2e-writer` agent isn't built yet, so the run emulates it.

1. **Spawn the author before implementing.** Use a fresh subagent: the `Agent`
   tool with a non-fork type such as `general-purpose`. Never use `fork`,
   because a fork inherits the plan. Its prompt contains **only**:
   - the spec: ticket title and description, the FR/NFR snapshot and the
     confirmed scenarios;
   - the repo at the base commit, which is the run's branch before any
     implementation;
   - this section's rules, "Writing E2E tests that hold up", and the
     repo's stack guide if there is one (e.g. [encore-e2e.md](encore-e2e.md));
   - the names of the existing fakes and tapes, and how the E2E suite is run
     (`just e2e`).

   It never gets the plan, the plan review or any implementation notes. Tell
   it not to read the execution record.
2. **The author writes one E2E test per scenario** and commits them by
   themselves, with no other changes. Test-only support files the tests need
   (scenario fixtures, test setup data) may go in the same commit. Every file
   in that commit counts as an **E2E test file** from then on, except stub
   fakes (below).

   **Stub fakes.** A scenario may use an external service that has no fake
   on the base yet. Without one, its test would fail on setup, not on an
   assertion. In that case only, the author may add a **stub fake**: the
   smallest test-only stand-in that lets the test reach its assertion. It
   holds canned responses for the scenario and has no real logic. The author:
   - puts it in the red-proof commit;
   - lists it separately as a stub fake on the record;
   - says in a comment at the top of the file which boundary it stands in
     for.

   The stub can't replace an existing fake. If a fake exists but lacks
   behaviour the scenario needs, raise a `TEST_DISPUTE`.
3. **Red proof.** Run `just e2e` at that commit and read every test's
   failure:
   - Each scenario test must **fail on an assertion**, meaning the behaviour is
     missing. Setup errors don't count: a missing route, a broken fixture, an
     import error or a crash before the When step.
   - A test that fails on setup goes back to the author to fix before the red
     proof is recorded. This is not the dispute revision.
   - A test that **passes** on the base means either the scenario is already
     satisfied or the test is weak. Stop and tell the user.

   Once every test fails on an assertion, record that commit as the red proof:
   ```bash
   RED_PROOF_SHA=$(git rev-parse HEAD)
   ```
   Put the SHA, the list of E2E test files and each test's failure line on the
   record (`add_note`, plus `store_artifact` with
   `artifact_type: "summary_notes"` for the full output).
4. **Ownership.**
   - The implementer must not edit, delete, rename, skip or weaken any E2E
     test file.
   - The test author touches nothing except E2E test files and stub fakes.
   - The implementer owns stub fakes after the red proof. It may grow a stub
     into a real fake only test-first, through that boundary's boundary test
     (see below). The scenario's canned responses must stay true, or be
     corrected with evidence from the sandbox or tape.

### TEST_DISPUTE

If an E2E test looks wrong, stop and tell the user. Examples: it asserts
something the spec doesn't say, it can't pass without breaking another FR, or
it depends on a fake's behaviour that the boundary test shows is wrong. Send a
message headed `TEST_DISPUTE` that includes:
- the test file and its scenario id;
- the spec text it should express, quoted;
- what the test actually asserts, with the lines quoted;
- the evidence: failing output, the conflicting FR, or the boundary test result.

After the user agrees, the test author may revise that test **once**. Give the
same author (`SendMessage`) the dispute and nothing from the plan. The
revision is a separate commit that touches only E2E test files, and it becomes
the new `RED_PROOF_SHA`: re-run step 3 on the base plus that commit. If the
test is still disputed, stop. The user and you fix the spec together before
any more work.

## Baseline: before work starts

On the base, before the test author starts, run each command and keep each
result separately:

```bash
just e2e        # acceptance
just boundary   # validation
just verify     # lint, build, unit/integration
```

All three must pass on the base. If one fails, stop and report it, because
you can't tell new failures from old ones.

**Missing recipes:** if `e2e` or `boundary` doesn't exist in the Justfile,
ask the user before adding it. Justfiles are tier 2: never change one without
asking first.

## Implementation (TDD) and fix loop

- Implement each plan step with TDD: write a failing unit or integration test
  (red), make it pass with the smallest change (green), then refactor. Commit
  in small steps. Each step names the E2E scenario(s) it moves forward.
- After each step, run `just e2e` to see which scenarios now pass. Treat the
  red E2E tests as the outer target, not as a replacement for the inner
  tests.
- Build every boundary the diff touches test-first as well: write its boundary
  test (exact method, path, headers, body), then the client code. Use the same
  fakes and tapes the E2E tests use. If a fake has to change, its boundary
  test must prove the new behaviour matches the sandbox or tape. This
  includes turning a stub fake into a real one: write the boundary test
  first, then the fake. Never change a stub's responses just to make an E2E
  test pass.
- After each fix round, count the failing tests across `just e2e`,
  `just boundary` and the unit/integration suite, and log the count
  (`add_note`).
- **Keep going while each round lowers the failure count.** After **two
  rounds in a row with no drop**, or when the wall-clock budget runs out, stop.
  Show the user the failing tests with their output. Don't keep going, and
  don't touch the E2E tests.

## Verify (G3)

Run all three on the final SHA and report each result **separately** (command,
exit status, pass/fail counts):

| Command | Stage |
|---|---|
| `just e2e` | acceptance |
| `just boundary` | validation |
| `just verify` | lint, build, unit/integration (the TDD tests) |

All three must pass. Then the following checks are made and recorded. The
first is a command the producer runs. The `acceptance-verifier` makes the
rest, so the producer does not judge its own work (see
[verify-and-review.md](verify-and-review.md#the-requirement-audit)):

- [ ] `git diff "$RED_PROOF_SHA"..HEAD -- <E2E test files>` is empty. Stub
      fakes are excluded from this check.
- [ ] Every stub fake has become a real fake backed by a boundary test. Its
      diff since the red proof changes no scenario response without evidence
      from the sandbox or tape.
- [ ] Each E2E test really exercises its scenario: the same Given/When/Then,
      through the public entry point, with a real DB. It isn't weakened by
      looser assertions, skips, extra stubbing or a different entry point.
- [ ] New behaviour has the unit/integration tests TDD produced. E2E
      coverage alone doesn't count.
- [ ] Every boundary the diff touches has a boundary test that checks the
      exact request (method, path, headers, body).
- [ ] No production credentials appear in tests, tapes or config.

## Done means

- Every FR is covered by a **passing E2E test**. Record it with
  `evidence: [{ kind: "test", ref: "<scenario id>: <test name>" }]`.
- Every NFR has evidence at `demonstrated` or `tested`. Map the evidence
  levels onto `record_requirement_status` like this, and put the level in the
  evidence `note`:

  | Level | Meaning | Evidence `kind` |
  |---|---|---|
  | `tested` | an automated test checks it (E2E, boundary or unit) | `test` |
  | `demonstrated` | observed by running the real thing: a command, benchmark, request or log | `command` |
  | `asserted` | only claimed from reading the code or by hand | `code` / `manual` |

- Anything that rests only on `asserted` is **not done**. Record it as
  `partial` with the reason, and list it for the user in the final report and
  the PR description.
