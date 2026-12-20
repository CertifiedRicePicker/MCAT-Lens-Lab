# Anki review-history protocol adapter (synthetic only)

Status: experimental, fixture-only protocol adapter. It performs no live Anki
request, collection access, persistence, native UI, background polling or
scheduling work. The fixed live endpoint and live method allowlist are
unchanged; `reviews.list` is not enabled through the real transport. This code
has not been run against a real Anki collection.

Source: `prototype/Sources/LensCore/AnkiReviewHistory.swift`.
Tests: `prototype/Tests/LensCoreTests/AnkiReviewHistoryTests.swift`,
`prototype/Tests/LensCoreTests/AnkiLoopbackQualificationTests.swift`.
Retained evidence: `docs/evidence/anki-03/` and `docs/evidence/anki-04/`.

## 1. Verified upstream identities

AnkiConnect: `FooSoft/anki-connect` at
`97979f0a0629fedca75748874742c481af98958a` (release 26.12.7.0).

Inspected files:

- `API_V1.md` (`reviews.list`, `reviews.getLatestId`, `collection.get`).
- `api-v1.schema.json` (`Review`, `ReviewPage`, `Collection`, error envelope,
  selector and pagination parameter constraints).
- `plugin/services.py` (review record mapping, review IDs, signed interval
  conversion, timestamp derivation from the review ID).
- `plugin/runtime.py` (session binding, cursor snapshots, page slicing and
  omission of removed revlog rows).
- `plugin/protocol.py`, `plugin/web.py`, `plugin/config.json`,
  `plugin/compat.py` (JSON-RPC envelope, error mapping, limits and config).

Anki: `ankitects/anki` at
`3bd448040c3dd432134fa2e0284dd9a703b0b726`.

Inspected files:

- `rslib/src/stats/graphs/retention.rs` (26.11 retention definitions).
- `rslib/src/revlog/mod.rs` (review kinds, rating and lapse behavior).

No upstream implementation code was copied.

## 2. Protocol surface

The adapter uses only two methods through the injected
`AnkiReviewHistoryTransport` (`AnkiAsyncTransport`):

1. `collection.get` with empty params, to read `profile`, `session` and
   `scheduler`.
2. `reviews.list` with the pinned session, selector, `includeManual = true`,
   bounded `limit` and optional `cursor`.

`reviews.getLatestId` was inspected but is not used: the maximum review ID
does not establish snapshot completeness or remove cursor-omission limits.
Requests use JSON-RPC 2.0 with sequential integer IDs starting at 1. Responses
must match the request ID and carry exactly one of a non-null `result` or an
`error`.

The adapter never sends `afterId` and never sets `includeManual = false`.

## 3. Strict decoding and conflict handling

`Review` objects must contain exactly the ten schema fields: `id`, `cardId`,
`answeredAt`, `rating`, `interval`, `previousInterval`, `factor`, `elapsedMs`,
`kind`, `syncSequence`. Missing fields, unknown fields, wrong types, fractional
numbers where integers are required, out-of-range values and unsupported enums
fail the retrieval.

- `id` and `cardId` must be canonical positive `AnkiEntityID` strings
  (`1...Int64.max`, no sign or leading zero).
- `rating` is `again`, `hard`, `good`, `easy` or `null`.
- `interval` and `previousInterval` are `{value >= 0, unit: "seconds" | "days"}`.
- `factor` is `{encoding: "legacySm2EasePermille" | "fsrsNormalizedDifficulty" |
  "unknown", value >= 0}`. Reads currently emit `unknown`, but all schema
  encodings decode; encoding differences count as record conflicts.
- `elapsedMs >= 0`; `syncSequence >= -1`; `kind` is one of `learning`,
  `review`, `relearning`, `filtered`, `manual`, `rescheduled`.

`answeredAt` is validated against the pinned read mapping: the timestamp is
derived as `timestamp(id / 1000, timespec="milliseconds")`, so the adapter
accepts only the exact 24-character UTC shape `YYYY-MM-DDTHH:MM:SS.sssZ`, rejects
leap seconds, invalid calendar dates, offsets, extra or missing fractional
digits and lowercase suffixes, and requires the parsed epoch milliseconds to
equal the review `id`. No malformed value is defaulted or substituted.

Collection identity requires exactly `{profile, session, scheduler}`, non-empty
profile and session, and scheduler `sm2` or `fsrs`. Page results require exactly
`{items, nextCursor}`; `nextCursor` is `null` or a non-empty string, and a page
holds at most the requested `limit`.

Exact duplicate review IDs with identical decoded records are preserved in
`records` in upstream page order and suppressed by ANKI-02 analytics
(`exactDuplicateRecordsSuppressed`). Any same-ID record that differs in any
analytic field or factor encoding fails with
`conflictingReviewIdentity(reviewID:firstPage:duplicatePage:)`, including within
one page. Malformed duplicates therefore cannot produce a successful report.

Error envelopes are validated strictly: `code` and non-empty `message`, optional
object `data` with required `type` and optional object `details` and boolean
`retryable`. Codes `1001...1016` require `data.type`; when a code is known its
`data.type` must match the pinned mapping.

Classification (internal diagnostic classification; the public
`AnkiReviewHistoryError` is a struct exposing only a fixed safe `summary` and
`localizedDescription`, with raw upstream messages/cursors kept internal):

- `1004 collectionUnavailable` and `1006 unsupportedCapability` map to the
  unavailable diagnostic.
- `1005 staleSession`, `1014 staleCursor` and all other API errors map to
  stale-session, stale-cursor or API-error diagnostics.
- Malformed envelopes, response ID mismatches and malformed payloads map to the
  matching malformed collection/page/review diagnostic.
- `CancellationError` and arbitrary injected transport errors propagate
  unchanged. Timeout maps to the timeout diagnostic.
- No failure returns a partial result.

## 4. Pagination, session and limits

The collection session read once is bound to every `reviews.list` request.
Responses must carry sequential request IDs. Continuation validation rejects:

- a cursor already seen in the operation (including cycles),
- a final page with no records after page 1, or an empty non-final page,
- a page that adds no new review IDs,
- a non-final page with fewer records than the requested page size; this is
  counted in `detectedOmittedRowPages` and marks retrieval incomplete because
  the pinned runtime slices full snapshot ID pages and filters removed rows,
- more items than the requested limit, malformed next cursors, or malformed
  continuation responses.

Default policy (`AnkiReviewHistoryPolicy.standard`):

| Limit | Value | Rationale |
| --- | ---: | --- |
| `pageSize` | 1,000 | Pinned upstream maximum. |
| `maxPages` | 1,000 | 1,000 pages of 1,000 rows match the snapshot cap. |
| `maxRecords` | 1,000,000 | Pinned snapshot ID capacity. |
| `maxResponseBytes` | 4 MiB | Generous for 1,000 review records (measured pages are about 267-276 KB, ~15x headroom) while bounding each response. |
| `maxElapsed` | 60 s | Well below the 600 s cursor lifetime and above the measured 140,000-record retrieval time (4.94 s); see evidence for the 1,000,000-record extrapolation caveat. |

Initialization rejects bounds outside these ranges and deadlines over 600
seconds. The adapter byte cap is checked after the injected transport returns
`Data`; a transport can allocate a response before the adapter can reject its
size. The production loopback transport enforces its own configured cap during
receipt and was synthetically qualified on macOS (see `docs/evidence/anki-04/`);
its public default cap is 1 MiB, while this adapter default is 4 MiB, so future
live integration must select compatible caps. The whole-operation deadline
races the retrieval and returns `.failed(.timeout)` (or propagates cancellation)
without waiting for an uncooperative transport task; cancellation is requested
best-effort, and such a transport task can keep running in the background if it
ignores cancellation.

## 5. Selectors, status and analytics mapping

Selectors:

- `.allHistory`: no `cardIds` or `deck`; analytics use `currentCardIDs = nil`.
- `.cards([AnkiEntityID])`: non-empty, duplicate-free ordered IDs; analytics
  scope accepted records to `currentCardIDs`.
- `.deck(reference, includeChildren, membership)`: deck ID or non-empty name,
  `membership` limited to `current` or `home`; no historical membership exists
  upstream. Analytics run without a card scope.

Empty `cardIds` and empty deck names are rejected before any transport call.
`includeManual = true` is always sent so `manual` and `rescheduled` rows are not
silently removed.

The result exposes:

- `status`: `.complete` means no detectable incompleteness or selector
  limitation was found for the request; snapshot consistency is still not
  established and remains disclosed in `limitations`. Otherwise
  `.incomplete(reasons:)` with `currentDeckMembershipNotHistorical` for deck
  selectors, `partialStudyDayWindow` when the window does not align to study-day
  boundaries, and `upstreamCursorOmittedRowsDetected` for short non-final pages.
- `studyDayCoverage`: `.completeStudyDays` or `.partialStudyDays`, computed with
  the same integer, DST-safe local-day rule used by ANKI-02.
- `limitations`: `cursorSnapshotMayOmitRemovedRows`,
  `snapshotConsistencyNotEstablished`, plus
  `currentDeckMembershipIsRetroactive` and
  `deletedCardHistoryUnavailableForCardAndDeckSelectors` for deck selectors or
  the deleted-card limitation for card selectors.
- validated `records` (upstream page order, including exact duplicates),
  diagnostics and the accepted `AnkiObservedRecallReport`.

Collection `profile` and `session` values are internal diagnostics and are not
public result properties. For future UI integration, `disclosureSummary` and
standard string descriptions provide UI-safe text that never echoes raw
upstream messages, cursors, profile/session identifiers, or review rows, and
always state the snapshot limitations rather than claiming complete snapshot
consistency. `AnkiReviewHistoryError` and `AnkiSnapshotError` are public
structs exposing only fixed safe `summary`/localized/string descriptions; raw
upstream messages, cursors and diagnostic payloads are internal. `AnkiHTTPError`
uses the same fixed safe description pattern.

Each decoded row maps into the existing `AnkiReviewRecord`. The accepted
`aggregateAnkiObservedRecall` applies window-first semantics (half-open
`[start, end)` in epoch milliseconds), card scope, first-per-card-per-study-day
recall, lapses, elapsed summaries and diagnostics. `firstPerCardPerDay` uses
complete study-day windows or is explicitly labeled `partialStudyDays`;
`anki2611RetentionGraph` remains the documented compatibility approximation.
No Wilson interval, clustered inference, FSRS prediction, second scheduler or
persistence is added.

## 6. Confirmed limitations and risks

- Synthetic fixtures only; upstream interaction is verified from pinned source
  and schema, not from a live server.
- The API cannot establish snapshot consistency. Cursor continuation may omit
  revlog rows removed before reads; short non-final pages are detected, but
  omissions from the final page cannot be observed. Deleted-card history is not
  available to card or deck selectors, and deck membership is current, not
  historical.
- `reviews.list` documentation omits `busy` (`1010`), but the runtime page path
  can emit it; it is surfaced as `.failed(.apiError)`.
- An empty `cardIds` array is an upstream schema hole and is rejected.
- The release benchmark shows decoding and pagination dominate retrieval time
  for the synthetic 28,000-record workload compared with aggregation. This is
  recorded, not optimized, in this candidate; default limits still bound the
  operation, and no performance target was specified.
- The response byte cap cannot prevent a malicious or faulty injected transport
  from allocating an oversized response before returning it. A transport that
  ignores cancellation can leave a detached retrieval task running after a
  timeout or cancellation has already returned to the caller.
- Strict `id`/`answeredAt` equality matches the pinned renderer for realistic
  epochs. At extreme far-future IDs the pinned Python float timestamp rendering
  can round differently, in which case the adapter conservatively rejects the
  record instead of substituting a timestamp.
- macOS loopback qualification verifies redirect decline, the hardened empty
  proxy dictionary, fixed literal loopback destination, cancellation/timeout
  connection cleanup, receipt-time response caps and partial/stalled/oversized
  responses. It does not change system proxy settings or test a live Anki
  listener; Linux proxy isolation remains unestablished.
- The duplicated integer study-day helper (`studyDayIndex`/`floorDiv`) is
  identical in `AnkiObservedRecall.swift` and `AnkiReviewHistory.swift`. Existing
  spring-forward and repeated fall-back-hour tests, plus adapter boundary
  coverage for both the 23-hour spring-forward and 25-hour fall-back days, show
  no consequential DST defect; consolidation is deferred to consolidated review.
- The 1,000,000-record default ceiling is a safety bound. A 140,000-record
  synthetic history retrieves in 4.94 s; linear extrapolation to 1,000,000
  records is about 35 s with ~2.4 GB conservative two-live-result process RSS,
  which leaves limited fanless thermal margin under the 60 s deadline. Decode
  cost dominates (~98.9% of retrieval) and was not optimized.
- Live compatibility with a running Anki instance and the distributed add-on
  remains unverified.

## 7. Verification and retained evidence

Environment: Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic.

- Baseline: `(cd prototype && swift test --disable-xctest -j 4)` -> 153 tests
  in 9 suites passed.
- Final: same command -> 165 tests in 10 suites passed (153 existing tests plus
  12 new tests in `AnkiReviewHistoryTests`).
- Representative synthetic history: 7,000 cards, 28,000 records, 28 pages of
  1,000 records, 28,000 first-per-day reviews (21,000 passes), 10,500/14,000
  mature and 10,500/14,000 young, 7,000 lapses.
- Release benchmark on that fixture: fixture generation about 107.1 ms, full
  retrieval about 932-938 ms, aggregation-only about 10.5-10.9 ms, derived
  decode/pagination estimate about 921-927 ms; process real time 4.02 s,
  maximum resident set size 75,218,944 bytes. See
  `docs/evidence/anki-03/README.md` for the exact log and reproduction commands.

Evidence logs in `docs/evidence/anki-03/` were sanitized for paths and terminal
formatting as described in the evidence manifest. No raw unsanitized log is
tracked.

ANKI-04 synthetic macOS qualification (base main
`135c09519379865571d3e66e8f44ecd1f61c39f4`): baseline 167 tests in 10 suites;
final 182 tests in 11 suites; focused loopback qualification 11 tests in 1
suite. A 7,000-card benchmark reproduced the retained FNV-1a fixture hash
`0c309725027a3eb9` (retrieval ~965-969 ms, aggregation ~10.7 ms, max RSS
76.3 MB); a 35,000-card/140,000-record benchmark retrieved in 4.94 s with
aggregation 54.9 ms and max RSS 338.6 MB. See `docs/evidence/anki-04/README.md`
for commands, sanitized logs and limitations. Logs in `docs/evidence/anki-04/`
use the same sanitization and retain no raw paths or terminal escapes.
