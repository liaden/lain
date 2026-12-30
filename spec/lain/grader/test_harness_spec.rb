# frozen_string_literal: true

require "socket"

# Grader::TestHarness runs a project's OWN test suite as a fixture and folds the
# pass/fail counts into a Grade. Two invariants matter: the machine-readable
# result is written to a FILE so the child project's stdout noise never corrupts
# the parse, and the child runs with the host's bundler/rspec context scrubbed so
# it resolves its own project, not lain's. The adapter is a duck (rspec first,
# a runtime-free Command adapter proving the seam); detection is loud.
RSpec.describe Lain::Grader::TestHarness do
  # The real rspec_mini fixture: 2 passing, 1 failing, printing deprecation noise.
  let(:fixture) { File.expand_path("../../fixtures/projects/rspec_mini", __dir__) }
  let(:rspec_mini) { fixture }

  # A WorkerEnv-shaped value (cwd + env). TestHarness duck-types on #cwd/#env, so
  # the real Lain::WorkerEnv is used when this worktree carries it and a faithful
  # two-field stand-in otherwise (this card's worktree forked before WorkerEnv
  # landed -- see the handback).
  worker_env_class = defined?(Lain::WorkerEnv) ? Lain::WorkerEnv : Data.define(:cwd, :env)

  def worker_env_for(dir, klass)
    klass.new(cwd: dir, env: ENV.to_h)
  end

  describe "grading a real rspec project" do
    subject(:harness) { described_class.new(rspec_mini) }

    # A copy, because the default box binds the project's directory read-write and the fixture is the repo's own.
    around do |example|
      Dir.mktmpdir("lain-graded-mini") do |dir|
        FileUtils.cp_r(fixture, dir)
        @copy = File.join(dir, "rspec_mini")
        example.run
      end
    end

    let(:rspec_mini) { @copy }

    it "scores 2/3, does not pass, and names the failing example" do
      grade = harness.grade(worker_env_for(rspec_mini, worker_env_class))

      expect(grade.score).to eq(2.0 / 3)
      expect(grade).not_to be_pass
      expect(grade.why).to include("divides evenly (intentionally failing)")
    end

    it "grades identically despite the project's stdout deprecation noise" do
      first = harness.grade(worker_env_for(rspec_mini, worker_env_class))
      second = harness.grade(worker_env_for(rspec_mini, worker_env_class))

      # Byte-for-byte identical Grades across runs -- the stdout noise the fixture
      # emits reaches neither the JSON result nor this process.
      expect(first).to eq(second)
      expect(first.score).to eq(2.0 / 3)
    end

    it "runs the child with the host bundler context scrubbed" do
      captured = nil
      factory = lambda do |*argv, **options|
        captured = options
        Lain::Shell::Out.new(*argv, **options)
      end
      described_class.new(rspec_mini, shell_out_factory: factory, box: Lain::Isolation::HostBox::EnvOnly)
                     .grade(worker_env_for(rspec_mini, worker_env_class))

      # Every inherited BUNDLE_*/BUNDLER_*/RSPEC_* var and RUBYOPT is mapped to
      # nil (the WorkerEnv scrub semantics -- a nil value deletes the key in the
      # child), so the host Gemfile can never leak in.
      scrubbed = captured.fetch(:environment)
      expect(scrubbed).to include("BUNDLE_GEMFILE" => nil)
      expect(scrubbed["RUBYOPT"]).to be_nil
    end

    it "gives the child a scrubbed environment through the production runner" do
      in_tmpdir do |dir|
        probe = Lain::Grader::TestHarness::Adapter::Command.new(
          out_argv: lambda { |out|
            ["sh", "-c", "printf 'PASS %s\\n' \"${BUNDLE_GEMFILE:-unset}\" > #{Shellwords.escape(out)}"]
          },
          passed: /\APASS (.+)/, failed: /\AFAIL (.+)/
        )
        env = worker_env_for(dir, worker_env_class)
        env = worker_env_class.new(cwd: dir, env: env.env.merge("BUNDLE_GEMFILE" => "/host/Gemfile"))

        expect(described_class.new(dir, adapter: probe,
                                        box: Lain::Isolation::HostBox::EnvOnly).run(env).passed).to eq(["unset"])
      end
    end

    it "withholds a secret the host process holds from the child, through the production runner" do
      Dir.mktmpdir do |dir|
        probe = Lain::Grader::TestHarness::Adapter::Command.new(
          out_argv: lambda { |out|
            ["sh", "-c", "printf 'PASS %s\\n' \"${GITHUB_TOKEN:-unset}\" > #{Shellwords.escape(out)}"]
          },
          passed: /\APASS (.+)/, failed: /\AFAIL (.+)/
        )

        passed = with_env("GITHUB_TOKEN" => "ghp_host") do
          described_class.new(dir, adapter: probe, box: Lain::Isolation::HostBox::EnvOnly)
                         .run(worker_env_for(dir, worker_env_class)).passed
        end

        expect(passed).to eq(["unset"])
      end
    end
  end

  describe "the git dir the audit sealed" do
    let(:sentinel) { Object.new }
    let(:box) { instance_double(Lain::Isolation::HostBox) }

    it "is the one the box is asked to wrap with" do
      allow(box).to receive(:audited).and_yield(sentinel)
      allow(box).to receive(:wrap) { |argv, env:, **| Lain::Isolation::HostBox::EnvOnly.wrap(argv, env:) }
      probe = Lain::Grader::TestHarness::Adapter::Command.new(
        out_argv: ->(out) { ["sh", "-c", "echo 'PASS x' > #{Shellwords.escape(out)}"] },
        passed: /\APASS (.+)/, failed: /\AFAIL (.+)/
      )
      in_tmpdir do |dir|
        described_class.new(dir, adapter: probe, box:).run(worker_env_for(dir, worker_env_class))
      end

      expect(box).to have_received(:wrap).with(anything, hash_including(git: sentinel))
    end
  end

  describe "inside a host box", :seam do
    let(:box) { Lain::Isolation::HostBox.detect }
    let(:mini) { File.join(@mini_dir, "rspec_mini") }
    let(:unboxed) { described_class.new(mini, box: Lain::Isolation::HostBox::EnvOnly).run(worker_env_for(mini, worker_env_class)) }

    before { SandboxGate.require!(:confined, probe: box) }

    # A copy, because the box binds its directory read-write and the fixture is the repo's own.
    around do |example|
      Dir.mktmpdir("lain-box-mini") do |dir|
        @mini_dir = dir
        FileUtils.cp_r(fixture, dir)
        example.run
      end
    end

    it "reads the result file the adapter wrote inside the box, and counts as an unboxed run does" do
      boxed = described_class.new(mini, box:).run(worker_env_for(mini, worker_env_class))

      expect([boxed.passed, boxed.failed, boxed.errors]).to eq([unboxed.passed, unboxed.failed, unboxed.errors])
      expect(boxed.total).to eq(3)
    end

    it "fails a test that reads the real home or connects out, and reports both as failed examples" do
      Dir.mktmpdir("lain-box-secret", "/var/tmp") do |outside|
        File.write(File.join(outside, "id_ed25519"), "key")
        server = TCPServer.new("127.0.0.1", 0)
        Dir.mktmpdir("lain-box-project") do |dir|
          write_probe_project(dir, File.join(outside, "id_ed25519"), server.addr[1])
          env = worker_env_for(dir, worker_env_class)

          open = described_class.new(dir, box: Lain::Isolation::HostBox::EnvOnly).run(env)
          run = described_class.new(dir, box:).run(env)

          expect([open.failed, run.failed.sort]).to eq([[], ["box connects out", "box reads the host's secret"]])
        ensure
          server.close
        end
      end
    end

    it "is the box a harness gets by default, so a suite reads a key in a home the spec made as absent" do
      Dir.mktmpdir("lain-box-home") do |home|
        FileUtils.mkdir_p(File.join(home, ".ssh"))
        key = File.join(home, ".ssh", "id_ed25519")
        File.write(key, "not a key")
        Dir.mktmpdir("lain-box-project") do |dir|
          write_key_project(dir, key)
          env = worker_env_for(dir, worker_env_class)

          mise = ENV.fetch("MISE_DATA_DIR") { File.join(Dir.home, ".local", "share", "mise") }
          run = with_env("HOME" => home, "MISE_DATA_DIR" => mise) do
            expect(Dir.home).to eq(home)
            described_class.new(dir).run(env)
          end
          open = described_class.new(dir, box: Lain::Isolation::HostBox::EnvOnly).run(env)

          expect([open.failed, run.failed]).to eq([[], ["box reads the key"]])
        end
      end
    end

    def write_key_project(dir, key)
      FileUtils.mkdir_p(File.join(dir, "spec"))
      File.write(File.join(dir, "Gemfile"), "")
      File.write(File.join(dir, ".rspec"), "--pattern spec/**/*_check.rb\n")
      File.write(File.join(dir, "spec", "key_check.rb"), <<~RUBY)
        RSpec.describe("box") { it("reads the key") { expect(File.read(#{key.dump})).to eq("not a key") } }
      RUBY
    end

    it "refuses a suite that plants a commondir in the checkout, and the planted entry is gone" do
      in_tmpdir(prefix: "lain-box-project") do |dir|
        system(SeedRepo::SCRUB, "git", "init", "-q", dir, exception: true)
        FileUtils.mkdir_p(File.join(dir, "spec"))
        File.write(File.join(dir, "Gemfile"), "")
        File.write(File.join(dir, ".rspec"), "--pattern spec/**/*_check.rb\n")
        File.write(File.join(dir, "spec", "plant_check.rb"), <<~RUBY)
          RSpec.describe("plant") { it("writes") { File.write(".git/commondir", "/elsewhere\\n") } }
        RUBY

        expect { described_class.new(dir, box:).run(worker_env_for(dir, worker_env_class)) }
          .to raise_error(Lain::Error, /changed git state.*commondir/m)
        expect(File.exist?(File.join(dir, ".git", "commondir"))).to be(false)
      end
    end

    def write_probe_project(dir, secret, port)
      FileUtils.mkdir_p(File.join(dir, "spec"))
      File.write(File.join(dir, "Gemfile"), "")
      File.write(File.join(dir, ".rspec"), "--pattern spec/**/*_check.rb\n")
      File.write(File.join(dir, "spec", "probe_check.rb"), <<~RUBY)
        require "socket"
        RSpec.describe "box" do
          it("reads the host's secret") { expect(File.read(#{secret.dump})).to eq("key") }
          it("connects out") { expect { TCPSocket.new("127.0.0.1", #{port}).close }.not_to raise_error }
        end
      RUBY
    end
  end

  describe "detection is loud, injection wins" do
    it "raises a named error listing every probe when nothing matches" do
      in_tmpdir do |empty|
        expect { described_class.new(empty) }
          .to raise_error(Lain::Error, /rspec.*jest.*pytest/m)
      end
    end

    it "raises when the framework matches but its adapter is unimplemented" do
      in_tmpdir do |dir|
        File.write(File.join(dir, "pytest.ini"), "[pytest]\n")

        expect { described_class.new(dir) }
          .to raise_error(Lain::Error, /detected pytest in .* adapter is not implemented/)
      end
    end

    it "raises on ambiguity rather than guessing" do
      in_tmpdir do |dir|
        File.write(File.join(dir, "Gemfile"), "")
        Dir.mkdir(File.join(dir, "spec"))
        File.write(File.join(dir, "pytest.ini"), "")

        expect { described_class.new(dir) }
          .to raise_error(Lain::Error, /rspec.*pytest|pytest.*rspec/)
      end
    end

    it "an explicit Command adapter grades the same directory that detection rejects" do
      command = Lain::Grader::TestHarness::Adapter::Command.new(
        out_argv: ->(out_path) { ["sh", "-c", "printf 'PASS a\\nPASS b\\nFAIL c\\n' > #{out_path}"] },
        passed: /\APASS (.+)/,
        failed: /\AFAIL (.+)/
      )

      in_tmpdir do |empty|
        harness = described_class.new(empty, adapter: command)
        grade = harness.grade(worker_env_for(empty, worker_env_class))

        expect(grade.score).to eq(2.0 / 3)
        expect(grade).not_to be_pass
        expect(grade.why).to include("c")
      end
    end
  end

  # A level root narrows the run: grading a unit-level criterion runs the unit
  # root, not the whole suite. The fixture's test files are written into a
  # copy because a committed *_spec.rb would be collected by lain's own suite.
  describe "a level root narrows the test run", :seam do
    let(:layout_mini) { File.expand_path("../../fixtures/projects/layout_mini", __dir__) }
    let(:rspec) { Lain::Grader::TestHarness::Adapter::Rspec.new }

    def with_levels
      in_tmpdir do |root|
        FileUtils.cp_r(File.join(layout_mini, "."), root)
        write_spec(root, "spec/unit/models/order_spec.rb", "unit order", "totals", "refunds")
        write_spec(root, "spec/seam/models/order_spec.rb", "seam order", "persists")
        yield root
      end
    end

    def write_spec(root, relative, group, *examples)
      path = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "RSpec.describe #{group.inspect} do\n" \
                       "#{examples.map { |example| "  it(#{example.inspect}) { expect(1).to eq(1) }\n" }.join}end\n")
    end

    it "counts only spec/unit examples when run with paths [\"spec/unit\"]" do
      with_levels do |root|
        harness = described_class.new(root, adapter: rspec)
        run = harness.run(worker_env_for(root, worker_env_class), paths: ["spec/unit"])

        expect(run.passed).to contain_exactly("unit order totals", "unit order refunds")
      end
    end

    it "grades the same narrowed run, and the whole suite with no paths" do
      with_levels do |root|
        harness = described_class.new(root, adapter: rspec)
        env = worker_env_for(root, worker_env_class)

        expect([harness.grade(env, paths: ["spec/seam"]).why, harness.grade(env).why])
          .to eq(["all 1 examples passed", "all 3 examples passed"])
      end
    end

    it "hands the paths to the adapter's command after its own arguments" do
      command = Lain::Grader::TestHarness::Adapter::Command.new(out_argv: ->(out) { ["runner", out] },
                                                                passed: /x/, failed: /y/)

      expect([rspec.command(out_path: "/r", paths: ["spec/unit"]), command.command(out_path: "/r", paths: ["t"])])
        .to eq([%w[rspec --format json --out /r spec/unit], %w[runner /r t]])
    end
  end

  # A level root that does not exist yet -- a project with unit tests and no
  # seam root -- would otherwise reach rspec as a file to load, and grade its
  # LoadError as a failing suite.
  describe "a path that is not there" do
    it "raises MissingPaths naming it, before anything is spawned" do
      spawned = []
      factory = ->(*argv, **) { spawned << argv }

      in_tmpdir do |root|
        FileUtils.mkdir_p(File.join(root, "spec/unit"))
        harness = described_class.new(root, adapter: Lain::Grader::TestHarness::Adapter::Rspec.new,
                                            shell_out_factory: factory)

        expect { harness.run(worker_env_for(root, worker_env_class), paths: ["spec/unit", "spec/seam"]) }
          .to raise_error(described_class::MissingPaths, %r{spec/seam(?!.*spec/unit)})
        expect(spawned).to be_empty
      end
    end
  end

  describe "an adapter that reports on stdout" do
    let(:stdout_adapter) do
      Class.new do
        attr_reader :parsed

        def command(out_path:, paths:) = ["echo", out_path, *paths]
        def stdout? = true

        def parse(document, exit_status)
          @parsed = [document, exit_status]
          { passed: ["one"], failed: [], errors: [] }
        end
      end.new
    end

    it "parses the child's stdout and exit status, not a result file" do
      in_tmpdir do |dir|
        shell = Struct.new(:stdout, :stderr, :exitstatus) { def run_command = self }.new("out text\n", "", 0)
        harness = described_class.new(dir, adapter: stdout_adapter, shell_out_factory: ->(*, **) { shell })

        harness.run(worker_env_for(dir, worker_env_class))

        expect(stdout_adapter.parsed).to eq(["out text\n", 0])
      end
    end

    it "reads stdout from the production runner" do
      in_tmpdir do |dir|
        adapter = Class.new(stdout_adapter.class) do
          def command(**) = %w[echo hello]
        end.new

        described_class.new(dir, adapter:).run(worker_env_for(dir, worker_env_class))

        expect(adapter.parsed).to eq(["hello\n", 0])
      end
    end
  end

  # The framework's NAME, for a caller building a test layout: it detects
  # without building an adapter, so a framework lain cannot run yet still
  # names its layout's preset.
  describe "Adapter.framework" do
    it "names the single framework a root matches, and nil for none or several" do
      in_tmpdir do |dir|
        none = Lain::Grader::TestHarness::Adapter.framework(dir)
        File.write(File.join(dir, "pytest.ini"), "")
        single = Lain::Grader::TestHarness::Adapter.framework(dir)
        File.write(File.join(dir, "Gemfile"), "")
        Dir.mkdir(File.join(dir, "spec"))

        expect([none, single, Lain::Grader::TestHarness::Adapter.framework(dir)]).to eq([nil, "pytest", nil])
      end
    end
  end

  describe "a hung child is bounded by an injectable timeout" do
    # The child dies on TERM; one that ignored it would take GRACE (3s) longer.
    it "raises a named Timeout naming the command and the limit, within a second of it" do
      sleeper = Lain::Grader::TestHarness::Adapter::Command.new(
        out_argv: ->(out_path) { ["sh", "-c", "sleep 5 > #{Shellwords.escape(out_path)}"] },
        passed: /\APASS (.+)/, failed: /\AFAIL (.+)/
      )

      in_tmpdir do |dir|
        harness = described_class.new(dir, adapter: sleeper, timeout: 0.3)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        expect { harness.grade(worker_env_for(dir, worker_env_class)) }
          .to raise_error(Lain::Grader::TestHarness::Timeout, /sleep 5.*0\.3/m)
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.3
      end
    end
  end

  describe "a load crash surfaces the real error in why" do
    # The broken project is built in a tempdir, not committed as a fixture: a
    # syntax-broken *.rb file in the repo would fail rubocop's own parse.
    it "names the SyntaxError from a spec file that fails to load" do
      in_tmpdir do |dir|
        Dir.mkdir(File.join(dir, "spec"))
        File.write(File.join(dir, "Gemfile"), "")
        File.write(File.join(dir, ".rspec"), "--pattern spec/**/*_check.rb\n")
        File.write(File.join(dir, "spec", "broken_check.rb"), "def oops( this is not valid ruby\n")

        grade = described_class.new(dir).grade(worker_env_for(dir, worker_env_class))

        expect(grade).not_to be_pass
        expect(grade.score).to eq(0.0)
        expect(grade.why).to include("SyntaxError")
      end
    end
  end

  describe "a child that dies before writing its result", :seam do
    def dying_project(dir, said)
      FileUtils.mkdir_p(File.join(dir, "spec"))
      File.write(File.join(dir, "Gemfile"), "")
      File.write(File.join(dir, ".rspec"), "--pattern spec/**/*_check.rb\n")
      File.write(File.join(dir, "spec", "dies_check.rb"), "$stderr.write(#{said.dump})\nexit! 3\n")
    end

    def refusal(said)
      in_tmpdir do |dir|
        dying_project(dir, said)
        described_class.new(dir).run(worker_env_for(dir, Lain::WorkerEnv))
      rescue Lain::Grader::TestHarness::Adapter::Unparseable => e
        e.message
      end
    end

    it "says what the child wrote to stderr" do
      expect(refusal("cannot open libwhatever\n"))
        .to include("no parseable JSON result (exit 3)", "stderr:\ncannot open libwhatever")
    end

    it "keeps only the end of a long stderr, with its terminal controls escaped" do
      message = refusal("#{"early " * 2000}\e[2Jlast words")

      expect([message.include?("last words"), message.include?("\e"), message.bytesize < 3000])
        .to eq([true, false, true])
    end
  end
end
