# frozen_string_literal: true

# Handwritten Spinoff transaction booking baseline (same two-write + rollback guarantees).
require "spinoff"

class HandwrittenRollback < Exception # rubocop:disable Lint/InheritException
  attr_reader :result

  def initialize(result)
    @result = result
    super("rollback")
  end
end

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

class HandwrittenBookingTx
  def self.book(db, workshop_id, guest, confirm_ok)
    db.transaction(immediate: true) do
      workshop = db[:workshops].where(id: workshop_id).first
      if workshop.nil?
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :not_found))
      end

      taken = db[:bookings].where(workshop_id: workshop_id)
      unless taken.where(guest: guest).empty?
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :duplicate))
      end
      if taken.count >= workshop["seats"]
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :full))
      end

      booking_id = db[:bookings].insert(workshop_id: workshop_id, guest: guest)
      unless confirm_ok
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :confirmation_failed))
      end

      db[:confirmations].insert(booking_id: booking_id, code: "OK")
      HandwrittenResult.new(true, booking_id, nil)
    end
  rescue HandwrittenRollback => e
    e.result
  end
end

def setup_db
  db = Spinoff.sqlite(":memory:", foreign_keys: true)
  db.run("CREATE TABLE workshops (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, seats INTEGER NOT NULL)")
  db.run("CREATE TABLE bookings (id INTEGER PRIMARY KEY AUTOINCREMENT, workshop_id INTEGER NOT NULL, guest TEXT NOT NULL, UNIQUE(workshop_id, guest))")
  db.run("CREATE TABLE confirmations (id INTEGER PRIMARY KEY AUTOINCREMENT, booking_id INTEGER NOT NULL, code TEXT NOT NULL)")
  db[:workshops].insert(title: "Ruby", seats: 1_000_000)
  db
end

def run_scenario(mode, iters)
  db = setup_db
  checksum = 0
  i = 0
  if mode == "success"
    while i < iters
      r = HandwrittenBookingTx.book(db, 1, "g#{i}", true)
      checksum += r.success? ? r.value : -1
      i += 1
    end
  elsif mode == "early"
    while i < iters
      r = HandwrittenBookingTx.book(db, 999, "g#{i}", true)
      checksum += r.failure? && r.failure == :not_found ? 1 : 0
      i += 1
    end
  elsif mode == "late"
    while i < iters
      r = HandwrittenBookingTx.book(db, 1, "g#{i}", false)
      checksum += r.failure? && r.failure == :confirmation_failed ? 1 : 0
      i += 1
    end
  else
    raise ArgumentError, "unknown mode: #{mode}"
  end
  db.close
  checksum
end

mode = ARGV[0] || "success"
iters = (ARGV[1] || "2000").to_i
warmup = (ARGV[2] || "200").to_i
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
  cs = run_scenario(mode, iters)
  c1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  puts "sample=#{s} ns_per_op=#{format("%.3f", ((c1 - c0) * 1_000_000_000.0) / iters)} checksum=#{cs}"
  s += 1
end
