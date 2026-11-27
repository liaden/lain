# frozen_string_literal: true

RSpec.describe Lain::CLI::Command::Egress do
  subject(:command) { described_class.new }

  around do |example|
    Dir.mktmpdir do |dir|
      @feed = Lain::StatusFeed.new(path: File.join(dir, "state.json"))
      example.run
    end
  end

  def flag(turn:, part: "the messages", shapes: [], arms: [], host: "api.example.com")
    Lain::Telemetry::EgressRefused::Flagged.new(host:, regions: shapes.size, values: 0, turn:, part:, shapes:, arms:)
  end

  def env = build_command_env(status: @feed)

  it "names an entropy-only flag as a high-entropy token, not as a known value" do
    @feed << flag(turn: 1, arms: ["entropy"])

    expect(command.call("", env)).to end_with("api.example.com: message 1, high-entropy token")
  end

  it "registers as /egress with a usage that names what it clears" do
    expect([command.name, command.usage]).to match(["egress", a_string_starting_with("/egress").and(include("flag"))])
  end

  it "says so when nothing was flagged" do
    expect(command.call("", env)).to eq("no egress flags")
  end

  it "lists each flag on its own line, by place and shape, and never a value" do
    @feed << flag(turn: 2, shapes: ["jwt", "github token"])
    @feed << flag(turn: nil, part: "the system prompt", shapes: ["jwt"])
    @feed << flag(turn: 1)

    expect(command.call("", env)).to eq(
      "egress flags since the last /egress:\n  api.example.com: message 2, jwt, github token\n  " \
      "api.example.com: the system prompt, jwt\n  api.example.com: message 1, a known value"
    )
  end

  it "clears the tally, so a second call finds none and the HUD drops the count" do
    @feed << flag(turn: 1, shapes: ["jwt"])

    command.call("", env)

    expect([command.call("", env), @feed.state["egress_flagged"], @feed.state["hud"]])
      .to match(["no egress flags", 0, a_string_matching(/\A(?!.*flagged)/)])
  end

  it "takes no argument" do
    expect { command.call("now", env) }.to raise_error(Lain::Error, %r{/egress takes no argument})
  end

  it "runs while the agent works, since the flags are why a human looks" do
    expect(command.disposition).to eq(:control)
  end
end
