# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Stages do
  around do |example|
    Dir.mktmpdir do |made|
      @root = File.realpath(made)
      example.run
    end
  end

  let(:fresh) { Lain::Shell::Executable::Resolver::NeverFresh }
  let(:resolver) { Lain::Shell::Executable::Resolver.new(root: @root, fresh:) }
  let(:worker_env) { Lain::WorkerEnv.new(cwd: @root, env: {}) }

  def of(command, home: nil) = described_class.of(command, worker_env:, resolver:, home:)

  it "resolves a quoted script as the file its interpreter runs" do
    File.write(File.join(@root, "x.sh"), "true\n")

    read = of("bash 'x.sh' # note")

    expect(read).to be_known
    expect(read.stages.map { _1.executable.run_files.map(&:path) }).to eq([[File.join(@root, "x.sh")]])
    expect(read.stages.map(&:argv)).to eq([%w[bash x.sh]])
  end

  it "reads a parse a caller already holds as it reads the command" do
    FileUtils.mkdir_p(File.join(@root, "sub"))
    parsed = Lain::Shell::Parse.new.call("cd sub && ls")

    read = described_class.from(parsed, worker_env:, resolver:)

    expect(read.stages.map { [_1.argv, _1.directory] }).to eq([[%w[ls], File.join(@root, "sub")]])
  end

  it "cannot tell the stages of a parse of a command holding a NUL" do
    expect(described_class.from(Lain::Shell::Parse.new.call("ls > a\0b"), worker_env:, resolver:)).not_to be_known
  end

  it "resolves each stage where it runs, and leaves the shell's builtins out" do
    FileUtils.mkdir_p(File.join(@root, "sub"))

    read = of("cd sub && umask 022 && ls")

    expect(read.stages.map { [_1.argv, _1.directory] }).to eq([[%w[ls], File.join(@root, "sub")]])
    expect(read.stages.first.executable.resolved).to end_with("/ls")
  end

  it "resolves a git -C stage to git and the build files of the directory it names" do
    config = File.join(@root, "repo/.git/config")
    FileUtils.mkdir_p([File.dirname(config), File.join(File.dirname(config), "objects"),
                       File.join(File.dirname(config), "refs")])
    File.write(File.join(File.dirname(config), "HEAD"), "ref: refs/heads/main\n")
    File.write(config, "[core]\n")

    stage = of("git -C repo log --oneline").stages.sole

    expect(stage.executable.klass).not_to eq(:unresolved)
    expect(File.basename(stage.executable.resolved)).to eq("git")
    expect(stage.executable.run_files.map(&:path)).to eq([config])
  end

  it "leaves a git stage that moves the repository by an option it does not read unresolved" do
    FileUtils.mkdir_p(File.join(@root, "repo/.git"))

    read = of("git --exec-path=x log").stages.sole.executable

    expect(read.run_files).to contain_exactly(have_attributes(klass: :unresolved))
  end

  it "keeps a stage it cannot place, unplaced and unresolved" do
    read = of("cd sub && ls ; ls")

    expect(read.stages.map { |stage| stage.directory.nil? }).to eq([false, true])
    expect(read.stages.last.executable.klass).to eq(:unresolved)
  end

  describe "a leading assignment" do
    # A planted binary: a script's shebang would resolve to its interpreter instead.
    def bin(*names)
      dir = File.join(@root, "bin")
      FileUtils.mkdir_p(dir)
      names.each do |name|
        File.binwrite(File.join(dir, name), "\x7FELF".b)
        File.chmod(0o755, File.join(dir, name))
      end
      dir
    end

    it "reads as an env wrapper, resolving the program it runs" do
      dir = bin("env", "cargo")
      placed = Lain::WorkerEnv.new(cwd: @root, env: { "PATH" => dir })

      stage = described_class.of("RUST_BACKTRACE=1 cargo test --locked", worker_env: placed, resolver:).stages.sole

      expect(stage.argv).to eq(%w[env RUST_BACKTRACE=1 cargo test --locked])
      expect(stage.executable).to have_attributes(name: "cargo", resolved: File.join(dir, "cargo"))
      expect(stage.executable.wrappers.map(&:resolved)).to eq([File.join(dir, "env")])
    end

    it "leaves a shell builtin after an assignment to the shell" do
      FileUtils.mkdir_p(File.join(@root, "sub"))

      expect(of("LANG=C cd sub && ls").stages.map { [_1.argv, _1.directory] })
        .to eq([[%w[ls], File.join(@root, "sub")]])
    end

    it "cannot tell for an assignment no program follows" do
      expect(of("PATH=/tmp && ls")).to equal(described_class::UNKNOWN)
    end
  end

  it "cannot tell for a recursive glob, an expansion, a NUL byte or a command that is not a String" do
    ["ls **/x", "cat $X", "ls\0x", 5, nil].each do |command|
      expect(of(command)).to equal(described_class::UNKNOWN), command.inspect
    end
  end

  it "cannot tell when resolving a stage raises" do
    raising = Class.new { define_method(:for) { |_worker_env| raise IOError, "resolver gone" } }.new

    expect(described_class.of("ruby x.rb", worker_env:, resolver: raising)).to equal(described_class::UNKNOWN)
  end

  describe ".for_input" do
    def for_input(input) = described_class.for_input(input, worker_env:, resolver:, home: nil)

    it "reads the command and the call's own cwd from a tool input" do
      FileUtils.mkdir_p(File.join(@root, "sub"))

      [{ "command" => "ls", "cwd" => "sub" }, { command: "ls", cwd: "sub" }].each do |input|
        expect(for_input(input).stages.map(&:directory)).to eq([File.join(@root, "sub")]), input.inspect
      end
    end

    it "cannot tell for an input with no command, or a cwd no tool could resolve" do
      [{}, { "command" => "ls", "cwd" => 5 }, "ls"].each do |input|
        expect(for_input(input)).to equal(described_class::UNKNOWN), input.inspect
      end
    end
  end
end
