# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "json"

# The atomic-replace half of StatusFeed, extracted when the derivations grew
# past the class's line budget (CLAUDE.md: a tripped Metrics cop names a
# missing object). Deriving is an EVENT concern; landing bytes on disk without
# ever letting a reader see a half-written struct is a FILE concern, and it is
# the half with the failure mode a review probe had to go hunting for.
RSpec.describe Lain::StatusFeed::Publication do
  around do |example|
    Dir.mktmpdir("publication-spec") { |dir| @dir = dir and example.run }
  end

  def path = File.join(@dir, "state.json")

  def published = JSON.parse(File.read(path))

  it "writes the struct the block composed, not the token it compared" do
    publication = described_class.new(path)

    publication.call({ "fleet" => [] }) { |token| token.merge("elapsed" => 7, "hud" => "") }

    expect(published).to eq({ "fleet" => [], "elapsed" => 7, "hud" => "" })
  end

  it "answers the struct it wrote, and nil when nothing was written" do
    publication = described_class.new(path)

    expect(publication.call("token") { |t| { "t" => t, "hud" => "" } }).to eq({ "t" => "token", "hud" => "" })
    expect(publication.call("token") { |t| { "t" => t, "hud" => "" } }).to be_nil
  end

  # The whole point of taking a token rather than the struct: StatusFeed's
  # measures are read from a running clock, so composing them into the
  # comparison would make "did anything change" answer yes once a second.
  it "never calls the block for an unchanged token, so a caller pays nothing to skip" do
    publication = described_class.new(path)
    composed = 0
    compose = ->(_token) { composed += 1 and { "hud" => "" } }

    3.times { publication.call("same") { |token| compose.call(token) } }

    expect(composed).to eq(1)
  end

  it "creates the destination directory on demand" do
    nested = File.join(@dir, ".lain", "state.json")

    described_class.new(nested).call("t") { { "ok" => true, "hud" => "" } }

    expect(JSON.parse(File.read(nested))).to eq({ "ok" => true, "hud" => "" })
  end

  it "leaves no tmp file behind after a successful publish" do
    described_class.new(path).call("t") { { "ok" => true, "hud" => "x" } }

    expect(Dir.children(@dir)).to contain_exactly("state.json", "hud.txt")
  end

  it "writes the hud field to hud.txt beside the state file" do
    described_class.new(path).call("t") { { "hud" => "agents 1 " } }

    expect(File.read(File.join(@dir, "hud.txt"))).to eq("agents 1 ")
  end

  it "lands hud.txt by rename, never a partial write onto the published path" do
    renames = []
    allow(File).to receive(:rename).and_wrap_original do |original, from, to|
      renames << to
      original.call(from, to)
    end

    described_class.new(path).call("t") { { "hud" => "h" } }

    expect(renames).to include(File.join(@dir, "hud.txt"))
  end

  it "writes neither file again for an unchanged token" do
    publication = described_class.new(path)
    publication.call("t") { { "hud" => "h" } }
    allow(Lain::AtomicFile).to receive(:write).and_call_original

    publication.call("t") { { "hud" => "h" } }

    expect(Lain::AtomicFile).not_to have_received(:write)
  end

  it "raises Unpublishable naming the path when the directory is read-only" do
    FileUtils.mkdir_p(File.join(@dir, "ro"))
    FileUtils.chmod(0o500, File.join(@dir, "ro"))
    target = File.join(@dir, "ro", "state.json")

    expect { described_class.new(target).call("t") { { "hud" => "h" } } }
      .to raise_error(described_class::Unpublishable, /#{Regexp.escape(target)}/)
  ensure
    FileUtils.chmod(0o700, File.join(@dir, "ro"))
  end

  # A failed write must leave the LAST GOOD state in place rather than a
  # truncated one -- that is what the tmp-then-rename buys -- and it must
  # raise, because a feed that cannot write should not pretend it did.
  it "leaves the previous good bytes intact when the write fails mid-flight" do
    publication = described_class.new(path)
    publication.call("first") { { "n" => 1, "hud" => "" } }
    good = File.read(path)

    allow(File).to receive(:binwrite).and_raise(Errno::ENOSPC)

    expect { publication.call("second") { { "n" => 2, "hud" => "" } } }.to raise_error(described_class::Unpublishable)
    expect(File.read(path)).to eq(good)
  end

  # ...and the token must NOT be remembered, or the retry after the disk
  # cleared would be skipped as a duplicate and the state would stay stale for
  # the rest of the run.
  it "does not remember a token whose write failed, so the next attempt still publishes" do
    publication = described_class.new(path)
    allow(File).to receive(:binwrite).and_raise(Errno::ENOSPC)
    expect { publication.call("t") { { "n" => 1, "hud" => "" } } }.to raise_error(described_class::Unpublishable)

    allow(File).to receive(:binwrite).and_call_original

    expect(publication.call("t") { { "n" => 1, "hud" => "" } }).to eq({ "n" => 1, "hud" => "" })
    expect(published).to eq({ "n" => 1, "hud" => "" })
  end

  # This file moved from `<project>/.lain/`, which is essentially always
  # writable because the user is working in it, to a state home that can be
  # read-only, owned by someone else, or have a plain file sitting where the
  # directory belongs. The raise is right -- a feed that cannot write must not
  # pretend it did -- but a bare `Errno` names a path the operator never typed
  # and says nothing about lain, so it reads as a crash rather than as a
  # misconfiguration with a lever.
  describe "when the state home cannot be written" do
    it "refuses by name when the directory cannot be created" do
      readonly = File.join(@dir, "readonly")
      FileUtils.mkdir_p(readonly)
      FileUtils.chmod(0o500, readonly)

      publication = described_class.new(File.join(readonly, "status", "abc", "state.json"))

      expect { publication.call("t") { { "n" => 1, "hud" => "" } } }
        .to raise_error(described_class::Unpublishable, /state feed/)
    ensure
      FileUtils.chmod(0o700, readonly)
    end

    # The other shape, and the one a `find`-happy cleanup script produces: a
    # plain FILE where the per-project directory belongs. EEXIST, not EACCES.
    it "refuses by name when a file sits where the directory belongs" do
      File.write(File.join(@dir, "occupied"), "not a directory\n")

      publication = described_class.new(File.join(@dir, "occupied", "state.json"))

      expect { publication.call("t") { { "n" => 1, "hud" => "" } } }
        .to raise_error(described_class::Unpublishable)
    end

    it "names the path, the cause, and the variable that moves it" do
      allow(File).to receive(:write).and_raise(Errno::EACCES)

      described_class.new(path).call("t") { { "n" => 1, "hud" => "" } }
    rescue described_class::Unpublishable => e
      expect(e.message).to include(path, "Permission denied", "XDG_STATE_HOME")
    end

    # Wrapping must not lose what actually happened: `#cause` is how a
    # `rescue Errno::ENOSPC` upstream, or a human reading a backtrace, still
    # gets the kernel's answer.
    it "keeps the original errno as the cause" do
      allow(File).to receive(:write).and_raise(Errno::ENOSPC)

      described_class.new(path).call("t") { { "n" => 1, "hud" => "" } }
    rescue described_class::Unpublishable => e
      expect(e.cause).to be_a(Errno::ENOSPC)
    end

    it "is a Lain::Error, so the CLI boundary presents it rather than dumping it" do
      expect(described_class::Unpublishable.ancestors).to include(Lain::Error)
    end
  end
end
