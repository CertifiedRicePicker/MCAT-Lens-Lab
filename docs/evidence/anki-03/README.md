# ANKI-03 retained evidence

This directory is retained with the FREEBUFF-ANKI-03 candidate commit in the
isolated checkout. Base commit:
`47db4a0eae0728bcdb8022953de8e775457bc125` (tree
`cc4256ffd1cec2ce1e90953e599afd0b0318e8ec`).

Environment: Swift 6.4.4, arm64, macOS 27.4. All fixtures are synthetic. No
live Anki request, real collection, credentials or personal data were used.

## Files

- `baseline-test.log`: pre-change full test run showing 153 tests in 9 suites
  passed.
- `final-test.log`: post-change full test run showing 165 tests in 10 suites
  passed (the 153 existing tests plus 12 new tests in 1 new suite).
- `benchmark-7000-release.log`: release benchmark over a synthetic 7,000-card,
  28,000-record history decoded through 28 fixture pages, including
  `/usr/bin/time -l` resource use for the whole process.
- `bench/`: local Swift package that depends on `../../../../prototype` and
  generates the 7,000-card wire fixture for the benchmark.

## Sanitization disclosure

The committed logs were sanitized for paths and terminal formatting. Temporary
absolute checkout paths were replaced with repository-relative `prototype/...`
paths, and ANSI escape sequences (including OSC 8 diagnostic links) were removed.
Test counts, outcomes, timings, measurements, and reproduction commands were not
changed. Original raw logs remain outside tracked files in the isolated
workspace and are not published.

## Reproduction commands

From the repository root:

```sh
(cd prototype && swift test --disable-xctest -j 4)
(cd docs/evidence/anki-03/bench && swift build -c release)
/usr/bin/time -l docs/evidence/anki-03/bench/.build/release/ReviewHistoryBench
```

## Benchmark notes

Fixture identity: 7,000 cards x 4 study days, 28,000 records, 28 pages of 1,000
records, FNV-1a 64 hash over concatenated record JSON bytes
`0c309725027a3eb9`. The unit test `testRepresentativeSevenThousandCardHistory`
pins the same fixture shape and analytic totals.

Measured output (one run, isolated checkout):

| Phase | Observed |
| --- | --- |
| Fixture generation | 107.052 ms |
| Warm-up retrieval | 920.903 ms |
| Retrieval run 1 / 2 / 3 | 937.656 / 932.232 / 933.756 ms |
| Aggregation-only run 1 / 2 / 3 | 10.753 / 10.905 / 10.524 ms |
| Derived decode+pagination estimate run 1 / 2 / 3 | 926.903 / 921.327 / 923.232 ms |
| Whole process real time | 4.02 s |
| Maximum resident set size | 75,218,944 bytes |
| Peak memory footprint | 72,090,104 bytes |

The retrieval phase includes transport envelope creation, strict JSON decoding,
pagination, duplicate checks, analytics aggregation and result assembly. The
aggregation-only phase calls the accepted `aggregateAnkiObservedRecall` directly
on the validated records. The decode+pagination line is derived as retrieval
minus aggregation-only for each run and therefore also includes envelope
creation, duplicate checks and result assembly; decoding and aggregation are not
separately exposed by the public adapter API. The timings are single-machine
observations, not a general performance claim. Decoding is the dominant measured
cost; no optimization was applied in this candidate.
