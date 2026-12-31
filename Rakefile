# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "shellwords"

RSpec::Core::RakeTask.new(:spec)

# The parallel spec run: files knapsack-packed by recorded runtime. The suite is
# parallel-safe by construction (tmpdirs, per-pid sockets, injected env), and the
# untagged posture guards live in a real spec file (spec/network_posture_spec.rb),
# so no worker re-runs what another already owns.
#
# GROUPING is measured and still holds: parallel_tests' default groups by file
# SIZE, and this suite's slowest files are small ones that are slow for reasons
# size cannot see (a real subprocess kill, a sweep build). RuntimeLogger
# re-records per-file runtimes into the gitignored tmp log on every run; the next
# run packs by them. A fresh clone has no log yet and `--group-by runtime` raises
# ENOENT rather than falling back, so the fallback lives here.
#
# The WORKER-COUNT reasoning that used to sit here is RETIRED rather than deleted,
# because a deleted number invites someone to re-derive it. It said boot and specs
# were CPU-bound and that 16 workers beat 8 on CPU but not on wall (3.4s vs 2.7s).
# That was genuinely measured -- on a 5518-example suite running in ~3s. This suite
# is 10865 examples at 21-35s and is subprocess-bound, so the measurement no longer
# transfers. What replaced it is beside `spec_workers` below.
desc "Run the spec suite in parallel"
task :pspec do
  runtime_log = "tmp/parallel_runtime_rspec.log"
  # A partial log (CI restores one) must not raise; missing files weigh the average known runtime.
  group_by = File.exist?(runtime_log) ? "--group-by runtime --allowed-missing 100 " : ""
  command = "bundle exec parallel_rspec spec -n #{spec_workers} #{group_by}--test-options " \
            "'--format progress --format ParallelTests::RSpec::RuntimeLogger --out #{runtime_log}'"
  # Two suites at once share TMPDIR and give false reds, so a second run waits for the first.
  require "lain"
  command = scoped_to_suite_slice(command)
  Lain::Isolation::SuiteLock.holding(paths: Lain::Paths.new, notice: ->(text) { warn text }) do
    sh({ "LAIN_SLOW" => "1" }, command)
  end
end

# One cgroup scope around the whole run, so a runaway worker cannot take the desktop down with it.
# MemoryMax counts page cache, so the cap is a base for the parent and git children plus a share per worker
# (measured peak 7.65 GiB across 12 workers, about 640MB each with their subprocesses, so suite growth is what
# pushes the cap). The command stays one shell string for `sh`.
def suite_memory_max
  "#{2048 + (768 * spec_workers)}M"
end

def scoped_to_suite_slice(command)
  limits = Lain::Limits.detect
  return command if limits.equal?(Lain::Limits::None)

  Shellwords.join(Lain::Limits::Scope.new(memory_max: suite_memory_max).wrap(["sh", "-c", command], env: ENV).argv)
end

# A deliberately CONSERVATIVE default, and not the fastest count -- which is the
# one thing the previous version of this comment got right for the wrong reason.
#
# It used to say the constraint is MEMORY rather than CPU. Measured 2026-08-05 on
# an 8-physical/15.9G box, neither is: at `physical - 1` the machine is 52.6%
# idle, because a worker blocked in `git` holds no core, and memory never came
# near binding -- zero swap growth at every count, memory pressure 0.35%, 6.9G
# still available. What actually stops the count paying is kernel spawn cost;
# past ~11 workers the marginal one buys system time rather than throughput. The
# measured optimum there was 12-14 workers, with `physical - 1` the WORST count
# tried (median 31.8s against 24.4s). CLAUDE.md carries the readings.
#
# The default stays below that anyway, because those are ONE box's numbers and
# generalising from one box is the error this reasoning is being corrected for.
# The two risks are not symmetric either: guessing low costs wall time a developer
# can see and fix with `LAIN_SPEC_WORKERS`, while guessing high risks an OOM kill,
# and parallel_tests does not fail loudly when that happens -- the run reports only
# the examples that SURVIVED (4523 of 5518 on the run that prompted the original
# note) and exits non-zero, which reads as a broken commit rather than a starved
# machine. So: a floor for hardware nobody has measured, not a recommendation.
# On a box you know, set `LAIN_SPEC_WORKERS` above it.
def spec_workers
  override = Integer(ENV.fetch("LAIN_SPEC_WORKERS", ""), exception: false)
  return override if override&.positive?

  [physical_cores - 1, 1].max
end

# `lscpu -p=core` yields one line per LOGICAL cpu naming its physical core;
# the unique count is the physical-core count. Logical count as the fallback
# for platforms without lscpu -- over-provisioned beats zero workers.
def physical_cores
  require "etc"
  cores = `lscpu -p=core 2>/dev/null`.lines.grep_v(/\A#/).map(&:to_i).uniq.size
  cores.positive? ? cores : Etc.nprocessors
end

# pre-commit runs its HOOKS serially -- overlap between checks has to happen
# inside one hook. `rake compile check` is that hook's entry: compile once
# (the extension, which both need, and the lain-fence binary), then rubocop and
# the parallel spec run fan out together. Their streamed output may interleave;
# each tool's summary block still lands intact at its end.
multitask check: %i[pspec rubocop]

# The lain-daemon release binary `Lain::Daemon::Launch` runs. The git sha is stamped in here
# because the binary reports it as its build id and has no .git to ask at run time.
namespace :daemon do
  desc "Compile the lain-daemon release binary"
  task :build do
    sha = `git rev-parse --short=12 HEAD 2>/dev/null`.strip
    sh(sha.empty? ? {} : { "LAIN_GIT_SHA" => sha }, "cargo build -p lain-daemon --release")
  end
end

# Re-derives the canonical vectors in ext/lain/corpus from Canonical, on the manifest's seed unless CORPUS_SEED
# names another; the other 4 files are frozen and carried through. CORPUS_SHA is required, because a default would
# rewrite the manifest's sha, the stated provenance of the 4 carried files.
namespace :conformance do
  desc "Regenerate the canonical conformance vectors (CORPUS_SHA names the commit the corpus was generated on)"
  task :corpus do
    $LOAD_PATH.unshift(File.expand_path("lib", __dir__))
    require "lain"
    require_relative "spec/conformance/corpus_generator"
    sha = ENV.fetch("CORPUS_SHA") do
      raise "conformance:corpus needs CORPUS_SHA, the commit the corpus was generated on"
    end
    seed = ENV["CORPUS_SEED"]&.then { Integer(_1) } || ConformanceCorpus.recorded_seed
    ConformanceCorpus.write!(seed:, sha:)
  end
end

require "rubocop/rake_task"

RuboCop::RakeTask.new

require "rb_sys/extensiontask"

task build: :compile

GEMSPEC = Gem::Specification.load("lain.gemspec")

RbSys::ExtensionTask.new("lain", GEMSPEC) do |ext|
  ext.lib_dir = "lib/lain"
end

task :compile do
  if RbConfig::CONFIG["host_os"].include?("linux")
    sh "cargo build -p lain-fence --release"
  else
    puts "lain-fence is Linux-only and was not built; the sandbox will run degraded"
  end
end

MUTANT_FILES = %w[canonical event digest dag graph nogvl bm25 toml_table entropy regions/decide recurrences]
               .map { |f| "ext/lain/src/#{f}.rs" }.freeze
# cargo-mutants exits 2 for a missed mutant and 3 for a timeout: both are results to read, not a failed sweep.
MUTANT_EXITS = [0, 2, 3].freeze

# A mutant that gives every event 1 digest makes a graph walk endless, and 1 test process then takes the machine's
# memory. Past the cap its allocation aborts, which counts as caught. The unmutated tests need 2 GB of address space.
def mutant_memory_cap
  return {} unless RbConfig::CONFIG["host_os"].include?("linux")

  triple = `rustc --print host-tuple`.strip.upcase.tr("-", "_")
  { "CARGO_TARGET_#{triple}_RUNNER" => "prlimit --as=#{5 << 29}" }
end

# Level 1 runs the tests about 2.5 times faster and keeps the debug assertions and overflow checks. A target directory
# shared by the parallel jobs tests 1 job's mutant against another's binary, so none is passed on.
def mutant_build
  { "CARGO_PROFILE_DEV_OPT_LEVEL" => "1", "CARGO_PROFILE_DEV_DEBUG" => "0",
    "CARGO_TARGET_DIR" => nil, "CARGO_BUILD_TARGET_DIR" => nil }
end

desc "Mutation sweep by hand: lists each change to the Rust that no cargo test caught"
task "rust:mutants" do
  out = File.join(ENV.fetch("TMPDIR", "tmp"), "lain-mutants")
  files = ENV.fetch("LAIN_MUTANT_FILES", MUTANT_FILES.join(",")).split(",")
  timeout = ENV.fetch("LAIN_MUTANT_TIMEOUT", "300")
  # The ffi modules are compiled only into the extension, so cargo test cannot catch a mutant there.
  command = %w[nice -n 10 cargo mutants -p lain -j 4 --exclude-re ffi:: --timeout] + [timeout, "--output", out]
  system(mutant_memory_cap.merge(mutant_build), *command, *files.flat_map { |f| ["--file", f] })
  status = Process.last_status.exitstatus
  abort "cargo mutants exited #{status.inspect}, not one of #{MUTANT_EXITS}" unless MUTANT_EXITS.include?(status)
end

task default: %i[compile pspec rubocop]
