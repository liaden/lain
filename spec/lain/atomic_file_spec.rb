# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::AtomicFile, :seam do
  around do |example|
    Dir.mktmpdir("lain-atomic-file") do |dir|
      @dir = dir
      example.run
    end
  end

  let(:path) { File.join(@dir, "nested", "out.txt") }

  it "creates the parent and writes the bytes" do
    described_class.write(path, "hello")

    expect(File.binread(path)).to eq("hello")
  end

  it "replaces an existing file whole" do
    described_class.write(path, "old old old")
    described_class.write(path, "new")

    expect(File.binread(path)).to eq("new")
  end

  it "leaves only the target behind" do
    described_class.write(path, "x")

    expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
  end

  it "removes the scratch file and keeps the old bytes when the rename is refused" do
    described_class.write(path, "old")
    allow(File).to receive(:rename).and_raise(Errno::EACCES)

    expect { described_class.write(path, "new") }.to raise_error(Errno::EACCES)
    expect(File.binread(path)).to eq("old")
    expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
  end

  it "removes the scratch file and keeps the old bytes when the write fails" do
    described_class.write(path, "old")
    allow(File).to receive(:binwrite).and_wrap_original do |original, scratch, _bytes, **opts|
      original.call(scratch, "par", **opts)
      raise Errno::ENOSPC, scratch
    end

    expect { described_class.write(path, "new") }.to raise_error(Errno::ENOSPC)
    expect(File.binread(path)).to eq("old")
    expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
  end

  it "applies the mode when given" do
    described_class.write(path, "x", mode: 0o600)

    expect(File.stat(path).mode & 0o777).to eq(0o600)
  end

  it "uses the umask-derived mode of an ordinary write when none is given" do
    File.write(File.join(@dir, "plain"), "x")

    described_class.write(path, "x")

    expect(File.stat(path).mode).to eq(File.stat(File.join(@dir, "plain")).mode)
  end

  describe "file mode" do
    around do |example|
      old = File.umask(0o022)
      example.run
    ensure
      File.umask(old)
    end

    it "keeps the mode of the file it replaces" do
      described_class.write(path, "old", mode: 0o600)

      described_class.write(path, "new")

      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end

    it "gives the given mode whatever the umask" do
      File.umask(0o077)

      described_class.write(path, "x", mode: 0o644)

      expect(File.stat(path).mode & 0o777).to eq(0o644)
    end

    it "never creates the scratch at a wider mode than asked" do
      File.umask(0)
      seen = Queue.new
      done = false
      poller = Thread.new do
        until done
          Dir.glob("#{path}.*.partial").each { |f| seen << (File.stat(f).mode & 0o777) rescue nil } # rubocop:disable Style/RescueModifier
        end
      end

      20.times { described_class.write(path, "s" * 2_000_000, mode: 0o600) }
      done = true
      poller.join
      modes = Array.new(seen.size) { seen.pop }

      expect(modes - [0o600]).to be_empty
      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end
  end

  describe "fsync" do
    it "syncs the scratch before the rename and then the directory" do
      events = []
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        events << :rename
        original.call(from, to)
      end
      allow_any_instance_of(File).to receive(:fsync).and_wrap_original do |original, *args| # rubocop:disable RSpec/AnyInstance
        events << (File.directory?(original.receiver.path) ? :dir : :file)
        original.call(*args)
      end

      described_class.write(path, "x", fsync: true)

      expect(events).to eq(%i[file rename dir])
    end

    it "does not sync by default" do
      allow_any_instance_of(File).to receive(:fsync).and_raise("synced") # rubocop:disable RSpec/AnyInstance

      expect { described_class.write(path, "x") }.not_to raise_error
    end
  end

  describe ".stream" do
    it "yields the scratch IO and publishes what the block wrote" do
      described_class.stream(path) { |io| io.write("hel") && io.write("lo") }

      expect(File.binread(path)).to eq("hello")
      expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
    end

    it "yields a scratch beside the target, not the target" do
      seen = nil
      described_class.stream(path) { |io| seen = io.path }

      expect(File.dirname(seen)).to eq(File.dirname(path))
      expect(seen).not_to eq(path)
    end

    it "keeps the old bytes and leaves no scratch behind when the block raises" do
      described_class.write(path, "old")

      expect { described_class.stream(path) { |io| io.write("par") && raise("boom") } }.to raise_error("boom")
      expect(File.binread(path)).to eq("old")
      expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
    end

    it "applies the mode and dir_mode" do
      described_class.stream(path, mode: 0o600, dir_mode: 0o750) { |io| io.write("x") }

      expect(File.stat(path).mode & 0o777).to eq(0o600)
      expect(File.stat(File.dirname(path)).mode & 0o777).to eq(0o750)
    end

    it "syncs the scratch after the block and before the rename, then the directory" do
      events = []
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        events << :rename
        original.call(from, to)
      end
      allow_any_instance_of(File).to receive(:fsync).and_wrap_original do |original, *args| # rubocop:disable RSpec/AnyInstance
        events << (File.directory?(original.receiver.path) ? :dir : :file)
        original.call(*args)
      end

      described_class.stream(path, fsync: true) { |io| (events << :block) && io.write("x") }

      expect(events).to eq(%i[block file rename dir])
    end
  end

  describe "dir_mode" do
    it "sets the mode on each created directory and leaves an existing parent alone" do
      File.chmod(0o755, @dir)
      deep = File.join(@dir, "a", "b", "c", "out.txt")
      old = File.umask(0o077)

      begin
        described_class.write(deep, "x", dir_mode: 0o750)
      ensure
        File.umask(old)
      end

      modes = %w[a a/b a/b/c].map { |d| File.stat(File.join(@dir, d)).mode & 0o777 }
      expect(modes).to eq([0o750] * 3)
      expect(File.stat(@dir).mode & 0o777).to eq(0o755)
    end
  end

  it "survives concurrent writers of the same path" do
    Array.new(8) { |i| Thread.new { 20.times { described_class.write(path, "writer-#{i}") } } }.each(&:join)

    expect(File.binread(path)).to match(/\Awriter-\d\z/)
    expect(Dir.children(File.dirname(path))).to eq(["out.txt"])
  end
end
