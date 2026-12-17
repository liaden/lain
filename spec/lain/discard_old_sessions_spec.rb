# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"

load File.expand_path("../../bin/discard-old-sessions", __dir__)

RSpec.describe DiscardOldSessions do
  let(:root) { Dir.mktmpdir("discard-old-sessions") }
  let(:dir) { File.join(root, "sessions", "proj") }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:old_time) { Time.utc(2026, 11, 1) }
  let(:new_time) { Time.utc(2026, 12, 1) }

  before { FileUtils.mkdir_p(dir) }

  after { FileUtils.remove_entry(root) }

  def session(name, at:, resumed_from: nil, bytes: 10, chain: nil)
    path = File.join(dir, name)
    header = { "type" => "session", "format" => 1 }
    header["resumed_from"] = { "file" => resumed_from } if resumed_from
    header["resumed_from"] = chain if chain
    File.write(path, "#{JSON.generate(header)}\n#{"x" * bytes}\n")
    File.utime(at, at, path)
    wal = Lain::Paths.wal_for(path)
    File.write(wal, "frames")
    File.utime(at, at, wal)
    path
  end

  def with_wals(paths) = paths.flat_map { |path| [path, Lain::Paths.wal_for(path)] }

  def total_bytes(paths) = with_wals(paths).sum { |path| File.size(path) }

  def discard(*argv) = described_class.run(["--dir", dir, *argv], out:, err:)

  context "with 3 old files and 1 newer" do
    let!(:olds) { %w[a.ndjson b.ndjson c.ndjson].map { |name| session(name, at: old_time) } }
    let!(:fresh) { session("d.ndjson", at: new_time) }

    it "lists the old files and their total size on a dry run and deletes nothing" do
      status = discard("--before", "2026-11-26")

      expect(status).to eq(0)
      expect(olds.map { |path| out.string.include?(path) }).to all(be(true))
      expect(out.string).not_to include(fresh)
      expect(out.string).to include("#{total_bytes(olds)} bytes")
      expect((olds + [fresh]).map { |path| File.exist?(path) }).to all(be(true))
    end

    it "removes the free old files and their WALs under --apply, and keeps a held one" do
      held = File.new(olds.first)
      held.flock(File::LOCK_SH)

      status = discard("--before", "2026-11-26", "--apply")

      expect(status).to eq(0)
      expect(with_wals(olds.drop(1)).map { |path| File.exist?(path) }).to all(be(false))
      expect(with_wals([olds.first, fresh]).map { |path| File.exist?(path) }).to all(be(true))
      expect(out.string).to match(/held.*#{Regexp.escape(File.basename(olds.first))}/)
    ensure
      held&.close
    end

    it "reports the bytes it freed as the files and WALs it removed" do
      expected = total_bytes(olds)

      discard("--before", "2026-11-26", "--apply")

      expect(out.string).to include("freed #{expected} bytes")
    end
  end

  it "holds an old file a kept session resumed from, and the files behind it" do
    root_file = session("a.ndjson", at: old_time)
    middle = session("b.ndjson", at: old_time, resumed_from: "a.ndjson")
    child = session("c.ndjson", at: new_time, resumed_from: "b.ndjson")
    loose = session("z.ndjson", at: old_time)

    discard("--before", "2026-11-26", "--apply")

    expect([root_file, middle, child].map { |path| File.exist?(path) }).to all(be(true))
    expect(File.exist?(loose)).to be(false)
    expect(out.string).to match(/held.*b\.ndjson.*resumed/)
  end

  it "does not hold an old file only another discarded file resumed from" do
    first = session("a.ndjson", at: old_time)
    second = session("b.ndjson", at: old_time, resumed_from: "a.ndjson")

    discard("--before", "2026-11-26", "--apply")

    expect([first, second].map { |path| File.exist?(path) }).to all(be(false))
  end

  def raw(name, content, at: old_time)
    path = File.join(dir, name)
    File.write(path, content)
    File.utime(at, at, path)
    path
  end

  def exist?(*paths) = paths.flatten.map { |path| File.exist?(path) || File.symlink?(path) }

  describe "fail-closed cases" do
    it "holds the older file a live session resumes from" do
      older = session("a.ndjson", at: old_time)
      live = session("b.ndjson", at: old_time, resumed_from: "a.ndjson")
      held = File.new(live)
      held.flock(File::LOCK_SH)

      discard("--before", "2026-11-26", "--apply")

      expect(exist?(older, live)).to all(be(true))
      expect(out.string).to match(/held.*a\.ndjson/)
    ensure
      held&.close
    end

    it "removes a .wal.gz companion with its file" do
      path = session("a.ndjson", at: old_time)
      gz = Lain::Paths.wal_gz_for(path)
      File.write(gz, "gz")

      discard("--before", "2026-11-26", "--apply")

      expect(exist?(path, gz)).to all(be(false))
    end

    it "skips a file whose header does not parse and holds every old file beside it" do
      bad = raw("bad.ndjson", "not json\n")
      other = session("a.ndjson", at: old_time)

      expect(discard("--before", "2026-11-26", "--apply")).to eq(0)

      expect(exist?(bad, other)).to all(be(true))
      expect(out.string).to match(/skipped.*bad\.ndjson/)
      expect(out.string).to match(/held.*a\.ndjson/)
    end

    it "holds every old file beside a kept session whose resumed_from is a string" do
      other = session("a.ndjson", at: old_time)
      kept = session("c.ndjson", at: new_time, chain: "a.ndjson")

      discard("--before", "2026-11-26", "--apply")

      expect(exist?(other, kept)).to all(be(true))
      expect(out.string).to match(/held.*a\.ndjson/)
    end

    it "keeps a directory named like a session and still discards the rest" do
      FileUtils.mkdir_p(File.join(dir, "x.ndjson"))
      old = session("a.ndjson", at: old_time)

      expect(discard("--before", "2026-11-26", "--apply")).to eq(0)

      expect(File.directory?(File.join(dir, "x.ndjson"))).to be(true)
      expect(File.exist?(old)).to be(false)
      expect(out.string).to match(/skipped.*x\.ndjson/)
    end

    it "keeps a dangling symlink and goes on" do
      link = File.join(dir, "l.ndjson")
      File.symlink(File.join(root, "nowhere"), link)
      old = session("a.ndjson", at: old_time)

      expect(discard("--before", "2026-11-26", "--apply")).to eq(0)

      expect(File.symlink?(link)).to be(true)
      expect(File.exist?(old)).to be(false)
      expect(out.string).to match(/skipped.*l\.ndjson/)
    end

    it "keeps an unreadable file, holds the old files beside it, and goes on" do
      skip "root reads anything" if Process.uid.zero?
      locked = session("a.ndjson", at: old_time)
      File.chmod(0, locked)
      other = session("b.ndjson", at: old_time)

      expect(discard("--before", "2026-11-26", "--apply")).to eq(0)

      expect(exist?(locked, other)).to all(be(true))
      expect(out.string).to match(/skipped.*a\.ndjson/)
    ensure
      File.chmod(0o644, locked) if locked && File.exist?(locked)
    end

    it "keeps a non-session .ndjson and discards the sessions beside it" do
      other = raw("n.ndjson", "{\"type\":\"other\"}\n")
      old = session("a.ndjson", at: old_time)

      discard("--before", "2026-11-26", "--apply")

      expect(File.exist?(other)).to be(true)
      expect(File.exist?(old)).to be(false)
      expect(out.string).to match(/skipped.*n\.ndjson/)
    end

    it "keeps a file written at exactly the cutoff" do
      edge = session("a.ndjson", at: Time.utc(2026, 11, 26))

      discard("--before", "2026-11-26", "--apply")

      expect(File.exist?(edge)).to be(true)
    end

    it "stops at a delete that fails and says what went and what did not" do
      first = session("a.ndjson", at: old_time)
      second = session("b.ndjson", at: old_time)
      allow(File).to receive(:delete).and_call_original
      allow(File).to receive(:delete).with(Lain::Paths.wal_for(second)).and_raise(Errno::EACCES)

      expect(discard("--before", "2026-11-26", "--apply")).to eq(1)

      expect(exist?(first)).to all(be(false))
      expect(File.exist?(second)).to be(true)
      expect(err.string).to include(second)
      expect(out.string).to include("1 files")
    end

    it "warns that --dir scans only the named directories" do
      discard("--before", "2026-11-26")

      expect(err.string).to include("--dir")
    end
  end

  describe "chains across directories and header position" do
    let(:other_dir) { File.join(root, "sessions", "other") }

    before { FileUtils.mkdir_p(other_dir) }

    def kept_elsewhere(name, content)
      path = File.join(other_dir, name)
      File.write(path, content)
      File.utime(new_time, new_time, path)
      path
    end

    def discard_both(*argv) = described_class.run(["--dir", dir, "--dir", other_dir, *argv], out:, err:)

    it "holds old files in every directory when a kept file elsewhere has a string resumed_from" do
      old = session("a.ndjson", at: old_time)
      kept_elsewhere("k.ndjson", "#{JSON.generate("type" => "session", "resumed_from" => "a.ndjson")}\n")

      discard_both("--before", "2026-11-26", "--apply")

      expect(File.exist?(old)).to be(true)
      expect(out.string).to match(/held.*a\.ndjson/)
    end

    it "holds old files in every directory when a kept file elsewhere has a header that does not parse" do
      old = session("a.ndjson", at: old_time)
      kept_elsewhere("k.ndjson", "{\"type\":\"session\", broken\n")

      discard_both("--before", "2026-11-26", "--apply")

      expect(File.exist?(old)).to be(true)
    end

    it "reads the header from a later line, as a resume does" do
      old = session("a.ndjson", at: old_time)
      header = JSON.generate("type" => "session", "resumed_from" => { "file" => "a.ndjson" })
      kept_elsewhere("k.ndjson", "#{JSON.generate("type" => "turn")}\n#{header}\n")

      discard_both("--before", "2026-11-26", "--apply")

      expect(File.exist?(old)).to be(true)
      expect(out.string).to match(/held.*a\.ndjson.*resumed from by k\.ndjson/)
    end

    it "refuses a --dir that does not exist" do
      expect(discard_both("--before", "2026-11-26", "--dir", File.join(root, "missing"))).to eq(1)
      expect(err.string).to include("missing")
    end

    it "prints the summary line once under --apply" do
      session("a.ndjson", at: old_time)

      discard("--before", "2026-11-26", "--apply")

      expect(out.string.scan(/\d+ files,/).size).to eq(1)
    end
  end

  it "exits 1 and says --before is required when no cutoff is given" do
    session("a.ndjson", at: old_time)

    expect(discard).to eq(1)
    expect(err.string).to include("--before is required")
    expect(File.exist?(File.join(dir, "a.ndjson"))).to be(true)
  end

  it "exits 1 on a cutoff that is not a date" do
    expect(discard("--before", "last week")).to eq(1)
    expect(err.string).to include("--before")
  end

  describe "the script as run by hand" do
    it "finds every project directory under the state home when given no --dir" do
      home = File.join(root, "home")
      other = File.join(root, "state", "lain", "sessions", "other")
      FileUtils.mkdir_p([home, other])
      old = File.join(other, "a.ndjson")
      File.write(old, "{\"type\":\"session\"}\n")
      File.utime(old_time, old_time, old)
      script = File.expand_path("../../bin/discard-old-sessions", __dir__)
      env = { "HOME" => home, "XDG_STATE_HOME" => File.join(root, "state") }

      stdout, _, status = Open3.capture3(env, RbConfig.ruby, script, "--before", "2026-11-26", "--apply")

      expect(status.exitstatus).to eq(0)
      expect(stdout).to include(old)
      expect(File.exist?(old)).to be(false)
    end
  end
end
