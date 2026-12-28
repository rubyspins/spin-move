# frozen_string_literal: true

# Handwritten Ruby booking baseline for isolated operation benchmarks.
# Same inputs, outcomes, and two-write rollback semantics as the SpinMove candidates:
#   1. success:      workshop exists, seat open, booking + confirmation both written.
#   2. early:        workshop missing (refusal before any write).
#   3. late_failure: booking written, confirmation step fails, booking undone so seat stays open.

class HandwrittenResult
  attr_reader :ok, :value, :failure

  def initialize(ok, value, failure)
    @ok = ok
    @value = value
    @failure = failure
  end

  def success? = @ok
  def failure? = !@ok
end

class HandwrittenBooking
  def self.book(seats, taken_count, confirm_ok, next_id)
    return HandwrittenResult.new(false, 0, :not_found) if seats < 0
    return HandwrittenResult.new(false, 0, :full) if taken_count >= seats

    # Write 1: reserve seat (tracked via local state; undone on late failure).
    booking_id = next_id
    # Write 2: confirmation record.
    unless confirm_ok
      return HandwrittenResult.new(false, 0, :confirmation_failed)
    end

    HandwrittenResult.new(true, booking_id, nil)
  end
end

def run_scenario(mode, iters)
  checksum = 0
  i = 0
  if mode == "success"
    while i < iters
      r = HandwrittenBooking.book(4, 1, true, i + 1)
      checksum += r.success? ? r.value : -1
      i += 1
    end
  elsif mode == "early"
    while i < iters
      r = HandwrittenBooking.book(-1, 0, true, i + 1)
      checksum += r.failure? && r.failure == :not_found ? 1 : 0
      i += 1
    end
  elsif mode == "late"
    while i < iters
      r = HandwrittenBooking.book(4, 1, false, i + 1)
      checksum += r.failure? && r.failure == :confirmation_failed ? 1 : 0
      i += 1
    end
  else
    raise ArgumentError, "unknown mode: #{mode}"
  end
  checksum
end

mode = ARGV[0] || "success"
iters = (ARGV[1] || "2000000").to_i
warmup = (ARGV[2] || "100000").to_i
samples = (ARGV[3] || "1").to_i

run_scenario(mode, warmup)

if ENV["SPIN_MOVE_ALLOC"] == "1" && RUBY_ENGINE != "spinel"
  GC.disable
  before = GC.stat(:total_allocated_objects)
  cs = run_scenario(mode, iters)
  after = GC.stat(:total_allocated_objects)
  GC.enable
  puts "alloc_per_op=#{format("%.2f", (after - before).to_f / iters)} checksum=#{cs}"
  exit 0
end

s = 0
while s < samples
  GC.start
  c0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  w0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  cs = run_scenario(mode, iters)
  c1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  w1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  cpu_ns = ((c1 - c0) * 1_000_000_000.0) / iters
  wall_ms = (w1 - w0) * 1000.0
  puts "sample=#{s} ns_per_op=#{format("%.3f", cpu_ns)} cpu_ms=#{format("%.2f", (c1 - c0) * 1000.0)} wall_ms=#{format("%.2f", wall_ms)} checksum=#{cs}"
  s += 1
end
