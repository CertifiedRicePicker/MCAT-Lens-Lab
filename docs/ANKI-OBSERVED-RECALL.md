# Anki observed-recall analytics (synthetic only)

Status: experimental, pure analytics over synthetic review records. No live Anki
endpoint, collection, credentials, native UI, persistence, scheduler or FSRS work
is included. `AnkiLoopbackTransport` and its method allowlist are unchanged.
This code has not been run against a real Anki collection.

Source: `prototype/Sources/LensCore/AnkiObservedRecall.swift`.
Tests: `prototype/Tests/LensCoreTests/AnkiObservedRecallTests.swift`.
Algorithm version: `anki-observed-recall-v1`.

## 1. Verified upstream identities

### AnkiConnect v1 review contract

Pinned commit: `97979f0a0629fedca75748874742c481af98958a` (release 26.12.7.0).

- API documentation, `reviews.list`: https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/API_V1.md#reviewslist
- JSON schema: https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/api-v1.schema.json
- Review mapping: https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/plugin/services.py#L1167-L1175 (`review_record`) and https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/plugin/services.py#L1145-L1165 (`review_ids`)
- Signed interval conversion: https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/plugin/services.py#L122-L123

The v1 `Review` type has ten required fields. Only `rating` is nullable.

| v1 field | Definition and observed mapping |
| --- | --- |
| `id` | Positive integer string (`EntityId`). Upstream review mapping derives `answeredAt` from this review ID divided by 1000. |
| `cardId` | Positive integer string (`EntityId`). Must be a current card for `cardIds` filters. |
| `answeredAt` | RFC 3339 UTC timestamp string. Derived from the review ID, not from a separate answer-time column. |
| `rating` | `again` / `hard` / `good` / `easy` / `null`. Raw revlog ease 1-4 maps to those values in order; other ease values map to `null`. |
| `interval` | Object `{value: integer >= 0, unit: "seconds" | "days"}`. Raw signed revlog `ivl`: negative values map to seconds, zero/positive values to days. |
| `previousInterval` | Same interval shape as `interval`, using the pre-review interval (`lastIvl`). |
| `factor` | Object `{encoding, value >= 0}`. Read mapping emits the raw revlog factor with encoding `"unknown"`; the schema lists `legacySm2EasePermille`, `fsrsNormalizedDifficulty`, `unknown`. |
| `elapsedMs` | Integer milliseconds >= 0. Mapped from raw `revlog.time` without a read-side cap. Anki caps answer time at write time (default 60 s). |
| `kind` | `learning` / `review` / `relearning` / `filtered` / `manual` / `rescheduled`, mapped from raw revlog type 0-5. |
| `syncSequence` | Integer >= -1, mapped from raw `revlog.usn`. |

`reviews.list` behavior at the pinned commit:

- Parameters: `cardIds?`, `deck?` (`{id}` or `{name}`), `includeChildren=false`, `membership=current|home`, `afterId?` (exclusive), `includeManual=true`, `limit=100` (range 1...1000), `cursor?`, `session?`.
- `cardIds` and `deck` are mutually exclusive. Missing current cards return `notFound`.
- Deck filters use current card membership. Moved cards follow their current deck retroactively; historical deck membership is not available.
- `includeManual=false` removes both `manual` and `rescheduled` records.
- Ordering is ascending review ID. Cursors use a 10-minute snapshot; continuation can silently omit revlog rows that are no longer present.
- No selector reads revlog rows directly. Orphan revlog rows (deleted cards) are not returned by `cardIds` or deck selectors.
- Reads never create resources.
- Documented errors include `staleSession`, `staleCursor`, `collectionUnavailable`, `invalidParams`, `notFound`, `internalError`.
- An empty `cardIds` array is a schema hole; callers must not rely on a meaning for it.

Unresolved v1 ambiguities relevant to analytics:

- `answeredAt` is derived from the review ID. Declared selector order is review-ID order. Imported history or clock anomalies can break answer-time chronology, so the model sorts by `answeredAt` and then review ID instead of assuming input order.
- `factor.encoding` is always `"unknown"` in the read mapping. A cram `filtered` review (factor 0) cannot be reliably separated from an early non-cram `filtered` review (factor non-zero) through v1.
- Deleted-card attribution is unavailable from `reviews.list`. Only a separately supplied current-card set can scope the report.
- The timestamp precision actually carried by `answeredAt` after deriving it from the review ID was not validated against a live server in this assignment.

### Anki documented True Retention and actual 26.11 behavior

- Anki manual, True Retention table: https://docs.ankiweb.net/stats.html#true-retention-table
- Anki source, retention graph: https://github.com/ankitects/anki/blob/3bd448040c3dd432134fa2e0284dd9a703b0b726/rslib/src/stats/graphs/retention.rs (tag commit `3bd448040c3dd432134fa2e0284dd9a703b0b726`; the checked main branch had the same relevant code).
- Revlog kind/rating eligibility helpers (`has_rating_and_affects_scheduling`, cramming, review kinds): https://github.com/ankitects/anki/blob/3bd448040c3dd432134fa2e0284dd9a703b0b726/rslib/src/revlog/mod.rs

Documented True Retention behavior:

- Mature cards have an interval of 21 days or more.
- Only the first review of each card per day counts.
- Again is a failure; Hard, Good and Easy are passes.
- The manual paragraph does not specify event-kind eligibility (learning, relearning, filtered, manual, rescheduled).

Actual 26.11 retention-graph behavior (`retention.rs`):

- Eligible events need a rating and `has_rating_and_affects_scheduling()`, and either `kind == Review` or a pre-review interval of at least 1 day (`<= -86400` seconds or `>= 1` day).
- Maturity uses the pre-review SQL `lastIvl` with a raw comparison `< 21` days for young. A seconds-encoded negative prior interval therefore classifies as young.
- No first-review-per-card-per-day / `min(id)` deduplication is implemented in the checked source, although the manual documents it.
- Manual and rescheduled events have no rating and are excluded. Cram (filtered with factor 0) is excluded. Early non-cram filtered reviews with factor non-zero and a prior interval of at least 1 day can be included by Anki.
- Collection stats include orphan revlog rows; deck/search stats join current cards and exclude them. Moved cards follow current card membership.
- Trailing week/month spans are fixed 86,400-second spans anchored to the local rollover hour (default 4 AM). The answer-time cap happens at write time (default 60 s). Retention ignores time.
- A lapse is an Again on a card in the review state, which increments card lapses; relearning entries are generally not lapses.

## 2. Two explicit metric views

The report does not silently choose one definition. It returns both views with
metric definitions, window, numerator, denominator, unique-card count and elapsed
summary together in every `AnkiRecallMetric`.

### `firstPerCardPerDay` (documented behavior, operationalized)

- Eligible event: `kind == review` and a non-nil rating.
- Deduplication: first eligible event per `(cardID, local study day)` ordered by
  `(answeredAtMilliseconds, review id)`. Other review events on that card and day
  are excluded from recall and counted in
  `firstPerCardPerDaySuppressedEvents`.
- Maturity uses the semantic pre-review interval: valid `previousInterval` of at
  least 21 days (days unit `>= 21`, seconds unit `>= 1,814,400`) is mature; valid
  but shorter is young; missing or negative is maturity-unclassified.
- The manual's mature True Retention is the `mature` metric: numerator is rated
  first-per-day review events with Hard/Good/Easy; denominator is all rated
  first-per-day review events with a mature pre-review interval.
- The manual itself does not state kind eligibility or the exact day-boundary
  rule; this operationalization is explicit here.

### `anki2611RetentionGraph` (compatibility approximation)

- Eligible event: non-nil rating and kind `review`; or kind `learning` /
  `relearning` with a valid pre-review interval of at least 1 day.
- `filtered`, `manual` and `rescheduled` are excluded by kind, even when a
  record carries a rating and a long prior interval. This is deliberately
  conservative: v1 emits `factor.encoding == "unknown"`, so early non-cram
  filtered reviews that 26.11 might count cannot be identified reliably.
- No per-card-per-day deduplication, matching the checked 26.11 source.
- Compatibility maturity mirrors the raw signed comparison: days-encoded prior
  interval `>= 21` is mature; any valid seconds-encoded prior interval is young
  (negative raw values compare below 21); missing/negative is unclassified.
- This is a documented approximation, not a bit-exact reproduction of 26.11.
  In particular, a rated `filtered` event with a long prior interval diverges
  from real Anki if that event is non-cram.

Both views always report `all`, `mature`, `young` and `maturityUnclassified`,
and the maturity denominators sum to the all denominator.

## 3. Model and processing rules

`AnkiReviewRecord` stores optional analytic fields so missing or malformed data is
diagnosed instead of replaced with zero. The wire-decoding adapter is not part of
this assignment; it must validate v1 JSON and convert `answeredAt` to epoch
milliseconds.

Deterministic pipeline:

1. Reject records with review ID `<= 0` or card ID `<= 0`
   (`invalidIdentityRecords`).
2. Group by review ID. Byte-for-byte equal analytic records are collapsed to one
   (`exactDuplicateRecordsSuppressed`). Any group whose records differ in any
   stored field is excluded entirely (`conflictingReviewIDs`,
   `recordsInConflictingIDs`), and no record in that group favors another.
3. Reject missing or negative timestamps (`missingOrInvalidTimestampRecords`).
4. Apply the half-open window `[startMilliseconds, endMilliseconds)` in epoch
   milliseconds, start inclusive and end exclusive (`outOfWindowRecords`).
   Window filtering happens before first-per-day selection: an out-of-window
   review on the same card and study day does not suppress an in-window review.
5. If `currentCardIDs` is supplied, exclude records whose card is not in the set
   (`unattributedCardRecords`, `cardScopeApplied = true`). This is the explicit
   deleted/unattributed-card policy. `nil` keeps available orphan history and
   reports `cardScopeApplied = false`.
6. Sort accepted records by `(answeredAtMilliseconds, review id)`. Input order and
   duplicate-group dictionary order cannot change the result.
7. Count accepted records by kind (`learning`, `review`, `relearning`,
   `filtered`, `manual`, `rescheduled`, `missingKind`). These category counts
   include accepted events only; rejected records appear in diagnostics.
8. Build first-per-card-per-day recall, compatibility recall, lapses, elapsed
   summaries and diagnostics.

Other definitions:

- Study day: explicit time-zone identifier and rollover hour `0...23`. The local
  offset is taken at the event instant with `TimeZone.secondsFromGMT(for:)` and
  integer arithmetic is used, so DST spring-forward and fall-back do not shift
  events into different study days by accident. Host time zone is never used.
- Lapse: every accepted `kind == review` event with rating `again`, including
  same-day events suppressed from first-per-day recall. Learning and relearning
  Again events are not lapses. `lapses.definition` is
  `review-card-again-events-all-accepted-v1`; event count, unique-card count,
  window and semantic maturity split are reported together.
- Elapsed review time: sum and median of non-negative recorded `elapsedMs` values
  over the events included in a metric. Missing and negative values are excluded
  from the summary and counted separately; zero is a usable value. A sum overflow
  sets `totalOverflowed = true` and `totalMilliseconds = nil` without wrapping.
  No read-side cap is applied; upstream applies its answer-time cap at write time.
  `elapsedTime.definition` is
  `sum-and-median-recorded-elapsed-ms-in-included-events-v1`.
- Pass rate uses `Counts.rate` only. The report contains no Wilson interval
  property.
- Every metric carries its definition, window, numerator, denominator,
  unique-card count and elapsed summary.

## 4. Repeated-card dependence and deferral of intervals

A card contributes many reviews, so reviews within a card are dependent. A naive
binomial Wilson interval assumes independent trials and is not calibrated here.
The report exposes `uncertainty = .notEstimated(reason:)` with the repeated-card
dependence reason. No interval is displayed or implied.

Retained simulation: `docs/evidence/anki-02/repeated_card_dependence.py`
(log: `docs/evidence/anki-02/repeated-card-dependence.log`). It samples 300 cards per replicate and a
latent card recall probability from `Beta(3, 1.5)` (true mean `2/3`), then draws
`m` Bernoulli reviews per card with that same probability. It applies the same
Wilson 95% formula as `Counts.wilson95` to the pooled count over 2,000 seeded
replicates (seed `20261220`):

| Scenario | Pooled n | Naive Wilson coverage of 2/3 | Variance / binomial variance | Mean naive width |
| --- | ---: | ---: | ---: | ---: |
| 1 review/card, heterogeneous cards | 300 | 0.9635 | 0.993 | 0.105883 |
| 10 reviews/card, heterogeneous cards | 3000 | 0.7645 | 2.710 | 0.033692 |
| 10 reviews/card, constant probability 2/3 | 3000 | 0.9460 | 1.024 | 0.033711 |

With repeated reviews of heterogeneous cards, the pooled variance is about 2.7
times the binomial variance and naive 95% Wilson coverage falls to 76.45%. This
supports deferring intervals until a cluster-aware method is specified and
validated.

## 5. Known limitations and unresolved statistical questions

Limitations:

- Synthetic fixtures only. No live Anki collection, live endpoint, or exported
  real review history was used.
- The wire adapter is not implemented; malformed-field handling is defined for
  the analytic type, not for raw RFC 3339 JSON decoding.
- `anki2611RetentionGraph` is an approximation, not bit-exact parity with Anki
  26.11 (notably early non-cram filtered reviews).
- Semantic maturity and compatibility maturity intentionally differ for
  seconds-encoded negative legacy intervals.
- The checked Anki implementation does not match the manual on first-per-card-per-day
  deduplication; both definitions are exposed instead of reconciled into one.
- Performance is measured on one synthetic fixture and one machine; it is not a
  general performance claim.

Unresolved statistical and protocol questions:

- What is the correct dependence unit for intervals: card, card-day, or card plus
  time trend (within-card autocorrelation beyond a shared latent rate)?
- Which interval method should be used (cluster bootstrap, beta-binomial,
  sandwich/GEE, or Bayesian partial pooling), and what coverage target and
  minimum sample rule should gate display?
- How should deck/maturity composition differences and selection from deleted
  cards be handled before comparing cohorts?
- Should lapses and first-per-day recall be analyzed jointly, and how should
  same-day suppressed Again events weight a lapse rate denominator?
- How should early non-cram filtered reviews be identified once a future API or
  adapter exposes factor encoding reliably?
- Should `filtered` records be excluded from first-per-day recall in all cases?
  The current definition uses review-kind only, matching the operationalized
  review cohort, not filtered reviews.
- How should duplicate groups that differ only in opaque fields (`factorValue`,
  `syncSequence`) be resolved after adapter validation rules exist?
- How should `elapsedMs` outliers or upstream cap differences be summarized across
  long intervals?

## 6. Verification and retained evidence

Environment: Swift 6.4.4, arm64, macOS 27.4 (Darwin 27.3.0 reported by toolchain).
Base commit: `a9101c1c75b714fdd174609ef4a5d24ce41d00d2`.

Evidence log sanitization: the committed logs in `docs/evidence/anki-02/`
were sanitized for paths and terminal formatting. Temporary absolute checkout
paths were replaced with repository-relative `prototype/...` paths, and ANSI
terminal escape sequences were removed. Test outcomes, counts, measured values,
timestamps, and command results were not changed. The original raw logs are
preserved locally in the original candidate commit; this evidence package
contains the sanitized copies.

Commands and observed results:

- Pre-change baseline: `(cd prototype && swift test --disable-xctest -j 4)` ->
  140 tests in 7 suites passed. Log: `docs/evidence/anki-02/baseline-test.log`.
- After changes: same command -> 153 tests in 9 suites passed (all 140 existing
  tests plus 13 new tests in 2 new suites). Log:
  `docs/evidence/anki-02/final-test.log`.
- Synthetic fixture: 7,000 cards, 104,335 input records (104,274 unique review
  IDs, 61 exact duplicates), 98,000 first-per-day recall events (84,342 passes),
  103,903 compatibility-view events, 13,658 lapses.
- Release benchmark (`swift build -c release` in the retained evidence package
  `docs/evidence/anki-02/bench`, then `/usr/bin/time -l` on the built
  executable; log `docs/evidence/anki-02/benchmark-7000-release.log`):
  aggregation wall time after warmup = 62.179 ms, 58.929 ms, 58.533 ms for three
  runs; process real time 0.37 s; maximum resident set size 192,069,632 bytes;
  peak memory footprint 189,760,088 bytes. Fixture identity FNV-1a 64:
  `0ebdbf57e9a61ddf` (seed `0x5EEDA11CE002`). Process time and memory include
  fixture generation and four aggregation passes, not only one call.

The candidate and evidence are retained together in the isolated checkout
(`docs/evidence/anki-02/`) and as a local commit. No remote publication or merge
was done. See `docs/evidence/anki-02/README.md` for the evidence manifest and
reproduction commands.
