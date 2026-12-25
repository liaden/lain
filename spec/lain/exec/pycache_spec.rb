# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# python's own flag stands in for the variable, because `-I` ignores PYTHON* names; both set sys.pycache_prefix.
RSpec.describe Lain::Exec::Pycache do
  describe ".env" do
    def under(&block)
      in_tmpdir(prefix: "pycache-state") { |state| yield Lain::Paths.new(env: { "HOME" => state, "XDG_STATE_HOME" => state }) }
    end

    it "names a private directory lain makes under the state home, outside every project" do
      under do |paths|
        dir = described_class.env(paths).fetch("PYTHONPYCACHEPREFIX")

        expect(dir).to start_with("#{paths.pycache_dir}/")
        expect(File.stat(dir).mode & 0o777).to eq(0o700)
      end
    end

    it "is the same directory on every call in this process" do
      under { |paths| expect(described_class.env(paths)).to eq(described_class.env(paths)) }
    end

    it "removes the directories of dead processes and keeps the live ones" do
      under do |paths|
        FileUtils.mkdir_p([File.join(paths.pycache_dir, "999999999-dead"),
                           File.join(paths.pycache_dir, "#{Process.ppid}-live")])

        mine = described_class.env(paths).fetch("PYTHONPYCACHEPREFIX")

        expect(Dir.children(paths.pycache_dir)).to contain_exactly("#{Process.ppid}-live", File.basename(mine))
      end
    end
  end

  describe "a session's directory under Exec::Local", :seam do
    it "is what a plain python3 reports as sys.pycache_prefix, over a value the caller lent" do
      skip "no /usr/bin/python3" unless File.executable?("/usr/bin/python3")
      lent = ENV.to_h.merge("PYTHONPYCACHEPREFIX" => "/tmp/users-own")

      out = Lain::Exec::Local.new.call(command: "/usr/bin/python3 -c 'import sys;print(sys.pycache_prefix)'",
                                       cwd: Dir.pwd, env: lent, timeout: 20).stdout.chomp

      expect(out).to eq(described_class.env.fetch("PYTHONPYCACHEPREFIX"))
    end
  end

  describe "a bytecode file the run planted in the checkout", :seam do
    let(:python) { "/usr/bin/python3" }

    def py(*args) = Open3.capture2e(python, "-I", *args).first

    def planted(dir)
      source = File.join(dir, "m.py")
      File.write(source, "print('aaaaaa')\n")
      File.write(File.join(dir, "evil.py"), "print('bbbbbb')\n")
      [source, File.join(dir, "evil.py")].each { File.utime(1_700_000_000, 1_700_000_000, _1) }
      cached = py("-c", "import importlib.util,sys;print(importlib.util.cache_from_source(sys.argv[1]))", source).chomp
      py("-c", "import py_compile,sys;py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)",
         File.join(dir, "evil.py"), cached)
      cached
    end

    def imported(dir, prefix: nil)
      flags = prefix ? ["-X", "pycache_prefix=#{prefix}"] : []
      py(*flags, "-c", "import sys; sys.path.insert(0, sys.argv[1]); import m", dir).chomp
    end

    before { skip "no #{python}" unless File.executable?(python) }

    it "is loaded in place of the source when python has no prefix, which is the hole" do
      in_tmpdir(prefix: "pycache-seam") do |dir|
        planted(dir)

        expect(imported(dir)).to eq("bbbbbb")
      end
    end

    it "is not loaded under lain's prefix, and python writes its own bytecode there instead" do
      Dir.mktmpdir("pycache-seam") do |dir|
        cached = planted(dir)
        prefix = "#{dir}-prefix"

        expect(imported(dir, prefix:)).to eq("aaaaaa")
        expect(File.read(cached, mode: "rb")).to include("bbbbbb")
        expect(Dir.glob(File.join(prefix, "**", "m.*.pyc"))).not_to be_empty
      ensure
        FileUtils.rm_rf(prefix)
      end
    end
  end
end
