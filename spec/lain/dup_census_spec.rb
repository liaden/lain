# frozen_string_literal: true

require "open3"
require "pathname"
require "tmpdir"

# `load`, not `require_relative`: the subject is the extensionless `bin/dup-census`.
load File.expand_path("../../bin/dup-census", __dir__)

RSpec.describe DupCensus do
  let(:repo_root) { Pathname.new(File.expand_path("../..", __dir__)) }

  def tree(files)
    Dir.mktmpdir("dup-census").tap do |dir|
      files.each do |name, source|
        path = File.join(dir, name)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, source)
      end
    end
  end

  def run_cli(*args, dir: repo_root)
    Open3.capture3(RbConfig.ruby, (repo_root / "bin/dup-census").to_s, *args, chdir: dir.to_s)
  end

  after { FileUtils.rm_rf(@dir) if @dir }

  describe ".findings" do
    it "reports a method that writes a scratch path and renames it over a target" do
      @dir = tree("lib/lain/saver.rb" => <<~RUBY)
        class Saver
          def save(path, text)
            scratch = "\#{path}.tmp"
            File.write(scratch, text)
            File.rename(scratch, path)
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/saver.rb:save"])
    end

    it "reports a write through File.open with a write mode" do
      @dir = tree("lib/lain/opener.rb" => <<~RUBY)
        class Opener
          def replace(path, text)
            File.open(path + ".new", File::WRONLY | File::CREAT) { _1.write(text) }
            File.rename(path + ".new", path)
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/opener.rb:replace"])
    end

    it "reports a class whose write and rename sit in two methods" do
      @dir = tree("lib/lain/halves.rb" => <<~RUBY)
        class Halves
          def written(path) = File.write(path + ".tmp", "x")

          def publish(path) = File.rename(path + ".tmp", path)
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/halves.rb:publish"])
    end

    it "reports a scratch file linked onto the target" do
      @dir = tree("lib/lain/linker.rb" => <<~RUBY)
        class Linker
          def keep(path)
            File.write(path + ".tmp", "x")
            File.link(path + ".tmp", path)
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/linker.rb:keep"])
    end

    it "reports a root-qualified rename" do
      @dir = tree("lib/lain/rooted.rb" => <<~RUBY)
        class Rooted
          def save(path)
            ::File.write(path + ".tmp", "x")
            ::File.rename(path + ".tmp", path)
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/rooted.rb:save"])
    end

    it "reports a rename of a local got from a method that returns the scratch path" do
      @dir = tree("lib/lain/handoff.rb" => <<~RUBY)
        class Handoff
          def written(path)
            File.write(path + ".tmp", "x")
            path + ".tmp"
          end

          def keep(path)
            scratch = written(path)
            File.rename(scratch, path)
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to eq(["lib/lain/handoff.rb:keep"])
    end

    it "does not report a rename of a parameter in a class that also writes" do
      @dir = tree("lib/lain/mixed.rb" => <<~RUBY)
        class Mixed
          def record(path) = File.write(path, "x")

          def claim(path) = File.rename(path, path + ".taken")
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to be_empty
    end

    it "does not fold a write in one class with a rename in another" do
      @dir = tree("lib/lain/apart.rb" => <<~RUBY)
        class Writer
          def fill(path) = File.write(path, "x")
        end

        class Mover
          def move(from, to) = File.rename(from, to)
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to be_empty
    end

    it "does not report a rename of a path the method never wrote" do
      @dir = tree("lib/lain/mover.rb" => <<~RUBY)
        class Mover
          def claim(path) = File.rename(path, path + ".taken")

          def rotate(path)
            File.open(path) { |file| file.read }
            File.rename(path, path + ".1")
          end
        end
      RUBY

      expect(described_class.findings(@dir).fetch(:write_then_rename)).to be_empty
    end
  end

  describe ".unexpected" do
    it "names a finding that is not in the allowlist" do
      found = { write_then_rename: ["lib/lain/saver.rb:save", "lib/lain/remote/devices.rb:replace"] }

      expect(described_class.unexpected(found)).to eq(write_then_rename: ["lib/lain/saver.rb:save"])
    end
  end

  describe "the allowlist" do
    it "holds exactly the five writers that cannot go through AtomicFile, and the three moves of existing files" do
      expect(described_class::ALLOWED.fetch(:write_then_rename)).to contain_exactly(
        "lib/lain/remote/devices.rb:replace",
        "lib/lain/gateway/token_file.rb:write",
        "lib/lain/boot/frozen_load_path.rb:write_atomically",
        "lib/lain/review/queue/pending.rb:keep",
        "lib/lain/sandbox/caches.rb:raise_up",
        "lib/lain/sandbox/caches.rb:set_aside",
        "lib/lain/frontend/tty.rb:move_pointer_files",
        "lib/lain/sandbox/nested_repos.rb:replace"
      )
    end
  end

  describe "the binary" do
    it "exits 0 over the real tree, which has exactly the allowed writers" do
      _out, err, status = run_cli("--check")

      expect([status.exitstatus, err]).to eq([0, ""])
    end

    it "exits 1 and names a finding outside the allowlist" do
      @dir = tree("lib/lain/saver.rb" => <<~RUBY)
        class Saver
          def save(path, text)
            File.write("\#{path}.tmp", text)
            File.rename("\#{path}.tmp", path)
          end
        end
      RUBY

      out, _err, status = run_cli("--check", "--root", @dir)

      expect([status.exitstatus, out]).to match([1, include("lib/lain/saver.rb:save")])
    end
  end
end
