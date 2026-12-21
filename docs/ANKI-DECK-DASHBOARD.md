# Synthetic Anki deck scope and dashboard

Status: experimental, pure in-memory deck classification and dashboard projection
over generated fixtures. It performs no live Anki request, collection access,
persistence, schema change, planner edit, scheduling or FSRS work. The fixed live
endpoint and four-method transport allowlist are unchanged. No test or demo
contacts a real Anki collection.

Source: `prototype/Sources/LensCore/AnkiDeckDashboard.swift`.
Tests: `prototype/Tests/LensCoreTests/AnkiDeckDashboardTests.swift`.
Demo output: `(cd prototype && swift run LensDemo)` section 5.

## 1. Reuse and scope

The dashboard reuses accepted ANKI-02 observed-recall analytics and ANKI-03
review-history outcomes without adding a competing formula:

- Recall metrics are read from `AnkiObservedRecallReport` returned by
  `retrieveAnkiReviewHistory` or `aggregateAnkiObservedRecall`.
- Pass rates use the existing `AnkiRecallMetric.passRate` (`Counts.rate`).
- Retrieval status, study-day coverage, limitations, diagnostics and the
  UI-safe `disclosureSummary` come from `AnkiReviewHistoryResult`.
- Deck counts use the existing validated `AnkiDeckCounts` from `AnkiSnapshot`
  (`decks.getCounts` with `includeChildren=true`).
- No Wilson interval, FSRS predicted retrievability, desired retention, due
  forecast, study-time estimate or automatic planner change is added.

Everything is in memory. This Lab module does not change the native application;
native integration is maintained separately under its own authorization. It
remains synthetic-only and adds no live Anki path.

## 2. Deck classification

Each catalog deck has four explicit states:

| State | MCAT analytics | Eventual workload accounting |
| --- | --- | --- |
| `mcat` | Included | Eligible |
| `otherActive` | Excluded | Eligible |
| `ignoredInactive` | Excluded | Excluded |
| `unclassified` | Excluded, shown as needing classification | Excluded, shown as needing classification |

Classifications are keyed by stable positive `AnkiEntityID`, not by deck name.
They apply only to the catalog identity (profile, session, scheduler) they were
confirmed for. A draft is separate from the confirmed selection:

- Draft edits never change the dashboard's confirmed scope.
- `cancelDraft()` discards draft edits and restores the confirmed selection.
- `confirmDraft()` is the only operation that commits a draft and increments
  `confirmedRevision`.
- Before any confirmation, the dashboard state is `notConfirmed`; totals are
  absent, not zero.
- Unclassified decks are listed in `unclassifiedDeckIDs` and rows; their
  snapshots are never added to MCAT or workload totals.

## 3. Nested decks and no double counting

Anki counts are requested with `includeChildren=true`, so a parent deck's count
already includes its nested decks. Classification does not inherit:

- A classified deck whose nested decks are all classified the **same** way is
  counted once. Its nested decks are listed in `coveredNestedDecks` and are not
  added again.
- A classified deck with any nested deck that is **unclassified** or classified
  **differently** is excluded from totals and listed in
  `excludedOverlapAncestorDecks` / `overlaps`. Anki cannot separate its mixed
  nested cards from the parent count, so excluding it avoids silent attribution
  and double counting.
- Classified nested decks under an excluded ancestor are evaluated on their own.
- Catalog output is sorted by deck name and stable ID.

For example, selecting `MCAT`, `MCAT::Biology`, `MCAT::CARS` and
`MCAT::Chemistry` all as MCAT counts the `MCAT` parent total once (79 cards in
the fixture) and marks the three children covered. A missing classification on
`MCAT::CARS` excludes the `MCAT` parent and counts only the explicitly classified
children, with `mcatCardScope.isComplete == false`.

## 4. Catalog and collection changes

- **Rename:** the stable ID keeps its classification and name-based hierarchy is
  recomputed from the new catalog. Moving a deck out of a parent changes current
  coverage accordingly.
- **Deleted deck:** removed from the confirmed selection, draft, rows and totals.
  A `removedDeck` catalog change is reported.
- **New deck:** appears unclassified, never auto-classified, with a
  `discoveredDeck` notice.
- **Profile, session or scheduler change:** confirmed selection, draft and
  notices are invalidated; the status becomes
  `invalidatedProfileOrSessionChange` or `invalidatedSchedulerChange` and
  reconfirmation is required. A consistency failure during a read without a
  replacement identity uses `invalidatedCollectionChange` and
  `invalidateForCollectionIdentityChange()`, which clears selections and
  advances both revisions without inventing an identity. Snapshots from the
  previous identity are treated as unavailable.
- **Card movement:** resolved scope uses current deck names/membership and
  snapshots; historical deck membership is not available and is disclosed.
- Each catalog change increments `catalogRevision`. Snapshot states carry the
  `catalogRevision` under which they were collected; entries from another
  revision, including retained failure summaries, are evicted as unavailable.
  A moved or deleted nested deck therefore cannot combine an old parent count
  with a new child count. Same-catalog stale fallback is unchanged.

## 5. Snapshot and recall states

Snapshot freshness mirrors the existing native synthetic workload rule:

- `current(retrievedAt:)` while age is below `staleAfter` (default 300 s).
- `staleAged(retrievedAt:)` at or after the threshold.
- `staleRefreshFailed(retrievedAt:summary:)` when a refresh failed but a prior
  snapshot exists; counts remain visible only as stale.
- `unavailable(reason:)` when no snapshot exists, the deck ID does not match,
  the snapshot belongs to another collection identity, or its `catalogRevision`
  does not match the current catalog revision.

Card-scope totals:

- `freshCounts` is present only when every counted deck has a current snapshot
  and sums do not overflow. A confirmed deck with real zero counts yields a zero
  total, distinct from missing data.
- `lastKnownCounts` sums available snapshots (including stale ones) and is
  marked with `lastKnownIncludesStale` and `lastKnownIsPartial`.
- Excluded overlaps set `isComplete == false`.

Recall evidence is one of:

- `unavailable(reason:)` — no retrieval yet or explicit reason.
- `failed(summary:)` — safe failure text, no numeric output.
- `outOfDate(reason:lastKnown:)` — evidence is not confirmed, belongs to another
  collection session, its card selector does not match the bound current MCAT
  card IDs, the selection/catalog revision changed after retrieval, no MCAT
  deck is eligible in the resolved scope, the MCAT scope is incomplete because
  of a nested overlap, or the evidence is not bound to the resolved counted
  MCAT deck set.
- `available(view)` — the accepted report plus disclosure. Freshness is
  `current` or `staleAged`; incomplete retrieval is shown through the disclosure
  status and reasons.

The caller binds evidence with `AnkiRecallScopeBinding(confirmedRevision:
catalogRevision:cardIDs:mcatDeckIDs:)`. The adapter contract requires a `.cards`
selector covering the current MCAT card IDs and the resolved counted MCAT deck
ID set; `.allHistory`, a deck selector, a different card set, an empty or
overlap-incomplete MCAT scope or a different deck set is not shown as confirmed
MCAT recall. Matching revisions alone do not establish valid scope. The engine checks the selector,
revisions, session and resolved MCAT deck set against the caller-supplied
binding, but it cannot independently verify that those card IDs belong to the
confirmed MCAT decks (review history does not carry deck membership). Callers
must derive the card IDs and deck IDs from current confirmed scope; this is
reported as a fixed limitation.

**Evidence ownership.** The portable API accepts caller-supplied snapshots and
recall evidence. Keep all cached snapshots, revision counters and recall
bindings with the dashboard state that produced them, and discard them when a
state is recreated or diverges. A caller that imports evidence from another
state can reproduce incorrect totals or recall (for example, 133 total after a
moved-child revision collision, or 75% recall after state recreation with a
changed child). The demo uses one state. Future cross-state reuse needs stronger
binding to the full catalog or a state generation, with tests for changed
ancestor coverage; a generation still cannot certify card membership.

## 6. Fixed limitations

Every report includes UI-safe limitation strings: synthetic demo data only;
Anki remains authoritative and Lens is read-only; deck membership is current,
not historical; snapshot card counts are not study time, due forecasts or
workload minutes; observed recall is not FSRS predicted retrievability or
desired retention; repeated-card dependence prevents binomial intervals; nested
decks are not classified automatically; recall card IDs are caller-supplied
and their deck membership is not independently verified; no automatic planner
changes. Raw profile, session and review data are never placed in the report
text.

## 7. Verification and retained evidence

Environment: Apple Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic.

- Baseline at Lab main `1e9c06240140d46f583a31f651943b6c21917eb9`:
  `(cd prototype && swift test --disable-xctest -j 4)` -> 182 tests in 11
  suites passed.
- Original ANKI-05 candidate `4666fd5bc87632aac1a02e372e91824704006f71`:
  contributor-reported same command -> 194 tests in 12 suites passed (12 tests
  in `AnkiDeckDashboardTests`). This is the original implementation evidence;
  the retained logs below cover this candidate only.
- ANKI-05-FIX-01 correction candidate `52939e4c34bc8c91108866ec9e416ef0fd49e318`:
  contributor-reported same command -> 198 tests in 12 suites passed (16 tests
  in `AnkiDeckDashboardTests`: 12 original plus 4 correction regressions). This
  contributor result was not independently reproduced in full under the review
  sandbox.
- Independent sandboxed execution of the correction candidate: full suite
  registered 198 tests; **188 passed and 10 loopback bind failures** in 12
  suites. Rerun with `AnkiLoopbackQualificationTests` excluded: **187 passed**
  in 11 suites. The ten failures were ephemeral loopback listener bind denials
  in the existing Darwin socket suite, not dashboard projection failures.
- Focused `--filter AnkiDeckDashboardTests` -> 16 tests passed. No hosted Linux
  CI result is recorded for this prepared candidate; green public CI is required
  before publication.

The tests cover mixed MCAT/university/ignored/unclassified decks, explicit
confirmation, draft cancellation, parent/child same-class counting, mixed-class
and unclassified nested overlaps, stable identity across rename and hierarchy
change, catalog revision eviction for moved and deleted decks, collection
identity invalidation without a replacement identity, current-membership
snapshot changes, deleted and newly discovered decks, profile/session and
scheduler invalidation, empty catalog, zero versus unavailable counts, stale
and failed snapshots, count overflow, hand-calculated recall denominators and
sample counts, incomplete and stale recall evidence, recall scope binding for
empty or different MCAT selections, scope/session/revision mismatch, read-only
transport methods and deterministic ordering.

Retained logs `docs/evidence/anki-05/baseline-test.log` and
`docs/evidence/anki-05/final-test.log` are sanitized copies from the original
ANKI-05 candidate (`4666fd5bc87632aac1a02e372e91824704006f71`). They do not
contain FIX-01 correction results. The FIX-01 results above come from the
contributor report and independent review; no raw FIX-01 logs are retained in
this repository. See [the evidence index](evidence/anki-05/README.md).

## 8. Remaining live integration prerequisites

This module is synthetic-only and is not qualified for live Anki use. Before
live integration:

- Keep the fixed four-method transport allowlist (`api.describe`,
  `collection.get`, `decks.list`, `decks.getCounts`) and keep `reviews.list`
  disabled through the real transport. Do not contact a live Anki collection or
  wire live data into the dashboard without separate authorization.
- Restrict identity surfaces that can reconstruct profile or session
  identifiers, and sanitize raw API error payloads, catalog text and diagnostic
  descriptions at display and log boundaries.
- Obtain independently verified current card-to-deck membership before showing
  any numeric observed recall. Native observed recall remains unavailable.
  Review current-versus-historical membership, review-history pagination
  completeness and deleted-card limitations.
- Add a sequential-deck-read notice to the count presentation and correct
  overlap/membership wording before live use; deck reads may reflect different
  moments.
- Complete distributed add-on/runtime qualification and reconciliation, real
  session-rejection handling, and resolve or explicitly accept the Lab loopback
  sandbox verification limitation.
- Keep cached evidence with its producing state as described above; any future
  cross-state portable reuse requires stronger binding to the full catalog or a
  state generation, plus tests for changed ancestor coverage.
