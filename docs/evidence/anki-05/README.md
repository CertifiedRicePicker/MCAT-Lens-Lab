# ANKI-05 retained evidence

Synthetic-only deck classification and dashboard projection candidate in the
isolated Lab worktree. Base main commit:
`1e9c06240140d46f583a31f651943b6c21917eb9` (tree
`f2c6401284669cdbced2f8eca3f13a98d5ce6c77`).

Environment: Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic. No live
Anki instance, real profile, collection, credentials or personal data were used.
No persistent configuration or planner change was made.

## Files

- `baseline-test.log`: pre-change portable test run at Lab main, 182 tests in 11
  suites passed.
- `final-test.log`: post-change portable test run, 194 tests in 12 suites passed
  (182 existing tests plus 12 new tests in `AnkiDeckDashboardTests`).

Build paths were sanitized to `<workspace>/`. Test output contains only
synthetic fixture data.
