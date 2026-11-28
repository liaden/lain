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

  def runner(factory: self.factory, account: self.account, cwd: "/work", **options)
    described_class.new(account:, cwd:, shell_out_factory: factory, **options)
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
    expect { runner.run(%w[pr list], role: :model) }.to raise_error(ArgumentError, /model/)
    expect(spawned).to be_empty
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
