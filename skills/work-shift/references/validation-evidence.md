# Validation evidence

Passing tests show the code agrees with its tests. Validation evidence shows
the requester that the change works as expected: the real requests sent to the
running backend and what came back, or screenshots and video of the real UI.
It is part of verification, not an extra. A run that changes an API or a UI is
not verified until its evidence is captured.

## When it applies

| The diff changes | Capture |
|---|---|
| A backend API: an HTTP/RPC endpoint, its request or response shape, status codes, auth, validation, or an API's side effects | The requests made and the responses received ([API exchanges](#api-exchanges)) |
| Frontend or browser behaviour: a page, component, layout, flow, or client-side validation | Screenshots, plus a video or GIF for anything with interaction or motion ([Screenshots and video](#screenshots-and-video)) |
| Both | Both |
| Neither (internal refactor, library, job, tooling) | Nothing. Write `Validation evidence: not applicable — <reason>` in the report and the PR description |

For a CLI change, the command and its output play the same role as an API
exchange. Capture them the same way.

If the environment cannot run the service or a browser, never skip the
evidence silently. Say what could not be captured and why, in the report and
in the PR description. In a watched run or a work shift, ask the user first. In
a night shift, `add_note` it and list it under ISSUES ENCOUNTERED.

## API exchanges

Run the service locally the same way a client would reach it (for example
`encore run`, `npm run dev`, `uvicorn …`), with test data and
[every external service mocked](#external-services-always-mocked). Never use
production data or credentials. Then send real requests, with `curl -i` or an
equivalent that shows the status line and headers.

For every endpoint the diff adds or changes, capture at least:
- the happy path for each FR it serves;
- one rejected request (validation error, missing auth, or not found), when
  the ticket defines that behaviour;
- a follow-up read that shows a side effect, when the endpoint writes
  something (for example a `GET` after the `POST`).

### External services: always mocked

Every external service the code path calls is replaced by a local mock that
records each request it receives. This covers third-party APIs, LLM
providers, email and SMS senders, webhooks, payment providers, CRMs and
outreach tools, and remote storage. Evidence runs never reach the real
service, and not its sandbox either. The mock is what lets you see and show
exactly what the service sends out.

- Reuse the project's existing fakes or tapes (the ones the E2E tests use)
  when they can log what they receive. Otherwise start a local mock server
  and point the service at it through its base-URL config or environment
  variable. Any recording mock works: WireMock, `mockttp`, MSW, `respx` /
  `responses`, or a short script that writes each request (method, path,
  headers, body) to `$EVIDENCE_DIR/outbound.jsonl` and returns a canned
  response.
- Take canned responses from the provider's documented response shape or an
  existing tape, and name the source in the evidence.
- Before you capture anything, confirm that no request leaves for a real host.
  Check the configured base URLs, and check that the mock's log grows when
  you call the endpoint. A request that reaches a real external service is a
  failed run: stop, fix the configuration, and start the capture again.
- Show what the service sent. Under each inbound exchange, list the outbound
  requests the mock recorded and the response it returned. When the ticket
  says no call should go out (for example on a validation error), show that
  the mock recorded none.

Record each exchange in this format, numbered in the order sent:

````markdown
#### 1. FR-001 — create a saved search (happy path)

```http
POST /v1/searches HTTP/1.1
Host: localhost:4000
Authorization: Bearer <redacted>
Content-Type: application/json

{"name": "SaaS DACH", "filters": {"sector": "saas", "country": ["DE", "AT"]}}
```

```http
HTTP/1.1 201 Created
Content-Type: application/json

{"id": "srch_TEST_7f3c", "name": "SaaS DACH", "createdAt": "2026-12-03T10:15:02Z"}
```

Outbound calls recorded by the mocks (1):

```http
POST /v2/companies/search HTTP/1.1
Host: crm-mock.localhost:9100        # mock for the CRM API
Authorization: Bearer <redacted>
Content-Type: application/json

{"sector": "saas", "countries": ["DE", "AT"], "limit": 100}
```

```http
HTTP/1.1 200 OK                      # canned: tapes/crm/search-saas.json

{"total": 2, "items": [ … 2 items … ]}
```

Expected: `201` and the new id; one CRM search with the mapped filters. ✅ Matches.
````

Rules:
- Label each exchange with the FR/NFR id or scenario id it demonstrates, and
  end it with one line: what was expected, and whether it matched. The
  expectation covers the outbound calls too: which service, how many calls,
  and the payload that the mapping should produce.
- Include every outbound call the mocks recorded during the exchange, or
  write `Outbound calls recorded by the mocks: none`.
- Copy the request and response from real output. Never write or edit a
  response by hand. If a response is not what the ticket expects, that is a
  failed check: fix the code, or record the requirement as `unmet`.
- Redact secrets and personal data before the exchange leaves your
  terminal. Replace tokens, cookies, API keys, passwords and real people's
  names or emails with `<redacted>`. Keep only the headers that matter to the
  behaviour (`Content-Type`, `Location`, auth challenges, rate-limit headers).
- Keep bodies readable. Pretty-print JSON. For a body longer than about 40
  lines, keep the part that proves the behaviour and mark the cut with
  `… <N> more items`.
- Save the full, untruncated exchanges to a file outside the repo (for
  example `$EVIDENCE_DIR/api-exchanges.md`, with
  `EVIDENCE_DIR=$(mktemp -d)`). Never commit evidence to the feature branch.

## Screenshots and video

Drive the real UI in a browser against the locally running app, with test data.
Use whatever browser automation is available: Playwright (`page.screenshot`,
`recordVideo` on the browser context), the session's browser or preview tools,
or the project's own E2E runner.

External services are mocked here as well. Run the backend with the mocks from
[External services: always mocked](#external-services-always-mocked). If the
browser itself calls a third-party service (analytics, maps, payments,
auth), intercept those calls (for example with Playwright's `page.route`),
answer them from a fixture, and list the recorded requests next to the
screenshots, as for API exchanges.

Capture:
- one screenshot per changed state that a requirement describes (the empty,
  loaded, error and success states that the change touches), named after the
  requirement, for example `fr-002-empty-state.png`;
- a before and after pair when the change alters an existing screen;
- a short video for any flow with interaction, motion or several steps.
  GitHub renders a GIF inline, so convert a short clip when it helps:
  `ffmpeg -i flow.webm -vf "fps=10,scale=960:-1" fr-003-flow.gif`.
- the viewport sizes the ticket mentions. If it mentions none and the change
  is layout work, add a phone-width screenshot.

Crop or blur anything sensitive, and use test accounts so that no real
customer data is visible. Save everything to `$EVIDENCE_DIR`, not the repo.

### Getting images into a PR

A PR description can only show images that have a URL. Upload them in the
first way that works:
1. An upload tool in the session, for example Linear's file upload. Use the
   URL it returns.
2. A dedicated evidence branch, never the feature branch:

   ```bash
   EVID_BRANCH="evidence/$BRANCH"
   EVID_WT=$(mktemp -d)
   git worktree add --detach "$EVID_WT"
   (
     cd "$EVID_WT"
     git checkout -q --orphan "$EVID_BRANCH"
     git rm -rfq .
     cp "$EVIDENCE_DIR"/*.{png,gif,mp4,webm} . 2>/dev/null
     git add -A && git commit -qm "evidence: $BRANCH"
     git push -q -u origin "$EVID_BRANCH"
     git rev-parse HEAD
   )
   git worktree remove --force "$EVID_WT"
   ```

   Link each file pinned to that commit:
   `![FR-002 empty state](https://github.com/<owner>/<repo>/blob/<sha>/fr-002-empty-state.png?raw=true)`.
   A video that GitHub does not play inline is a plain link.
3. If neither works, list the local file paths, say plainly that the images
   are not uploaded, and ask the user to drag them into the PR.

## Where the evidence goes

Evidence that only sits in a file has not reached the requester. Put it in
all of these:

1. **Your final response** to the user (the report, morning report or
   handoff). Include the exchanges and images inline. When there are many,
   show the most important ones in full, and give the path to the rest.
2. **The PR description**, under `## Validation evidence`, whenever a PR is
   created, by you or later by a human from your branch. Put long sections
   inside `<details>` so the description stays readable. GitHub caps a PR body
   at 65,536 characters. If the evidence would exceed that, put the rest in a
   PR comment and link it.
3. **The Night Shift execution**: `store_artifact` with
   `artifact_type: "summary_notes"` and the full evidence markdown, and a
   `Validation evidence` section in `summary_html`. Embed images in
   `summary_html` only by an uploaded URL. It has no access to local files.
4. **The requirement records**: add an evidence entry to the
   `record_requirement_status` call of each requirement an exchange or
   screenshot demonstrates, for example
   `{ kind: "command", ref: "POST /v1/searches → 201", note: "validation evidence #1" }`.

PR description section:

````markdown
## Validation evidence

Recorded against the locally running service at <commit sha>, with test data.

<details><summary>API: 4 exchanges (FR-001, FR-002, NFR-001)</summary>

#### 1. FR-001 — create a saved search (happy path)
…exchanges in the format above…

</details>

### UI
![FR-002 empty state](<url>)
[FR-003 flow video](<url>)
````

Capture the evidence again whenever a later fix changes the behaviour it
shows, before the final push. Evidence from an older commit does not prove
the code that ships.
