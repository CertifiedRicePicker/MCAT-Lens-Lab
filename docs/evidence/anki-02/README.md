# ANKI-02 retained evidence

This directory is retained with the FREEBUFF-ANKI-02 candidate commit in the
isolated checkout. Base commit: `a9101c1c75b714fdd174609ef4a5d24ce41d00d2`.

Environment: Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic.

## Files

- `baseline-test.log`: pre-change full test run showing 140 tests in 7 suites passed.
- `final-test.log`: post-change full test run showing 153 tests in 9 suites passed
  (the 140 existing tests plus 13 new tests in 2 new suites).
- `repeated_card_dependence.py`: deterministic repeated-card dependence simulation.
- `repeated-card-dependence.log`: output used for the Wilson-interval deferral.
- `benchmark-7000-release.log`: release run on the 7,000-card synthetic history.
- `bench/`: local Swift package that depends on `../../../../prototype` and
  generates the 7,000-card fixture for the benchmark.

## Sanitization disclosure

The committed logs were sanitized for paths and terminal formatting. Temporary
absolute checkout paths were replaced with repository-relative `prototype/...`
paths, and ANSI escape sequences were removed from the baseline log. Test
counts, outcomes, timings, measurements, and reproduction commands were not
changed. The original raw logs are preserved locally in the original candidate
commit; this evidence package contains the sanitized copies.

## Reproduction commands

From the repository root:

```sh
(cd prototype && swift test --disable-xctest -j 4)
python3 docs/evidence/anki-02/repeated_card_dependence.py
(cd docs/evidence/anki-02/bench && swift build -c release)
/usr/bin/time -l docs/evidence/anki-02/bench/.build/release/RecallBench
```

Fixture identity: seed `0x5EEDA11CE002`, 7,000 cards, 104,335 input records,
104,274 unique review IDs, 61 exact duplicates, FNV-1a 64 hash
`0ebdbf57e9a61ddf`. The unit test suite pins the same counts and analytic totals.
