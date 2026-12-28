# frozen_string_literal: true

# Spinoff integration parity test: commit, early refusal, late rollback (undoing both writes),
# nested savepoints (inner rollback + outer commit, inner rollback + outer rollback, inner commit + outer rollback),
# and unexpected exception propagation. Runs on CRuby and natively on Spinel.
require "spinoff"
require "spin_move"
require "spin_move/spinoff"

db = Spinoff.sqlite(":memory:", foreign_keys: true)
db.run("CREATE TABLE workshops (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, seats INTEGER NOT NULL)")
db.run("CREATE TABLE bookings (id INTEGER PRIMARY KEY AUTOINCREMENT, workshop_id INTEGER NOT NULL, guest TEXT NOT NULL, UNIQUE(workshop_id, guest))")
db.run("CREATE TABLE confirmations (id INTEGER PRIMARY KEY AUTOINCREMENT, booking_id INTEGER NOT NULL, code TEXT NOT NULL)")

w1 = db[:workshops].insert(title: "Ruby", seats: 1)

class BookWithConfirmation < SpinMove
  extend SpinMove::Spinoff

  def self.call(db, workshop_id, guest, confirm_ok)
    transaction(db, immediate: true) do
      workshop = db[:workshops].where(id: workshop_id).first
      next failure(:not_found) if workshop.nil?

      taken = db[:bookings].where(workshop_id: workshop_id)
      next failure(:duplicate) unless taken.where(guest: guest).empty?
      next failure(:full) if taken.count >= workshop["seats"]

      booking_id = db[:bookings].insert(workshop_id: workshop_id, guest: guest)
      next failure(:confirmation_failed) unless confirm_ok

      conf_id = db[:confirmations].insert(booking_id: booking_id, code: "OK-#{booking_id}")
      success({booking_id: booking_id, confirmation_id: conf_id})
    end
  end
end

# 1. Late failure: booking inserted, confirmation fails -> BOTH writes rolled back, seat stays available!
r_late = BookWithConfirmation.call(db, w1, "Ada", false)
puts "late=#{r_late.failure?}:#{r_late.failure}:bookings=#{db[:bookings].count}:confs=#{db[:confirmations].count}"

# 2. Commit: same seat is still available, now confirmation succeeds -> BOTH writes committed!
r_ok = BookWithConfirmation.call(db, w1, "Ada", true)
puts "commit=#{r_ok.success?}:b=#{r_ok.value[:booking_id]}:c=#{r_ok.value[:confirmation_id]}:bookings=#{db[:bookings].count}:confs=#{db[:confirmations].count}"

# 3. Early refusals: duplicate, full, not_found
r_dup = BookWithConfirmation.call(db, w1, "Ada", true)
r_full = BookWithConfirmation.call(db, w1, "Bo", true)
r_missing = BookWithConfirmation.call(db, 999, "Bo", true)
puts "refusals=#{r_dup.failure},#{r_full.failure},#{r_missing.failure}:bookings=#{db[:bookings].count}"

# 4. Nested savepoint: outer succeeds, inner fails -> inner write rolled back, outer write kept!
w2 = db[:workshops].insert(title: "Spinel", seats: 2)
outer_res = SpinMove::Spinoff.transaction(db, immediate: true) do
  b_outer = db[:bookings].insert(workshop_id: w2, guest: "Cy")
  inner_res = SpinMove::Spinoff.transaction(db) do
    db[:bookings].insert(workshop_id: w2, guest: "Di")
    next SpinMove.failure(:inner_abort)
  end
  SpinMove.success({outer: b_outer, inner: inner_res.failure})
end
w2_guests = db[:bookings].where(workshop_id: w2).order(:id).all.map { |r| r["guest"] }
puts "nested_inner_rollback=#{outer_res.success?}:#{outer_res.value[:inner]}:guests=#{w2_guests.join(",")}"

# 5. Nested savepoint: inner commits, outer fails -> BOTH rolled back!
outer_fail = SpinMove::Spinoff.transaction(db, immediate: true) do
  db[:bookings].insert(workshop_id: w2, guest: "Ev")
  inner_ok = SpinMove::Spinoff.transaction(db) do
    db[:confirmations].insert(booking_id: 99, code: "TEMP")
    SpinMove.success(:inner_ok)
  end
  next SpinMove.failure(:outer_abort) if inner_ok.success?
  SpinMove.success(:never)
end
w2_guests_after = db[:bookings].where(workshop_id: w2).order(:id).all.map { |r| r["guest"] }
puts "nested_outer_rollback=#{outer_fail.failure?}:#{outer_fail.failure}:guests=#{w2_guests_after.join(",")}:confs=#{db[:confirmations].count}"

# 6. Unexpected exception: rolls back and propagates untouched
begin
  SpinMove::Spinoff.transaction(db, immediate: true) do
    db[:bookings].insert(workshop_id: w2, guest: "Fay")
    raise RuntimeError, "disk full"
  end
  puts "exc=missed"
rescue RuntimeError => e
  w2_guests_exc = db[:bookings].where(workshop_id: w2).order(:id).all.map { |r| r["guest"] }
  puts "exc=#{e.message}:guests=#{w2_guests_exc.join(",")}"
end

# 7. rollback: true option always rolls back even on Success
r_forced = SpinMove::Spinoff.transaction(db, rollback: true) do
  db[:bookings].insert(workshop_id: w2, guest: "Gus")
  SpinMove.success(:rolled)
end
w2_guests_forced = db[:bookings].where(workshop_id: w2).order(:id).all.map { |r| r["guest"] }
puts "forced_rollback=#{r_forced.success?}:#{r_forced.value}:guests=#{w2_guests_forced.join(",")}"

db.close
