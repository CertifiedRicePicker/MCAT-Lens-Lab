# ANKI-05 retained evidence

Synthetic-only deck classification and dashboard projection candidates in the
isolated Lab worktree. Base main commit:
`1e9c06240140d46f583a31f651943b6c21917eb9` (tree
`f2c6401284669cdbced2f8eca3f13a98d5ce6c77`).

Candidate commits:

- ANKI-05 implementation: `4666fd5bc87632aac1a02e372e91824704006f71`
  (tree `d87f1199665ceb20d794f9e1e4c42bd56a80150e`).
- ANKI-05-FIX-01 correction: `52939e4c34bc8c91108866ec9e416ef0fd49e318`
  (tree `489a54f7929d9ed4bcd539255e6bb77245d4a5b0`).

Environment: Apple Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic.
No live Anki instance, real profile, collection, credentials or personal data
were used. No persistent configuration or planner change was made.

## Files

- `baseline-test.log`: pre-change portable test run at Lab main, 182 tests in 11
  suites passed.
- `final-test.log`: post-change portable test run for the original ANKI-05
  candidate, 194 tests in 12 suites passed (182 existing tests plus 12 new tests
  in `AnkiDeckDashboardTests`).

Build paths were sanitized to `<workspace>/`. Test output contains only
synthetic fixture data.

## FIX-01 verification

The retained logs above cover only the original ANKI-05 implementation. They do
not include FIX-01 correction results. The contributor reported that FIX-01
passed 198 tests in 12 suites on macOS. Independent sandboxed execution
registered 198 tests and recorded 188 passed and 10 loopback bind failures in
12 suites; excluding `AnkiLoopbackQualificationTests`, 187 passed. The focused
dashboard suite passed 16 tests. See
[the dashboard documentation](../../ANKI-DECK-DASHBOARD.md) for limitations,
including portable evidence ownership and synthetic-only scope.

## Runtime engineering compatibility acceptance

The accepted ANKI-RUNTIME Part A compatibility correction is Lab commit
`37e6a6c3f1d2d272fca3c9118854afe5cbb2c34d` (tree
`ce6052bf45fb51b2234179725a44a0ec7cf5729c`, parent
`41d6ab30095d0dc0ba0292df3eadcd132f1c3760`). It changes only
`prototype/Sources/LensCore/AnkiSnapshot.swift` and
`prototype/Tests/LensCoreTests/AnkiSnapshotTests.swift`. It maps AnkiConnect
error code 1005 to `AnkiSnapshotError.staleSession` during snapshot decoding
and exposes `requiresCollectionIdentityInvalidation` for stale-session and
collection-changed errors without exposing raw diagnostic text.

Independent private acceptance of the runtime engineering candidate verified
this shared source. The portable Swift suite passed 165 tests (161 LensCore
tests in nine suites plus 4 private probe tests); focused snapshot tests passed
46 and loopback transport tests passed 17. The separate private qualification
tooling passed 22 Python tests independently. That private tooling, its
protected custody details and live runtime access are not transferred to this
public repository. No broad tests were rerun for the documentation-only
integration branch.

This remains synthetic-only. Actual Anki launch, live API requests, collection
creation, add-on retrieval or installation, personal activation and release
remain on HOLD. Earlier independent-sandbox loopback bind denials were
environmental; no source change was made for them, and live runtime behaviour
remains unverified.
