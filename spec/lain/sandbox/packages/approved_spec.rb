# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Packages::Approved do
  let(:dir) { Dir.mktmpdir("approved") }
  let(:path) { File.join(dir, "state", "approved.json") }
  let(:lockfile) { Lain::Sandbox::Packages::Lockfile }
  let(:change_class) { Lain::Sandbox::Packages::Changes::Change }

  after { FileUtils.remove_entry(dir) }

  def lock(*gems)
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { "    #{_1}\n" }.join}\n"
  end

  def head(*gems) = { "Gemfile.lock" => lockfile.parse("Gemfile.lock", lock(*gems)) }

  def change_for(name, version = "1.0")
    pin = lockfile::Pin.new(version:, flaw: nil, source: "GEM https://rubygems.org")
    change_class.new(ecosystem: :bundler, file: "Gemfile.lock", name:, version:, previous: nil, source: pin.source,
                     raw: name, pin:)
  end

  def names(approved, file = "Gemfile.lock") = approved.pins(file).keys

  it "holds the pins at HEAD when it starts" do
    approved = described_class.new(path:)
    approved.start(head("rack (3.0.8)"))

    expect(names(approved)).to eq(%w[rack])
  end

  it "holds nothing for a lockfile HEAD has no pins for" do
    approved = described_class.new(path:)
    approved.start({})

    expect(names(approved, "Cargo.lock")).to be_empty
  end

  it "adds a pin only when told it was approved, and keeps it across a restart that sees a moved HEAD" do
    first = described_class.new(path:)
    first.start(head("rack (3.0.8)"))
    first.approve(change_for("rexml"))

    again = described_class.new(path:)
    again.start(head("rack (3.0.8)", "evil (6.6.6)"))

    expect(names(again)).to contain_exactly("rack", "rexml")
  end

  it "takes HEAD, on a first use, only for a lockfile path the store has no entry for" do
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(approved: { "Gemfile.lock" => [["rack", "3.0.8", nil, "GEM https://rubygems.org"]] },
                                   refused: {}))
    cargo = { "Cargo.lock" => lockfile.parse("Cargo.lock", %([[package]]\nname = "serde"\nversion = "1.0.0"\n)) }
    again = described_class.new(path:)
    again.start(head("evil (6.6.6)").merge(cargo))

    expect([names(again), names(again, "Cargo.lock")]).to eq([%w[rack], %w[serde]])
  end

  it "writes the whole set and the marker, private, synced, and leaves no scratch file" do
    allow(Lain::AtomicFile).to receive(:write).and_call_original
    approved = described_class.new(path:)
    approved.start(head("rack (3.0.8)"))
    approved.approve(change_for("rexml"))

    expect(Lain::AtomicFile).to have_received(:write).with(anything, anything,
                                                           hash_including(fsync: true)).at_least(3).times
    expect(File.stat(path).mode & 0o777).to eq(0o600)
    expect(Dir.children(File.dirname(path))).to contain_exactly("approved.json", "started", "approved.lock")
  end

  describe "once lain has started a part for the project" do
    before { described_class.new(path:).tap { _1.start(head("rack (3.0.8)")) } }

    it "trusts nothing when the store is gone, whatever HEAD says" do
      FileUtils.rm_f(path)
      again = described_class.new(path:)
      again.start(head("rack (3.0.8)", "evil (6.6.6)"))

      expect(names(again)).to be_empty
    end

    it "trusts nothing when the store cannot be parsed" do
      File.write(path, "{ not json")
      again = described_class.new(path:)
      again.start(head("rack (3.0.8)"))

      expect(names(again)).to be_empty
    end

    it "trusts nothing for a lockfile the store has no entry for" do
      File.write(path, JSON.generate(approved: { "Gemfile.lock" => [] }, refused: {}))
      cargo = { "Cargo.lock" => lockfile.parse("Cargo.lock", %([[package]]\nname = "serde"\nversion = "1.0.0"\n)) }
      again = described_class.new(path:)
      again.start(cargo)

      expect(names(again, "Cargo.lock")).to be_empty
    end
  end

  it "trusts nothing for a store it cannot parse, even on a first use" do
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "{ not json")
    approved = described_class.new(path:)
    approved.start(head("rack (3.0.8)"))

    expect(names(approved)).to be_empty
  end

  it "is not started again by a second start, so a lease sharing it cannot reset it" do
    approved = described_class.new(path:)
    approved.start(head("rack (3.0.8)"))
    approved.approve(change_for("rexml"))
    approved.start(head("evil (6.6.6)"))

    expect(names(approved)).to contain_exactly("rack", "rexml")
  end

  describe "a refusal" do
    it "is kept across a restart, and no approval turns it around" do
      first = described_class.new(path:)
      first.start(head("rack (3.0.8)"))
      first.refuse(change_for("evil"))
      first.approve(change_for("evil"))
      again = described_class.new(path:)
      again.start(head("rack (3.0.8)"))

      expect([again.refused?(change_for("evil")), names(again)]).to eq([true, %w[rack]])
    end
  end

  describe "two chats on one project" do
    it "write one at a time, under a lock beside the store" do
      approved = described_class.new(path:)
      approved.start(head("rack (3.0.8)"))
      writer = nil
      File.open(File.join(File.dirname(path), "approved.lock"), File::RDWR | File::CREAT) do |held|
        held.flock(File::LOCK_EX)
        writer = Thread.new { approved.approve(change_for("late")) }

        expect(writer.join(0.3)).to be_nil
      end
      expect(writer.join(5)).not_to be_nil
    end

    it "keep each other's approvals and refusals" do
      one = described_class.new(path:)
      two = described_class.new(path:)
      one.start(head("rack (3.0.8)"))
      two.start(head("rack (3.0.8)"))
      one.approve(change_for("aaa"))
      two.approve(change_for("bbb"))
      two.refuse(change_for("ccc"))
      one.reload

      expect(names(one)).to contain_exactly("rack", "aaa", "bbb")
      expect(names(two)).to contain_exactly("rack", "aaa", "bbb")
      expect(one.refused?(change_for("ccc"))).to be(true)
    end
  end

  it "ignores an approval of a change with no pin, such as an unreadable lockfile" do
    approved = described_class.new(path:)
    approved.start(head("rack (3.0.8)"))
    approved.approve(change_class.new(ecosystem: :bundler, file: "Gemfile.lock", name: "Gemfile.lock",
                                      version: "unreadable", previous: nil, flaw: :unread))

    expect(names(approved)).to eq(%w[rack])
  end

  it "keeps its set in memory when it has no path" do
    approved = described_class.new
    approved.start(head("rack (3.0.8)"))
    approved.approve(change_for("rexml"))

    expect(names(approved)).to contain_exactly("rack", "rexml")
  end

  it "is empty before it is started, so nothing is trusted" do
    expect(names(described_class.new)).to be_empty
  end

  describe ".dir_for" do
    let(:paths) { Lain::Paths.new(env: { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "state") }) }
    let(:root) { File.realpath(Dir.mktmpdir("root", dir)) }

    it "is keyed on the root" do
      expect(described_class.dir_for(paths, root)).to eq(paths.container("packages", key: paths.project_hash(root)))
    end

    # A sandboxed call can write all of .git, so nothing it writes there may move the store.
    {
      "renames .git away" => ->(root) { File.rename(File.join(root, ".git"), File.join(root, ".git-away")) },
      "plants a commondir" => lambda { |root|
        FileUtils.mkdir_p(File.join(root, "fake", ".git"))
        File.write(File.join(root, ".git", "commondir"), File.join(root, "fake", ".git"))
      },
      "swaps .git for a gitdir file" => lambda { |root|
        FileUtils.mkdir_p(File.join(root, "fake", ".git"))
        File.rename(File.join(root, ".git"), File.join(root, ".git-real"))
        File.write(File.join(root, ".git"), "gitdir: #{File.join(root, "fake", ".git")}\n")
      }
    }.each do |what, sabotage|
      it "is the same directory after a call that #{what}" do
        SeedRepo.git(root, "init", "-q")
        before = described_class.dir_for(paths, root)
        sabotage.call(root)

        expect(described_class.dir_for(paths, root)).to eq(before)
      end
    end
  end

  describe "a first start that cannot write the project's directory" do
    after { FileUtils.chmod(0o700, File.dirname(path, 2)) }

    def unwritable_start
      parent = File.dirname(path, 2)
      FileUtils.mkdir_p(parent)
      FileUtils.chmod(0o500, parent)
      described_class.new(path:).tap { _1.start(head("rack (3.0.8)")) }
    end

    it "trusts nothing, not even HEAD, since no marker could be written" do
      expect(names(unwritable_start)).to be_empty
    end

    it "writes the marker and the store once it can, so a restart trusts nothing new" do
      approved = unwritable_start
      FileUtils.chmod(0o700, File.dirname(path, 2))
      approved.flush
      again = described_class.new(path:)
      again.start(head("rack (3.0.8)", "evil (6.6.6)"))

      expect(names(again)).to be_empty
    end
  end

  describe "a store another lain holds the lock of" do
    def locked_by_another
      FileUtils.mkdir_p(File.dirname(path))
      File.open(File.join(File.dirname(path), "approved.lock"), File::RDWR | File::CREAT, 0o600) do |other|
        other.flock(File::LOCK_EX)
        yield
      end
    end

    def timed
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    it "gives up at its deadline, keeps the change in memory, and says it is locked" do
      approved = described_class.new(path:, wait: 0.3)
      approved.start(head("rack (3.0.8)"))
      locked_by_another do
        took = timed { approved.approve(change_for("rexml")) }

        expect([took.between?(0.25, 1.5), approved.locked?, names(approved)]).to eq([true, true, %w[rack rexml]])
      end
    end

    it "does not hold up its start past the deadline, and writes what it holds once the lock is free" do
      approved = described_class.new(path:, wait: 0.3)
      locked_by_another do
        expect(timed { approved.start(head("rack (3.0.8)")) }).to be < 1.5
      end
      approved.approve(change_for("rexml"))

      expect([approved.locked?, JSON.parse(File.read(path)).dig("approved", "Gemfile.lock").map(&:first)])
        .to eq([false, %w[rexml]])
    end

    it "writes the marker whatever the lock, so a later start trusts nothing new" do
      approved = described_class.new(path:, wait: 0.2)
      locked_by_another { approved.start(head("rack (3.0.8)")) }
      again = described_class.new(path:)
      again.start(head("rack (3.0.8)", "evil (6.6.6)"))

      expect(names(again)).to be_empty
    end

    it "takes an approvals lock already there for a start already made" do
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.touch(File.join(File.dirname(path), "approved.lock"))
      approved = described_class.new(path:)
      approved.start(head("rack (3.0.8)"))

      expect(names(approved)).to be_empty
    end

    it "writes what a held lock kept once it is free, when flushed" do
      approved = described_class.new(path:, wait: 0.2)
      approved.start(head("rack (3.0.8)"))
      locked_by_another { approved.approve(change_for("rexml")) }
      approved.flush

      expect([approved.locked?, JSON.parse(File.read(path)).dig("approved", "Gemfile.lock").map(&:first)])
        .to eq([false, %w[rack rexml]])
    end

    it "keeps an unwritten approval when it is started again, as a lease starting after the chat does" do
      approved = described_class.new(path:, wait: 0.2)
      approved.start(head("rack (3.0.8)"))
      locked_by_another { approved.approve(change_for("rexml")) }
      approved.start(head("rack (3.0.8)"))

      expect(names(approved)).to contain_exactly("rack", "rexml")
    end

    it "holds both versions of a name two chats approved, whichever reads the other's" do
      one = described_class.new(path:)
      two = described_class.new(path:)
      [one, two].each { _1.start(head("rack (3.0.8)")) }
      one.approve(change_for("rexml", "1.0"))
      two.approve(change_for("rexml", "2.0"))
      one.reload

      expect(one.pins("Gemfile.lock").fetch("rexml").map(&:version)).to contain_exactly("1.0", "2.0")
    end

    it "is not locked when the lock is free" do
      approved = described_class.new(path:)
      approved.start(head("rack (3.0.8)"))

      expect(approved.locked?).to be(false)
    end
  end

  describe "a lockfile below the root" do
    let(:row_keys) { %w[../Gemfile.lock /etc/Gemfile.lock a/../../Gemfile.lock web/yarn.lock web/Gemfile.lock] }

    def nested_change(name, file)
      change_for(name).with(file:)
    end

    it "is keyed by its path, so approving a package there approves nothing at the root" do
      approved = described_class.new(path:)
      approved.start(head("rack (3.0.8)"))
      approved.approve(nested_change("rexml", "web/Gemfile.lock"))

      expect([names(approved, "web/Gemfile.lock"), names(approved)]).to eq([%w[rexml], %w[rack]])
    end

    it "holds a refusal for that path alone" do
      approved = described_class.new(path:)
      approved.start({})
      approved.refuse(nested_change("rexml", "web/Gemfile.lock"))

      expect([approved.refused?(nested_change("rexml", "web/Gemfile.lock")), approved.refused?(change_for("rexml"))])
        .to eq([true, false])
    end

    it "holds what HEAD has there when it starts, and keeps an approval across a restart" do
      nested = { "web/Gemfile.lock" => lockfile.parse("Gemfile.lock", lock("rack (3.0.8)")) }
      first = described_class.new(path:)
      first.start(nested)
      first.approve(nested_change("rexml", "web/Gemfile.lock"))
      again = described_class.new(path:)
      again.start({})

      expect(names(again, "web/Gemfile.lock")).to contain_exactly("rack", "rexml")
    end

    it "loads a store that holds root keys only, as an older lain wrote it" do
      FileUtils.mkdir_p(File.dirname(path))
      row = [["rack", "3.0.8", nil, "GEM https://rubygems.org"]]
      File.write(path, JSON.generate(approved: { "Gemfile.lock" => row }, refused: { "Cargo.lock" => [] }))
      again = described_class.new(path:)
      again.start({})

      expect(names(again)).to eq(%w[rack])
    end

    it "drops a stored key that names a file out of the root or no lockfile" do
      row = [["rack", "3.0.8", nil, "GEM https://rubygems.org"]]
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, JSON.generate(approved: { "../Gemfile.lock" => row, "/etc/Gemfile.lock" => row,
                                                 "a/../../Gemfile.lock" => row, "web/yarn.lock" => row,
                                                 "web/Gemfile.lock" => row }, refused: {}))
      described_class.new(path:).start({})

      kept = JSON.parse(File.read(path)).fetch("approved").keys & row_keys
      expect(kept).to eq(%w[web/Gemfile.lock])
    end
  end
end
