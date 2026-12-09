# frozen_string_literal: true

RSpec.describe Lain::Agent::ToolRunner::Announcer do
  let(:display) { [] }
  let(:ticks) { [10.0, 10.4, 11.0, 11.4] }
  let(:clock) { -> { ticks.shift } }
  let(:secrets) { Lain::Sensitivity::Secrets::Source::DEFAULT }
  let(:known) { Lain::Sensitivity::KnownPaths::NONE }
  let(:mask) { Lain::Sensitivity::LineMask.new(secrets:, known_paths: known) }
  let(:announcer) { described_class.new(display:, mask:, clock:) }

  let(:call_context) { Lain::CallContext::NONE }

  def tool_use(input) = Struct.new(:id, :name, :input).new("tu_1", "bash", input)

  def run_call(input, block: { "is_error" => false })
    announcer.begin(tool_use(input), nil, call_context).tap { |call| call.finish(block) }
  end

  it "announces a call's start and its end, with the seconds between" do
    run_call({ "command" => "ls" })

    expect(display.map { |event| [event.class, event.phase, event.summary, event.outcome] })
      .to eq([[Lain::Telemetry::ToolCalled, "start", "ls", nil], [Lain::Telemetry::ToolCalled, "end", "ls", "ok"]])
    expect(display.last.seconds).to be_within(0.001).of(0.4)
  end

  it "stamps a child's spawn on both edges, and none for the main chat" do
    run_call({ "command" => "ls" })
    child = Lain::CallContext.mint(turn: "t", index: 0, tool_use_id: "tu_1",
                                   origin: Lain::CallContext::Origin.child(requester: "worker", spawn: "ab12"))
    announcer.begin(tool_use({ "command" => "ls" }), nil, child).finish({})

    expect(display.map(&:spawn)).to eq(["", "", "ab12", "ab12"])
  end

  it "masks a credential and clips the summary with the fleet's ellipsis" do
    token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"

    run_call({ "command" => "#{"a" * 70} #{token}" })

    expect(display.first.summary).to eq("#{"a" * 70} <redacted:1>#{Lain::StatusFeed::Fleet::Row::ELLIPSIS}")
  end

  it "clips at the same width the fleet's rows do" do
    run_call({ "command" => "é" * 200 })

    expect(display.first.summary).to eq(Lain::StatusFeed::Fleet::Row.clamped("é" * 200))
  end

  it "closes a call once, so abandoning after finishing adds nothing" do
    call = run_call({ "command" => "ls" })
    call.abandon

    expect(display.map(&:phase)).to eq(%w[start end])
  end

  it "reports an abandoned call as interrupted" do
    announcer.begin(tool_use({ "command" => "ls" }), nil, call_context).abandon

    expect(display.last.outcome).to eq("interrupted")
  end

  it "names a failure with the masked first line of its error" do
    run_call({ "command" => "ls" }, block: { "is_error" => true, "content" => "boom\nmore" })

    expect(display.last.outcome).to eq("failed boom")
  end

  it "shows a failed tool's human summary in place of the first line of its text" do
    result = Lain::Tool::Result.error("window too big\nnarrow it\nor else", human: "read_file refused: too big")
    block = Lain::Tool::ResultBlock.of(result, tool_use_id: "tu_1")

    run_call({ "command" => "ls" }, block:)

    expect(display.last.outcome).to eq("failed read_file refused: too big")
  end

  it "masks a credential in a human summary" do
    token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
    result = Lain::Tool::Result.error("boom", human: "refused #{token}")

    run_call({ "command" => "ls" }, block: Lain::Tool::ResultBlock.of(result, tool_use_id: "tu_1"))

    expect(display.last.outcome).to eq("failed refused <redacted:1>")
  end

  it "survives a display that raises" do
    broken = Class.new { def <<(_event) = raise("display down") }.new

    expect do
      described_class.new(display: broken, mask:, clock:).begin(tool_use({}), nil, call_context)
    end.not_to raise_error
  end

  describe ".for" do
    it "builds a Silent announcer over a null display, which shows nothing" do
      silent = described_class.for(display: Lain::Channel::Null.new, mask:, clock:)

      expect(silent).to be_a(described_class::Silent)
      expect(silent.begin(tool_use({}), nil, call_context).finish({})).to be_nil
    end

    it "builds a real announcer over any other display" do
      expect(described_class.for(display:, mask:, clock:)).to be_a(described_class)
    end
  end

  context "when a path runs through the project root" do
    let(:paths) do
      Lain::Paths.new(env: { "HOME" => "/home/alice", "XDG_STATE_HOME" => "/home/alice/.local/state",
                             "XDG_RUNTIME_DIR" => "/run/user/1000" })
    end
    let(:root) { "/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes" }
    let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }

    it "masks part of the path where no root is known" do
      run_call({ "path" => "#{root}/SPEC.md" })

      expect(display.first.summary).to eq("<redacted:1>.md")
    end

    context "when the root is known" do
      let(:known) { Lain::Sensitivity::KnownPaths.of(paths, root:) }

      it "shows the file read" do
        run_call({ "path" => "#{root}/SPEC.md" })

        expect(display.first.summary).to eq("#{root}/SPEC.md")
      end

      it "shows the path under an aliased home" do
        aliased = "/home/<lain:user>/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes/SPEC.md"

        run_call({ "path" => aliased })

        expect(display.first.summary).to eq(aliased)
      end

      it "shows the path in a refusal's first line" do
        run_call({ "path" => "#{root}/SPEC.md" },
                 block: { "is_error" => true, "content" => "#{root}/SPEC.md: No such file\nmore" })

        expect(display.last.outcome).to eq("failed #{root}/SPEC.md: No such file")
      end

      it "still masks a token inside the path" do
        run_call({ "path" => "#{root}/#{token}" })

        expect(display.first.summary).not_to include(token)
      end

      it "still masks a token inside the path in a refusal" do
        run_call({ "path" => "x" }, block: { "is_error" => true, "content" => "#{root}/#{token}: refused" })

        expect(display.last.outcome).not_to include(token)
      end

      it "still masks a random segment beside the root's own" do
        key = "6Fz9qL2vX8mN4pR7tY1wK3sD"

        run_call({ "path" => "#{root}/#{key}" })

        expect(display.first.summary).not_to include(key)
      end
    end
  end
end
