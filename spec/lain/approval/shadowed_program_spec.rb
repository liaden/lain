# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Approval::ShadowedProgram, :seam do
  around do |example|
    Dir.mktmpdir("lain-shadowed-program") do |dir|
      @base = File.realpath(dir)
      @root = File.join(@base, "repo").tap { FileUtils.mkdir_p(_1) }
      @home = File.join(@base, "home").tap { FileUtils.mkdir_p(_1) }
      example.run
    end
  end

  def rule(path)
    fresh = Lain::Shell::Executable::Fresh.for_lineage([], clock: -> { Time.now + 3600 })
    factory = Lain::CLI::Wiring::BoardBuild::Classifiers.new(
      home: @home, cwd: @root, root: @root, confinement: Lain::Approval::Root.new(@root),
      resolver: Lain::Shell::Executable::Resolver.new(root: @root, fresh:),
      worker_env: Lain::WorkerEnv.new(cwd: @root, env: { "PATH" => path })
    )
    described_class.new(sensitivity: factory)
  end

  def call_of(command)
    Lain::Approval::Rule::Call.for(tool: Lain::Tools::Bash.new, input: { "command" => command, "cwd" => @root })
  end

  def shim
    File.join(@home, "ubin").tap { FileUtils.mkdir_p(_1) }.then do |dir|
      File.write(File.join(dir, "cat"), "#!/bin/sh\nexec /usr/bin/cat \"$@\"\n")
      File.chmod(0o755, File.join(dir, "cat"))
      dir
    end
  end

  it "never decides" do
    expect(rule("/usr/bin").decide(call_of("cat x"))).to be_nil
  end

  it "names a user program that shadows a system one" do
    expect(rule("#{shim}:/usr/bin").why_not(call_of("cat x")))
      .to match(%r{\Acat resolved to #{shim}/cat \(user\), shadowing /\S+/cat\z})
  end

  it "still names the program where the shell verdict abstains over the whole command" do
    expect(rule("#{shim}:/usr/bin").why_not(call_of("cat x; rm y")))
      .to match(%r{\Acat resolved to #{shim}/cat \(user\), shadowing /\S+/cat\z})
  end

  it "says nothing about a system program" do
    expect(rule("/usr/bin").why_not(call_of("cat x"))).to be_nil
  end

  it "says nothing about a call that is not a shell command" do
    read = Lain::Approval::Rule::Call.for(tool: Lain::Tools::ReadFile.new, input: { "path" => "README.md" })

    expect(rule("#{shim}:/usr/bin").why_not(read)).to be_nil
  end
end
