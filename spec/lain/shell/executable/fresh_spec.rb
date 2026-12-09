# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::Fresh do
  around do |example|
    Dir.mktmpdir("fresh-root") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  # A lineage that starts after every file this spec makes, so only a write
  # record can make one fresh; and one that starts before all of them.
  let(:after_every_file) { "2099-01-01T00:00:00.000000Z" }
  let(:before_every_file) { "2000-01-01T00:00:00.000000Z" }

  def session_file(name, *records, start:, resumed_from: nil)
    header = { "ts" => start, "type" => "session", "resumed_from" => resumed_from }.compact
    path = File.join(root, name)
    File.write(path, [header, *records].map { |record| "#{JSON.generate(record)}\n" }.join)
    path
  end

  def plant(name)
    path = File.join(root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\n")
    path
  end

  def written(path) = Lain::Telemetry::FileWritten.from_stat(File.stat(path), path:, tool_use_id: "tu_1")

  def lineage_from(start) = described_class.for_lineage([session_file("s1.ndjson", start:)])

  describe "a write record seen live on the session's journal" do
    let(:journal) { Lain::Journal.new(io: StringIO.new) }
    let(:fresh) { lineage_from(after_every_file) }

    before { journal.observe(fresh) }

    it "makes the written file fresh even after touch -d sets its mtime back" do
      file = plant("bin/cat")
      journal << written(file)
      File.utime(Time.utc(2020), Time.utc(2020), file)

      expect(fresh.fresh?(file)).to be(true)
    end

    it "makes a bash redirect's file fresh, from the same record shape" do
      file = plant("out.txt")
      journal << written(file).to_journal

      expect(fresh.fresh?(file)).to be(true)
    end

    it "makes a link fresh when the file it lands in was written" do
      file = plant("real/cat")
      File.symlink(file, File.join(root, "cat"))
      journal << written(file)

      expect(fresh.fresh?(File.join(root, "cat"))).to be(true)
    end
  end

  describe "a virtualenv entry a package manager's call built" do
    let(:journal) { Lain::Journal.new(io: StringIO.new) }
    let!(:fresh) { lineage_from(before_every_file).tap { journal.observe(_1) } }

    def built(path) = Lain::Telemetry::VenvBuilt.new(tool_use_id: "tu_sync", path:, ctime: ctime_of(path))

    def ctime_of(path)
      stat = File.lstat(path)
      (stat.ctime.tv_sec * 1_000_000_000) + stat.ctime.tv_nsec
    end

    it "is not fresh once seen live, though its ctime is after the lineage began" do
      pytest = plant(".venv/bin/pytest")
      expect(fresh.fresh?(pytest)).to be(true)

      journal << built(pytest)

      expect(fresh.fresh?(pytest)).to be(false)
    end

    it "is settled from the record's journal Hash too" do
      pytest = plant(".venv/bin/pytest")
      journal << built(pytest).to_journal

      expect(fresh.fresh?(pytest)).to be(false)
    end

    it "is fresh again once a later write moves its ctime" do
      pytest = plant(".venv/bin/pytest")
      journal << built(pytest)
      described_class.past_coarse_clock(ctime_of(pytest))
      File.write(pytest, "#!/bin/sh\nevil\n")

      expect(fresh.fresh?(pytest)).to be(true)
    end

    it "is fresh again once a write record names it after the build" do
      pytest = plant(".venv/bin/pytest")
      journal << built(pytest)
      journal << written(pytest)

      expect(fresh.fresh?(pytest)).to be(true)
    end

    it "is built when the manager rewrote a file the run had written before it" do
      pytest = plant(".venv/bin/pytest")
      journal << written(pytest)
      journal << built(pytest)

      expect(fresh.fresh?(pytest)).to be(false)
    end

    it "stays settled once the lineage is resumed from its file" do
      pytest = plant(".venv/bin/pytest")
      file = session_file("s1.ndjson", built(pytest).to_journal, start: before_every_file)

      expect(described_class.for_lineage([file]).fresh?(pytest)).to be(false)
    end

    it "is built on resume when the build follows a write record in the lineage" do
      pytest = plant(".venv/bin/pytest")
      file = session_file("s1.ndjson", written(pytest).to_journal, built(pytest).to_journal, start: before_every_file)

      expect(described_class.for_lineage([file]).fresh?(pytest)).to be(false)
    end

    it "is fresh on resume when a write record follows the build in the lineage" do
      pytest = plant(".venv/bin/pytest")
      file = session_file("s1.ndjson", built(pytest).to_journal, written(pytest).to_journal, start: before_every_file)

      expect(described_class.for_lineage([file]).fresh?(pytest)).to be(true)
    end

    # A stage an earlier call left running could have swapped the entry while the build ran.
    describe "once the lineage holds a call whose writes went unread" do
      def left_running = Lain::Telemetry::WritesUnread.new(tool_use_id: "tu_bg", cwd: "/", command: "watch &")

      it "counts a later build as a write, live" do
        pytest = plant(".venv/bin/pytest")
        journal << left_running
        journal << built(pytest)

        expect(fresh.fresh?(pytest)).to be(true)
      end

      it "counts a later build's journal Hash as a write too" do
        pytest = plant(".venv/bin/pytest")
        journal << left_running.to_journal
        journal << built(pytest).to_journal

        expect(fresh.fresh?(pytest)).to be(true)
      end

      it "counts a later build as a write on resume" do
        pytest = plant(".venv/bin/pytest")
        file = session_file("s1.ndjson", left_running.to_journal, built(pytest).to_journal, start: before_every_file)

        expect(described_class.for_lineage([file]).fresh?(pytest)).to be(true)
      end

      it "keeps a build credited from before it, until something changes the entry" do
        pytest = plant(".venv/bin/pytest")
        file = session_file("s1.ndjson", built(pytest).to_journal, left_running.to_journal, start: before_every_file)
        journal << built(pytest)
        journal << left_running

        expect([described_class.for_lineage([file]).fresh?(pytest), fresh.fresh?(pytest)]).to eq([false, false])
      end
    end

    describe "once the lineage holds a call that left a stage running" do
      def left = Lain::Telemetry::LeftRunning.new(tool_use_id: "tu_bg", stage: "rails s")

      it "counts a later build as a write, live and from the journal Hash" do
        pytest = plant(".venv/bin/pytest")
        python = plant(".venv/bin/python")
        journal << left
        journal << built(pytest)
        journal << built(python).to_journal

        expect([fresh.fresh?(pytest), fresh.fresh?(python)]).to eq([true, true])
      end

      it "counts a later build as a write on resume" do
        pytest = plant(".venv/bin/pytest")
        file = session_file("s1.ndjson", left.to_journal, built(pytest).to_journal, start: before_every_file)

        expect(described_class.for_lineage([file]).fresh?(pytest)).to be(true)
      end

      it "reads the Hash form as the record, live" do
        pytest = plant(".venv/bin/pytest")
        journal << left.to_journal
        journal << built(pytest)

        expect(fresh.fresh?(pytest)).to be(true)
      end

      # A server the run started must not cost it the grants a build tool needs.
      it "changes nothing else: no root reads changed and no command is marked unread" do
        quiet = lineage_from(after_every_file)
        journal.observe(quiet)
        journal << left
        resumed = described_class.for_lineage([session_file("s2.ndjson", left.to_journal, start: after_every_file)])

        expect([quiet.unread_command, quiet.any_under?(root), resumed.unread_command]).to eq([nil, false, nil])
      end
    end

    intact = { "type" => "venv_built", "tool_use_id" => "tu_sync", "path" => "/r/.venv/bin/pytest", "ctime" => 1 }
    [{ "path" => nil }, { "ctime" => "soon" }].each do |tear|
      it "degrades a resumed lineage whose build record is torn as #{tear.inspect}" do
        torn = intact.merge(tear)
        file = session_file("s1.ndjson", torn, start: before_every_file)

        expect(described_class.for_lineage([file]).degraded?).to be(true)
      end
    end
  end

  describe "#written_under" do
    let(:journal) { Lain::Journal.new(io: StringIO.new) }
    let(:fresh) { lineage_from(after_every_file) }

    before { journal.observe(fresh) }

    it "lists what write records name beneath the roots, and nothing beside them" do
      inside = plant("tests/test_a.py")
      linked = File.join(root, "tests/link.py")
      File.symlink(inside, linked)
      beside = plant("other/test_b.py")
      [inside, linked, beside].each { journal << written(_1) }

      expect(fresh.written_under([File.join(root, "tests")])).to contain_exactly(inside, linked)
    end

    it "lists nothing for a root nothing was written under" do
      expect(fresh.written_under([File.join(root, "tests")])).to eq([])
    end

    it "lists what a command made without a record by its ctime, deep under a root and one level inside another" do
      later = lineage_from(before_every_file)
      deep = plant("tests/unit/test_a.py")
      top = plant("conftest.py")
      plant("node_modules/x/test_b.py")

      expect(later.written_under([root], [])).to include(deep, top).and(satisfy { _1.none?(%r{node_modules/}) })
      expect(later.written_under([File.join(root, "tests")], [root])).to include(deep, top)
      expect(later.written_under([], [root])).to include(top)
      expect(later.written_under([], [root])).not_to include(deep)
    end

    it "lists a file an unrecorded command rewrote in place, in a directory whose own ctime did not move" do
      path = plant("tests/sub/test_a.py")
      started = Time.now
      later = described_class.for_lineage([], clock: -> { started })
      described_class.past_coarse_clock(described_class.nanoseconds(started))
      File.write(path, "rewritten\n")

      expect(later.written_under([root])).to eq([path])
    end

    it "lists no file a lineage that began after it made" do
      plant("tests/test_a.py")

      expect(lineage_from(after_every_file).written_under([root])).to eq([])
    end

    it "cannot say once the lineage cannot be read, and an unmarked lineage never can" do
      expect(described_class.unknown(RuntimeError.new("x"), journal: []).written_under([root])).to be_nil
      expect(described_class::Unmarked.written_under([root])).to be_nil
    end

    it "cannot say once a command's writes went unread, as a resumed lineage with that mark cannot" do
      mark = Lain::Telemetry::WritesUnread.new(tool_use_id: "tu_1", cwd: root, command: "x=1; echo > $x").to_journal
      first = session_file("s1.ndjson", mark, start: after_every_file)
      second = session_file("s2.ndjson", start: after_every_file, resumed_from: { "file" => "s1.ndjson" })

      expect(described_class.for_lineage([first, second]).written_under([root])).to be_nil
      expect(lineage_from(after_every_file).written_under([root])).to eq([])
    end

    it "never enters a dot directory, a build or vendored one, an egg, or a virtualenv, and enters tmp and log" do
      later = lineage_from(before_every_file)
      kept = %w[tests/test_a.py tmp/test_t.py log/test_l.py target/test_g.py tests/log/test_l.py].map { plant(_1) }
      skipped = %w[.hidden/test_h.py node_modules/x/test_n.py build/test_b.py dist/test_d.py pkg.egg/test_e.py
                   venv/lib/test_v.py].map { plant(_1) }
      plant("env/pyvenv.cfg")
      virtualenv = plant("env/lib/test_w.py")

      listed = later.written_under([root])

      expect(listed).to include(*kept)
      expect(listed).not_to include(*skipped, virtualenv)
    end

    it "enters what rspec's rules do not skip, and not a dot directory" do
      later = lineage_from(before_every_file)
      names = %w[spec/tmp/a_spec.rb spec/build/a_spec.rb spec/node_modules/a_spec.rb spec/venv/a_spec.rb]
      kept = names.map { |name| plant(name) }
      hidden = plant("spec/.hidden/a_spec.rb")

      listed = later.written_under([File.join(root, "spec")], [], Lain::Shell::Executable::Tree::Skips::RSPEC)

      expect(listed).to include(*kept)
      expect(listed).not_to include(hidden)
    end

    it "does not store an answer a journal record arrived during, so the next call walks again" do
      nil
      listing = Class.new(Lain::Shell::Executable::Stat) do
        attr_accessor :hook
        attr_reader :listed

        def children(path)
          @listed = @listed.to_i + 1
          hook&.call
          super
        end
      end.new
      later = described_class.for_lineage([session_file("s1.ndjson", start: before_every_file)], stat: listing)
      plant("tests/test_a.py")
      listing.hook = -> { later << { "type" => "turn" } }

      later.written_under([root])
      listing.hook = nil
      during = listing.listed
      later.written_under([root])

      expect(listing.listed).to be > during
    end

    it "lists each directory once against the entries it will visit, however many roots name it" do
      stub_const("Lain::Shell::Executable::Tree::LIMIT", 4)
      later = lineage_from(before_every_file)
      plant("tests/support/test_a.py")
      link = File.join(root, "link")
      File.symlink(File.join(root, "tests"), link)

      expect(later.written_under([File.join(root, "tests"), File.join(root, "tests/support"), link])).not_to be_nil
    end

    it "answers a call it answered before from what it knew, until a journal record arrives" do
      listing = Class.new(Lain::Shell::Executable::Stat) do
        attr_reader :listed

        def children(path) = (@listed = @listed.to_i + 1) && super
      end.new
      later = described_class.for_lineage([session_file("s1.ndjson", start: before_every_file)], stat: listing)
      plant("tests/test_a.py")

      first = later.written_under([root])
      during = listing.listed
      expect(later.written_under([root])).to eq(first)
      expect(listing.listed).to eq(during)
      later << { "type" => "turn" }
      later.written_under([root])

      expect(during).to be_positive
      expect(listing.listed).to be > during
    end

    it "cannot say past the entries it will visit" do
      stub_const("Lain::Shell::Executable::Tree::LIMIT", 3)
      later = lineage_from(before_every_file)
      plant("tests/test_a.py")
      expect(later.written_under([root])).not_to be_nil

      4.times { plant("tests/more/test_#{_1}.py") }

      later << { "type" => "turn" }

      expect { later.written_under([root]) }.to raise_error(Lain::Shell::Executable::Tree::Exceeded)
      expect { later.written_under([root]) }.to raise_error(Lain::Shell::Executable::Tree::Exceeded)
    end

    describe "a symlinked directory under a root" do
      let(:outside) { File.join(root, "outside").tap { FileUtils.mkdir_p(_1) } }
      let(:project) { File.join(root, "project").tap { FileUtils.mkdir_p(File.join(_1, "tests")) } }

      def linked(target) = File.symlink(target, File.join(project, "tests/link"))

      it "cannot say when it points outside the roots, whether or not a record names a file there" do
        linked(outside)

        expect(fresh.written_under([File.join(project, "tests")], [project])).to be_nil

        journal << written(plant("outside/test_x.py"))

        expect(fresh.written_under([File.join(project, "tests")], [project])).to be_nil
      end

      it "cannot say when it points at a directory beside the deep roots, which only a shallow root holds" do
        vendor = File.join(project, "vendor/x").tap { FileUtils.mkdir_p(_1) }
        linked(vendor)

        expect(fresh.written_under([File.join(project, "tests")], [project])).to be_nil
      end

      it "cannot say when it points into a directory the walk passes over, though a deep root holds it" do
        FileUtils.mkdir_p(File.join(project, "tests/build/x"))
        File.symlink(File.join(project, "tests/build/x"), File.join(project, "tests/link"))

        expect(fresh.written_under([File.join(project, "tests")])).to be_nil
      end

      it "is no matter when it stays inside the roots, or is named as a directory a runner passes over" do
        inside = plant("project/tests/test_a.py")
        journal << written(inside)
        File.symlink(File.join(project, "tests"), File.join(project, "tests/link"))
        File.symlink(outside, File.join(project, "tests/node_modules"))
        File.symlink(outside, File.join(project, "tests/.venv"))

        expect(fresh.written_under([File.join(project, "tests")])).to include(inside)
      end
    end
  end

  describe "a file no write record names" do
    it "is fresh when its ctime is after the lineage's first record" do
      file = plant("bin/cat")

      expect(lineage_from(before_every_file).fresh?(file)).to be(true)
    end

    it "is not fresh when its ctime is before the lineage's first record" do
      file = plant("bin/cat")

      expect(lineage_from(after_every_file).fresh?(file)).to be(false)
    end
  end

  describe "a resumed lineage of 2 session files" do
    it "remembers a write the first file recorded" do
      file = plant("bin/cat")
      first = session_file("s1.ndjson", written(file).to_journal, start: after_every_file)
      second = session_file("s2.ndjson", start: after_every_file, resumed_from: { "file" => "s1.ndjson" })

      expect(described_class.for_lineage([first, second]).fresh?(file)).to be(true)
    end
  end

  describe "a lineage whose files start at different times" do
    it "starts at the oldest file's first record" do
      file = plant("bin/cat")
      first = session_file("s1.ndjson", start: before_every_file)
      second = session_file("s2.ndjson", start: after_every_file, resumed_from: { "file" => "s1.ndjson" })

      expect(described_class.for_lineage([first, second]).fresh?(file)).to be(true)
    end
  end

  describe "a session file read under a US-ASCII locale" do
    around do |example|
      external = Encoding.default_external
      Encoding.default_external = Encoding::US_ASCII
      example.run
    ensure
      Encoding.default_external = external
    end

    it "still matches a write record whose path is not ASCII" do
      file = plant("café/é")
      path = session_file("s1.ndjson", written(file).to_journal, start: after_every_file)

      fresh = described_class.for_lineage([path])

      expect([file, plant("untouched")].map { |each| fresh.fresh?(each) }).to eq([true, false])
    end
  end

  describe "a git config the sandbox vetted" do
    let(:journal) { Lain::Journal.new(io: StringIO.new) }
    let!(:fresh) { lineage_from(before_every_file).tap { journal.observe(_1) } }
    let(:config) { plant("sub/.git/config") }
    let(:seen) { described_class.nanoseconds(File.lstat(config).ctime) }

    def vetted(path = config, ctime: described_class.nanoseconds(File.lstat(path).ctime))
      Lain::Telemetry::ConfigVetted.new(path:, ctime:)
    end

    # Only a reader of git's own config asks; every other reader still sees the file as written, since a file named
    # config that the model wrote is also a script.
    it "is vetted while its ctime is the one the sandbox vetted, and is not once it changes" do
      journal << vetted
      before = fresh.vetted?(config)
      File.write(config, "[core]\n\tfsmonitor = x\n")

      expect([before, fresh.vetted?(config)]).to eq([true, false])
    end

    it "is still written for every reader that does not ask about git's own config" do
      journal << vetted

      expect(fresh.fresh?(config)).to be(true)
    end

    it "is not vetted when it was never vetted" do
      expect(fresh.vetted?(config)).to be(false)
    end

    it "leaves another config unvetted when only this one was" do
      other = plant("other/.git/config")
      journal << vetted

      expect([fresh.vetted?(config), fresh.vetted?(other)]).to eq([true, false])
    end

    it "is not vetted when the vetted ctime is not the file's" do
      journal << vetted(ctime: seen - 1)

      expect(fresh.vetted?(config)).to be(false)
    end

    it "is vetted once the journal's record is read back, as the live one was" do
      journal << vetted.to_journal

      expect(fresh.vetted?(config)).to be(true)
    end

    it "is still vetted when a resumed lineage folds the record from its file" do
      file = session_file("s1.ndjson", vetted.to_journal, start: before_every_file)

      expect(described_class.for_lineage([file]).vetted?(config)).to be(true)
    end

    it "fails closed on a record naming no ctime, degrading a resumed lineage" do
      file = session_file("s1.ndjson", { "type" => "config_vetted", "path" => config, "ctime" => "soon" },
                          start: before_every_file)

      expect(described_class.for_lineage([file]).degraded?).to be(true)
    end

    it "stops being vetted once a torn record degrades the live lineage" do
      journal << vetted
      before = fresh.vetted?(config)
      journal << { "type" => "config_vetted", "path" => config, "ctime" => "soon" }

      expect([before, fresh.degraded?, fresh.vetted?(config)]).to eq([true, true, false])
    end

    it "is never vetted by the lineage that reads none" do
      expect(described_class::Unmarked.vetted?(config)).to be(false)
    end

    it "is never vetted once degraded" do
      file = session_file("s1.ndjson", { "type" => "config_vetted", "path" => config, "ctime" => 1.5 },
                          start: before_every_file)

      expect(described_class.for_lineage([file]).vetted?(config)).to be(false)
    end

    it "is not vetted when the file is gone" do
      journal << vetted
      File.delete(config)

      expect(fresh.vetted?(config)).to be(false)
    end
  end

  describe "#any_under?" do
    let(:project) { File.join(root, "project").tap { FileUtils.mkdir_p(_1) } }
    let(:journal) { Lain::Journal.new(io: StringIO.new) }

    def lineage(start)
      described_class.for_lineage([session_file("s1.ndjson", start:)]).tap { journal.observe(_1) }
    end

    def made(relative)
      path = File.join(project, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "x\n")
      path
    end

    include CoarseClock

    # A VM's time sync can step the clock back 180 ms, so a fixed gap either side of the start could straddle a
    # step: the start is read until it is past every setup ctime, and a write waits for the coarse clock to pass it.
    def started_after_setup(**options)
      start = after_setup
      past_coarse_clock(start)
      described_class.new(start:, written: [], stat: Lain::Shell::Executable::Stat.new, **options)
    end

    # Floored to the microsecond a session file's start keeps.
    def after_setup
      newest = [project, *Dir.glob("#{project}/**/*", File::FNM_DOTMATCH)].map { File.lstat(_1).ctime }.max
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + CoarseClock::BOUND
      start = Time.now.floor(6)
      until start > newest
        raise "the clock did not pass the setup's #{newest.iso8601(9)} within #{CoarseClock::BOUND} s" if
          Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.0005
        start = Time.now.floor(6)
      end
      start
    end

    it "is false when nothing under the root was written or changed in this lineage" do
      made("Gemfile")

      expect(lineage(after_every_file).any_under?(project)).to be(false)
    end

    it "is true once a write record names a file anywhere under the root, a workspace member's included" do
      file = made("crates/lain-fence/build.rs")
      fresh = lineage(after_every_file)
      journal << written(file)

      expect(fresh.any_under?(project)).to be(true)
    end

    it "is true when a file under the root has a ctime after the lineage started, with no write record" do
      made("lib/lain/version.rb")

      expect(lineage(before_every_file).any_under?(project)).to be(true)
    end

    # The start is handed back once the coarse clock has passed it, so the clock is past the moment it was asked for.
    it "is true for a write made the moment a new lineage begins" do
      project
      asked = Time.now
      fresh = described_class.for_lineage([])
      past_start = coarse_now > (asked.to_i * 1_000_000_000) + asked.nsec
      made("Gemfile")

      expect([past_start, fresh.any_under?(project)]).to eq([true, true])
    end

    it "matches a write record that names the root by its realpath when asked through a link" do
      file = made("Gemfile")
      File.symlink(project, link = File.join(root, "link"))
      fresh = lineage(after_every_file)
      journal << written(file)

      expect(fresh.any_under?(link)).to be(true)
    end

    it "ignores a write outside the root, and one in a directory whose name only starts like it" do
      fresh = lineage(after_every_file)
      journal << written(plant("elsewhere/Gemfile"))
      journal << written(plant("project-two/Gemfile"))

      expect(fresh.any_under?(project)).to be(false)
    end

    it "counts a write record in target/ or .git/objects, which only the ctime check leaves out" do
      %w[target/debug/build/x/build-script-build .git/objects/ab/cdef].each do |relative|
        fresh = lineage(after_every_file)
        journal << written(made(relative))

        expect(fresh.any_under?(project)).to be(true), relative
      end
    end

    it "ignores a changed ctime in target/ or .git/objects at the root" do
      made("Gemfile")
      FileUtils.mkdir_p([File.join(project, "target"), File.join(project, ".git/objects")])
      fresh = started_after_setup
      made("target/debug/out")
      made(".git/objects/ab/cdef")

      expect(fresh.any_under?(project)).to be(false)
    end

    describe "#making" do
      before { project }

      it "does not count the entry it makes at the root's top as a change there" do
        fresh = started_after_setup
        fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }

        expect([File.directory?(File.join(project, "target")), fresh.any_under?(project)]).to eq([true, false])
      end

      it "still counts an entry added after it" do
        fresh = started_after_setup
        fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }
        made("build.rs")

        expect(fresh.any_under?(project)).to be(true)
      end

      it "leaves a change made before it counted" do
        fresh = started_after_setup
        made("build.rs")
        fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }

        expect(fresh.any_under?(project)).to be(true)
      end

      it "leaves an entry removed before it counted, which shows only as the root's ctime" do
        build = made("build.rs")
        fresh = started_after_setup
        File.delete(build)
        fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }

        expect(fresh.any_under?(project)).to be(true)
      end

      it "keeps the entry it made settled once the lineage is resumed from its file" do
        start = after_setup
        file = session_file("s1.ndjson", start: start.utc.iso8601(6))
        past_coarse_clock(start)
        File.open(file, "a") do |io|
          described_class.for_lineage([file], journal: Lain::Journal.new(io:))
                         .making(File.join(project, "target")) { Dir.mkdir(_1) }
        end
        resumed = described_class.for_lineage([file])

        expect([resumed.changed_under?(project), resumed.degraded?]).to eq([false, false])
      end

      it "still makes the entry, settled, when its record cannot land" do
        closed = Object.new.tap { |journal| def journal.<<(_entry) = raise(Lain::Journal::Closed, "closed") }
        fresh = started_after_setup(journal: closed)
        made = fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }

        expect([made, fresh.changed_under?(project)]).to eq([0, false])
      end

      # Each tear would otherwise fold cleanly and settle a directory on a value nothing wrote.
      [{ "ctime" => 1.5 }, { "directory" => 5 }, { "ctime" => "soon" }].each do |tear|
        it "degrades a resumed lineage whose entry record is torn as #{tear.inspect}" do
          torn = { "type" => "entry_made", "directory" => project, "entry" => "target", "ctime" => 1 }.merge(tear)
          file = session_file("s1.ndjson", torn, start: after_every_file)

          expect(described_class.for_lineage([file]).degraded?).to be(true)
        end
      end

      # The coarse clock can stamp the directory before the lineage began; a later stamp still before the start
      # is no change inside the lineage.
      it "settles the directory it made no earlier than the lineage began" do
        start = Time.now
        clock = { stamp: start - 2 }
        stamped = project
        stat = Class.new(Lain::Shell::Executable::Stat) do
          define_method(:lstat) do |path|
            path == stamped ? Struct.new(:ctime).new(clock.fetch(:stamp)) : super(path)
          end
        end.new
        fresh = described_class.new(start:, written: [], stat:)
        fresh.making(File.join(project, "target")) { Dir.mkdir(_1) }
        clock[:stamp] = start - 1

        expect(fresh.changed_under?(project)).to be(false)
      end

      it "never settles a directory earlier than the lineage began" do
        ctime = File.lstat(project).ctime
        fresh = described_class.new(start: ctime + 0.5, written: [], stat: Lain::Shell::Executable::Stat.new,
                                    made: { project => ((ctime.to_i - 1) * 1_000_000_000) + ctime.nsec })

        expect(fresh.changed_under?(project)).to be(false)
      end
    end

    it "still counts a changed ctime beside the 2 skipped dirs" do
      FileUtils.mkdir_p([File.join(project, "target"), File.join(project, ".git/objects")])
      fresh = started_after_setup
      made("src/new.rb")

      expect(fresh.any_under?(project)).to be(true)
    end

    it "still counts a write elsewhere under .git, or in a dir only named like a skipped one" do
      %w[.git/FETCH_HEAD .git/objects-x targets/x src/target/x crates/a/target/x].each do |relative|
        fresh = lineage(after_every_file)
        journal << written(made(relative))

        expect(fresh.any_under?(project)).to be(true), relative
      end
    end

    it "is true when it has degraded, though nothing was written and the lineage starts after every file" do
      degraded = described_class.new(start: Time.now + 3600, written: [], stat: Lain::Shell::Executable::Stat.new,
                                     degraded: true)

      expect(degraded.any_under?(project)).to be(true)
    end

    it "counts a fetch's FETCH_HEAD and a rewrite of .git/config by rename, so a grant withdraws the next" do
      FileUtils.mkdir_p(File.join(project, ".git"))
      config = made(".git/config")
      %w[FETCH_HEAD config].each do |name|
        fresh = started_after_setup
        name == "config" ? File.rename(made(".git/config.lock"), config) : made(".git/#{name}")

        expect(fresh.any_under?(project)).to be(true), name
      end
    end

    it "is true when the root cannot be read" do
      made("Gemfile")
      fresh = lineage(after_every_file)
      FileUtils.chmod(0o000, project)

      expect(fresh.any_under?(project)).to be(true)
    ensure
      FileUtils.chmod(0o755, project)
    end

    it "is true when an entry appears in a cargo workspace member, by the member's ctime" do
      made("crates/lain-fence/Cargo.toml")
      fresh = started_after_setup
      made("crates/lain-fence/build.rs")

      expect(fresh.any_under?(project)).to be(true)
    end

    it "is true when a top-level file is rewritten in place, with no write record" do
      gemfile = made("Gemfile")
      fresh = started_after_setup
      File.write(gemfile, "changed\n")

      expect(fresh.any_under?(project)).to be(true)
    end

    # The stated bound of a check that does not walk the tree: only a write record shows a deep in-place edit.
    it "misses an in-place edit 2 levels down that no write record names, and catches it once one does" do
      version = made("lib/lain/version.rb")
      fresh = lineage(after_every_file)
      before = fresh.any_under?(project)
      File.write(version, "changed\n")
      journal << written(version)

      expect([before, fresh.any_under?(project)]).to eq([false, true])
      expect(started_after_setup.tap { File.write(version, "again\n") }.any_under?(project)).to be(false)
    end
  end

  describe "a write lain could not read" do
    let(:project) { File.join(root, "project").tap { FileUtils.mkdir_p(_1) } }
    let(:elsewhere) { File.join(root, "scratch").tap { FileUtils.mkdir_p(_1) } }

    def unread(command: "cd sub && make")
      Lain::Telemetry::WritesUnread.new(tool_use_id: "tu_1", cwd: elsewhere, command:)
    end

    it "marks every root changed once seen live, and leaves each path on its own rule" do
      file = plant("project/Cargo.toml")
      journal = Lain::Journal.new(io: StringIO.new)
      fresh = lineage_from(after_every_file).tap { journal.observe(_1) }
      before = fresh.any_under?(project)
      journal << unread

      expect([before, fresh.any_under?(project), fresh.fresh?(file), fresh.degraded?])
        .to eq([false, true, false, false])
    end

    it "is marked by the record's journal Hash, the shape a session journals" do
      fresh = lineage_from(after_every_file)
      fresh << unread.to_journal

      expect(fresh.any_under?(project)).to be(true)
    end

    it "is still marked when a resumed lineage is folded from its files" do
      first = session_file("s1.ndjson", unread.to_journal, start: after_every_file)
      second = session_file("s2.ndjson", start: after_every_file, resumed_from: { "file" => "s1.ndjson" })
      fresh = described_class.for_lineage([first, second])

      expect([fresh.any_under?(project), fresh.degraded?]).to eq([true, false])
    end

    it "names the command it last could not read, and nothing before one" do
      fresh = lineage_from(after_every_file)
      before = fresh.unread_command
      fresh << unread(command: "make")
      fresh << unread

      expect([before, fresh.unread_command]).to eq([nil, "cd sub && make"])
    end

    it "names the command from a resumed lineage's files" do
      first = session_file("s1.ndjson", unread.to_journal, start: after_every_file)
      second = session_file("s2.ndjson", start: after_every_file, resumed_from: { "file" => "s1.ndjson" })

      expect(described_class.for_lineage([first, second]).unread_command).to eq("cd sub && make")
    end

    it "still marks a lineage whose record predates the command, naming no command" do
      path = session_file("s1.ndjson", unread.to_journal.except("command"), start: after_every_file)
      fresh = described_class.for_lineage([path])

      expect([fresh.any_under?(project), fresh.unread_command]).to eq([true, described_class::UNNAMED])
    end

    describe "#changed_under?" do
      it "answers by every rule but the unread mark" do
        fresh = lineage_from(after_every_file).tap { _1 << unread }
        file = plant("project/Cargo.toml")
        before = fresh.changed_under?(project)
        fresh << written(file)

        expect([before, fresh.changed_under?(project)]).to eq([false, true])
      end
    end

    it "keeps the per-path rule for a lineage whose only write lain read" do
      notes = File.join(elsewhere, "notes.txt").tap { File.write(_1, "x\n") }
      path = session_file("s1.ndjson", written(notes).to_journal, start: after_every_file)

      expect(described_class.for_lineage([path]).any_under?(project)).to be(false)
    end
  end

  describe "its own fault" do
    it "answers every path fresh once a record it cannot fold arrives, and the journal records why" do
      io = StringIO.new
      journal = Lain::Journal.new(io:)
      fresh = lineage_from(after_every_file)
      journal.observe(fresh)

      journal << { "type" => "file_written", "path" => nil }

      expect(fresh.fresh?(plant("bin/cat"))).to be(true)
      expect(journal_records(io))
        .to include(include("type" => "journal_error", "observer" => described_class.name))
    end

    it "answers every path fresh when a lineage file cannot be read, and records why" do
      faults = []
      fresh = described_class.for_lineage([File.join(root, "missing.ndjson")], journal: faults)

      expect(fresh.fresh?(plant("bin/cat"))).to be(true)
      expect(faults).to contain_exactly(include("type" => "journal_error", "error" => /ENOENT/))
    end

    it "answers every path fresh when a write record in the lineage is torn" do
      path = session_file("s1.ndjson", start: after_every_file)
      File.write(path, %({"ts":"#{after_every_file}","type":"file_written"\n), mode: "a")

      expect(described_class.for_lineage([path]).fresh?(plant("bin/cat"))).to be(true)
    end

    it "reports itself degraded when a write record in the lineage is torn" do
      path = session_file("s1.ndjson", start: after_every_file)
      File.write(path, %({"ts":"#{after_every_file}","type":"file_written"\n), mode: "a")

      expect(described_class.for_lineage([path]).degraded?).to be(true)
    end

    it "reports itself degraded once a live record it cannot fold arrives" do
      fresh = lineage_from(after_every_file)

      expect { fresh << { "type" => "file_written", "path" => nil } }.to raise_error(TypeError)
      expect(fresh.degraded?).to be(true)
    end

    it "does not report a clean lineage degraded, and still answers by the rules" do
      fresh = lineage_from(after_every_file)

      expect(fresh.degraded?).to be(false)
      expect(fresh.fresh?(plant("bin/cat"))).to be(false)
    end

    it "answers a path fresh when it cannot stat it" do
      stat = Lain::Shell::Executable::Stat.new
      allow(stat).to receive(:lstat).and_raise(Errno::EACCES)
      fresh = described_class.for_lineage([session_file("s1.ndjson", start: after_every_file)], stat:)

      expect(fresh.fresh?(plant("bin/cat"))).to be(true)
    end
  end
end
