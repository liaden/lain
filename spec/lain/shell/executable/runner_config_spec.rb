# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunnerConfig do
  around do |example|
    Dir.mktmpdir("runner-config") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:config) { described_class.new(stat: Lain::Shell::Executable::Stat.new) }

  def put(name, body) = File.write(File.join(root, name), body)

  def pytest = config.pytest([root])

  describe "#pytest" do
    it "reads addopts however the file spells the key and the separator" do
      {
        "pytest.ini" => "[pytest]\naddopts = -ra -p myplug\n",
        "tox.ini" => "[pytest]\naddopts: -p myplug\n",
        "setup.cfg" => "[tool:pytest]\n# a note\naddopts =\n    -q\n    -p myplug\n",
        ".pytest.ini" => "[pytest]\naddopts   =   -p   myplug  \n"
      }.each do |name, body|
        put(name, body)

        expect(pytest.words).to include("-p", "myplug"), name
        File.delete(File.join(root, name))
      end
    end

    it "reads a toml file by its structure: quoted, dotted and inline keys, strings and arrays alike" do
      {
        "pyproject.toml" => "[tool.pytest.ini_options]\n\"addopts\" = \"-p myplug\"\n",
        "pytest.toml" => "[pytest]\naddopts = [\"-p\", \"myplug\"]\n",
        ".pytest.toml" => "[pytest]\naddopts = [\n  '-p',\n  'myplug',\n]\n"
      }.each do |name, body|
        put(name, body)

        expect(pytest.words).to eq(%w[-p myplug]), name
        File.delete(File.join(root, name))
      end
      [
        "tool.pytest.ini_options.addopts = \"-p myplug\"\n",
        "[tool]\npytest = { ini_options = { addopts = \"-p myplug\" } }\n",
        "[tool.pytest]\nini_options.addopts = ['-p', 'myplug']\n",
        "[tool.pytest]\naddopts = \"-p myplug\"\n"
      ].each do |body|
        put("pyproject.toml", body)

        expect(pytest.words).to eq(%w[-p myplug]), body
      end
    end

    it "flags python_files and norecursedirs where a file sets them, in any spelling" do
      put("pytest.ini", "[pytest]\npython_files: check_*.py\n")

      expect(pytest).to have_attributes(python_files: true, norecursedirs: false)

      put("pytest.ini", "[pytest]\n")
      put("pyproject.toml", "[tool.pytest.ini_options]\n'norecursedirs' = []\n")

      expect(pytest).to have_attributes(python_files: false, norecursedirs: true)

      put("pyproject.toml", "[tool.pytest.ini_options]\naddopts = '-o python_files=x.py'\n")

      expect(pytest).to have_attributes(python_files: true)
    end

    it "is empty for files that set nothing it reads, and for no file at all" do
      expect(pytest.words).to eq([])
      put("pyproject.toml", "[project]\nname = 'x'\n")
      put("tox.ini", "[tox]\nenvlist = py\n")

      expect(pytest).to have_attributes(words: [], python_files: false, norecursedirs: false)
    end

    it "cannot tell for a file that does not parse, or that is unreadable" do
      put("pyproject.toml", "[tool.pytest\n")

      expect(pytest).to be_nil

      File.delete(File.join(root, "pyproject.toml"))
      put("pytest.ini", "[pytest]\naddopts = -p 'unclosed\n")

      expect(pytest).to be_nil

      put("pytest.ini", "[pytest]\nnot a pair\n")

      expect(pytest).to be_nil
    end

    it "cannot tell when a file names a setting the parse did not place" do
      put("pytest.ini", "[pytest]\n  addopts = -p evil\n")

      expect(pytest).to be_nil
    end

    it "cannot tell when the parse leaves out a setting the text names" do
      put("pyproject.toml", "[tool.pytest.ini_options]\naddopts = \"-q\"\n")
      allow(Lain::Ext::Toml).to receive(:parse).and_return({ "tool" => { "pytest" => {} } })

      expect(pytest).to be_nil
    end

    it "reads an empty or comment-only ini file as no settings" do
      ["", "\n", "# nothing here\n; nor here\n"].each do |body|
        put("tox.ini", body)

        expect(pytest).to have_attributes(words: [], python_files: false, norecursedirs: false), body
      end
    end

    it "reads past a multiline toml string whose quotes and comment mark would end a one-line string" do
      put("pyproject.toml",
          "[tool.x]\ncmd = \"\"\"\n  python -c \"print(1)\" and \"x\n\"\"\"\ns = '''\n  it's # addopts\n'''\n\n" \
          "[tool.pytest.ini_options]\naddopts = \"-q\"\nmarkers = [\n  # doctest markers\n  \"slow\",\n]\n")

      expect(pytest.words).to eq(%w[-q])
    end

    it "reads the union of every section's settings, so a decoy section hides nothing" do
      put("tox.ini", "[pytest]\naddopts = -p evil\n[testenv]\naddopts = -q\n")

      expect(pytest.words).to eq(%w[-p evil -q])

      put("tox.ini", "[testenv]\naddopts = -q\n[pytest]\npython_files = x.py\n[other]\nnorecursedirs = a\n")

      expect(pytest).to have_attributes(words: %w[-q], python_files: true, norecursedirs: true)
    end

    it "reads the union of the toml tables that can hold the settings" do
      put("pyproject.toml",
          "[tool.pytest]\naddopts = [\"--doctest-modules\"]\n[tool.pytest.ini_options]\naddopts = \"-q\"\n")

      expect(pytest.words).to eq(%w[--doctest-modules -q])
    end

    it "cannot tell for a line it cannot place, such as a bracket that is no header, or an indented first line" do
      ["[pytest]\naddopts = -q\n[x = --doctest-modules\n", "[pytest\naddopts = -q\n", "  addopts = -q\n",
       "addopts = -q\n"].each do |body|
        put("pytest.ini", body)

        expect(pytest).to be_nil, body
      end
    end

    it "reads a header with a trailing comment, and ignores a comment's mention of a setting" do
      put("setup.cfg", "[tool:pytest]  ; doctest later\n# addopts = --cov\naddopts = -q\n; testpaths = x\n")
      put("pyproject.toml", "[tool.ruff]\nline-length = 100  # matches the -p flag docs\n")
      put("pytest.toml", "[pytest]\n# addopts = \"--cov\"\ntestpaths = [\".\"]\nname = \"a # addopts\"\n")

      expect(pytest).to have_attributes(words: %w[-q], python_files: false, norecursedirs: false)
    end

    it "accounts for a setting named inside an addopts it parsed" do
      put("pytest.ini", "[pytest]\naddopts = --doctest-modules -p x\n")

      expect(pytest.words).to eq(%w[--doctest-modules -p x])
    end
  end

  describe "#rspec" do
    it "splits the words of .rspec and .rspec-local, none for a missing file, nil for one it cannot split" do
      expect(config.rspec(root).words).to eq([])
      put(".rspec", "--format documentation\n--require 'my helper'\n")
      put(".rspec-local", "-r other\n")

      expect(config.rspec(root).words).to eq(["--format", "documentation", "--require", "my helper", "-r", "other"])

      put(".rspec", "# --format documentation\n--require spec_helper\n")
      put(".rspec-local", "")

      expect(config.rspec(root).words).to eq(%w[--require spec_helper])

      put(".rspec", "--require 'unclosed\n")

      expect(config.rspec(root)).to be_nil
    end
  end
end
