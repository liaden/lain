# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Packages::HeadLockfiles do
  let(:root) { Dir.mktmpdir("head-lockfiles") }
  let(:checkout) { Lain::Isolation::WalkedCheckout.of(root) }
  let(:everything) { ->(entries) { entries } }
  let(:locks) { ->(entries) { entries.select { |path, *| path.end_with?("Cargo.lock", "yarn.lock", "Gemfile.lock") } } }

  after { FileUtils.remove_entry(root) }

  def committed(files, &extra)
    SeedRepo.derived([:head_lockfiles, files, extra&.source_location], into: root) do |dir|
      files.each do |name, body|
        FileUtils.mkdir_p(File.dirname(File.join(dir, name)))
        File.write(File.join(dir, name), body)
      end
      extra&.call(dir)
      SeedRepo.git(dir, "add", "-A")
      SeedRepo.git(dir, "commit", "-q", "-m", "lockfiles")
    end
  end

  def spawned(&block)
    runs = []
    allow(checkout).to(receive(:run).and_wrap_original do |original, *args, **opts|
      (runs << [args.first, opts[:timeout]]) && original.call(*args, **opts)
    end)
    yield
    runs
  end

  describe ".read" do
    it "answers each plain file HEAD holds that the selection keeps, by path" do
      committed("Cargo.lock" => "a", "web/yarn.lock" => "b", "README" => "c")

      found = described_class.read(checkout, &everything)

      expect(found).to eq("Cargo.lock" => "a", "web/yarn.lock" => "b", "README" => "c")
    end

    it "lists only the pathspec when one is given" do
      committed("Cargo.lock" => "a", "web/Cargo.lock" => "b")

      expect(described_class.read(checkout, paths: %w[Cargo.lock], &everything)).to eq("Cargo.lock" => "a")
    end

    it "reads only the entries the selection returns, handing it path, object id and size" do
      committed("Cargo.lock" => "abc", "Gemfile.lock" => "d")
      seen = nil

      found = described_class.read(checkout) do |entries|
        seen = entries
        entries.select { |path, *| path == "Gemfile.lock" }
      end

      expect(found).to eq("Gemfile.lock" => "d")
      expect(seen.map { [_1[0], _1[2]] }).to include(["Cargo.lock", 3], ["Gemfile.lock", 1])
      expect(seen.map { _1[1] }).to all(match(/\A\h{40,64}\z/))
    end

    it "spawns git twice, each bounded, however many files there are" do
      committed("Cargo.lock" => "a", "yarn.lock" => "b")

      runs = spawned { described_class.read(checkout, &everything) }

      expect(runs).to eq([["ls-tree", 10], ["cat-file", 10]])
    end

    it "skips a file over the size bound and keeps the rest" do
      committed("Cargo.lock" => "a" * 9, "yarn.lock" => "b")
      stub_const("#{described_class}::LARGEST", 8)

      expect(described_class.read(checkout, &locks)).to eq("yarn.lock" => "b")
    end

    it "reads no link and no submodule, which are no blob of text" do
      committed("Gemfile.lock" => "g", "real" => "t") { |dir| File.symlink("real", File.join(dir, "Cargo.lock")) }

      expect(described_class.read(checkout, paths: %w[Cargo.lock Gemfile.lock], &everything))
        .to eq("Gemfile.lock" => "g")
    end

    it "lists with a NUL, so a name holding a newline reaches the reader whole" do
      committed("odd\nname/Cargo.lock" => "n")

      expect(described_class.read(checkout, &locks)).to eq("odd\nname/Cargo.lock" => "n")
    end

    it "stops reading at a batch header that is not the blob listed" do
      committed("Cargo.lock" => "aaa", "yarn.lock" => "bb")
      reply = "junk\n#{"x" * 4}0 blob 2\nbb\n"
      allow(checkout).to receive(:run).and_wrap_original do |original, *args, **opts|
        args.first == "cat-file" ? Struct.new(:exitstatus, :stdout).new(0, reply) : original.call(*args, **opts)
      end

      expect(described_class.read(checkout, &everything)).to eq({})
    end

    it "answers nothing for a root with no HEAD" do
      expect(described_class.read(checkout, &everything)).to eq({})
    end

    [0, 1].each do |failing|
      it "answers nothing when git's spawn number #{failing + 1} times out" do
        committed("Cargo.lock" => "a")
        calls = 0
        allow(checkout).to receive(:run).and_wrap_original do |original, *args, **opts|
          raise Lain::Shell::Out::Timeout, "slow" if (calls += 1) == failing + 1

          original.call(*args, **opts)
        end

        expect(described_class.read(checkout, &everything)).to eq({})
      end
    end
  end

  describe "the 2 callers" do
    it "read the same blobs through it, skip the oversized one in both, and agree" do
      committed("Cargo.lock" => %(source = "sparse+https://index.crates.io/"\n),
                "Gemfile.lock" => "GEM\n  remote: https://rubygems.org/\n\n  specs:\n    rack (3.0.8)\n",
                "yarn.lock" => %(  resolved "https://registry.yarnpkg.com/a"\n#{"#" * 200}\n))
      stub_const("#{described_class}::LARGEST", 150)
      reads = []
      allow(described_class).to receive(:read).and_wrap_original do |original, *args, **opts, &block|
        original.call(*args, **opts, &block).tap { reads << _1.keys }
      end

      hosts = Lain::Sandbox::LockfileHosts.under(root, checkout:)
      held = Lain::Sandbox::Packages::Changes.head(root, checkout:)

      expect(reads).to eq([%w[Cargo.lock Gemfile.lock], %w[Cargo.lock Gemfile.lock]])
      expect(hosts.values.uniq).to contain_exactly("Cargo.lock", "Gemfile.lock")
      expect(held["Gemfile.lock"].keys).to eq(%w[rack])
    end
  end
end
