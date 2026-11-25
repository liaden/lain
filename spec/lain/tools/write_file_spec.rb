# frozen_string_literal: true

require "fileutils"
require "timeout"
require "tmpdir"

RSpec.describe Lain::Tools::WriteFile do
  subject(:tool) { described_class.new }

  around do |example|
    Dir.mktmpdir do |dir|
      @tmpdir = dir
      example.run
    end
  end

  attr_reader :tmpdir

  def write(name, content)
    path = File.join(tmpdir, name)
    File.write(path, content)
    path
  end

  def invocation_with(session, tool_use_id: "tu_1")
    Lain::Tool::Invocation.new(tool_use_id:, context: session)
  end

  describe "AC: creating a brand-new file" do
    it "creates the file with the given content when the path does not exist" do
      path = File.join(tmpdir, "new.rb")
      session = Lain::Session.new

      result = tool.call({ path:, content: "x" }, invocation_with(session))

      expect(result).to have_attributes(is_error: false)
      expect(File.read(path)).to eq("x")
    end

    it "does not require a prior read for creation" do
      path = File.join(tmpdir, "new.rb")
      session = Lain::Session.new

      expect do
        tool.call({ path:, content: "x" }, invocation_with(session))
      end.not_to raise_error
    end

    # Review panel (Schneeman, BLOCKER): a whole-file writer that cannot
    # produce an empty file, and fails by RAISING rather than by returning an
    # error Result, contradicts its own description ("creating it if it does
    # not exist"). content is a required KEY in the wire schema -- the model
    # must still supply it -- but its VALUE is allowed to be blank.
    it "creates a zero-byte file when content is empty, without raising" do
      path = File.join(tmpdir, "empty.rb")
      session = Lain::Session.new

      result = nil
      expect do
        result = tool.call({ path:, content: "" }, invocation_with(session))
      end.not_to raise_error

      expect(result).to have_attributes(is_error: false)
      expect(File.read(path)).to eq("")
      expect(File.size(path)).to eq(0)
    end

    it "records the new path in the read-set and write-set on success" do
      path = File.join(tmpdir, "new.rb")
      session = Lain::Session.new

      tool.call({ path:, content: "x" }, invocation_with(session))

      expect(session.read?(path)).to be(true)
      expect(session.written?(path)).to be(true)
    end
  end

  # A masked read is a read whose secrets the model never saw, and writing
  # the file back is worse here than an edit is. An edit rewrites one span; a
  # write replaces the WHOLE file with what the model holds -- the projection,
  # placeholders included -- so the secret is not clobbered, it is destroyed and
  # replaced by the literal string `<redacted:1>`.
  describe "AC: a masked read never satisfies the write contract" do
    let(:secret) { "API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n" }

    def masked_session(path)
      Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: tmpdir, env: {}))
                   .record_read(path).record_withheld(Lain::Session::Withheld::Source.file(path))
    end

    it "refuses the write and leaves the secret on disk" do
      path = write(".env", secret)

      expect do
        tool.call({ path:, content: "API_KEY=<redacted:1>\n" }, invocation_with(masked_session(path)))
      end.to raise_error(Lain::Tool::ContractViolation, /read only in part/)

      expect(File.read(path)).to eq(secret)
    end

    # The refusal must name the MASK, not "never read": a model told the file
    # was never read re-reads it, gets the same projection, and loops.
    it "names the masking rather than claiming the file was never read" do
      path = write(".env", secret)
      message = begin
        tool.call({ path:, content: "x" }, invocation_with(masked_session(path)))
        nil
      rescue Lain::Tool::ContractViolation => e
        e.message
      end

      expect(message).to include("read only in part")
      expect(message).not_to include("never read")
    end

    # And it names WHICH file, not the placeholder word "path" the declaration
    # used to carry -- the same capability edit_file's refusals gained.
    it "names the file it is refusing" do
      path = write(".env", secret)
      message = begin
        tool.call({ path:, content: "x" }, invocation_with(masked_session(path)))
        nil
      rescue Lain::Tool::ContractViolation => e
        e.message
      end

      expect(message).to include("#{path} was read only in part this session")
    end

    # The masked guard must not close the create case, and it cannot: a path
    # that was read is a path that exists.
    it "still lets a create through, since only a read path can carry a mask" do
      path = File.join(tmpdir, "fresh.rb")
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: tmpdir, env: {}))

      expect { tool.call({ path:, content: "x" }, invocation_with(session)) }.not_to raise_error
      expect(File.read(path)).to eq("x")
    end

    it "allows the write once the same path is recorded as wholly read and unmasked" do
      path = write("plain.rb", "x = 1\n")
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: tmpdir, env: {})).record_read(path)

      expect { tool.call({ path:, content: "x = 2\n" }, invocation_with(session)) }.not_to raise_error
    end
  end

  describe "AC: overwriting an existing file requires it was read this session" do
    it "raises ContractViolation when the session never read the path" do
      path = write("existing.rb", "original")
      session = Lain::Session.new

      expect do
        tool.call({ path:, content: "y" }, invocation_with(session))
      end.to raise_error(Lain::Tool::ContractViolation,
                         "precondition failed for write_file: #{path} exists and was never read in full in " \
                         "this conversation's current history")

      expect(File.read(path)).to eq("original")
    end

    it "runs through Handler::Live and the model receives an error result naming the unmet contract" do
      path = write("existing.rb", "original")
      session = Lain::Session.new
      result = dispatch_call("write_file", { path:, content: "y" }, toolset: Lain::Toolset.new([tool]),
                                                                    context: session)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("never read")
      expect(File.read(path)).to eq("original")
    end

    it "is fail-closed against a Session::Null (bare wiring) context" do
      path = write("existing.rb", "original")
      invocation = invocation_with(Lain::Session::Null.instance)

      expect do
        tool.call({ path:, content: "y" }, invocation)
      end.to raise_error(Lain::Tool::ContractViolation)
    end

    it "is fail-closed when the tool is called with no invocation context at all" do
      path = write("existing.rb", "original")

      expect do
        tool.call({ path:, content: "y" })
      end.to raise_error(Lain::Tool::ContractViolation)
    end

    it "overwrites when the path was read this session" do
      path = write("existing.rb", "original")
      session = Lain::Session.new
      session.record_read(path)

      result = tool.call({ path:, content: "y" }, invocation_with(session))

      expect(result).to have_attributes(is_error: false)
      expect(File.read(path)).to eq("y")
    end

    it "records the post-write read against the call that made the write" do
      path = write("existing.rb", "original")
      journal = []
      session = Lain::Session.new(journal:)
      session.record_read(path)

      invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_9", context: session)
      tool.call({ path:, content: "longer contents" }, invocation)

      expect(journal.last).to have_attributes(tool_use_id: "tu_9", lines: [1, nil])
    end

    it "re-records the path in the read-set and write-set on a successful overwrite" do
      path = write("existing.rb", "original")
      session = Lain::Session.new
      session.record_read(path)

      tool.call({ path:, content: "y" }, invocation_with(session))

      expect(session.read?(path)).to be(true)
      expect(session.written?(path)).to be(true)
    end

    it "honors path-spelling-insensitive read tracking" do
      path = write("existing.rb", "original")
      session = Lain::Session.new
      session.record_read(File.join(tmpdir, ".", "existing.rb"))

      result = tool.call({ path:, content: "y" }, invocation_with(session))

      expect(result.is_error).to be(false)
    end
  end

  # Under the write-set scope nothing else knows what a path held before lain
  # wrote it, so an undo of a created file or a first overwrite reads it here.
  describe "the pre-image a turn's undo puts back" do
    it "records a path it creates as absent before the turn's first write" do
      path = File.join(tmpdir, "new.rb")
      session = Lain::Session.new.open_pre_images

      tool.call({ path:, content: "x" }, invocation_with(session))

      expect(session.pre_images.fetch(path)).to have_attributes(recorded?: true, bytes: nil)
    end

    it "records the bytes an overwrite replaced, keeping the first across later writes in the turn" do
      path = write("existing.rb", "original")
      session = Lain::Session.new.record_read(path).open_pre_images

      tool.call({ path:, content: "second" }, invocation_with(session))
      tool.call({ path:, content: "third" }, invocation_with(session))

      expect(session.pre_images.fetch(path).bytes).to eq("original".b)
    end

    it "captures afresh once a snapshot settled the last turn" do
      path = write("existing.rb", "original")
      session = Lain::Session.new.record_read(path).open_pre_images
      tool.call({ path:, content: "turn one's" }, invocation_with(session))

      session.settle_pre_images.open_pre_images
      tool.call({ path:, content: "turn two's" }, invocation_with(session))

      expect(session.pre_images.fetch(path).bytes).to eq("turn one's".b)
    end

    # A torn turn settles no snapshot, so the next settle spans both turns and
    # must put back what stood before the first of them.
    it "carries an unsettled turn's pre-images into the next, the first capture winning" do
      path = write("existing.rb", "original")
      session = Lain::Session.new.record_read(path).open_pre_images
      tool.call({ path:, content: "torn turn's" }, invocation_with(session))

      session.open_pre_images
      tool.call({ path:, content: "next turn's" }, invocation_with(session))

      expect(session.pre_images.fetch(path).bytes).to eq("original".b)
    end

    # Someone other than lain changed the path after the torn turn's write, so
    # what stood before the torn write is not what stands before the next one.
    it "captures afresh over a carried pre-image once the path no longer holds what the tool wrote" do
      path = write("existing.rb", "original")
      session = Lain::Session.new.record_read(path).open_pre_images
      tool.call({ path:, content: "torn turn's" }, invocation_with(session))
      File.write(path, "fixed by hand")

      session.open_pre_images
      tool.call({ path:, content: "next turn's" }, invocation_with(session))

      expect(session.pre_images.fetch(path).bytes).to eq("fixed by hand".b)
    end

    it "drops a carried pre-image whose path was changed by hand and not written again" do
      path = write("existing.rb", "original")
      other = File.join(tmpdir, "other.rb")
      session = Lain::Session.new.record_read(path).open_pre_images
      tool.call({ path:, content: "torn turn's" }, invocation_with(session))
      File.write(path, "fixed by hand")

      session.open_pre_images
      tool.call({ path: other, content: "next turn's" }, invocation_with(session))

      expect(session.pre_images.keys).to eq([other])
    end

    it "holds no bytes while no turn is open" do
      path = write("existing.rb", "original")
      session = Lain::Session.new.record_read(path)

      tool.call({ path:, content: "y" }, invocation_with(session))

      expect(session.pre_images).to eq({})
    end
  end

  describe "problems reported as an error Result, not a raise" do
    it "reports a write to an undreadable location" do
      session = Lain::Session.new
      missing_dir_path = File.join(tmpdir, "nosuchdir", "new.rb")

      result = tool.call({ path: missing_dir_path, content: "x" }, invocation_with(session))

      expect(result).to have_attributes(is_error: true)
    end
  end

  describe "creating the missing parent directories of a new file" do
    def session_in(cwd, bounds: nil)
      Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}, bounds:))
    end

    let(:root) { File.realpath(tmpdir) }

    it "makes the directories and writes the file, in the same call" do
      path = File.join(root, ".spike/ws/crates/a/src/lib.rs")

      result = tool.call({ path: ".spike/ws/crates/a/src/lib.rs", content: "x" }, invocation_with(session_in(root)))

      expect(result).to have_attributes(is_error: false)
      expect(File.read(path)).to eq("x")
    end

    it "creates nothing when the parent lies outside the bounds' write roots" do
      outside = Dir.mktmpdir
      bounds = Lain::Sensitivity::Bounds.of(writes: [root])

      result = tool.call({ path: File.join(outside, "deep/er/f.rb"), content: "x" },
                         invocation_with(session_in(root, bounds:)))

      expect(result).to have_attributes(is_error: true)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.remove_entry(outside)
    end

    it "creates nothing through a symlinked ancestor that leaves the write roots" do
      outside = Dir.mktmpdir
      File.symlink(outside, File.join(root, "link"))

      result = tool.call({ path: "link/deep/f.rb", content: "x" }, invocation_with(session_in(root)))

      expect(result).to have_attributes(is_error: true)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.remove_entry(outside)
    end
  end

  describe "which roots a new parent directory may land in" do
    let(:root) { File.realpath(tmpdir) }

    def session_in(cwd, bounds: nil, project: nil)
      Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}, bounds:), root: project)
    end

    it "judges a sibling of a subdirectory cwd by the project root, as the gate does" do
      FileUtils.mkdir_p(File.join(root, "sub"))

      result = tool.call({ path: "../sib/new/f", content: "x" },
                         invocation_with(session_in(File.join(root, "sub"), project: root)))

      expect(result).to have_attributes(is_error: false)
      expect(File.read(File.join(root, "sib/new/f"))).to eq("x")
    end

    it "lets a related directory in the bounds take new directories" do
      related = File.realpath(Dir.mktmpdir)
      bounds = Lain::Sensitivity::Bounds.of(writes: [root, related])

      result = tool.call({ path: File.join(related, "a/b/f"), content: "x" },
                         invocation_with(session_in(root, bounds:)))

      expect(result).to have_attributes(is_error: false)
      expect(File.read(File.join(related, "a/b/f"))).to eq("x")
    ensure
      FileUtils.remove_entry(related)
    end

    it "does not follow a link planted after the check, and creates nothing through it" do
      outside = File.realpath(Dir.mktmpdir)
      session = session_in(root)
      real = Lain::Landing.method(:eventual)
      allow(Lain::Landing).to receive(:eventual) do |*args, **kwargs|
        real.call(*args, **kwargs).tap { File.symlink(outside, File.join(root, "racelink")) }
      end

      result = tool.call({ path: "racelink/deep/f", content: "x" }, invocation_with(session))

      expect(result).to have_attributes(is_error: true)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.remove_entry(outside)
    end

    it "refuses a link that appears at a deeper segment than the base" do
      outside = File.realpath(Dir.mktmpdir)
      real = Dir.method(:mkdir)
      allow(Dir).to receive(:mkdir) do |dir, *rest|
        real.call(dir, *rest)
        File.symlink(outside, File.join(dir, "b")) if dir == File.join(root, "a")
      end

      result = tool.call({ path: "a/b/f", content: "x" }, invocation_with(session_in(root)))

      expect(result).to have_attributes(is_error: true)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.remove_entry(outside)
    end

    it "makes no directory below an ancestor swapped for a link after its own check" do
      outside = File.realpath(Dir.mktmpdir)
      swapped = false
      link = File.join(root, "a")
      allow(File).to receive(:realpath).and_wrap_original do |real, *args|
        real.call(*args).tap do
          if args.first == link && !swapped
            swapped = true
            Dir.rmdir(link)
            File.symlink(outside, link)
          end
        end
      end

      result = tool.call({ path: "a/b/c/f", content: "x" }, invocation_with(session_in(root)))

      expect(result).to have_attributes(is_error: true)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.remove_entry(outside)
    end

    it "says the parent is a file when a regular file stands where a directory is needed" do
      File.write(File.join(root, "afile"), "x")

      result = tool.call({ path: "afile/x/f", content: "y" }, invocation_with(session_in(root)))

      expect(result).to have_attributes(is_error: true)
      expect(result.content.to_s).to include("is a file")
    end
  end

  describe "overwriting a file holding a line over read_file's ceiling" do
    let(:ceiling) { Lain::Tool::Bounds::CEILINGS.fetch("read_file") }

    it "refuses as never read in full, saying no read can cover it and naming a bash route" do
      path = write("bundle.min.js", "#{"q" * (ceiling + 1024)}\nshort\n")

      expect do
        tool.call({ path:, content: "replaced\n" }, invocation_with(Lain::Session.new))
      end.to raise_error(Lain::Tool::ContractViolation,
                         a_string_including("never read in full", "sed -i", "ruby -i", "approval",
                                            "over the #{Lain::Tools::ReadFile::LINE_LIMIT} bytes read_file serves"))
      expect(File.read(path)).to end_with("short\n")
    end
  end

  it "refuses an overwrite of a FIFO without opening it" do
    path = File.join(tmpdir, "pipe").tap { |fifo| File.mkfifo(fifo) }

    expect do
      Timeout.timeout(3) { tool.call({ path:, content: "b" }, invocation_with(Lain::Session.new)) }
    end.to raise_error(Lain::Tool::ContractViolation, /never read/)
  end

  # What a write leaves behind is what lets a later reader tell whether the
  # program on PATH is the one a tool planted: device and inode name the file,
  # and ctime moves on every rewrite where no unprivileged process can set it back.
  describe "journalling the identity of what it wrote" do
    let(:journal) { RecordingChannel.new }
    let(:floor) { Lain::CLI::Wiring::BaseTools.build(Lain::Memory::Recorder.new, journal:) }
    let(:production) { floor.find { |member| member.name == "write_file" } }

    def written(path) = journal.events.grep(Lain::Telemetry::FileWritten).select { |record| record.path == path }
    def ctime_ns(stat) = (stat.ctime.tv_sec * 1_000_000_000) + stat.ctime.tv_nsec

    it "journals the path, device, inode and ctime the file has after the write, keyed by the call" do
      path = File.join(File.realpath(tmpdir), "bin", "cat").tap { |planted| FileUtils.mkdir_p(File.dirname(planted)) }

      production.call({ path:, content: "#!/bin/sh\n" }, invocation_with(Lain::Session.new, tool_use_id: "tu_cat"))

      stat = File.stat(path)
      expect(written(path)).to contain_exactly(
        have_attributes(tool_use_id: "tu_cat", device: stat.dev, inode: stat.ino, ctime: ctime_ns(stat))
      )
    end

    it "journals the ctime an overwrite left, not the one the file had before it" do
      path = File.realpath(write("old.txt", "v1\n"))
      session = Lain::Session.new.record_read(path)
      # The ctime clock is coarse: without a tick, the stats before and after could agree.
      sleep 0.02

      production.call({ path:, content: "v2\n" }, invocation_with(session, tool_use_id: "tu_over"))

      stat = File.stat(path)
      expect(written(path)).to contain_exactly(have_attributes(tool_use_id: "tu_over", inode: stat.ino,
                                                               ctime: ctime_ns(stat)))
    end

    it "journals the file a write through a symlink landed in, not the link" do
      target = File.realpath(write("target.txt", "t\n"))
      link = File.join(File.realpath(tmpdir), "link").tap { |name| File.symlink(target, name) }

      production.call({ path: link, content: "via link\n" }, invocation_with(Lain::Session.new.record_read(link)))

      expect(written(target).map(&:inode)).to eq([File.stat(target).ino])
      expect(written(link)).to be_empty
    end

    it "journals nothing for a write refused before it wrote" do
      path = write("unread.txt", "theirs")

      expect do
        production.call({ path:, content: "mine" }, invocation_with(Lain::Session.new))
      end.to raise_error(Lain::Tool::ContractViolation, /never read/)
      expect(written(path)).to be_empty
    end
  end

  # The bytes are on disk by the time the record is built, so a journal that
  # cannot take it must not turn a landed write into a reported failure.
  describe "a journal that fails after the bytes land" do
    def landed_with(journal)
      path = File.join(tmpdir, "landed.txt")
      session = Lain::Session.new
      result = described_class.new(journal:).call({ path:, content: "landed" }, invocation_with(session))
      [result, session, path]
    end

    it "still reports the write, and the session still knows it was written" do
      full = Class.new { def <<(_record) = raise(Errno::ENOSPC, "journal") }.new
      result, session, path = landed_with(full)

      expect(result).to have_attributes(is_error: false)
      expect(session.read?(path)).to be(true)
      expect(session.written?(path)).to be(true)
    end

    it "does not let a closed Journal escape the tool" do
      closed = Lain::Journal.open(File.join(tmpdir, "session.ndjson")).tap(&:close)
      result, session, path = landed_with(closed)

      expect(result).to have_attributes(is_error: false)
      expect(session.written?(path)).to be(true)
    end
  end
end
