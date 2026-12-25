# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Config::VerbLine do
  def check(line, target: :project, **over) = described_class.check(line, target:, **over)

  def refusal_of(line, **over) = check(line, **over).refusal&.message

  describe "a valid line for its file" do
    subject(:checked) { check("approval judge_timeout: 60") }

    it "returns the parsed call with no refusal" do
      expect([checked.refusal, checked.call.verb, checked.call.kwargs]).to eq([nil, :approval, { judge_timeout: 60 }])
    end

    it "returns a call no caller can mutate" do
      expect(Ractor.shareable?(check("roles dev: { model: \"a\" }", target: :user).call)).to be(true)
    end
  end

  it "refuses a value the verb's own reader refuses" do
    expect(refusal_of("approval judge_timeout: -1")).to include("judge_timeout must be above 0 seconds")
  end

  describe "placement" do
    it "refuses a project verb in the user's file" do
      expect(refusal_of("approval judge_timeout: 60", target: :user)).to include("judge_timeout belongs in a project's")
    end

    it "refuses a user verb in the project's file" do
      expect(refusal_of("keys approval_cycle: \"C-x\"")).to include("keys belongs in the user's config.rb")
    end
  end

  describe "control bytes" do
    where(:bytes) { [["a\0b"], ["a\x04b"], ["a\x1ab"]] }
    with_them do
      it "refuses those bytes, which no config line holds" do
        expect(refusal_of("think \"#{bytes}\"")).to include("control")
      end
    end
  end

  describe "nothing executes" do
    let(:dir) { Dir.mktmpdir }
    let(:marker) { File.join(dir, "x") }

    after { FileUtils.rm_rf(dir) }

    it "refuses a backtick as not a literal and spawns nothing" do
      allow(Process).to receive(:spawn)

      checked = check("roles reviewer_code: { model: `touch #{marker}` }", target: :user)

      expect([checked.refusal.message, File.exist?(marker)]).to match([/not a literal/, false])
      expect(Process).not_to have_received(:spawn)
    end

    it "refuses a string the collector would evaluate, naming the verb it does not know" do
      line = "approval do instance_eval \"system('touch #{marker}')\" end"

      expect([refusal_of(line), File.exist?(marker)]).to match([/has no verb :instance_eval/, false])
    end

    it "refuses a line holding 2 statements" do
      expect(refusal_of("think \"low\"; think \"high\"")).to include("not a literal")
    end

    it "refuses a method call inside an argument" do
      expect(refusal_of("think File.read(\"x\")")).to include("not a literal")
    end

    it "refuses an interpolated string" do
      expect(refusal_of("think \"\#{1 + 1}\"")).to include("not a literal")
    end

    it "refuses a call on a receiver" do
      expect(refusal_of("Kernel.think \"low\"")).to include("not a literal")
    end

    it "refuses a line Ruby cannot parse" do
      expect(refusal_of("think \"low\",")).to include("not a literal")
    end

    it "refuses text after __END__" do
      expect(refusal_of("think \"low\"\n__END__\nthink \"high\"")).to include("holds text after __END__")
    end

    it "refuses a trailing comment" do
      expect(refusal_of("think \"low\" # trailing")).to include("holds a comment")
    end

    it "refuses a magic encoding comment" do
      expect(refusal_of("# encoding: ascii-8bit\nthink \"low\"")).to include("holds a comment")
    end

    it "refuses a trailing backslash and line break" do
      expect(refusal_of("think \"low\" \\\n")).to include("holds a line break")
    end

    it "refuses a line break inside a string" do
      expect(refusal_of("think \"lo\nw\"")).to include("holds a line break")
    end

    it "refuses a carriage return" do
      expect(refusal_of("think \"low\"\r")).to include("holds a line break")
    end

    it "refuses a line over the byte cap before parsing it" do
      allow(Prism).to receive(:parse).and_call_original

      expect(refusal_of("think \"#{"a" * described_class::MAX_BYTES}\"")).to include("longer than")
      expect(Prism).not_to have_received(:parse)
    end

    it "refuses a deeply nested literal rather than raising" do
      expect(refusal_of("think #{"[" * 5000}#{"]" * 5000}")).to include("longer than")
    end

    it "refuses the deepest literal under the cap rather than raising" do
      depth = (described_class::MAX_BYTES - 6) / 2

      expect(refusal_of("think #{"[" * depth}#{"]" * depth}")).to include("think takes a level name")
    end

    it "refuses a block with a parameter" do
      expect(refusal_of("approval do |x| allow \"bash\" end")).to include("not a literal")
    end

    it "refuses a string-keyed keyword" do
      expect(refusal_of("approval \"timeout\" => 5")).to include("not a literal")
    end

    it "refuses a top-level instance_eval as an unknown verb and runs nothing" do
      line = "instance_eval \"system('touch #{marker}')\""

      expect([refusal_of(line), File.exist?(marker)])
        .to match([a_string_including("has no verb :instance_eval"), false])
    end
  end

  describe "a line appended to a file" do
    where(:line) do
      [
        ["approval judge_timeout: 60"],
        ["think \"low\"\n__END__"],
        ["approval judge_timeout: 60 \\\n"],
        ["think \"low\" # trailing"],
        ["approval do allow \"bash\", command: \"ls\" end"]
      ]
    end
    with_them do
      it "is refused or leaves the next line in force" do
        outcome = check(line).refusal ||
                  Lain::Config::Builder.evaluate("#{line}\nisolation retain_days: 3\n", path: "/x/.lain/config.rb")
                                       .isolation.retain_days

        expect(outcome).to be_a(Lain::Config::Refusal).or eq(3)
      end
    end
  end

  describe "an unknown verb" do
    it "lists the known verbs of the project's file" do
      expect(refusal_of("approvals timeout: 5"))
        .to include("has no verb :approvals; known verbs: #{Lain::Config::Builder::VERBS.join(", ")}")
    end

    it "lists the known verbs of the user's file" do
      expect(refusal_of("approvals timeout: 5", target: :user))
        .to include("known verbs: #{Lain::Config::Builder::USER_VERBS.join(", ")}")
    end
  end

  describe "budget" do
    it "admits a row naming a skill the caller passes" do
      expect(refusal_of("budget iterations: { \"triage-notes\" => 80 }", skills: %w[triage-notes])).to be_nil
    end

    it "refuses a row naming no default, role or passed skill, and reads no catalog" do
      allow(Lain::Skill::Catalog).to receive(:load)

      expect(refusal_of("budget iterations: { \"triage-notes\" => 80 }"))
        .to include("which is no skill, role or default")
      expect(Lain::Skill::Catalog).not_to have_received(:load)
    end
  end

  it "refuses github, whose roots resolve against the working directory" do
    expect(refusal_of("github account: \"a\"", target: :user)).to include("github cannot be changed by one line")
  end

  it "refuses middleware, which takes code in a block" do
    expect(refusal_of("middleware do end", target: :user)).to include("middleware cannot be changed by one line")
  end

  describe "an approval block" do
    subject(:checked) { check("approval do allow \"bash\", command: \"bundle exec rspec\" end") }

    it "admits literal allow rows and records them on the call" do
      row = checked.call.block.first

      expect([checked.refusal, row.verb, row.args, row.kwargs])
        .to eq([nil, :allow, ["bash"], { command: "bundle exec rspec" }])
    end

    it "refuses a row the reader refuses" do
      expect(refusal_of("approval do allow \"bash\", \"rspec\" end")).to include("allow takes one tool name")
    end

    it "refuses a call that is not one of the block's verbs" do
      expect(refusal_of("approval do gate \"research\", \"auto\" end")).to include("has no verb :gate")
    end

    it "refuses a row whose argument is not a literal" do
      expect(refusal_of("approval do allow ENV.fetch(\"X\") end")).to include("not a literal")
    end

    it "refuses a nested block" do
      expect(refusal_of("approval do allow \"bash\" do end end")).to include("not a literal")
    end
  end

  it "refuses a block on a verb that takes none" do
    expect(refusal_of("think \"low\" do allow \"bash\" end")).to include("think takes no block")
  end

  it "refuses an empty block on a verb that takes none" do
    expect(refusal_of("think \"low\" do end")).to include("think takes no block")
  end

  it "admits an empty block on a verb that takes one" do
    expect(refusal_of("approval do end")).to be_nil
  end
end
