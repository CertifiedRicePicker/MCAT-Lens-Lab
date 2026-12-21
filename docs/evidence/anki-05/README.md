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
