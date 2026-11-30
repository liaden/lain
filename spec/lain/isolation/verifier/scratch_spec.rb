# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "tmpdir"

RSpec.describe Lain::Isolation::Verifier::Scratch do
  around do |example|
    Dir.mktmpdir("lain-verifier-scratch") do |dir|
      @dir = File.realpath(dir)
      FileUtils.mkdir_p(checkout)
      example.run
    end
  end

  let(:state_home) { File.join(@dir, "state") }
  let(:checkout) { File.join(@dir, "checkout") }
  let(:verify_root) { File.join(state_home, "verify") }
  let(:notices) { [] }
  let(:spare) { File.join(File.dirname(@dir), "spare-#{SecureRandom.hex(3)}").tap { FileUtils.mkdir_p(_1) } }
  let(:scratch) { described_class.new(state_home:, timeout: 60, notice: notices.method(:<<)) }

  before { allow(Dir).to receive(:tmpdir).and_return(spare) }

  after { FileUtils.rm_rf(spare) }

  def dir_used = scratch.within(checkout) { |dir| dir }

  describe "#within" do
    it "makes an owner-only directory in the state directory's verify first, and removes it after" do
      seen = scratch.within(checkout) { |dir| [dir, File.stat(dir).mode & 0o777] }

      expect([seen.first.start_with?("#{verify_root}/lain-verify-"), seen.last, File.exist?(seen.first)])
        .to eq([true, 0o700, false])
    end

    it "names the directory lain-verify- and 8 hex" do
      expect(File.basename(dir_used)).to match(/\Alain-verify-\h{8}\z/)
    end

    it "skips a root on another device than the checkout" do
      real = File.method(:stat)
      allow(File).to receive(:stat) do |path|
        stat = real.call(path)
        path.to_s == File.realpath(verify_root) ? instance_double(File::Stat, dev: stat.dev + 1) : stat
      end

      expect([dir_used.start_with?("#{spare}/lain-verify-"), notices])
        .to match([true, [a_string_including("another device")]])
    end

    it "skips a root holding a .git at itself" do
      FileUtils.mkdir_p(File.join(verify_root, ".git"))

      expect([dir_used.start_with?("#{spare}/"), notices]).to match([true, [a_string_including("is a repository")]])
    end

    it "skips a root with a .git 2 levels up" do
      FileUtils.mkdir_p(File.join(@dir, ".git"))

      expect([dir_used.start_with?("#{spare}/"), notices]).to match([true, [a_string_including("is a repository")]])
    end

    it "refuses a verify directory that is a link" do
      FileUtils.mkdir_p(state_home)
      other = File.join(@dir, "other").tap { FileUtils.mkdir_p(_1) }
      File.symlink(other, verify_root)

      expect([dir_used.start_with?("#{spare}/"), Dir.children(other), notices])
        .to match([true, [], [a_string_including("link, or not a directory of this user")]])
    end

    it "falls back to the checkout's own tmp, and says why each place was refused and where it ended up" do
      FileUtils.mkdir_p(state_home)
      File.write(verify_root, "in the way")
      allow(Dir).to receive(:tmpdir).and_return(File.join(checkout, "elsewhere"))

      expect([dir_used.start_with?("#{checkout}/tmp/lain-verify-"), notices]).to match(
        [true, [a_string_including("verify is not used"), a_string_including("elsewhere is not used"),
                a_string_including("TMPDIR, so it is made inside the checkout")]]
      )
    end
  end

  describe "#sweep" do
    let(:old) { Time.now - 100_000 }

    def left(name, at: old)
      File.join(FileUtils.mkdir_p(verify_root, mode: 0o700).first, name).tap do |dir|
        FileUtils.mkdir_p(File.join(dir, "inner"))
        File.utime(at, at, dir)
      end
    end

    it "removes an old entry named exactly so, and keeps a fresh one, a glued name and a file" do
      stale = left("lain-verify-0123abcd")
      fresh = left("lain-verify-4567abcd", at: Time.now)
      glued = [left("lain-verify-0123abcdx"), left("mine-lain-verify-0123abcd")]
      File.write(File.join(verify_root, "lain-verify-89abcdef"), "a file")

      scratch.sweep

      expect([stale, fresh, *glued, File.join(verify_root, "lain-verify-89abcdef")].map { File.exist?(_1) })
        .to eq([false, true, true, true, true])
    end

    it "follows no link: a link by the name is left, and what it points at is untouched" do
      target = File.join(@dir, "precious").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(target, "keep"), "x")
      FileUtils.mkdir_p(verify_root)
      File.symlink(target, File.join(verify_root, "lain-verify-0123abcd"))

      scratch.sweep

      expect([File.symlink?(File.join(verify_root, "lain-verify-0123abcd")), File.exist?(File.join(target, "keep"))])
        .to eq([true, true])
    end

    it "sweeps nothing when the verify directory is a link" do
      real = File.join(@dir, "real-verify")
      FileUtils.mkdir_p(File.join(real, "lain-verify-0123abcd", "inner"))
      File.utime(old, old, File.join(real, "lain-verify-0123abcd"))
      FileUtils.mkdir_p(state_home)
      File.symlink(real, verify_root)

      scratch.sweep

      expect(File.exist?(File.join(real, "lain-verify-0123abcd"))).to be(true)
    end

    it "leaves a verify directory it cannot read alone, without raising" do
      stale = left("lain-verify-0123abcd")
      FileUtils.chmod(0o300, verify_root)

      expect { scratch.sweep }.not_to raise_error
    ensure
      FileUtils.chmod(0o700, verify_root)
      expect(File.exist?(stale)).to be(true)
    end

    it "leaves an entry another user owns" do
      stale = left("lain-verify-0123abcd")
      real = File.method(:lstat)
      allow(File).to receive(:lstat) do |path|
        stat = real.call(path)
        path.to_s == stale ? instance_double(File::Stat, directory?: true, owned?: false, mtime: stat.mtime) : stat
      end

      scratch.sweep

      expect(File.exist?(stale)).to be(true)
    end

    it "does nothing when there is no verify directory" do
      expect { scratch.sweep }.not_to raise_error
    end

    it "never touches Dir.tmpdir" do
      tmp = File.join(@dir, "systmp").tap { FileUtils.mkdir_p(_1) }
      allow(Dir).to receive(:tmpdir).and_return(tmp)
      stale = File.join(tmp, "lain-verify-0123abcd").tap { FileUtils.mkdir_p(_1) }
      File.utime(old, old, stale)

      scratch.sweep

      expect(File.exist?(stale)).to be(true)
    end
  end
end
