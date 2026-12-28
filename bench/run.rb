#!/usr/bin/env ruby
# frozen_string_literal: true

# Statistical benchmark runner for spin-move.
#
# Compiles baseline and candidate scripts with the same Spinel revision and flags
# (-O2 --strict-require), runs warmed alternating ABBA pairs, reports:
#   - baseline variation (CV%) and smallest slowdown reliably detectable (MDE%)
#   - paired relative differences (mean, median, 95% CI)
#   - CRuby allocations per operation
#   - verdict: PASS, FAIL (regression), or INCONCLUSIVE
#
# Usage:
#   SPINEL_ROOT=/path/to/spinel ruby bench/run.rb --calibrate
#   SPINEL_ROOT=/path/to/spinel ruby bench/run.rb --candidate bench/explicit_booking.rb
#   SPINEL_ROOT=/path/to/spinel ruby bench/run.rb --baseline bench/spinoff_baseline.rb \
#     --candidate bench/spinoff_candidate.rb --iters 500 --pairs 12

require "fileutils"
require "open3"
require "optparse"

ROOT = File.expand_path("..", __dir__)
BUILD_DIR = File.join(ROOT, "build", "bench")

opts = {
  baseline: File.join(ROOT, "bench", "baseline_booking.rb"),
  candidate: nil,
  calibrate: false,
  modes: %w[success early late],
  iters: 3_000_000,
  warmup: 200_000,
  pairs: 16,
  spinel_root: ENV["SPINEL_ROOT"],
  extra_flags: [],
  include_dirs: [File.join(ROOT, "lib")],
}

OptionParser.new do |o|
  o.banner = "Usage: ruby bench/run.rb [options]"
  o.on("--baseline PATH", "Baseline Ruby script") { |v| opts[:baseline] = File.expand_path(v) }
  o.on("--candidate PATH", "Candidate Ruby script") { |v| opts[:candidate] = File.expand_path(v) }
  o.on("--calibrate", "Run baseline vs baseline to measure noise and MDE") { opts[:calibrate] = true }
  o.on("--modes LIST", "Comma-separated modes (default: success,early,late)") { |v| opts[:modes] = v.split(",") }
  o.on("--iters N", Integer, "Iterations per sample") { |v| opts[:iters] = v }
  o.on("--warmup N", Integer, "Warmup iterations per process") { |v| opts[:warmup] = v }
  o.on("--pairs N", Integer, "Number of ABBA pairs (default: 16)") { |v| opts[:pairs] = v }
  o.on("--spinel-root DIR", "Spinel checkout root") { |v| opts[:spinel_root] = v }
  o.on("-I DIR", "Additional include directory") { |v| opts[:include_dirs] << File.expand_path(v) }
  o.on("--flag ARG", "Additional Spinel flag (repeatable)") { |v| opts[:extra_flags] << v }
end.parse!(ARGV)

def resolve_spinel(spinel_root)
  if spinel_root && !spinel_root.empty?
    bin = File.join(File.expand_path(spinel_root), "bin", "spinel")
    abort "No spinel at #{bin}" unless File.executable?(bin)
    return bin
  end
  bin = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |d| File.join(d, "spinel") }.find { |p| File.executable?(p) }
  abort "No spinel found; set SPINEL_ROOT" unless bin
  bin
end

def compile_native(spinel, src, out, include_dirs, extra_flags)
  FileUtils.mkdir_p(File.dirname(out))
  flags = include_dirs.uniq.flat_map { |d| ["-I", d] } + extra_flags
  cmd = [spinel, "-O2", "--strict-require", *flags, src, "-o", out]
  out_s, err_s, st = Open3.capture3(*cmd)
  unless st.success?
    abort "Compile failed (#{cmd.join(" ")}):\n#{out_s}\n#{err_s}"
  end
  out
end

def run_once(bin, mode, iters, warmup)
  out_s, err_s, st = Open3.capture3(bin, mode, iters.to_s, warmup.to_s, "1")
  abort "Run failed (#{bin} #{mode}):\n#{out_s}\n#{err_s}" unless st.success?
  ns = out_s[/ns_per_op=([0-9.]+)/, 1]
  cs = out_s[/checksum=(-?[0-9]+)/, 1]
  abort "Could not parse output from #{bin}: #{out_s.inspect}" unless ns && cs
  [ns.to_f, cs.to_i]
end

def cruby_alloc(src, mode, iters, include_dirs)
  flags = include_dirs.uniq.flat_map { |d| ["-I", d] }
  env = { "SPIN_MOVE_ALLOC" => "1" }
  out_s, err_s, st = Open3.capture3(env, RbConfig.ruby, *flags, src, mode, iters.to_s, "100", "1")
  abort "CRuby alloc run failed (#{src} #{mode}):\n#{out_s}\n#{err_s}" unless st.success?
  alloc = out_s[/alloc_per_op=([0-9.]+)/, 1]
  cs = out_s[/checksum=(-?[0-9]+)/, 1]
  [alloc ? alloc.to_f : nil, cs ? cs.to_i : nil]
end

# Two-sided t critical values for 95% CI (alpha=0.05) by df = n - 1.
def t_crit_95(df)
  table = {
    1 => 12.706, 2 => 4.303, 3 => 3.182, 4 => 2.776, 5 => 2.571,
    6 => 2.447, 7 => 2.365, 8 => 2.306, 9 => 2.262, 10 => 2.228,
    11 => 2.201, 12 => 2.179, 13 => 2.160, 14 => 2.145, 15 => 2.131,
    16 => 2.120, 17 => 2.110, 18 => 2.101, 19 => 2.093, 20 => 2.086,
    24 => 2.064, 29 => 2.045, 30 => 2.042, 40 => 2.021, 60 => 2.000,
  }
  return table[df] if table.key?(df)
  return 1.96 if df > 60
  keys = table.keys.sort
  k = keys.find { |x| x >= df } || 60
  table[k]
end

def stats(arr)
  n = arr.length
  sorted = arr.sort
  median = n.odd? ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
  mean = arr.sum / n.to_f
  var = n > 1 ? arr.sum { |x| (x - mean) ** 2 } / (n - 1).to_f : 0.0
  sd = Math.sqrt(var)
  { n: n, mean: mean, median: median, sd: sd, cv_pct: mean == 0.0 ? 0.0 : (sd / mean.abs) * 100.0 }
end

spinel = resolve_spinel(opts[:spinel_root])
spinel_ver, = Open3.capture3(spinel, "--version")
puts "Spinel: #{spinel_ver.strip}"
puts "Flags:  -O2 --strict-require #{opts[:extra_flags].join(" ")}".strip
puts "Pairs:  #{opts[:pairs]} (ABBA alternating), iters=#{opts[:iters]}, warmup=#{opts[:warmup]}"
puts

base_bin = compile_native(spinel, opts[:baseline], File.join(BUILD_DIR, File.basename(opts[:baseline], ".rb")), opts[:include_dirs], opts[:extra_flags])
cand_src = opts[:calibrate] ? opts[:baseline] : opts[:candidate]
abort "Pass --calibrate or --candidate PATH" unless cand_src
cand_bin = opts[:calibrate] ? base_bin : compile_native(spinel, cand_src, File.join(BUILD_DIR, File.basename(cand_src, ".rb")), opts[:include_dirs], opts[:extra_flags])

overall_ok = true

opts[:modes].each do |mode|
  base_vals = []
  cand_vals = []
  rel_diffs = []
  expected_cs = nil

  opts[:pairs].times do |p|
    # ABBA order cancels monotonic thermal or clock drift.
    if p.even?
      b, b_cs = run_once(base_bin, mode, opts[:iters], opts[:warmup])
      c, c_cs = run_once(cand_bin, mode, opts[:iters], opts[:warmup])
    else
      c, c_cs = run_once(cand_bin, mode, opts[:iters], opts[:warmup])
      b, b_cs = run_once(base_bin, mode, opts[:iters], opts[:warmup])
    end
    abort "Checksum mismatch on #{mode}: baseline=#{b_cs} candidate=#{c_cs}" unless b_cs == c_cs
    expected_cs ||= b_cs
    base_vals << b
    cand_vals << c
    rel_diffs << ((c - b) / b) * 100.0
  end

  bs = stats(base_vals)
  cs = stats(cand_vals)
  ds = stats(rel_diffs)
  t95 = t_crit_95(ds[:n] - 1)
  se = ds[:sd] / Math.sqrt(ds[:n])
  ci_lo = ds[:mean] - t95 * se
  ci_hi = ds[:mean] + t95 * se
  # Minimum detectable slowdown at alpha=0.05 (two-sided), power=80% (t_0.80 ~ 0.85):
  mde = (t95 + 0.85) * se

  alloc_iters = [opts[:iters], 2_000].min
  base_alloc, b_acs = cruby_alloc(opts[:baseline], mode, alloc_iters, opts[:include_dirs])
  cand_alloc, c_acs = cruby_alloc(cand_src, mode, alloc_iters, opts[:include_dirs])
  abort "CRuby alloc checksum mismatch on #{mode}: baseline=#{b_acs} candidate=#{c_acs}" unless b_acs == c_acs

  verdict = if opts[:calibrate]
              "CALIBRATED"
            elsif ci_lo > 0.0
              overall_ok = false
              "FAIL (repeatable slowdown)"
            elsif ci_hi <= [mde, 3.0].max
              "PASS"
            else
              overall_ok = false
              "INCONCLUSIVE (CI too wide)"
            end

  puts format("mode=%-8s base=%7.3f ns/op (CV=%.2f%%)  cand=%7.3f ns/op (CV=%.2f%%)",
              mode, bs[:median], bs[:cv_pct], cs[:median], cs[:cv_pct])
  puts format("              paired delta: mean=%+.2f%% median=%+.2f%% 95%%CI=[%+.2f%%, %+.2f%%] MDE=%.2f%%",
              ds[:mean], ds[:median], ci_lo, ci_hi, mde)
  puts format("              CRuby alloc/op: base=%.2f cand=%.2f  checksum=%d  => %s",
              base_alloc, cand_alloc, expected_cs, verdict)
end

exit(overall_ok ? 0 : 1)
