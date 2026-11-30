# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::CLI::Command::Grants do
  subject(:command) { described_class.new(grants:) }

  around do |example|
    Dir.mktmpdir("lain-command-grants") do |dir|
      @paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => dir, "HOME" => dir })
      example.run
    end
  end

  let(:grants) { Lain::Sandbox::Grants.for(root: "/work/project", paths: @paths) }
  let(:env) { build_command_env }

  def grant(subject) = grants.grant(kind: :host, subject:, requester: Lain::Requester.main, by: "human")

  it "registers as /grants with a usage that names revoke" do
    expect([command.name, command.usage]).to match(["grants", a_string_starting_with("/grants").and(include("revoke"))])
  end

  it "lists the live grants one row each, as lain grants does" do
    row = grant("crates.io")
    gone = grant("rubygems.org")
    grants.revoke(gone.id)

    expect(command.call("", env)).to eq([row.id, "host", "crates.io", "agent", "human"].join("\t"))
  end

  it "says so when nothing is granted" do
    expect(command.call("", env)).to eq("no grants")
  end

  it "revokes by id, so the next read of the chat's own store sees it gone" do
    row = grant("crates.io")

    expect([command.call("revoke #{row.id}", env), grants.to_a]).to eq(["revoked host crates.io for agent", []])
  end

  it "refuses an id that is not live as a Lain::Error, which the session says in a line" do
    expect { command.call("revoke nope", env) }.to raise_error(Lain::Error, /no live grant has the id "nope"/)
  end

  it "refuses a revoke with no id, and anything else it does not know" do
    expect { command.call("revoke", env) }.to raise_error(Lain::Error, %r{usage: /grants})
    expect { command.call("forget x", env) }.to raise_error(Lain::Error, %r{usage: /grants})
    expect { command.call("revoke x more", env) }.to raise_error(Lain::Error, %r{usage: /grants})
  end

  it "answers for a run that keeps no grants" do
    expect(described_class.new(grants: Lain::Sandbox::Grants::NONE).call("", env)).to eq("no grants")
  end

  it "runs while the agent works, since a revoke is why a human looks" do
    expect(command.disposition).to eq(:control)
  end
end
