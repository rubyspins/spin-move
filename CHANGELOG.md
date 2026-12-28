# Changelog

## 0.1.0 - 2026-12-28

- Initial release: `SpinMove`, `SpinMove::Result`, and `SpinMove::UnwrapError` for explicit Ruby business operations on CRuby and Spinel.
- Optional `spin_move/spinoff` adapter (`SpinMove::Spinoff.transaction`) that rolls back transactions and nested savepoints on failure results while returning the failure result to the caller.
- Handwritten RBS signatures in `sig/spin_move.rbs`, validated with `rbs` and Spinel `--strict-rbs -DSP_RBS_CHECK`.
- Statistical benchmark harness (`bench/run.rb`) comparing isolated and Spinoff transactional operations against handwritten Ruby on Spinel `-O2`.
