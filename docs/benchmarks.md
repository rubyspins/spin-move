# Benchmarks

All measurements ran on macOS arm64 using Spinel `f2b03e82c3` (`-O2 --strict-require`, the revision pinned by Spin Road 0.15.0) with warmed alternating ABBA pairs (`bench/run.rb`), timing CPU time per operation (`CLOCK_PROCESS_CPUTIME_ID`) after `GC.start`, plus CRuby allocations (`GC.stat(:total_allocated_objects)`).

## Isolated operation (2M ops/sample, 16 ABBA pairs)

Baseline: handwritten 3-field `HandwrittenResult` + `HandwrittenBooking.book` (`bench/baseline_booking.rb`).
Candidate: `class BookSeat < SpinMove; def self.call(...)` (`bench/explicit_booking.rb`).

| Scenario | Baseline (ns/op) | `SpinMove` (ns/op) | Paired mean delta | 95% CI | MDE | CRuby alloc/op (base / cand) | Verdict |
| --- | ---: | ---: | ---: | --- | ---: | --- | --- |
| Success | 15.36 | 8.96 | -40.70% | [-42.34%, -39.06%] | 2.30% | 1.00 / 1.00 | PASS |
| Early refusal | 20.05 | 10.59 | -47.39% | [-48.59%, -46.18%] | 1.68% | 1.00 / 1.00 | PASS |
| Late failure | 19.77 | 10.20 | -48.29% | [-49.40%, -47.19%] | 1.54% | 1.00 / 1.00 | PASS |

Reused instance calls (`op = BookSeat.new; op.call(...)`) also matched or beat the baseline (-4.18% to -25.87%, 1.00 alloc/op).

## Spinoff transaction adapter (SQLite `:memory:`, 14–20 ABBA pairs)

Baseline: handwritten `db.transaction(immediate: true)` with explicit rollback exception on failure (`bench/spinoff_baseline.rb`).
Candidate: `SpinMove::Spinoff.transaction(db, immediate: true)` (`bench/spinoff_candidate.rb`).

| Scenario | Iters/sample | Baseline (ns/op) | `SpinMove::Spinoff` (ns/op) | Paired mean delta | 95% CI | MDE | CRuby alloc/op (base / cand) | Verdict |
| --- | ---: | ---: | ---: | ---: | --- | ---: | --- | --- |
| Success (commit 2 writes) | 8,000 | 98,795 | 99,235 | +0.31% | [-1.49%, +2.11%] | 2.51% | 167.07 / 167.07 | PASS |
| Early refusal (rollback) | 40,000 | 4,286 | 4,252 | -1.46% | [-4.41%, +1.50%] | 4.12% | 73.05 / 62.05 | PASS |
| Late failure (rollback write 1) | 20,000 | 16,618 | 16,764 | +1.01% | [-0.59%, +2.61%] | 2.25% | 154.06 / 143.06 | PASS |

## Optional `step` syntax evaluation (omitted)

Two `dry-operation`-style `step` prototypes were benchmarked against `bench/explicit_booking.rb` (1M ops/sample, 8 ABBA pairs):

| Candidate | Success | Early refusal | Late failure | CRuby alloc/op | Verdict |
| --- | ---: | ---: | ---: | --- | --- |
| `step` (`catch`/`throw`) | +352.25% (42.1 ns/op) | +325.42% (42.7 ns/op) | +387.86% (52.4 ns/op) | 2.00–3.00 | FAIL (omitted) |
| `step` (`raise`/`rescue`) | +367.22% (41.1 ns/op) | +651.01% (88.7 ns/op) | +838.03% (98.3 ns/op) | 3.00–4.00 | FAIL (omitted) |

Because `step` requires per-step `Result` wrapping/unwrapping and frame setup (`setjmp`/`longjmp`), it could not match explicit Ruby and was omitted from `spin-move`.

## Spin Road HTTP benchmark (`wrk -t2 -c16 -d5s`, 6 ABBA pairs)

Measured on Spinel `1a2e31e8db51` (`-O2 --strict-require`, pinned by Spin Road 0.16.0) with `bench/http_bench.rb`, comparing a handwritten two-write Road booking server (`3534 KiB`) against the same server using `SpinMove` + `SpinMove::Spinoff` (`3566 KiB`) on WAL SQLite:

| Route | Baseline req/cpu-s | `SpinMove` req/cpu-s | Paired mean delta | 95% CI | MDE | RSS (base / cand) |
| --- | ---: | ---: | ---: | --- | ---: | --- |
| `POST /api/workshops/1/bookings` | 14,862 | 14,518 | +0.02% (median +1.30%) | [-8.25%, +8.29%] | 11.01% | 11 MB / 11 MB |
| `GET /up` (unrelated route) | 62,764 | 62,812 | -1.55% (median -1.32%) | [-7.14%, +4.04%] | 7.44% | 10 MB / 10 MB |

No measurable regression on the booking endpoint or the unrelated `/up` route.

