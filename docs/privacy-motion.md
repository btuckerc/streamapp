# Sparse motion scoring

A patch stores each sample's byte offset at the source luma stride in place of its column. It keeps the original row and value arrays, plus the stride and two integer sums. A full-height candidate at that stride reuses the offsets and sums. Otherwise the scorer reconstructs columns, checks row visibility and computes all sums from the included samples. No pointer into the original frame survives patch creation. No per-search table, mutable stride cache or new synchronization is needed.

The floating-point expression, minimum sample count, contrast checks, candidate ranking, dense verification and failure paths are unchanged. The fast loop uses wrapping integer arithmetic only on pixel products and sums. A 64-bit signed sum of products of two bytes cannot overflow below 141 trillion samples, far beyond a screen patch. Address arithmetic remains checked.

## Reproduction on macOS

Run in isolated copies of the source tree. For the baseline at `d8e4f5f`, copy only [PrivacyMotionBenchmark.swift](../Tests/StreamAppTests/PrivacyMotionBenchmark.swift) into its test target. The new differential tests require the optimized source. The evaluation writes PNGs to fixed paths under `/tmp`. Redirect them in each scratch copy to avoid collisions.

```sh
python3 scripts/build-aec.py
sed -i '' "s|/tmp/privacy-eval-|$PWD/privacy-eval-|" Tests/StreamAppTests/PrivacyEvaluation.swift
STREAMAPP_MOTION_BENCH=1 swift test -c release --no-parallel --filter PrivacyMotionBenchmark
swift test -c release --no-parallel --filter Privacy
STREAMAPP_PRIVACY_EVAL="$PWD/eval.json" swift test -c release --no-parallel --filter PrivacyEvaluation
```

[PrivacySparseScoreTests.swift](../Tests/StreamAppTests/PrivacySparseScoreTests.swift) reconstructs the original signature from dense bytes and compares Float bit patterns over 27,876 cases. These include changed pitches in both directions, empty and small signatures, flat targets, uneven cells, clipped origins, and both horizontal edges. Placement checks exercise near and far moves, equally distant matches, partial visibility and rejection beyond the right and left edges.

## Synthetic measurements

Apple M4, Swift 6.4.4, release build. Median wall microseconds per operation across nine batches of 500 iterations (60 for far and absent). A deterministic 640 × 32 patch moves on a 1920 × 1080 plane. Preparation builds one ScanResult including normalization and patch extraction. Placement uses the production tracker with prediction disabled to repeatedly measure a first placement, including ranking, dense checks and unresolved handling. Frame generation is outside the timing.

| Case | Reused scan before | Reused scan after | Including preparation before | Including preparation after |
| --- | ---: | ---: | ---: | ---: |
| Preparation alone | — | — | 16.57 | 16.81 |
| Identical | 0.64 | 0.64 | 17.14 | 17.34 |
| +6 rows | 24.33 | 17.59 | 41.06 | 34.41 |
| +37 rows | 65.24 | 28.55 | 82.66 | 45.90 |
| +400 rows | 574.66 | 181.80 | 587.48 | 198.23 |
| Absent | 566.94 | 167.17 | 580.66 | 184.51 |

The identical case bypasses sparse scoring. These timings use matching strides. Changed strides and clipped candidates retain a slower per-sample path. The cases do not estimate the frequency of misses, live CPU load or output cadence.

## Offline evaluation on the same Mini

Across all 58 synthetic scenarios the production planner (labelled `replacement`) had identical leak-frame counts, leaking character-frame counts, first/last leaks and benign coverage before and after. Seven scenarios still reported leaks in both builds. These were scroll-pixel-fast (3 frames), typing (39), flash-1/2/3 (1/2/3), scroll-reversal (1) and wide-interior-only (22). Mean covered area differed by less than 0.000014 of the frame in scroll-pixel and scroll-phase-2. Mean excess also changed in scroll-pixel. These are separate OCR runs, so this comparison does not establish identical per-frame output.

The unweighted mean of the 58 tracking CPU averages went from 0.150 to 0.102 ms per frame. Median scenario wall p95 went from 0.196 to 0.181 ms. These are single full runs per revision.

The release privacy filter passed 39 of 40 tests with the benchmark enabled and the evaluation restricted to scroll-fast, drag-scroll, scroll-repeated, edge-top, edge-bottom and changed-miss-1. The separate full evaluation passed on both builds. The Core Image guard-mask test failed on both with 30,685 mismatched pixels. It exercises the renderer directly without running the tracker.
