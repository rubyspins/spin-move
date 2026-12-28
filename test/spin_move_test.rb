# frozen_string_literal: true

require "spin_move"

# Stateless single-call operation subclassing SpinMove.
class BookSeat < SpinMove
  def self.call(seats, taken, guest, confirm_ok, log)
    log << "check"
    return failure(:not_found) if seats < 0
    return failure(:full) if taken >= seats

    log << "book"
    unless confirm_ok
      log << "rollback"
      return failure(:confirmation_failed)
    end

    log << "confirm"
    success({guest: guest, seat: taken + 1})
  end
end

# Dependency-injected instance operation subclassing SpinMove.
class PlaceOrder < SpinMove
  def initialize(stock, log)
    @stock = stock
    @log = log
  end

  def call(item, qty)
    @log << "validate"
    return failure(:invalid_qty) if qty <= 0

    @log << "reserve"
    return failure(:out_of_stock) if qty > @stock

    raise RuntimeError, "gateway exploded" if item == "boom"

    @log << "charge"
    success({item: item, qty: qty})
  end
end

puts "version=#{SpinMove::VERSION}"
puts "init_count=#{SpinMove.init_count}"

# Direct Result construction: success and failure
ok = SpinMove.success("ルビー")
err = SpinMove.failure(:missing)
puts "ok=#{ok.success?},#{ok.failure?},#{ok.value},#{ok.failure.inspect},#{ok.value!},#{ok.value_or("x")}"
puts "err=#{err.success?},#{err.failure?},#{err.value.inspect},#{err.failure},#{err.value_or("x")},#{err.value_or { |f| "got:#{f}" }}"

# Edge payloads: nil and false
ok_false = SpinMove.success(false)
ok_nil = SpinMove.success
err_nil = SpinMove.failure
puts "ok_false=#{ok_false.success?},#{ok_false.value.inspect},#{ok_false.value_or(true).inspect}"
puts "ok_nil=#{ok_nil.success?},#{ok_nil.value.inspect},#{ok_nil.value_or("fallback").inspect}"
puts "err_nil=#{err_nil.failure?},#{err_nil.failure.inspect},#{err_nil.value_or("fallback")}"

# Equality, hash, inspect
puts "eq_ok=#{ok == SpinMove.success("ルビー")},#{ok == SpinMove.success("other")},#{ok == SpinMove.failure("ルビー")}"
puts "eq_err=#{err == SpinMove.failure(:missing)},#{err.eql?(SpinMove.failure(:missing))},#{err.hash == SpinMove.failure(:missing).hash}"
puts "inspect=#{ok.inspect}|#{err.inspect}"

# UnwrapError on failure#value!
begin
  err.value!
  puts "unwrap=missed"
rescue SpinMove::UnwrapError => e
  puts "unwrap=#{e.class}:#{e.failure}:#{e.message}"
end

# Stateless operation: success, early refusal (skipped work), late failure
log1 = []
r1 = BookSeat.call(4, 1, "Ada", true, log1)
puts "book_ok=#{r1.success?}:#{r1.value[:guest]}:#{r1.value[:seat]}:#{log1.join(",")}"

log2 = []
r2 = BookSeat.call(-1, 0, "Ada", true, log2)
puts "book_early=#{r2.failure?}:#{r2.failure}:#{log2.join(",")}"

log3 = []
r3 = BookSeat.call(4, 4, "Ada", true, log3)
puts "book_full=#{r3.failure?}:#{r3.failure}:#{log3.join(",")}"

log4 = []
r4 = BookSeat.call(4, 1, "Ada", false, log4)
puts "book_late=#{r4.failure?}:#{r4.failure}:#{log4.join(",")}"

# Instance operation: success, skipped work, unexpected exception propagation
log5 = []
op = PlaceOrder.new(5, log5)
o1 = op.call("book", 2)
puts "order_ok=#{o1.success?}:#{o1.value[:item]}:#{o1.value[:qty]}:#{log5.join(",")}"

log6 = []
o2 = PlaceOrder.new(5, log6).call("book", 0)
puts "order_invalid=#{o2.failure?}:#{o2.failure}:#{log6.join(",")}"

log7 = []
begin
  PlaceOrder.new(5, log7).call("boom", 1)
  puts "order_boom=missed"
rescue RuntimeError => e
  puts "order_boom=#{e.message}:#{log7.join(",")}"
end
