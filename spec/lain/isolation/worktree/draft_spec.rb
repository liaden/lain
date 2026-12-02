# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Isolation::Worktree::Draft do
  around do |example|
    Dir.mktmpdir("lain-draft") do |dir|
      @root = File.realpath(dir)
      [held, fresh, outside].each { FileUtils.mkdir_p(_1) }
      example.run
    end
  end

  let(:held) { File.join(@root, "held") }
  let(:fresh) { File.join(@root, "fresh") }
  let(:outside) { File.join(@root, "outside") }
  let(:target) { "spec/unit/models/order_spec.rb" }

  def put(dir, relative, body)
    FileUtils.mkdir_p(File.dirname(File.join(dir, relative)))
    File.write(File.join(dir, relative), body)
  end

  def tree(dir) = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort - [".", ".."]

  # A parent swapped for a link to `outside` once it has been opened.
  def swapping(dir, name, seen: [])
    lambda do |opened|
      seen << opened
      if opened == name
        File.rename(File.join(dir, name), File.join(dir, "moved"))
        File.symlink(outside, File.join(dir, name))
      end
    end
  end

  def needs_descriptors
    return if File.directory?("/proc/self/fd")

    skip("walks through /proc/self/fd, which this platform lacks")
  end

  describe ".read" do
    before { needs_descriptors }

    it "reads a plain file, in a directory or two, whose name is not ASCII" do
      put(held, "spec/ünï/a_spec.rb", "ok\n")

      expect(described_class.read(held, "spec/ünï/a_spec.rb")).to eq("ok\n")
    end

    it "reads nothing from a link to a plain file, a dangling link, or a fifo" do
      put(outside, "secret", "secret\n")
      File.symlink(File.join(outside, "secret"), File.join(held, "link.rb"))
      File.symlink(File.join(outside, "gone"), File.join(held, "dangling.rb"))
      File.mkfifo(File.join(held, "pipe.rb"))

      expect(%w[link.rb dangling.rb pipe.rb].map { described_class.read(held, _1) }).to all(be_nil)
    end

    it "reads nothing from a hard link" do
      put(outside, "secret", "secret\n")
      File.link(File.join(outside, "secret"), File.join(held, "hard.rb"))

      expect(described_class.read(held, "hard.rb")).to be_nil
    end

    it "reads nothing through a linked parent, a file or a fifo standing where a parent should be" do
      put(outside, "spec/a.rb", "outside\n")
      File.symlink(outside, File.join(held, "linked"))
      put(held, "plain", "a file\n")
      File.mkfifo(File.join(held, "pipe"))

      expect(%w[linked/spec/a.rb plain/a.rb pipe/a.rb].map { described_class.read(held, _1) }).to all(be_nil)
    end

    it "reads the whole of a file at the bound, and nothing of one a byte over it" do
      put(held, "big.rb", "x" * (described_class::MAX_BYTES + 1))
      put(held, "edge.rb", "y" * described_class::MAX_BYTES)

      expect([described_class.read(held, "big.rb"), described_class.read(held, "edge.rb")&.size])
        .to eq([nil, described_class::MAX_BYTES])
    end

    it "reads nothing of a file that grew past the bound after it was sized" do
      put(held, "grown.rb", "x" * described_class::MAX_BYTES)
      allow(File).to receive(:open).and_wrap_original do |original, *args, **kw, &blk|
        original.call(*args, **kw) do |io|
          if args.first.to_s.end_with?("grown.rb")
            sized = io.stat
            File.write(File.join(held, "grown.rb"), "z", mode: "a")
            allow(io).to receive(:stat).and_return(sized)
          end
          blk.call(io)
        end
      end

      expect(described_class.read(held, "grown.rb")).to be_nil
    end

    it "reads nothing from a fifo whose writer still holds it open, though bytes are waiting in it" do
      fifo = File.join(held, "pipe.rb")
      File.mkfifo(fifo)
      File.open(fifo, File::RDWR) do |writer|
        writer.write("RSpec.describe Order do\nend\n")
        writer.flush

        expect(described_class.read(held, "pipe.rb")).to be_nil
      end
    end

    it "reads nothing from a fifo whose writer wrote and closed" do
      fifo = File.join(held, "pipe.rb")
      File.mkfifo(fifo)
      File.open(fifo, File::RDONLY | File::NONBLOCK) do |_keeps_the_pipe|
        File.open(fifo, File::WRONLY | File::NONBLOCK) { |writer| writer.write("RSpec.describe Order do\nend\n") }

        expect(described_class.read(held, "pipe.rb")).to be_nil
      end
    end

    it "reads nothing from a terminal that has input waiting" do
      require "pty"
      master, slave = PTY.open
      master.write("RSpec.describe Order do\n")
      answer = File.open(File.dirname(slave.path)) do |parent|
        described_class.send(:plain, parent, File.basename(slave.path))
      end

      expect(answer).to be_nil
    rescue Errno::ENOENT, Errno::EACCES, NotImplementedError
      skip("no pty here")
    ensure
      [master, slave].each { _1&.close }
    end

    it "does not read a file whose size is over the bound at all" do
      put(held, "big.rb", "x" * (described_class::MAX_BYTES + 1))
      allow(File).to receive(:open).and_wrap_original do |original, *args, **kw, &blk|
        original.call(*args, **kw) do |io|
          if io.stat.size > described_class::MAX_BYTES
            allow(io).to receive(:read).and_raise("read a file over the bound")
          end
          blk.call(io)
        end
      end

      expect(described_class.read(held, "big.rb")).to be_nil
    end

    it "reads nothing from an empty file" do
      put(held, "empty.rb", "")

      expect(described_class.read(held, "empty.rb")).to be_nil
    end

    it "reads nothing that is not valid UTF-8" do
      File.binwrite(File.join(held, "bin.rb"), "\xff\xfe".b)

      expect(described_class.read(held, "bin.rb")).to be_nil
    end

    it "refuses a name that climbs, repeats a separator, ends in one, holds a dot, a NUL, or is empty or absolute" do
      put(outside, "a.rb", "outside\n")
      put(held, "spec/a.rb", "inside\n")
      names = ["../outside/a.rb", "spec//a.rb", "spec/a.rb/", "spec/./a.rb", "spec/a\0.rb", "", "/etc/passwd", "spec/"]

      expect(names.map { described_class.read(held, _1) }).to all(be_nil)
    end

    it "refuses a name that is not valid text, or in another encoding" do
      put(held, "a.rb", "inside\n")

      expect([described_class.read(held, "bad\xff.rb".b.force_encoding("UTF-8")),
              described_class.read(held, "a.rb".encode("UTF-16LE"))]).to eq([nil, nil])
    end

    it "refuses a name of more than 64 components, and takes one of 64" do
      put(held, "#{Array.new(described_class::MAX_COMPONENTS - 1, "d").join("/")}/f.rb", "ok\n")
      over = "#{Array.new(described_class::MAX_COMPONENTS, "d").join("/")}/f.rb"
      put(held, over, "over\n")

      expect([described_class.read(held, "#{Array.new(described_class::MAX_COMPONENTS - 1, "d").join("/")}/f.rb"),
              described_class.read(held, over)]).to eq(["ok\n", nil])
    end

    it "creates no directory in the tree it reads" do
      described_class.read(held, "spec/unit/a.rb")

      expect(tree(held)).to eq([])
    end

    it "reads from the directory it opened when a parent is swapped for a link between steps" do
      put(held, "spec/a.rb", "original\n")
      put(outside, "a.rb", "outside\n")

      seen = []

      expect(described_class.read(held, "spec/a.rb", after_step: swapping(held, "spec", seen:))).to eq("original\n")
      expect(seen).to eq(["spec"])
    end
  end

  describe ".write" do
    before { needs_descriptors }

    it "creates the file and the directories above it, 2 deep, with the bytes, readable and not executable" do
      expect(described_class.write(fresh, target, "draft\n")).to be(true)
      expect(File.read(File.join(fresh, target))).to eq("draft\n")
      expect(File.stat(File.join(fresh, target)).mode & 0o777).to eq(0o644 & ~File.umask)
    end

    it "never replaces a file already there" do
      put(fresh, target, "mine\n")

      expect(described_class.write(fresh, target, "draft\n")).to be(false)
      expect(File.read(File.join(fresh, target))).to eq("mine\n")
    end

    it "follows no link at the target, dangling or not" do
      File.symlink(File.join(outside, "gone"), File.join(fresh, "dangling.rb"))
      put(outside, "kept", "kept\n")
      File.symlink(File.join(outside, "kept"), File.join(fresh, "live.rb"))

      expect([described_class.write(fresh, "dangling.rb", "x"), described_class.write(fresh, "live.rb", "x")])
        .to eq([false, false])
      expect(tree(outside)).to eq(["kept"])
      expect(File.read(File.join(outside, "kept"))).to eq("kept\n")
    end

    it "writes through no linked parent and no file standing where a parent should be" do
      File.symlink(outside, File.join(fresh, "linked"))
      put(fresh, "plain", "a file\n")

      expect([described_class.write(fresh, "linked/a.rb", "x"), described_class.write(fresh, "plain/a.rb", "x")])
        .to eq([false, false])
      expect(tree(outside)).to eq([])
    end

    it "writes into the directory it opened when a parent is swapped for a link between steps" do
      FileUtils.mkdir_p(File.join(fresh, "spec"))

      seen = []
      described_class.write(fresh, "spec/a.rb", "draft\n", after_step: swapping(fresh, "spec", seen:))

      expect(seen).to eq(["spec"])
      expect(tree(outside)).to eq([])
      expect(File.read(File.join(fresh, "moved", "a.rb"))).to eq("draft\n")
    end

    it "refuses a name that climbs, holds a NUL, or is not valid text, and writes nothing" do
      names = ["../outside/a.rb", "a/../b.rb", "a\0.rb", "bad\xff.rb".b.force_encoding("UTF-8"),
               "a.rb".encode("UTF-16LE")]

      expect(names.map { described_class.write(fresh, _1, "x") }).to all(be(false))
      expect(tree(outside) + tree(fresh)).to eq([])
    end

    it "makes no directory for a name holding a NUL" do
      expect([described_class.write(fresh, "spec/a\0.rb", "x"), tree(fresh)]).to eq([false, []])
    end

    it "refuses a name over the component bound, and writes nothing" do
      deep = "#{Array.new(described_class::MAX_COMPONENTS, "d").join("/")}/f.rb"

      expect(described_class.write(fresh, deep, "x")).to be(false)
      expect(tree(fresh)).to eq([])
    end

    it "takes a name of 4096 bytes, and refuses one over it, writing nothing" do
      part = "a" * 254
      within = [*[part] * 14, "f"].join("/")
      over = [*[part] * 17, "f"].join("/")

      expect([within.bytesize <= 4096, over.bytesize > 4096]).to eq([true, true])
      expect(described_class.write(fresh, over, "x")).to be(false)
      expect(tree(fresh)).to eq([])
      expect(described_class.write(fresh, within, "x")).to be(true)
    end

    it "removes the file it created when the write fails midway, and says it wrote nothing" do
      failing = lambda do |io, bytes|
        io.write(bytes[0, 2])
        raise Errno::ENOSPC
      end

      expect(described_class.write(fresh, target, "draft\n", sink: failing)).to be(false)
      expect(File).not_to exist(File.join(fresh, target))
    end

    it "removes a small file whose bytes were still buffered when the flush fails" do
      failing = lambda do |io, bytes|
        io.write(bytes)
        io.define_singleton_method(:flush) { raise Errno::ENOSPC }
      end

      expect(described_class.write(fresh, target, "draft\n", sink: failing)).to be(false)
      expect(File).not_to exist(File.join(fresh, target))
    end

    it "removes a small file the filesystem will not take, under a file size limit" do
      pid = fork do
        Signal.trap("XFSZ", "IGNORE")
        Process.setrlimit(Process::RLIMIT_FSIZE, 2)
        refused = !described_class.write(fresh, target, "draft\n")
        exit!(refused && !File.exist?(File.join(fresh, target)) ? 0 : 1)
      end
      expect(Process.wait2(pid).last.exitstatus).to eq(0)
    end

    it "removes a draft whose write ran short inside a reactor, where a short write is not an error" do
      half = ->(io, bytes) { io.write(bytes[0, bytes.bytesize / 2]) }

      written = Sync { described_class.write(fresh, target, "x" * 12_000, sink: half) }

      expect([written, File.exist?(File.join(fresh, target))]).to eq([false, false])
    end

    it "removes a large draft the filesystem cut short under a file size limit, inside a reactor" do
      pid = fork do
        Signal.trap("XFSZ", "IGNORE")
        Process.setrlimit(Process::RLIMIT_FSIZE, 8192)
        refused = Sync { !described_class.write(fresh, target, "x" * 12_000) }
        exit!(refused && !File.exist?(File.join(fresh, target)) ? 0 : 1)
      end
      expect(Process.wait2(pid).last.exitstatus).to eq(0)
    end

    it "removes a draft that holds more than the bytes it was given" do
      over = ->(io, bytes) { io.write("#{bytes}extra") }

      expect(described_class.write(fresh, target, "draft\n", sink: over)).to be(false)
      expect(File).not_to exist(File.join(fresh, target))
    end

    it "keeps the complete file a reactor write made" do
      expect(Sync { described_class.write(fresh, target, "x" * 12_000) }).to be(true)
      expect(File.size(File.join(fresh, target))).to eq(12_000)
    end

    it "lets an interrupt go on as the interrupt, not as the error closing the file then raises" do
      pid = fork do
        Signal.trap("XFSZ", "IGNORE")
        Process.setrlimit(Process::RLIMIT_FSIZE, 2)
        interrupted = ->(io, bytes) { io.write(bytes) && raise(Interrupt) }
        outcome = begin
          described_class.write(fresh, target, "draft\n", sink: interrupted)
        rescue Interrupt
          :interrupt
        rescue Exception => e # rubocop:disable Lint/RescueException
          e.class
        end
        exit!(outcome == :interrupt ? 0 : 1)
      end
      expect(Process.wait2(pid).last.exitstatus).to eq(0)
    end

    it "removes a whole draft whose close fails, since the bytes may never reach the disk" do
      failing = lambda do |io, bytes|
        io.write(bytes)
        io.define_singleton_method(:close) do
          super()
          raise Errno::EIO
        end
      end

      expect(described_class.write(fresh, target, "draft\n", sink: failing)).to be(false)
      expect(File).not_to exist(File.join(fresh, target))
    end

    it "says it wrote nothing when the stream was closed under it" do
      closing = ->(io, _bytes) { io.close }

      expect(described_class.write(fresh, target, "draft\n", sink: closing)).to be(false)
      expect(File).not_to exist(File.join(fresh, target))
    end

    it "removes the file it created when it is interrupted or cancelled mid-write, and lets the error go on" do
      [Interrupt, Class.new(Interrupt)].each do |error|
        interrupted = ->(io, bytes) { io.write(bytes[0, 2]) && raise(error) }

        expect { described_class.write(fresh, target, "draft\n", sink: interrupted) }.to raise_error(error)
        expect(File).not_to exist(File.join(fresh, target))
      end
    end

    it "leaves a file alone that replaced the one it created before the write failed" do
      failing = lambda do |io, _bytes|
        File.unlink(File.join(fresh, "a.rb"))
        File.write(File.join(fresh, "a.rb"), "someone else's\n")
        io.write("x")
        raise Errno::ENOSPC
      end

      expect(described_class.write(fresh, "a.rb", "draft\n", sink: failing)).to be(false)
      expect(File.read(File.join(fresh, "a.rb"))).to eq("someone else's\n")
    end

    it "leaves the directories it made when the write then fails" do
      failing = ->(_io, _bytes) { raise Errno::ENOSPC }
      described_class.write(fresh, target, "x", sink: failing)

      expect(tree(fresh)).to eq(%w[spec spec/unit spec/unit/models])
    end
  end

  # Where the walk has nothing to open its steps through, nothing is read or written, and callers can tell.
  describe "without /proc/self/fd" do
    before { stub_const("Lain::Isolation::Worktree::Draft::DESCRIPTORS", File.join(@root, "no-such-descriptors")) }

    it "says it is unavailable" do
      expect(described_class.available?).to be(false)
    end

    it "reads nothing, and writes nothing, of a plain file" do
      put(held, target, "ok\n")

      expect([described_class.read(held, target), described_class.write(fresh, target, "x"), tree(fresh)])
        .to eq([nil, false, []])
    end
  end
end
