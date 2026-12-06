# frozen_string_literal: true

# The one spawner of gh. The factory is the Shell::Out seam, so no example starts a real gh.
RSpec.describe Lain::Forge::Gh::Runner do
  let(:spawned) { [] }
  let(:shell) { instance_double(Lain::Shell::Out, run_command: nil) }
  let(:factory) do
    lambda do |*argv, **options|
      spawned << [argv, options]
      shell
    end
  end
  let(:account) { instance_double(Lain::Forge::Gh::Account, environment: { "GH_TOKEN" => "t0k" }) }

  def runner(factory: self.factory, account: self.account, cwd: "/work", guard: [], **options)
    described_class.new(account:, cwd:, shell_out_factory: factory, guard:, **options)
  end

  it "gives the child the account's environment and nothing else" do
    runner.run(%w[pr list], role: :read)

    expect(spawned).to eq([[%w[gh pr list], { cwd: "/work", environment: { "GH_TOKEN" => "t0k" } }]])
  end

  it "passes an empty environment through when no account is configured" do
    runner(account: Lain::Forge::Gh::Account::None.new).run(%w[pr list], role: :read)

    expect(spawned.first.last[:environment]).to eq({})
  end

  it "returns the shell after running it" do
    expect(runner.run(%w[pr list], role: :read)).to be(shell)
    expect(shell).to have_received(:run_command)
  end

  it "opens a stdin pipe only for a caller that sends input" do
    runner.run(%w[api --input -], role: :write, input: "{}")

    expect(spawned.first.last).to include(input: "{}")
  end

  it "refuses a write verb under the read role before spawning" do
    expect { runner.run(%w[pr merge 1], role: :read) }
      .to raise_error(described_class::Refused, /pr merge 1/)
    expect(spawned).to be_empty
  end

  it "refuses an unknown role before spawning" do
    expect { runner.run(%w[pr list], role: :bogus) }.to raise_error(ArgumentError, /bogus/)
    expect(spawned).to be_empty
  end

  describe "the model role" do
    it "refuses each verb a model may never run, before spawning" do
      [%w[auth token], %w[auth status], %w[alias set x y], %w[extension install x],
       %w[config get editor]].each do |argv|
        expect { runner.run(argv, role: :model) }.to raise_error(described_class::Refused, /gh #{argv.join(" ")}/)
      end
      expect(spawned).to be_empty
    end

    it "refuses a forbidden verb behind a repo flag" do
      expect { runner.run(%w[-R a/b auth token], role: :model) }.to raise_error(described_class::Refused)
    end

    it "runs a read and a write, since the caller parks the write before it asks" do
      runner.run(%w[pr view 1], role: :model)
      runner.run(%w[pr merge 1], role: :model)

      expect(spawned.map(&:first)).to eq([%w[gh pr view 1], %w[gh pr merge 1]])
    end

    it "gives the child the account's environment and nothing else" do
      runner.run(%w[pr view 1], role: :model)

      expect(spawned.first.last).to include(environment: { "GH_TOKEN" => "t0k" })
    end
  end

  describe "what a sandboxed caller adds" do
    it "adds to the child's environment after the account's, and nothing else" do
      runner.run(%w[pr view 1], role: :model, env: { "GH_HOST" => "github.com", "GH_CONFIG_DIR" => "/empty" })

      expect(spawned.first.last[:environment])
        .to eq("GH_TOKEN" => "t0k", "GH_HOST" => "github.com", "GH_CONFIG_DIR" => "/empty")
    end

    it "tells the caller each pid it starts, to be ended by the caller" do
      allow(shell).to receive(:run_command)

      runner.run(%w[pr view 1], role: :model, on_spawn: :noted)

      expect(shell).to have_received(:run_command).with(on_spawn: :noted)
    end

    it "names the values it lends, for a caller that masks what the child printed" do
      expect(runner.secrets).to eq(["t0k"])
    end

    it "names none when the account has no token to lend" do
      refusing = instance_double(Lain::Forge::Gh::Account)
      allow(refusing).to receive(:environment).and_raise(Lain::Forge::Gh::Account::Refused, "no token")

      expect(runner(account: refusing).secrets).to eq([])
    end
  end

  describe "the parent-death guard of a model's gh" do
    let(:armed) { %w[setpriv --pdeathsig KILL] }

    it "puts the model's child under setpriv, so it dies with lain, when the box has it" do
      runner(guard: armed).run(%w[pr view 1], role: :model)

      expect(spawned.first.first).to eq(%w[setpriv --pdeathsig KILL gh pr view 1])
    end

    it "runs a model's gh as it is on a box without setpriv" do
      runner(guard: []).run(%w[pr view 1], role: :model)

      expect(spawned.first.first).to eq(%w[gh pr view 1])
    end

    it "leaves every other role's child as it is" do
      runner(guard: armed).run(%w[pr list], role: :read)

      expect(spawned.first.first).to eq(%w[gh pr list])
    end

    it "finds setpriv on the PATH it is given, and answers none where it is not" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "setpriv"), "#!/bin/sh\n")
        File.chmod(0o755, File.join(dir, "setpriv"))

        expect(described_class.parent_guard(path: dir)).to eq([File.realpath(File.join(dir, "setpriv")),
                                                               "--pdeathsig", "KILL"])
        expect(described_class.parent_guard(path: File.join(dir, "none"))).to eq([])
      end
    end

    it "never takes a setpriv from inside the root it is told of" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p(File.join(dir, "bin"))
        File.write(File.join(dir, "bin", "setpriv"), "#!/bin/sh\n")
        File.chmod(0o755, File.join(dir, "bin", "setpriv"))

        expect(described_class.parent_guard(path: File.join(dir, "bin"), root: dir)).to eq([])
      end
    end
  end

  describe "finding a program the host trusts" do
    around do |example|
      Dir.mktmpdir { |dir| (@dir = File.realpath(dir)) && example.run }
    end

    def program(*parts)
      path = File.join(@dir, *parts)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n")
      File.chmod(0o755, path)
      path
    end

    it "answers the real path of the first match outside the root" do
      inside = program("app", "bin", "gh")
      outside = program("host", "gh")
      link = File.join(@dir, "link")
      File.symlink(File.dirname(outside), link)

      found = described_class.locate("gh", path: [File.dirname(inside), link].join(":"), root: File.join(@dir, "app"))

      expect(found).to eq(outside)
    end

    it "answers none for a name found only in the root, a relative entry or a link into the root" do
      inside = program("app", "bin", "gh")
      File.symlink(File.dirname(inside), File.join(@dir, "alias"))

      path = ["bin", File.join(@dir, "alias"), File.dirname(inside)].join(":")

      expect(described_class.locate("gh", path:, root: File.join(@dir, "app"))).to be_nil
    end
  end

  describe "what the child may find by name" do
    it "is the directory its gh was found in and the system's, and nothing else" do
      expect(runner(binary: "/host/bin/gh").search_path).to eq("/host/bin:/usr/bin:/bin")
      expect(runner(binary: "/usr/bin/gh").search_path).to eq("/usr/bin:/bin")
    end

    it "is the system's alone for a gh known only by name" do
      expect(runner.search_path).to eq("/usr/bin:/bin")
    end
  end

  it "runs the gh it was given, and the guard's setpriv, by their own paths" do
    runner(binary: "/host/gh", guard: %w[/host/setpriv --pdeathsig KILL]).run(%w[pr view 1], role: :model)

    expect(spawned.first.first).to eq(%w[/host/setpriv --pdeathsig KILL /host/gh pr view 1])
  end

  it "says where its gh runs" do
    expect(runner(cwd: "/work").cwd).to eq("/work")
  end

  describe "a call's own cwd and timeout" do
    it "runs where the call says, and not where the runner was made" do
      runner.run(%w[pr list], role: :model, cwd: "/elsewhere")

      expect(spawned.first.last).to include(cwd: "/elsewhere")
    end

    it "kills the child at the call's timeout, over the runner's" do
      runner(timeout: 60).run(%w[pr list], role: :model, timeout: 5)

      expect(spawned.first.last).to include(timeout: 5)
    end

    it "keeps the runner's own cwd and timeout for a caller that names none" do
      runner(timeout: 60).run(%w[pr list], role: :read)

      expect(spawned.first.last).to include(cwd: "/work", timeout: 60)
    end
  end

  it "lets a write verb run under the write role" do
    runner.run(%w[pr merge 1], role: :write)

    expect(spawned.size).to eq(1)
  end

  it "lets an account refusal propagate before spawning" do
    refusing = instance_double(Lain::Forge::Gh::Account)
    allow(refusing).to receive(:environment).and_raise(Lain::Forge::Gh::Account::Refused, "no token")

    expect { runner(account: refusing).run(%w[pr list], role: :read) }
      .to raise_error(Lain::Forge::Gh::Account::Refused)
    expect(spawned).to be_empty
  end

  it "names a missing gh as Missing" do
    missing = ->(*, **) { raise Errno::ENOENT, "gh" }

    expect { runner(factory: missing).run(%w[pr list], role: :read) }.to raise_error(described_class::Missing, /gh/)
  end

  it "lets a timeout propagate for the caller to word" do
    slow = ->(*, **) { instance_double(Lain::Shell::Out).tap { |out| allow(out).to receive(:run_command).and_raise(Lain::Shell::Out::Timeout, "late") } }

    expect { runner(factory: slow).run(%w[pr list], role: :read) }.to raise_error(Lain::Shell::Out::Timeout)
  end

  it "names a missing working directory in the Missing message" do
    gone = ->(*, **) { raise Errno::ENOENT, "/nowhere" }

    expect { runner(factory: gone, cwd: "/nowhere").run(%w[pr list], role: :read) }
      .to raise_error(described_class::Missing, %r{/nowhere})
  end

  it "runs a real gh child under the shell's own timeout when none is given" do
    Dir.mktmpdir do |dir|
      stub = File.join(dir, "gh")
      File.write(stub, "#!/bin/sh\necho \"$GH_TOKEN $*\"\n")
      File.chmod(0o755, stub)
      real = described_class.new(account:, cwd: dir)

      with_env("PATH" => "#{dir}:#{ENV.fetch("PATH")}") do
        expect(real.run(%w[pr list], role: :read).stdout).to eq("t0k pr list\n")
      end
    end
  end

  describe ".token_reader" do
    it "asks gh for the named user's token, with no environment added" do
      allow(shell).to receive(:run_command).and_return(shell)
      read = described_class.token_reader(shell_out_factory: factory)

      expect(read.call("joel-fuze")).to be(shell)
      expect(spawned).to eq([[%w[gh auth token --user joel-fuze], {}]])
    end
  end
end
