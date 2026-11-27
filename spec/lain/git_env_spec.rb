# frozen_string_literal: true

RSpec.describe Lain::GitEnv do
  let(:repository_locating) do
    %w[GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
       GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CEILING_DIRECTORIES
       GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS
       GIT_GRAFT_FILE GIT_SHALLOW_FILE GIT_IMPLICIT_WORK_TREE]
  end

  describe "SCRUB" do
    it "leaves a child none of the variables that change which repository git sees" do
      polluted = repository_locating.to_h { |name| [name, "/elsewhere"] }

      shell = with_env(polluted) do
        Lain::Shell::Out.new("env", environment: described_class::SCRUB).run_command
      end

      seen = shell.stdout.lines.map { |line| line.split("=", 2).first }
      expect(seen & repository_locating).to be_empty
    end

    it "also drops the hook's -c settings" do
      shell = with_env("GIT_CONFIG_PARAMETERS" => "'a=b'", "GIT_CONFIG_COUNT" => "1") do
        Lain::Shell::Out.new("env", environment: described_class::SCRUB).run_command
      end

      expect(shell.stdout).not_to match(/^GIT_CONFIG_(PARAMETERS|COUNT)=/)
    end

    it "drops an inherited author and committer identity" do
      names = described_class::IDENTITY_NAMES
      shell = with_env(names.to_h { [_1, "x"] }) do
        Lain::Shell::Out.new("env", environment: described_class::SCRUB).run_command
      end

      expect(shell.stdout.lines.map { _1.split("=", 2).first } & names).to be_empty
    end

    it "names 23 variables, all deleting" do
      expect(described_class::SCRUB.size).to eq(23)
      expect(described_class::SCRUB.values.uniq).to eq([nil])
    end

    it "does not touch GIT_CONFIG_GLOBAL, which the specs set on purpose" do
      shell = with_env("GIT_CONFIG_GLOBAL" => "/spec/gitconfig") do
        Lain::Shell::Out.new("env", environment: described_class::SCRUB).run_command
      end

      expect(shell.stdout.lines).to include("GIT_CONFIG_GLOBAL=/spec/gitconfig\n")
    end

    it "is frozen" do
      expect(described_class::SCRUB).to be_frozen
    end
  end

  describe "SPAWN" do
    it "is the scrub plus the lazy-fetch stop, and frozen" do
      expect(described_class::SPAWN).to eq(described_class::SCRUB.merge("GIT_NO_LAZY_FETCH" => "1"))
      expect(described_class::SPAWN).to be_frozen
      expect(described_class::NO_LAZY_FETCH).to be_frozen
    end
  end

  describe ".scrubbed_spawn" do
    it "is SPAWN with every secret-shaped name the process holds unset" do
      stub_const("ENV", { "GH_TOKEN" => "t", "PATH" => "/bin" })

      expect(described_class.scrubbed_spawn).to eq(described_class::SPAWN.merge("GH_TOKEN" => nil))
    end
  end

  describe ".set?" do
    it "reads true spellings the way git's env bool does" do
      expect(%w[1 true yes on 2 TRUE Yes -1 +1 0x10 1k 010].map { described_class.set?(_1) }.uniq).to eq([true])
    end

    it "reads false spellings, an empty string and nil as false" do
      falsy = ["0", "false", "no", "off", "", nil, "00", "0x0", "FALSE"]

      expect(falsy.map { described_class.set?(_1) }.uniq).to eq([false])
    end

    it "reads a value git would refuse as false" do
      refused = ["abc", "1.5", "08", "1_0", " true", "true ", "99999999999999999999", "9223372036854775808"]

      expect(refused.map { described_class.set?(_1) }.uniq).to eq([false])
    end
  end

  describe ".git_variable?" do
    it "is true for a GIT_ name" do
      expect(%w[GIT_DIR GIT_CONFIG_GLOBAL].map { described_class.git_variable?(_1) }.uniq).to eq([true])
    end

    it "is false for any other name, even one that merely starts with GIT" do
      expect(%w[GITHUB_TOKEN EMAIL PATH XGIT_DIR].map { described_class.git_variable?(_1) }.uniq).to eq([false])
    end
  end

  describe ".ambient" do
    it "maps each GIT_ variable in the process env to nil, sparing the excepted names" do
      with_env("GIT_DIR" => "/x", "GIT_CONFIG_GLOBAL" => "/g", "PATH" => "/bin") do
        expect(described_class.ambient(except: %w[GIT_CONFIG_GLOBAL]).slice("GIT_DIR", "GIT_CONFIG_GLOBAL", "PATH"))
          .to eq("GIT_DIR" => nil)
      end
    end

    it "reads the env it is given" do
      expect(described_class.ambient(env: { "GIT_FOO" => "1", "EMAIL" => "a" })).to eq("GIT_FOO" => nil)
    end

    it "names every GIT_ variable when nothing is excepted" do
      with_env("GIT_DIR" => "/x", "GIT_CONFIG_GLOBAL" => "/g") do
        expect(described_class.ambient.keys).to include("GIT_DIR", "GIT_CONFIG_GLOBAL")
      end
    end
  end

  it "is not left on Isolation::Worktree" do
    expect(Lain::Isolation::Worktree.constants & %i[GIT_CONTEXT_SCRUB GIT_SPAWN_ENV NO_LAZY_FETCH]).to be_empty
  end
end
