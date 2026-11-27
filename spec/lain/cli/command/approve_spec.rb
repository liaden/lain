# frozen_string_literal: true

# Support kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module ApproveSpecSupport
  # The minimal effect a {Approval::Parked::Queue::Pending} reads: a name, an input, and
  # the tool_use_id the park's journal record correlates on.
  Effect = Struct.new(:name, :input, :tool_use_id)
end

RSpec.describe Lain::CLI::Command::Approve do
  subject(:approve) { described_class.new(prompt:) }

  let(:answers) { [] }
  let(:asked) { [] }
  # The drain UX is Frontend::ApprovalPolicy's own prompt loop, its reader
  # scripted the way the Repl scripts it over the conductor -- so decisions are
  # signed with the surface this command names, not the reader's own.
  let(:prompt) do
    Lain::Frontend::ApprovalPolicy.new(reader: lambda { |question|
      asked << question
      answers.shift
    })
  end

  def pending(tool = "bash", input = { "command" => "ls" })
    Lain::Approval::Parked::Queue::Pending.new(effect: ApproveSpecSupport::Effect.new(tool, input, "tu_#{tool}"),
                                               identity: Lain::Requester.main, clock: -> { 0.0 })
  end

  def env_over(parked)
    instance_double(Lain::CLI::Command::Env, approvals: parked)
  end

  it "registers as /approve with a one-line usage" do
    expect(approve.name).to eq("approve")
    expect(approve.usage).to include("/approve")
  end

  describe "as a control command" do
    it "acts during a run, so a line typed while nothing reads it is not held" do
      expect(approve.disposition).to eq(:control)
    end

    it "refuses with nothing to approve" do
      expect(approve.refusal(env_over([]))).to eq("no pending approvals")
    end

    it "refuses when every pending is already decided" do
      done = pending
      done.approve(surface: "slash_command")

      expect(approve.refusal(env_over([done]))).to eq("no pending approvals")
    end

    it "has no refusal while something is undecided" do
      expect(approve.refusal(env_over([pending]))).to be_nil
    end
  end

  describe "draining three parked pendings inline" do
    let(:parked) { [pending("bash"), pending("edit_file", { "path" => "/etc/passwd" }), pending("bash")] }
    let(:answers) { %w[y n y] }

    it "renders each pending for y/N in turn" do
      approve.call("", env_over(parked))

      expect(asked.size).to eq(3)
      expect(asked.first).to include("bash")
      expect(asked[1]).to include("edit_file")
    end

    it "decides each pending as answered, signed slash_command whoever typed the line" do
      approve.call("", env_over(parked))

      expect(parked.map(&:decision)).to eq(%i[approve deny approve])
      expect(parked.map(&:surface)).to eq(%w[slash_command slash_command slash_command])
    end

    it "returns the decisions as rendered text, never printing" do
      text = nil
      expect { text = approve.call("", env_over(parked)) }.not_to output.to_stdout
      expect(text).to be_a(String).and include("approved").and include("denied")
    end
  end

  it "skips a pending another surface already decided -- no human is asked about a settled call" do
    settled = pending("bash")
    settled.approve(surface: "editor")
    live = pending("edit_file")
    answers << "y"

    approve.call("", env_over([settled, live]))

    expect(asked.size).to eq(1)
    expect(settled.surface).to eq("editor")
  end

  it "says a call the human held was postponed, never denied" do
    answers << "hold after lunch"

    expect(approve.call("", env_over([pending("bash")]))).to eq("bash: postponed")
  end

  it "names the deciding surface when another surface wins mid-drain" do
    racy = pending("bash")
    race_prompt = Lain::Frontend::ApprovalPolicy.new(reader: lambda { |_question|
      racy.deny(surface: "timeout")
      "y"
    })

    text = described_class.new(prompt: race_prompt).call("", env_over([racy]))

    expect(text).to include("bash: denied (timeout)")
  end

  describe "the line for a call" do
    def outcome_for(surface)
      decided = pending("bash")
      decided.approve(surface:)
      described_class.outcome_line(decided)
    end

    it "names a watch prompt's surface, since that is not this command's answer" do
      expect([outcome_for("line_editor"), outcome_for("input_pane")])
        .to eq(["bash: approved (line_editor)", "bash: approved (input_pane)"])
    end

    it "leaves out slash_command, which is this command's own" do
      expect(outcome_for("slash_command")).to eq("bash: approved")
    end
  end

  it "renders an honest empty drain when nothing is parked" do
    expect(approve.call("", env_over([]))).to include("no pending approvals")
  end

  it "degrades to the same empty drain over NoApprovals (a session that wired no queue)" do
    expect(approve.call("", env_over(Lain::CLI::Command::Env::NoApprovals))).to include("no pending approvals")
  end
end
