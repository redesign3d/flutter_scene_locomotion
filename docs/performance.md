# Animation performance

Run `bash tool/benchmark.sh` with the pinned SDK and Chrome. Use
`CHROME_EXECUTABLE` for a custom browser path. The default destination is
`build/performance`. For a short counter check use
`dart run benchmarks/runtime/native.dart --bounded`. Only the longer runs
measure the budget.

[Raw trials and traces](verification/artifacts/p2/) include the
[summary](verification/artifacts/p2/summary.json), desktop baseline at
`ffb4e16`, native AOT and Chrome JS trials on an M3 Pro running macOS
26.5.2 with Flutter 3.50.4. Each case rotates through three trials of 300
warmup and 3,600 measured frames at 60 Hz. Times below are medians of
trial p95 in microseconds for three active base clips, layers and two-leg
IK. They exclude drawing and IO. These measurements preceded final cursor
reuse and lint changes.

| Target and joints | 5 clips | 50 | 500 | 5,000 |
| --- | ---: | ---: | ---: | ---: |
| Baseline 65 | 223 | 223 | 222 | 223 |
| Desktop 65 | 189 | 189 | 190 | 193 |
| Chrome 65 | 179 | 180 | 180 | 185 |
| Desktop 120 | 303 | 302 | 301 | 299 |
| Chrome 120 | 266 | 266 | 265 | 266 |

At 65 joints and five registered clips, eight active inputs cost 343 µs
desktop and 310 µs web. Desktop diagnostics changed p95 from 142 to 308 µs
with identical pose and event results. The 600-frame VM allocation probe
recorded zero new pose buffers or clip samplers. Vectors, rotations, maps
and typed lists still allocate. GPU frame cost and a zero-allocation core
remain unverified.

[Exact search](verification/artifacts/p2/search.json) over 10,200 rows
and 1,000 seeded queries pruned 5,943,504 comparisons with zero top-five
cost error. Indexed p50/p95/p99 were 588/1716/2236 µs versus
1565/2881/2949 µs exhaustive. The independent oracle had a better p95
of 1422 µs. Search runs separately from the table above. Tied data can
require a full scan.
