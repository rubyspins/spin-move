#!/usr/bin/env ruby
# frozen_string_literal: true

# HTTP benchmark comparing handwritten Road booking endpoint vs SpinMove + SpinMove::Spinoff
# using Road's benchmark metrics (req/s, CPU cores, req/CPU-s, p99 latency, RSS) on both:
#   1. POST /api/workshops/1/bookings (two-write booking + confirmation transaction)
#   2. GET /up (unrelated route for added overhead)
#
# Runs warmed alternating ABBA pairs and reports variation (CV%), paired deltas, 95% CI, and MDE.

require "fileutils"
require "open3"
require "socket"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
ROAD_LIB = ENV.fetch("ROAD_LIB", File.expand_path("../.worktrees/spin-road-spin-move/lib", ROOT))
SPINOFF_LIB = ENV.fetch("SPINOFF_LIB", File.expand_path("../gems/rubyspins/spinoff/lib", ROOT))
MOVE_LIB = File.join(ROOT, "lib")
SPINEL_ROOT = ENV.fetch("SPINEL_ROOT")
SPINEL = File.join(SPINEL_ROOT, "bin", "spinel")
BUILD = File.join(ROOT, "build", "http_bench")
PAIRS = (ENV["PAIRS"] || "6").to_i
DURATION = (ENV["D"] || "6").to_i
THREADS = (ENV["T"] || "2").to_i
CONNS = (ENV["C"] || "16").to_i

FileUtils.mkdir_p(BUILD)

BASE_SRC = File.join(BUILD, "base_server.rb")
CAND_SRC = File.join(BUILD, "cand_server.rb")
POST_LUA = File.join(BUILD, "post_booking.lua")

File.write(POST_LUA, <<~LUA)
  wrk.method = "POST"
  wrk.headers["Content-Type"] = "application/json"
  wrk.headers["x-api-key"] = "desk-key"
  local counter = 0
  request = function()
    counter = counter + 1
    return wrk.format("POST", "/api/workshops/1/bookings", nil, '{"guest":"g' .. counter .. '"}')
  end
LUA

COMMON_TAIL = <<~RUBY
  class BenchApp < Road
    on "/api" do
      before do
        key = header("x-api-key")
        halt 401, {error: "sign_in"} if key.nil?
        halt 403, {error: "forbidden"} unless key == "desk-key"
      end

      post "/workshops/:id(int)/bookings" do |id|
        body = json_body
        guest = body.is_a?(Hash) && body["guest"].is_a?(String) ? body["guest"].strip : ""
        halt 422, {error: "invalid", fields: {guest: "is required"}} if guest.empty?
        result = BookSeat.call($db, id, guest)
        if result.success?
          status 201
          {id: result.value, workshop_id: id, guest: guest}
        elsif result.failure == :not_found
          halt 404, {error: "not_found"}
        else
          halt 409, {error: result.failure.to_s}
        end
      end
    end

    get "/up" do
      {ok: true}
    end
  end

  $db = Spinoff.sqlite(ENV.fetch("BENCH_DB", ":memory:"), journal_mode: "wal", busy_timeout: 5000, foreign_keys: true)
  $db.run("CREATE TABLE IF NOT EXISTS workshops (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, seats INTEGER NOT NULL)")
  $db.run("CREATE TABLE IF NOT EXISTS bookings (id INTEGER PRIMARY KEY AUTOINCREMENT, workshop_id INTEGER NOT NULL, guest TEXT NOT NULL)")
  $db.run("CREATE TABLE IF NOT EXISTS confirmations (id INTEGER PRIMARY KEY AUTOINCREMENT, booking_id INTEGER NOT NULL, code TEXT NOT NULL)")
  $db[:workshops].insert(title: "Ruby", seats: 10_000_000) if $db[:workshops].count == 0
  Road::Server.from_env(BenchApp.handler).run
RUBY

File.write(BASE_SRC, <<~RUBY)
  require "road"
  require "road/server"
  require "spinoff"

  class HandwrittenRollback < Exception
    attr_reader :result
    def initialize(result)
      @result = result
      super("rollback")
    end
  end

  class HandwrittenResult
    attr_reader :value, :failure
    def initialize(ok, value, failure)
      @ok = ok
      @value = value
      @failure = failure
    end
    def success? = @ok
    def failure? = !@ok
  end

  class BookSeat
    def self.call(db, workshop_id, guest, confirm: true)
      db.transaction(immediate: true) do
        workshop = db[:workshops].where(id: workshop_id).first
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :not_found)) if workshop.nil?
        booking_id = db[:bookings].insert(workshop_id: workshop_id, guest: guest)
        raise HandwrittenRollback.new(HandwrittenResult.new(false, 0, :confirmation_failed)) unless confirm
        db[:confirmations].insert(booking_id: booking_id, code: "BK-\#{booking_id}")
        HandwrittenResult.new(true, booking_id, nil)
      end
    rescue HandwrittenRollback => e
      e.result
    end
  end

  #{COMMON_TAIL}
RUBY

File.write(CAND_SRC, <<~RUBY)
  require "road"
  require "road/server"
  require "spinoff"
  require "spin_move"
  require "spin_move/spinoff"

  class BookSeat < SpinMove
    extend SpinMove::Spinoff

    def self.call(db, workshop_id, guest, confirm: true)
      transaction(db, immediate: true) do
        workshop = db[:workshops].where(id: workshop_id).first
        next failure(:not_found) if workshop.nil?
        booking_id = db[:bookings].insert(workshop_id: workshop_id, guest: guest)
        next failure(:confirmation_failed) unless confirm
        db[:confirmations].insert(booking_id: booking_id, code: "BK-\#{booking_id}")
        success(booking_id)
      end
    end
  end

  #{COMMON_TAIL}
RUBY

def compile(src, out)
  cmd = [SPINEL, "-O2", "--strict-require", "-I", ROAD_LIB, "-I", SPINOFF_LIB, "-I", MOVE_LIB, src, "-o", out]
  o, e, st = Open3.capture3(*cmd)
  abort "Compile failed (#{src}):\n#{o}\n#{e}" unless st.success?
  out
end

def free_port
  s = TCPServer.new("127.0.0.1", 0)
  port = s.addr[1]
  s.close
  port
end

def ps_cpu_sec(pid)
  out, = Open3.capture2("ps", "-o", "time=", "-p", pid.to_s)
  t = out.strip
  return 0.0 if t.empty?

  parts = t.split(":")
  parts[0].to_f * 60.0 + parts[1].to_f
end

def ps_rss_mb(pid)
  out, = Open3.capture2("ps", "-o", "rss=", "-p", pid.to_s)
  out.strip.to_f / 1024.0
end

def parse_latency_ms(str)
  return 0.0 unless str

  if str.end_with?("us") then str.to_f / 1000.0
  elsif str.end_with?("ms") then str.to_f
  elsif str.end_with?("s") then str.to_f * 1000.0
  else str.to_f
  end
end

def bench_once(bin, route, lua: nil)
  port = free_port
  db_path = File.join(BUILD, "bench_#{Process.pid}_#{port}.sqlite3")
  [db_path, "#{db_path}-wal", "#{db_path}-shm"].each { |f| File.delete(f) if File.exist?(f) }
  pid = spawn({ "PORT" => port.to_s, "WORKERS" => "1", "BENCH_DB" => db_path }, bin, out: File::NULL, err: File::NULL)
  begin
    ready = false
    100.times do
      _, _, st = Open3.capture3("curl", "-sf", "-o", "/dev/null", "http://127.0.0.1:#{port}/up")
      if st.success?
        ready = true
        break
      end
      sleep 0.05
    end
    abort "Server #{bin} did not become ready on port #{port}" unless ready

    wrk_base = ["wrk", "-t#{THREADS}", "-c#{CONNS}"]
    wrk_base += ["-s", lua] if lua
    Open3.capture3(*wrk_base, "-d2s", "http://127.0.0.1:#{port}#{route}")

    c0 = ps_cpu_sec(pid)
    out, err, st = Open3.capture3(*wrk_base, "-d#{DURATION}s", "--latency", "http://127.0.0.1:#{port}#{route}")
    abort "wrk failed: #{err}" unless st.success?
    c1 = ps_cpu_sec(pid)
    rss = ps_rss_mb(pid)

    rps = out[%r{Requests/sec:\s+([0-9.]+)}, 1].to_f
    p99 = parse_latency_ms(out[/^\s*99%\s+(\S+)/, 1])
    non2xx = out[/Non-2xx or 3xx responses:\s+(\d+)/, 1].to_i
    abort "Unexpected non-2xx responses (#{non2xx}) on #{route}:\n#{out}" if non2xx > 0

    cpu_cores = [(c1 - c0) / DURATION.to_f, 0.01].max
    { rps:, cpu_cores:, rps_per_cpu: rps / cpu_cores, p99_ms: p99, rss_mb: rss }
  ensure
    begin
      Process.kill("TERM", pid)
    rescue StandardError
      nil
    end
    sleep 0.2
    begin
      Process.kill("KILL", pid)
    rescue StandardError
      nil
    end
    begin
      Process.wait(pid)
    rescue StandardError
      nil
    end
    [db_path, "#{db_path}-wal", "#{db_path}-shm"].each { |f| File.delete(f) if File.exist?(f) }
  end
end

def stats(arr)
  n = arr.length
  sorted = arr.sort
  median = n.odd? ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
  mean = arr.sum / n.to_f
  sd = n > 1 ? Math.sqrt(arr.sum { |x| (x - mean)**2 } / (n - 1).to_f) : 0.0
  { mean:, median:, sd:, cv: mean == 0.0 ? 0.0 : (sd / mean.abs) * 100.0 }
end

T95 = { 5 => 2.571, 6 => 2.447, 7 => 2.365, 8 => 2.306, 9 => 2.262, 10 => 2.228, 11 => 2.201 }.freeze

ver, = Open3.capture3(SPINEL, "--version")
puts "Spinel: #{ver.strip}"
puts "wrk:    -t#{THREADS} -c#{CONNS} -d#{DURATION}s, #{PAIRS} ABBA pairs"
puts

base_bin = File.join(BUILD, "base_server")
cand_bin = File.join(BUILD, "cand_server")
unless ENV["SKIP_COMPILE"] == "1" && File.executable?(base_bin) && File.executable?(cand_bin)
  compile(BASE_SRC, base_bin)
  compile(CAND_SRC, cand_bin)
end
puts "Built base (#{File.size(base_bin) / 1024} KiB) and cand (#{File.size(cand_bin) / 1024} KiB)"
puts

[
  ["POST /api/workshops/1/bookings", "/api/workshops/1/bookings", POST_LUA],
  ["GET /up", "/up", nil]
].each do |label, route, lua|
  b_rows = []
  c_rows = []
  PAIRS.times do |i|
    if i.even?
      b_rows << bench_once(base_bin, route, lua:)
      c_rows << bench_once(cand_bin, route, lua:)
    else
      c_rows << bench_once(cand_bin, route, lua:)
      b_rows << bench_once(base_bin, route, lua:)
    end
  end

  b_rps = stats(b_rows.map { |r| r[:rps] })
  c_rps = stats(c_rows.map { |r| r[:rps] })
  b_rcpu = stats(b_rows.map { |r| r[:rps_per_cpu] })
  c_rcpu = stats(c_rows.map { |r| r[:rps_per_cpu] })
  b_p99 = stats(b_rows.map { |r| r[:p99_ms] })
  c_p99 = stats(c_rows.map { |r| r[:p99_ms] })
  deltas_rcpu = b_rows.zip(c_rows).map { |b, c| ((c[:rps_per_cpu] - b[:rps_per_cpu]) / b[:rps_per_cpu]) * 100.0 }
  ds = stats(deltas_rcpu)
  t95 = T95[PAIRS - 1] || 2.131
  se = ds[:sd] / Math.sqrt(PAIRS)
  ci_lo = ds[:mean] - t95 * se
  ci_hi = ds[:mean] + t95 * se
  mde = (t95 + 0.85) * se

  puts "=== #{label} ==="
  puts format("  base: %7.0f req/s (CV=%.1f%%) | %7.0f req/cpu-s (CV=%.1f%%) | p99=%.2fms | rss=%.0fMB",
    b_rps[:median], b_rps[:cv], b_rcpu[:median], b_rcpu[:cv], b_p99[:median], b_rows.last[:rss_mb])
  puts format("  cand: %7.0f req/s (CV=%.1f%%) | %7.0f req/cpu-s (CV=%.1f%%) | p99=%.2fms | rss=%.0fMB",
    c_rps[:median], c_rps[:cv], c_rcpu[:median], c_rcpu[:cv], c_p99[:median], c_rows.last[:rss_mb])
  puts format("  req/cpu-s paired delta: mean=%+.2f%% median=%+.2f%% 95%%CI=[%+.2f%%, %+.2f%%] MDE=%.2f%%",
    ds[:mean], ds[:median], ci_lo, ci_hi, mde)
  puts
end
