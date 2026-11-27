# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Isolation::GitIdentity, :seam do
  around do |example|
    Dir.mktmpdir("lain-git-identity") do |dir|
      @dir = File.realpath(dir)
      previous = ENV.fetch("GIT_CONFIG_GLOBAL", nil)
      @global = File.join(@dir, "global")
      File.write(@global, "")
      ENV["GIT_CONFIG_GLOBAL"] = @global
      @repo = File.join(@dir, "repo")
      Dir.mkdir(@repo)
      SeedRepo.git(@repo, "init", "-q")
      example.run
    ensure
      ENV["GIT_CONFIG_GLOBAL"] = previous
    end
  end

  def git_config(file, key, value) = SeedRepo.git(@repo, "config", "--file", file, key, value)

  def global_identity(name: "Global", email: "global@example.test")
    git_config(@global, "user.name", name)
    git_config(@global, "user.email", email)
  end

  describe ".read" do
    it "prefers the repository's own identity to the global one" do
      global_identity
      git_config(File.join(@repo, ".git", "config"), "user.name", "Local")
      git_config(File.join(@repo, ".git", "config"), "user.email", "local@example.test")

      expect(described_class.read(@repo).pins).to eq(["user.name=Local", "user.email=local@example.test"])
    end

    it "uses a global-only identity" do
      global_identity

      expect(described_class.read(@repo)).to have_attributes(name: "Global", email: "global@example.test")
    end

    it "is deeply frozen" do
      global_identity

      expect(Ractor.shareable?(described_class.read(@repo))).to be(true)
    end

    it "refuses a missing key by name" do
      git_config(@global, "user.name", "Global")

      expect { described_class.read(@repo) }
        .to raise_error(described_class::Missing, /user\.email is not set/)
    end

    it "refuses a value holding a newline" do
      global_identity
      File.write(@global, "[user]\n\tname = Two\\nLines\n\temail = a@example.test\n")

      expect { described_class.read(@repo) }.to raise_error(described_class::Missing, /user\.name.*line break/)
    end

    it "refuses a blank value" do
      global_identity(email: " ")

      expect { described_class.read(@repo) }.to raise_error(described_class::Missing, /user\.email is not set/)
    end
  end

  describe ".lazy" do
    it "reads git once per key and only when first asked" do
      global_identity
      calls = []
      factory = lambda { |*args, **opts|
        calls << args
        Lain::Shell::Out.new(*args, **opts)
      }

      identity = described_class.lazy(@repo, shell_out_factory: factory)
      expect(calls).to be_empty

      pins = Array.new(3) { identity.pins }.uniq

      expect([pins, calls.size]).to eq([[["user.name=Global", "user.email=global@example.test"]], 2])
    end

    it "raises a missing identity at the first pins" do
      identity = described_class.lazy(@repo)

      expect { identity.pins }.to raise_error(described_class::Missing, /user\.name is not set/)
    end

    it "retries a failed read on the next call" do
      identity = described_class.lazy(@repo)
      expect { identity.pins }.to raise_error(described_class::Missing)
      global_identity

      expect(identity.pins).to eq(["user.name=Global", "user.email=global@example.test"])
    end
  end
end
