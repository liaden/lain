# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

# Real git, real yard-lint, a three-file lib in a scratch repo: the registry the hook builds is the thing under test.
RSpec.describe "bin/yard-lint-staged" do
  let(:repo) { File.expand_path("../..", __dir__) }
  let(:tool) { File.join(repo, "bin/yard-lint-staged") }

  around do |example|
    Dir.mktmpdir("yard-lint-staged-spec") do |dir|
      @root = File.realpath(dir)
      FileUtils.cp(File.join(repo, ".yard-lint.yml"), @root)
      git("init", "-q", ".")
      example.run
    end
  end

  def git(*args)
    identity = ["-c", "user.name=spec", "-c", "user.email=spec@example.invalid"]
    out, status = Open3.capture2e(SeedRepo::SCRUB, "git", *identity, *args, chdir: @root)
    raise "git #{args.join(" ")}: #{out}" unless status.success?

    out
  end

  def write(path, body)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), body)
  end

  def klass(name, doc: nil)
    "# frozen_string_literal: true\n\nmodule Foo\n#{"  # #{doc}\n" if doc}  class #{name}\n  end\nend\n"
  end

  def commit_all
    git("add", "-A")
    git("commit", "-qm", "base")
  end

  def stage(*paths) = git("add", *paths)

  def lint(*preloads)
    env = SeedRepo::SCRUB.merge("BUNDLE_GEMFILE" => File.join(repo, "Gemfile"))
    requires = [counter, *preloads].map { |path| "-r#{path}" }
    out, status = Open3.capture2e(env, RbConfig.ruby, *requires, tool, chdir: @root)
    [out, status.exitstatus]
  end

  # The whole-lib pass hands ResultBuilder one validator's output; the plain pass hands it all of them.
  def nil_build_preload
    path = File.join(@root, "..", "nil-build-#{File.basename(@root)}.rb")
    File.write(path, <<~RUBY)
      require "bundler/setup"
      require "yard-lint"
      Yard::Lint::ResultBuilder.prepend(Module.new { def build(name, raw) = raw.size == 1 ? nil : super })
    RUBY
    path
  end

  # Counts calls to the tool's whole-lib parse, which is the expensive step.
  def counter
    path = File.join(@root, "..", "count-parses-#{File.basename(@root)}.rb")
    File.write(path, <<~RUBY)
      $parses = 0
      TracePoint.new(:call) { |tp| $parses += 1 if tp.method_id == :parse_whole_lib }.enable
      at_exit { File.write(#{parses_file.inspect}, $parses.to_s) }
    RUBY
    path
  end

  def parses_file = File.join(@root, "..", "parses-#{File.basename(@root)}")

  def whole_lib_parses = File.read(parses_file).to_i

  # `Gate` lives in a file this commit does not touch; `Gateway`, staged beside it, is the near name that
  # made a staged-only registry call the link a typo.
  def seed_gate
    write("lib/foo/gate.rb", klass("Gate"))
    commit_all
    write("lib/foo/gateway.rb", klass("Gateway"))
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gate}."))
    stage("lib/foo/gateway.rb", "lib/foo/user.rb")
  end

  it "resolves a link into a file the commit does not stage, even beside a near-named staged class" do
    seed_gate

    expect(lint).to eq(["No offenses found\n", 0])
  end

  it "never builds the whole-lib registry when the staged files are clean" do
    write("lib/foo/gate.rb", klass("Gate"))
    commit_all
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gate}."))
    stage("lib/foo/user.rb")

    expect([lint, whole_lib_parses]).to eq([["No offenses found\n", 0], 0])
  end

  it "still reports a link that resolves nowhere in the lib" do
    seed_gate
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gatewy}."))
    stage("lib/foo/user.rb")

    out, status = lint

    expect([status, out]).to match([1, a_string_including("lib/foo/user.rb", "'Gatewy'", "'Gateway'")])
  end

  it "keeps the report to the staged files" do
    write("lib/foo/gate.rb", klass("Gate"))
    write("lib/foo/gateway.rb", klass("Gateway"))
    write("lib/foo/old.rb", klass("Old", doc: "Asks the {Gatewy}."))
    commit_all
    write("lib/foo/gateway.rb", klass("Gateway", doc: "Touched."))
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gate} and the {Gatewy}."))
    stage("lib/foo/gateway.rb", "lib/foo/user.rb")

    out, status = lint

    expect([status, whole_lib_parses]).to eq([1, 1])
    expect(out).to include("lib/foo/user.rb", "'Gatewy'")
    expect(out).not_to include("lib/foo/old.rb", "'Gate' ")
  end

  it "lints a staged file outside lib the way plain --staged does" do
    seed_gate
    write("bin/x.rb", klass("X", doc: "Asks the {Gatewy}."))
    stage("bin/x.rb")

    out, status = lint

    expect([status, out]).to match([1, a_string_including("bin/x.rb", "'Gatewy'")])
  end

  it "fails closed when the whole-lib pass builds no result" do
    seed_gate
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gate}."))
    stage("lib/foo/user.rb")
    write("lib/foo/gateway.rb", klass("Gateway", doc: "Touched {Gatewy}."))
    stage("lib/foo/gateway.rb")

    out, status = lint(nil_build_preload)

    expect([status, out]).to match([1, a_string_including("ReferenceTypo")])
  end

  it "prints each offense's own severity and fails only at the configured one" do
    seed_gate
    File.write(File.join(@root, ".yard-lint.yml"),
               "#{File.read(File.join(@root,
                                      ".yard-lint.yml"))}\nDocumentation/ReferenceTypo:\n  Severity: convention\n")
    write("lib/foo/user.rb", klass("User", doc: "Asks the {Gate} and the {Gatewy}."))
    stage("lib/foo/user.rb")

    out, status = lint

    expect([status, out]).to match([0, a_string_including("[C] ", "'Gatewy'")])
  end

  it "reports another finding in the file that has a resolved link" do
    seed_gate
    write("lib/foo/user.rb",
          "module Foo\n  # Asks the {Gate}.\n  # @param x [String] a thing\n  class User\n  end\nend\n")
    stage("lib/foo/user.rb")

    out, status = lint

    expect(status).to eq(1)
    expect(out).to include("lib/foo/user.rb", "Tags/MeaninglessTag")
    expect(out).not_to include("'Gate'")
  end
end
