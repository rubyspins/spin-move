# spin-move

Business operations for Ruby, with success and failure results.

Works on CRuby and compiles natively with Spinel. Zero runtime dependencies; optional Spinoff transaction rollback is opt-in via `require "spin_move/spinoff"`.

## Install

```ruby
gem "spin-move"
```

## Operations and results

Subclass `SpinMove` and return `success(value)` or `failure(reason)` with explicit Ruby control flow:

```ruby
require "spin_move"

class BookSeat < SpinMove
  def self.call(seats, taken, guest)
    return failure(:not_found) if seats < 0
    return failure(:full) if taken >= seats

    success({guest: guest, seat: taken + 1})
  end
end

result = BookSeat.call(4, 1, "Ada")
result.success?   # => true
result.failure?   # => false
result.value      # => {guest: "Ada", seat: 2}
result.value!     # => {guest: "Ada", seat: 2}
result.failure    # => nil
```

For operations that hold dependencies, define `initialize` and `#call`:

```ruby
class PlaceOrder < SpinMove
  def initialize(stock)
    @stock = stock
  end

  def call(item, qty)
    return failure(:out_of_stock) if qty > @stock

    success({item: item, qty: qty})
  end
end

op = PlaceOrder.new(5)
op.call("book", 2).value # => {item: "book", qty: 2}
```

Or build results directly without subclassing: `SpinMove.success(value)` and `SpinMove.failure(reason)`.

### `SpinMove::Result`

| Method | On success | On failure |
| --- | --- | --- |
| `success?` | `true` | `false` |
| `failure?` | `false` | `true` |
| `value` | payload | `nil` |
| `failure` | `nil` | reason |
| `value!` | payload | raises `SpinMove::UnwrapError` (`.failure` holds reason) |
| `value_or(default)` / `value_or { \|reason\| ... }` | payload | `default` or block result |

Unexpected exceptions raised inside an operation propagate untouched.

## Optional Spinoff transactions

Spinoff commits a transaction whenever its block returns a normal value, including a failure result. Load `spin_move/spinoff` to roll back automatically on any failure result and return that result to the caller:

```ruby
require "spinoff"
require "spin_move"
require "spin_move/spinoff"

class BookSeat < SpinMove
  extend SpinMove::Spinoff

  def self.call(db, workshop_id, guest)
    transaction(db, immediate: true) do
      workshop = db[:workshops].where(id: workshop_id).first
      next failure(:not_found) if workshop.nil?

      taken = db[:bookings].where(workshop_id: workshop_id)
      next failure(:duplicate) unless taken.where(guest: guest).empty?
      next failure(:full) if taken.count >= workshop["seats"]

      booking_id = db[:bookings].insert(workshop_id: workshop_id, guest: guest)
      conf_id = db[:confirmations].insert(booking_id: booking_id, code: "OK-#{booking_id}")
      next failure(:confirmation_failed) if conf_id.nil?

      success({booking_id: booking_id, confirmation_id: conf_id})
    end
  end
end
```

- Use `next failure(...)` (not `return`) inside `transaction do ... end` so the failure result reaches the transaction helper.
- Nested `transaction` calls use Spinoff savepoints: an inner failure rolls back only the inner savepoint and returns the failure result to the outer block.
- Unexpected exceptions roll back and propagate untouched.
- You can also call `SpinMove::Spinoff.transaction(db, immediate: true) { ... }` directly without `extend` or `include`.

## Why no `step` DSL?

`dry-operation`-style `step` (both `catch`/`throw` and `raise`/`rescue`) was benchmarked against explicit Ruby on Spinel `-O2` and added 325%–838% overhead and 2–4× allocations per operation. `spin-move` keeps explicit Ruby as the single, zero-overhead path. See [docs/benchmarks.md](docs/benchmarks.md).

## Verification

```sh
./bin/verify
```

## License

MIT — see [LICENSE](LICENSE).
