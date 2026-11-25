# frozen_string_literal: true

RSpec.describe Lain::CLI::HudRepaint do
  let(:asked) { [] }
  let(:tmux) do
    instance_double(Lain::CLI::Up::Tmux).tap { |t| allow(t).to receive(:run) { |*argv, **opts| asked << [argv, opts] } }
  end
  let(:repaint) { described_class.new(tmux:) }

  def publish(pending) = repaint.call("approvals_pending" => pending)

  it "sends exactly 1 refresh-client -S per change of approvals_pending, and none for an unchanged publish" do
    publish(0)
    publish(1)
    publish(1)

    expect(asked.map(&:first)).to eq([%w[refresh-client -S]])
  end

  it "sends 1 refresh-client -S per change of the egress flag count too, and none for an unchanged one" do
    repaint.call("approvals_pending" => 0, "egress_flagged" => 0)
    repaint.call("approvals_pending" => 0, "egress_flagged" => 1)
    repaint.call("approvals_pending" => 0, "egress_flagged" => 1)
    repaint.call("approvals_pending" => 0, "egress_flagged" => 0)

    expect(asked.map(&:first)).to eq([%w[refresh-client -S]] * 2)
  end

  it "stays quiet for the first publish of a quiet session" do
    publish(0)

    expect(asked).to be_empty
  end

  it "sends 1 per change however close together the changes come" do
    publish(1)
    publish(2)
    publish(1)

    expect(asked.size).to eq(3)
  end

  it "treats an absent count as none" do
    publish(nil)
    publish(0)

    expect(asked).to be_empty
  end

  it "bounds the redraw so a stuck tmux cannot hold the publishing thread" do
    publish(1)

    expect(asked.first.last).to eq(timeout: 2)
  end

  it "swallows a missing tmux, since a redraw is best effort" do
    allow(tmux).to receive(:run).and_raise(Lain::CLI::Up::TmuxUnavailable, "tmux not found")

    expect { publish(1) }.not_to raise_error
  end

  it "swallows a tmux that does not answer in time" do
    allow(tmux).to receive(:run).and_raise(Lain::Shell::Out::Timeout, "slow")

    expect { publish(1) }.not_to raise_error
  end

  describe ".from_environment" do
    it "does nothing outside tmux" do
      factory = ->(*) { raise "no tmux expected" }

      expect { described_class.from_environment({}, shell_out_factory: factory).call("approvals_pending" => 1) }
        .not_to raise_error
    end

    it "asks tmux through the shell runner when the process runs inside tmux" do
      ran = []
      runner = Struct.new(:argv) { def run_command = nil }
      factory = ->(*argv, **) { runner.new(argv).tap { ran << _1.argv } }

      described_class.from_environment({ "TMUX" => "/tmp/tmux-1/default,1,0" }, shell_out_factory: factory)
                     .call("approvals_pending" => 1)

      expect(ran).to eq([%w[tmux refresh-client -S]])
    end

    it "survives a missing tmux binary through the production constructor" do
      env = { "TMUX" => "/tmp/none,1,0" }
      factory = ->(*) { raise Errno::ENOENT }

      expect { described_class.from_environment(env, shell_out_factory: factory).call("approvals_pending" => 1) }
        .not_to raise_error
    end
  end
end
