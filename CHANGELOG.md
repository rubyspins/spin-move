# Changelog

## Unreleased

- `lib/spin_move.rb` says `# strict: true`: [spin-lint](https://github.com/rubyspins/spin-lint) refuses dynamic execution that isn't declared. The gem's behavior does not change.
- Needs Ruby 3.4 or later. Ruby 3.2 has reached the end of its life, and 3.3 does in March 2027.

## 0.1.2 - 2026-12-31

- The gem's files have no `# frozen_string_literal: true`: run Ruby with `--enable-frozen-string-literal` to freeze string literals, as Spinel does.

## 0.1.1 - 2026-12-28

- The code is formatted with [spin-lint](https://github.com/rubyspins/spin-lint). The gem's behavior does not change.

## 0.1.0 - 2026-12-28

- Initial release: `SpinMove`, `SpinMove::Result`, and `SpinMove::UnwrapError` for explicit Ruby business operations on CRuby and Spinel.
- Optional `spin_move/spinoff` adapter (`SpinMove::Spinoff.transaction`) that rolls back transactions and nested savepoints on failure results while returning the failure result to the caller.
- Handwritten RBS signatures in `sig/spin_move.rbs`, validated with `rbs` and Spinel `--strict-rbs -DSP_RBS_CHECK`.
- Statistical benchmark harness (`bench/run.rb`) comparing isolated and Spinoff transactional operations against handwritten Ruby on Spinel `-O2`.
