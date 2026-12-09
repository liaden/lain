# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::TestRunner do
  around do |example|
    Dir.mktmpdir("test-runner-root") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:wrote) { [] }
  let(:written) do
    Struct.new(:paths) do
      attr_reader :skips

      def written_under(deep, shallow = [], skips = nil)
        @skips = skips
        paths.select { |path| [*deep, *shallow].any? { path == _1 || path.start_with?("#{_1}/") } }
      end
    end.new(wrote)
  end

  def default_body(name)
    case File.basename(name)
    when /\A\.rspec/ then "--color\n"
    when /\.(?:toml|ini|cfg)\z/ then "[pytest]\n"
    else "x\n"
    end
  end

  # An option file holds options, so one the run wrote is no unreadable word.
  def touch(name, body = default_body(name))
    path = File.join(root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    path
  end

  # A path the run wrote, which exists.
  def write(name, *body) = touch(name, *body).tap { wrote << _1 }

  def files(*argv, cwd: root, set: written)
    described_class.new(cwd:, stat: Lain::Shell::Executable::Stat.new, roots: [root], written: set).files(argv.first,
                                                                                                          argv.drop(1))
  end

  describe "pytest" do
    it "names what the run wrote that a bare pytest loads: tests, conftest, packages and configs" do
      names = %w[test_w.py sub/deep/w_test.py conftest.py tests/__init__.py pytest.ini .pytest.ini pytest.toml
                 .pytest.toml pyproject.toml setup.cfg tox.ini]
      hits = names.map { write(_1) }
      touch("old/test_o.py")

      expect(files("pytest")).to include(*hits)
      expect(files("pytest")).not_to include(File.join(root, "old/test_o.py"))
    end

    it "does not name a written file that is no test, nor one pytest is not asked to collect" do
      write("helper.py")
      write("tests/data.txt")

      expect(files("pytest")).not_to include(File.join(root, "helper.py"), File.join(root, "tests/data.txt"))
    end

    it "names the tests under a directory operand, and the conftest and config above it, not other trees" do
      inside = write("tests/test_a.py")
      above = write("conftest.py")
      config = write("pytest.ini")
      other = write("other/test_b.py")
      loose = write("test_c.py")

      expect(files("pytest", "tests")).to include(inside, above, config)
      expect(files("pytest", "tests")).not_to include(other, loose)
    end

    it "names only what loads around an explicit file operand, whatever id or line follows it" do
      touch("sub/test_s.py")
      conftest = write("sub/conftest.py")
      sibling = write("sub/test_z.py")
      outer = write("conftest.py")

      ["sub/test_s.py", "sub/test_s.py::test_x", "sub/test_s.py::C::test_x[1:1]", "sub/test_s.py:3"].each do |operand|
        expect(files("pytest", operand)).to include(conftest, outer, File.join(root, "sub/test_s.py")), operand
        expect(files("pytest", operand)).not_to include(sibling), operand
      end
    end

    it "names the conftest above a cwd below the project root" do
      above = write("conftest.py")
      touch("sub/test_s.py")

      expect(files("pytest", cwd: File.join(root, "sub"))).to include(above)
    end

    it "names every written .py under the roots when a config sets python_files, but not for an explicit file" do
      touch("pytest.ini", "[pytest]\npython_files = check_*.py\n")
      custom = write("check_w.py")
      touch("test_old.py")

      expect(files("pytest")).to include(custom)
      expect(files("pytest", "test_old.py")).not_to include(custom)
    end

    it "cannot tell what a config it cannot read adds to the command line" do
      path = touch("pytest.ini", "[pytest]\n")
      File.chmod(0o000, path)
      write("check_w.py")

      expect(files("pytest")).to be_nil
    ensure
      File.chmod(0o644, path) if path
    end

    it "reads a value of an option that takes one as no operand" do
      touch("test_old.py")
      hit = write("sub/test_w.py")

      ["-k", "-m", "--maxfail", "--tb", "--durations", "--import-mode"].each do |option|
        expect(files("pytest", option, "x", "sub")).to include(hit), option
      end
      expect(files("pytest", "-q", "-x", "-vv", "-ra", "--tb=short", "-kexpr", "sub")).to include(hit)
    end

    it "reads --cov's optional value as no operand, as pytest-cov takes it, and --cov-report's too" do
      hit = write("tests/test_w.py")
      touch("src/m.py")

      ["--cov src", "--cov=src", "--cov", "--cov --cov-report term", "--cov-report=term"].each do |given|
        expect(files("pytest", *given.split)).to include(hit), given
      end
      expect(files("pytest", "--cov", "-q")).to include(hit)
    end

    it "names the written .txt files pytest's doctest plugin collects by default, named test*.txt" do
      hits = %w[test_w.txt testw.txt tests/test_doc.txt].map { write(_1) }
      miss = write("notes.txt")

      expect(files("pytest")).to include(*hits)
      expect(files("pytest")).not_to include(miss)
      expect(files("pytest", "tests")).to include(File.join(root, "tests/test_doc.txt"))
    end

    it "names no directory among the run files, which the walk of what it collects already covers" do
      FileUtils.mkdir_p(File.join(root, "tests/__pycache__"))
      touch("tests/test_a.py")

      expect(files("pytest", "tests", "tests/test_a.py")).to eq([File.join(root, "tests/test_a.py")])
    end

    it "applies norecursedirs only when a directory is walked, not for a named file" do
      touch("pytest.ini", "[pytest]\nnorecursedirs = \n")
      touch("test_old.py")
      touch("tests/test_a.py")

      expect(files("pytest", "test_old.py")).not_to be_nil
      expect(files("pytest", "tests/test_a.py")).not_to be_nil
      expect(files("pytest")).to be_nil
      expect(files("pytest", "tests")).to be_nil
    end

    it "cannot tell once a config sets norecursedirs, which can move what it passes over" do
      write("build/test_w.py")
      touch("pytest.ini", "[pytest]\nnorecursedirs = \n")

      expect(files("pytest")).to be_nil
      expect(files("pytest", "-o", "norecursedirs=x")).to be_nil
    end

    it "asks the lineage under pytest's skip rules, and rspec under its own" do
      files("pytest")
      pytest = written.skips
      files("rspec")

      expect([pytest, written.skips]).to eq([Lain::Shell::Executable::Tree::Skips::PYTEST,
                                             Lain::Shell::Executable::Tree::Skips::RSPEC])
    end

    it "names the module -p loads, found from the cwd" do
      plugin = touch("w.py")
      package = touch("pkg/__init__.py")
      touch("pkg/plug.py")

      expect(files("pytest", "-p", "w")).to include(plugin)
      expect(files("pytest", "-pw")).to include(plugin)
      expect(files("pytest", "-p", "pkg.plug")).to include(package, File.join(root, "pkg/plug.py"))
      expect(files("pytest", "-p", "no:cacheprovider")).not_to be_nil
    end

    it "cannot tell what an option that moves the config, the root or the arguments leaves" do
      [%w[-c pytest.ini], %w[--config-file x.ini], %w[-o python_files=*.py], %w[--override-ini=python_files=w.py],
       %w[--rootdir .], %w[--confcutdir .], %w[--pyargs pkg], %w[@args.txt], %w[--unknown-flag], %w[-U]].each do |argv|
        expect(files("pytest", *argv)).to be_nil, argv.join(" ")
      end
    end

    it "cannot tell when the lineage cannot say what was written" do
      expect(files("pytest", set: Lain::Shell::Executable::Fresh::Unmarked)).to be_nil
    end

    it "reads the options a config's addopts puts before the command line, so its -p names a plugin" do
      plugin = write("myplug.py")
      {
        "pytest.ini" => "[pytest]\naddopts = -ra -p myplug --strict-markers\n",
        "setup.cfg" => "[tool:pytest]\naddopts =\n    -q\n    -p myplug\n",
        "pyproject.toml" => "[tool.pytest.ini_options]\naddopts = \"-ra -p myplug\"\n",
        "tox.ini" => "[pytest]\naddopts = -ra\n  -pmyplug\n"
      }.each do |name, body|
        File.write(File.join(root, name), body)

        expect(files("pytest")).to include(plugin), name
        File.delete(File.join(root, name))
      end
    end

    it "reads a toml array of addopts, one word to an element" do
      plugin = write("myplug.py")
      touch("pyproject.toml", "[tool.pytest.ini_options]\naddopts = [\n\"-ra\",\n'-p', \"myplug\",\n]\n")

      expect(files("pytest")).to include(plugin)
    end

    it "reads the config above a cwd below the project root" do
      touch("pytest.ini", "[pytest]\naddopts = --doctest-modules\n")
      touch("sub/test_s.py")

      expect(files("pytest", cwd: File.join(root, "sub"))).to be_nil
    end

    it "cannot tell what an addopts it does not know the options of, or cannot split, or that names a path, adds" do
      ["-ra --doctest-modules", "-ra -c other.ini", "-ra \"unclosed", "-ra tests", "--rootdir=."].each do |addopts|
        touch("pytest.ini", "[pytest]\naddopts = #{addopts}\n")

        expect(files("pytest")).to be_nil, addopts
      end
    end

    it "reads an override of python_files in addopts as the setting, whatever the value" do
      custom = write("check_w.py")
      touch("pytest.ini", "[pytest]\naddopts = -o python_files=check_*.py\n")

      expect(files("pytest")).to include(custom)
    end

    it "reads addopts of the usual kind as changing nothing about what it loads" do
      hit = write("tests/test_w.py")
      touch("pytest.ini",
            "[pytest]\naddopts = -ra -q --strict-markers --cov=pkg --cov-report=term -n auto --tb=short\n")

      expect(files("pytest")).to include(hit)
    end

    it "tells a lineage that finds too many entries from a command it cannot read" do
      crowd = Class.new { def written_under(*) = raise(Lain::Shell::Executable::Tree::Exceeded, "too many") }.new
      runner = described_class.new(cwd: root, stat: Lain::Shell::Executable::Stat.new, roots: [root], written: crowd)

      expect(runner.files("pytest", [])).to be_nil
      expect([runner.crowded?("pytest", []), runner.crowded?("rspec", []), runner.crowded?("pytest", %w[-c x])])
        .to eq([true, true, false])
    end

    it "reads py.test as pytest" do
      hit = write("test_w.py")

      expect(files("py.test")).to include(hit)
    end
  end

  describe "rspec" do
    it "names what the run wrote that a bare rspec loads" do
      hits = %w[spec/a_spec.rb spec/models/b_spec.rb spec/spec_helper.rb spec/rails_helper.rb spec/support/x.rb
                spec/support/deep/y.txt .rspec .rspec-local].map { write(_1) }
      miss = write("lib/x.rb")

      expect(files("rspec")).to include(*hits)
      expect(files("rspec")).not_to include(miss)
    end

    it "names the specs under a directory operand and the helpers and config around it" do
      inside = write("spec/models/a_spec.rb")
      helper = write("spec/spec_helper.rb")
      config = write(".rspec")
      other = write("spec/views/b_spec.rb")

      expect(files("rspec", "spec/models")).to include(inside, helper, config)
      expect(files("rspec", "spec/models")).not_to include(other)
    end

    it "names the files -r requires, attached or separate, from the cwd, lib and spec" do
      local = touch("w.rb")
      lib = touch("lib/v.rb")
      spec = touch("spec/u.rb")

      expect(files("rspec", "--require=./w.rb")).to include(local)
      expect(files("rspec", "-r./w.rb")).to include(local)
      expect(files("rspec", "-r", "v")).to include(lib)
      expect(files("rspec", "--require", "u")).to include(spec)
    end

    it "strips line numbers and example ids from its operands" do
      touch("spec/a_spec.rb")
      touch("spec/w_spec.rb")
      hit = write("spec/w_spec.rb")

      expect(files("rspec", "spec/a_spec.rb:1", "spec/w_spec.rb[1:1]")).to include(hit)
      expect(files("rspec", "spec/w_spec.rb:12:3")).to include(hit)
    end

    it "names every written .rb under the roots when its config sets a pattern" do
      touch(".rspec", "--pattern '**/*_check.rb'\n")
      check = write("spec/a_check.rb")

      expect(files("rspec")).to include(check)
    end

    it "reads the options of .rspec and .rspec-local before the command line, so their --require names a file" do
      helper = write("spec/my_helper.rb")
      lib = write("lib/other.rb")
      touch(".rspec", "--format documentation\n--require my_helper\n--color\n")
      touch(".rspec-local", "-r other\n")

      expect(files("rspec")).to include(helper, lib)
    end

    it "cannot tell where a config moves the specs: a default path, or a pattern that does not stay under **" do
      ["--default-path test", "--default-path=test", "--pattern 'lib/**/*_spec.rb'", "-P lib/x_spec.rb",
       "--pattern=spec/**/*_check.rb", "--pattern **/*_spec.rb,../lib/**/*_spec.rb",
       "--pattern '**/*_spec.rb, ../lib/**/*_spec.rb'", "-P../lib/**/*_spec.rb", "-P**/*_spec.rb,../lib/**/*_spec.rb",
       "--pattern /abs/**/*_spec.rb", "--pattern **/{a,b}_spec.rb", "--pattern **/{x}_spec.rb",
       "-P **/../x_spec.rb"].each do |line|
        touch(".rspec", "#{line}\n")

        expect(files("rspec")).to be_nil, line
      end
      touch(".rspec-local", "--default-path test\n")
      File.delete(File.join(root, ".rspec"))

      expect(files("rspec")).to be_nil
    end

    it "reads a pattern that stays under ** as any written .rb counting, however it is attached" do
      check = write("spec/a_check.rb")

      ["--pattern **/*_check.rb", "--pattern=**/*_check.rb", "-P **/*_check.rb", "-P**/*_check.rb",
       "--pattern '**/*_check.rb,**/*_x.rb'", "--pattern '**/*_check.rb, **/*_x.rb'"].each do |line|
        touch(".rspec", "#{line}\n")

        expect(files("rspec")).to include(check), line
      end
    end

    it "cannot tell what an option of .rspec it does not know, or cannot split, adds" do
      ["--unknown-flag", "--require 'unclosed", "--options other.opts", "spec/a_spec.rb"].each do |line|
        touch(".rspec", "#{line}\n")

        expect(files("rspec")).to be_nil, line
      end
    end

    it "cannot tell what an option that moves its files leaves" do
      [%w[--default-path chk], %w[--default-path=chk], %w[--pattern x], %w[-P x], %w[--exclude-pattern x],
       %w[-O x.opts], %w[--options x.opts], %w[-I lib], %w[--unknown]].each do |argv|
        expect(files("rspec", *argv)).to be_nil, argv.join(" ")
      end
    end

    it "reads the values of its harmless options as no operand" do
      hit = write("spec/w_spec.rb")

      expect(files("rspec", "-f", "d", "--seed", "1", "-b", "--no-color", "--format=p", "-e", "x",
                   "spec")).to include(hit)
      expect(files("rspec", "--profile", "10", "--fail-fast=2", "--profile=3", "--profile", "spec")).to include(hit)
    end
  end

  describe "a cwd reached through a symlink" do
    it "names a written file the lineage recorded by its real path, for each runner" do
      real = File.join(root, "real")
      link = File.join(root, "link")
      FileUtils.mkdir_p(File.join(real, "spec/models"))
      FileUtils.mkdir_p(File.join(real, "tests"))
      File.symlink(real, link)
      spec = File.join(real, "spec/models/m_spec.rb")
      test = File.join(real, "tests/test_m.py")
      File.write(spec, "1\n")
      File.write(test, "1\n")
      FileUtils.mkdir_p(File.join(real, "spec/support"))
      support = File.join(real, "spec/support/h.rb").tap { File.write(_1, "1\n") }
      wrote.push(spec, test, support)

      expect(files("rspec", cwd: link)).to include(spec, support)
      expect(files("pytest", cwd: link)).to include(test)
      expect(files("pytest", "tests", cwd: link)).to include(test)
    end
  end
end
