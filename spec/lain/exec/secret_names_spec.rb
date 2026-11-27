# frozen_string_literal: true

RSpec.describe Lain::Exec::SecretNames do
  let(:env) do
    {
      "ANTHROPIC_API_KEY" => "a", "GH_TOKEN" => "b", "AWS_SECRET_ACCESS_KEY" => "c",
      "SSH_AUTH_SOCK" => "/run/agent", "DB_PASSWORD" => "d", "PATH" => "/bin", "HOME" => "/home/x"
    }
  end

  describe ".unset" do
    it "maps every secret-shaped name to nil and leaves other names out" do
      expect(described_class.unset(env)).to eq(
        "ANTHROPIC_API_KEY" => nil, "GH_TOKEN" => nil, "AWS_SECRET_ACCESS_KEY" => nil,
        "SSH_AUTH_SOCK" => nil, "DB_PASSWORD" => nil
      )
    end

    it "leaves a kept name out of the result" do
      result = described_class.unset(env, keep: ["SSH_AUTH_SOCK"])

      expect(result.keys).to contain_exactly("ANTHROPIC_API_KEY", "GH_TOKEN", "AWS_SECRET_ACCESS_KEY", "DB_PASSWORD")
      expect(result.values.uniq).to eq([nil])
    end

    it "reads the process environment by default" do
      stub_const("ENV", env)

      expect(described_class.unset.keys).to include("GH_TOKEN")
      expect(described_class.unset.keys).not_to include("PATH")
    end
  end

  describe ".ssh_agent_env" do
    it "names the agent socket the process holds, and nothing when it holds none" do
      stub_const("ENV", env)
      expect(described_class.ssh_agent_env).to eq("SSH_AUTH_SOCK" => "/run/agent")

      stub_const("ENV", env.except("SSH_AUTH_SOCK"))
      expect(described_class.ssh_agent_env).to eq({})
    end
  end
end
