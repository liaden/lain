# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "rbconfig"

# The spawner is always injected: nothing here starts a lain process, and the
# state dir is a throwaway. A launch decides from names, stamps and mtimes
# only; the child it spawns reads the session and decides whether to run.
RSpec.describe Lain::CLI::ImproveSchedule do
  around do |example|
    Dir.mktmpdir("lain-improve-schedule") do |dir|
      @state = File.join(dir, "state")
      @project = File.realpath(File.join(dir, "project").tap { FileUtils.mkdir_p(_1) })
      example.run
    end
  end

  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @state })) }
  let(:now) { Time.utc(2026, 9, 11, 12) }
  let(:spawned) { [] }
  let(:spawner) { ->(argv, **options) { spawned << [argv, options] } }
  let(:program) { "/opt/lain/exe/lain" }

  def schedule(program: self.program, enabled: -> { true }, clock: -> { now })
    described_class.new(root: @project, paths:, clock:, spawner:, program:, enabled:)
  end

  def sessions = paths.filing_dir(root: @project)

  def record(name, hours_old: 5)
    path = File.join(sessions, name)
    File.write(path, "not even json\n")
    File.utime(now - (hours_old * 3600), now - (hours_old * 3600), path)
  end

  def improved_names = spawned.map { _1.first.last }

  it "spawns one detached improve of the newest session, once a day, and marks it seen" do
    record("20260910T100000Z.ndjson")

    2.times { schedule.call }

    expect(spawned.size).to eq(1)
    argv, options = spawned.first
    expect(argv).to eq([RbConfig.ruby, program, "improve", "--if-friction", "20260910T100000Z.ndjson"])
    expect(options).to include(chdir: @project, in: File::NULL, pgroup: true)
    expect([options[:out], options[:err]]).to eq([[schedule.log_path, "a"], [schedule.log_path, "a"]])
    expect(File.read(schedule.send(:seen_path))).to eq("20260910T100000Z.ndjson\n")
  end

  it "has no command until a session is chosen, so it cannot name a nil one" do
    expect(schedule).not_to respond_to(:command)
  end

  it "never opens a session file's body" do
    record("20260910T100000Z.ndjson")
    %i[open read foreach binread readlines].each do |reader|
      allow(File).to receive(reader).and_wrap_original do |original, path, *args, **kwargs, &block|
        raise "launch read #{path}" if path.to_s.end_with?(".ndjson")

        original.call(path, *args, **kwargs, &block)
      end
    end

    expect(schedule.call).to be(true)
  end

  it "does not hand the same session over again a day later" do
    record("20260910T100000Z.ndjson")
    schedule.call

    expect(schedule(clock: -> { now + (25 * 3600) }).call).to be(false)
    expect(spawned.size).to eq(1)
  end

  it "holds a newer session to the next day while today's pass has gone out" do
    record("20260910T100000Z.ndjson")
    schedule.call
    record("20260911T100000Z.ndjson")

    expect(schedule.call).to be(false)
    expect(schedule(clock: -> { now + (25 * 3600) }).call).to be(true)
    expect(improved_names).to eq(%w[20260910T100000Z.ndjson 20260911T100000Z.ndjson])
  end

  it "leaves out a session written to within the hour, and a .btw one" do
    record("20260910T100000Z.ndjson")
    record("20260911T090000Z.ndjson", hours_old: 0.2)
    record("20260911T100000Z.btw.ndjson")

    schedule.call

    expect(improved_names).to eq(%w[20260910T100000Z.ndjson])
  end

  it "spawns nothing when there is no session" do
    expect(schedule.call).to be(false)
    expect(spawned).to be_empty
  end

  it "spawns nothing when the user turned it off" do
    record("20260910T100000Z.ndjson")

    expect(schedule(enabled: -> { false }).call).to be(false)
    expect(spawned).to be_empty
  end

  it "counts a config it cannot read as off, so a launch is never refused by it" do
    record("20260910T100000Z.ndjson")
    unreadable = -> { raise Lain::Config::Refusal.new("bad", path: "/u/config.rb:1") }

    expect(schedule(enabled: unreadable).call).to be(false)
    expect(spawned).to be_empty
  end

  it "spawns nothing from a launcher that is not lain" do
    record("20260910T100000Z.ndjson")

    expect(schedule(program: "/usr/bin/rspec").call).to be(false)
    expect(spawned).to be_empty
  end

  it "keeps its stamp apart from the worktree reap's" do
    expect(schedule.stamp_path).not_to eq(Lain::CLI::GcSchedule.new(root: @project, paths:).stamp_path)
  end

  it "is on when the user has no config.rb" do
    record("20260910T100000Z.ndjson")

    expect(described_class.new(root: @project, paths:, clock: -> { now }, spawner:, program:).call).to be(true)
  end
end
