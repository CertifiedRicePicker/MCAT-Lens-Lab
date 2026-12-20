# ANKI-04 retained evidence

This directory is retained with the FREEBUFF-ANKI-04 synthetic macOS transport
qualification candidate in the isolated checkout. Base main commit:
`135c09519379865571d3e66e8f44ecd1f61c39f4` (tree
`e91aef30f81b608cd43d636d9b1193344972b484`).

Environment: Swift 6.4.4, arm64, macOS 27.4 (Darwin 27.4.0), 16 GB-class
fanless MacBook Air target. All fixtures are synthetic. No real Anki instance,
existing listener, collection, credentials or personal data were used. The
fixture listeners bind only literal IPv4 loopback `127.0.0.1` on ephemeral ports
and reject port 8765. No system proxy settings were changed.

## Files

- `baseline-test.log`: pre-change portable test run, 167 tests in 10 suites
  passed.
- `final-test.log`: post-change portable test run, 182 tests in 11 suites
  passed (167 existing tests plus 15 new tests: 11 macOS loopback qualification
  tests and 4 portable safety/validation tests).
- `transport-qualification.log`: focused macOS synthetic loopback run, 11 tests
  in 1 suite passed. It uses a POSIX TCP listener in the test target and the
  production `URLSession` transport through an internal loopback-only endpoint
  seam.
- `benchmark-7000-release.log`: release benchmark over the retained 7,000-card,
  28,000-record, 28-page synthetic fixture (FNV-1a 64
  `0c309725027a3eb9`, matching ANKI-03), with `/usr/bin/time -l`.
- `benchmark-35000-release.log`: release benchmark over a 35,000-card,
  140,000-record, 140-page synthesis using the same fixture algorithm and policy
  (FNV-1a 64 `55b7980304155ffc`), with `/usr/bin/time -l`.
- `bench/`: local Swift package depending on `../../../../prototype`; defaults
  reproduce the 7,000-card workload and support `--cards` and `--runs`.

## Reproduction commands

From the repository root:

```sh
(cd prototype && swift test --disable-xctest -j 4)
(cd prototype && swift test --disable-xctest --filter AnkiLoopbackQualificationTests)
(cd docs/evidence/anki-04/bench && swift build -c release)
/usr/bin/time -l docs/evidence/anki-04/bench/.build/release/ReviewHistoryScaleBench --cards 7000 --runs 3
/usr/bin/time -l docs/evidence/anki-04/bench/.build/release/ReviewHistoryScaleBench --cards 35000 --runs 1
```

## Sanitization disclosure

Committed logs were sanitized for paths and terminal formatting. Temporary
absolute checkout paths were replaced with repository-relative `prototype/...`
paths or `.`; ANSI/OSC escape sequences were removed. Test counts, outcomes,
timings, measurements and reproduction commands were not changed. Raw logs
remain outside tracked files in the isolated workspace and are not published.

## Synthetic macOS transport qualification

The new Darwin-only tests use a minimal POSIX HTTP fixture bound to
`127.0.0.1` with port 0 (ephemeral), then verify `getsockname`, reject port 8765
and clean up every listener. The fixture never binds `0.0.0.0` or contacts any
other destination. Verified protections:

| Qualification | Observed result |
| --- | --- |
| Fixture listener identity/isolation | `127.0.0.1`, ephemeral port, not 8765; stopped listener refuses connections |
| Normal snapshot assembly over real loopback socket | 5 sequential requests, session parameters bound, bearer on every call, one connection per request |
| `reviews.list` restriction | Rejected with `.disallowedMethod` before any request; allowlist unchanged |
| Timeout on stalled response | Returns `.timeout` promptly; server observes peer close; a later request succeeds |
| Caller cancellation in flight | Returns `CancellationError` promptly; server observes peer close; a later request succeeds |
| Repeated cancellation cleanup | 20 concurrent cancelled requests; all 20 connections closed, active count 0, later request succeeds |
| Redirect | Real HTTP 302 to a second synthetic loopback listener; `.redirectRejected`; decoy receives 0 requests |
| Partial response | Truncated `Content-Length` body fails as `.transportFailure` |
| Receipt-time size cap | Paced 8 MiB chunked stream with 64 KiB cap fails `.responseTooLarge` in under 1 s, closes connection and leaves under half the planned bytes written |
| Size boundary | Exact configured limit succeeds; one byte over fails `.responseTooLarge` |
| Proxy configuration | On Darwin `connectionProxyDictionary` is an empty dictionary |
| Internal endpoint seam | Only literal `http://127.0.0.1:<port>/api/v1` without credentials/query/fragment is accepted; public API stays fixed at port 8765 |

`reviews.list` was not sent through the production transport. Review-history
adapter session binding and pagination remain covered by the existing injected
fixture transport tests, as required.

## Resource measurements and practical bounds

Measurements are single-machine observations on the synthetic workloads, not a
general performance claim. Both benchmarks retain the warm-up result while
measuring a new result, so process maximum RSS includes fixture page strings and
two live result snapshots as a conservative upper bound.

| Metric | 7,000 cards / 28,000 records | 35,000 cards / 140,000 records |
| --- | ---: | ---: |
| Pages / records per page | 28 / 1,000 | 140 / 1,000 |
| Page JSON bytes (min / max) | 267,178 / 275,286 | 267,178 / 276,287 |
| Fixture generation wall | 100.374 ms | 472.475 ms |
| Retrieval wall (measured runs) | 965.217 / 966.339 / 968.551 ms | 4,942.726 ms |
| Aggregation-only wall | 10.784 / 10.967 / 10.671 ms | 54.929 ms |
| Derived decode+pagination | 954.433 / 955.372 / 957.880 ms | 4,887.798 ms |
| Whole process real time | 4.10 s | 10.42 s |
| Maximum resident set size | 76,283,904 bytes | 338,575,360 bytes |
| Peak memory footprint | 73,138,680 bytes | 335,463,120 bytes |

The retrieval phase includes transport envelope creation, strict JSON decoding,
pagination, duplicate checks, analytics aggregation and result assembly. The
aggregation-only phase calls the accepted `aggregateAnkiObservedRecall`
directly. The decode+pagination line is derived as retrieval minus
aggregation-only and therefore also includes envelope creation, duplicate checks
and result assembly; decoding and transport allocation are not separately
exposed by the public adapter API. Actual network transport memory was not
isolated in this process-level benchmark; the loopback qualification separately
proves the receipt-time cap and connection cleanup. Fixture generation measures
pre-built page string creation; its retained pages are part of process RSS.

Bound assessment:

- **Page size 1,000**: pinned upstream maximum. Measured pages are 267-276 KB;
  the adapter's 4 MiB cap gives about 15x headroom. The public loopback
  transport default cap is 1 MiB (about 3.8x the measured page); future live
  integration must choose compatible transport/adapter caps. A 1 MiB transport
  cap would reject earlier but safely.
- **Pages / records ceilings 1,000 / 1,000,000**: match the pinned snapshot
  capacity. At 140,000 records, retrieval is 4.94 s with ~98.9% in the
  decode/pagination/result path. Linear extrapolation to 1,000,000 records is
  about 35 s and roughly 2.4 GB RSS under the conservative two-live-result
  benchmark pattern (single-result usage should be lower). That fits a 16 GB
  machine but is a heavy ceiling, not a routine target; fanless thermal
  throttling could reduce the 60 s deadline margin (about 1.7x on this machine).
  Typical 7,000-card histories stay under 1 s and 100 MB process RSS.
- **Response cap 4 MiB**: bounds each adapter response and is generous for
  1,000-record pages. The transport enforces its own configured cap while
  receiving; the adapter's cap still operates after an injected transport
  returns `Data`.
- **Deadline 60 s**: well below the 600 s cursor lifetime and above the
  extrapolated 1M-record decode time on this machine, but the 1M ceiling should
  be treated as an upper safety bound. Decoding remains the dominant measured
  cost; it was not optimized and is reported for separate prioritization.

## Scope notes

- **UI safety**: `AnkiReviewHistoryResult.profile`/`.session` and
  `AnkiSnapshot.profile`/`.session` are internal. `disclosureSummary` and
  standard `description`/`debugDescription`/`localizedDescription` forms never
  echo raw upstream error text, cursors, profile/session identifiers, and
  always disclose snapshot limitations. `AnkiReviewHistoryError` and
  `AnkiSnapshotError` are public structs exposing only fixed safe summaries;
  raw upstream messages, cursors and diagnostic detail are internal.
- **Study-day helper and repeated-hour DST**: `studyDayIndex`/`floorDiv` are
  duplicated in `AnkiObservedRecall.swift` and `AnkiReviewHistory.swift` with
  identical logic. Existing spring-forward and fall-back repeated-hour tests
  show no behavioral defect, and the adapter boundary tests now directly cover
  both the 23-hour spring-forward and 25-hour fall-back days; consolidation is
  left for consolidated review rather than changing accepted analytics in this
  qualification.
- **Remaining limitations**: no live Anki contact or add-on compatibility test;
  no system proxy mutation or non-loopback proxy bypass test was performed (only
  the hardened empty proxy dictionary, fixed literal loopback destination, and
  redirect-decoy behavior were verified); Linux proxy isolation remains
  unestablished; an injected transport that ignores cancellation can still
  leave a detached retrieval task after timeout/cancellation.
