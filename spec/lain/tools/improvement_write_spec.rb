# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Tools::ImprovementWrite do
  subject(:tool) { described_class.new(sink:) }

  let(:tmp) { Dir.mktmpdir }
  let(:paths) { Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => tmp }) }
  let(:sink) { Lain::Improvement::Sink.new(paths:, session: "sess-1") }
  let(:path) { File.join(tmp, "lain", "improvements.ndjson") }
  let(:note) do
    { note: "the judge times out on slow bash tools", kind: "config", target: "project",
      change: "approval judge_timeout: 60", signal: "rephrase_loop:bash", evidence_digests: "deadbeef" }
  end

  after { FileUtils.remove_entry(tmp) }

  def records = File.exist?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []

  # A refusal reaches the model either as the tool's own error result or as the
  # InvalidInput the tool runner turns into one; both name the reason.
  def refusal(input)
    result = tool.call(input)
    raise "expected a refusal, got #{result.content}" unless result.is_error

    result.content
  rescue Lain::Tool::InvalidInput => e
    e.message
  end

  describe "a config note the reader accepts" do
    it "appends 1 improvement record with an id, and the result names the id" do
      result = tool.call(note)

      expect(result.is_error).to be(false)
      expect(records.size).to eq(1)
      expect(records.first).to include("kind" => "config", "target" => "project",
                                       "change" => "approval judge_timeout: 60", "signal" => "rephrase_loop:bash",
                                       "evidence_digests" => ["deadbeef"])
      expect(records.first["id"]).to start_with("blake3:")
      expect(result.content).to include(records.first["id"])
    end
  end

  describe "refusals the model can act on" do
    it "refuses a change the config reader would refuse, naming the verb" do
      expect(refusal(note.merge(change: "approvals timeout: 5"))).to include("approvals")
      expect(records).to be_empty
    end

    it "refuses a change that is not a literal verb call" do
      expect(refusal(note.merge(change: "approval judge_timeout: `id`"))).to include("literal")
      expect(records).to be_empty
    end

    it "refuses a change placed in the file its verb does not belong in" do
      expect(refusal(note.merge(target: "user", change: "env pass: %w[FOO]"))).to include("project")
      expect(records).to be_empty
    end

    it "refuses an empty evidence_digests" do
      expect(refusal(note.merge(evidence_digests: ""))).to include("Evidence digests")
      expect(records).to be_empty
    end

    it "refuses an evidence_digests that names no digest" do
      expect(refusal(note.merge(evidence_digests: " , "))).to include("evidence_digests")
      expect(records).to be_empty
    end

    it "refuses a signal the friction report never raises" do
      expect(refusal(note.merge(signal: "vibes:bash"))).to include("signal")
      expect(records).to be_empty
    end

    it "refuses a config note with no target" do
      expect(refusal(note.except(:target))).to include("target")
      expect(records).to be_empty
    end

    it "refuses a config note with no change" do
      expect(refusal(note.except(:change))).to include("change")
      expect(records).to be_empty
    end

    it "refuses a note over 600 bytes" do
      expect(refusal(note.merge(note: "a" * 601))).to include("600")
      expect(records).to be_empty
    end

    it "refuses an unknown kind without echoing the value the model sent" do
      secret = %w[sk SECRET1 AKIAZZZ].join("-")

      expect(refusal(note.merge(kind: secret))).to include("Kind").and(not_include(secret))
    end
  end

  describe "a slot or skill note" do
    it "is stored with no target and no change" do
      tool.call(note.except(:target, :change).merge(kind: "skill"))

      expect(records.first).to include("kind" => "skill", "target" => nil, "change" => nil)
    end
  end

  describe "a repeat" do
    it "answers already recorded and adds no line when the same change is sent again" do
      tool.call(note)
      result = tool.call(note.merge(note: "the same change, for another reason"))

      expect(result.is_error).to be(false)
      expect(result.content).to include("already recorded")
      expect(records.size).to eq(1)
      expect(sink.appended).to eq(1)
    end

    it "stores a second line when the change differs" do
      tool.call(note)
      tool.call(note.merge(change: "approval judge_timeout: 90"))

      expect(records.size).to eq(2)
    end
  end

  it "stores the digests around an empty entry" do
    tool.call(note.merge(evidence_digests: "x,,y"))

    expect(records.last.fetch("evidence_digests")).to eq(%w[x y])
  end

  describe "a credential in change is refused before the sink" do
    let(:journal) { RecordingChannel.new }
    let(:guard) { Lain::Middleware::RefuseSecretWrites.new(journal:) }

    it "is refused by RefuseSecretWrites, and the file is untouched" do
      key = "sk-ant-api03-#{"A" * 93}AA"
      input = note.merge(change: %(env set: { "ANTHROPIC_API_KEY" => "#{key}" })).transform_keys(&:to_s)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "improvement_write", input:)

      env = guard.call({ effect:, context: nil }) { |inner| inner.merge(result: tool.call(inner[:effect].input)) }

      expect(env.fetch(:result).error?).to be(true)
      expect(env.fetch(:result).content).to include("improvement_write refused").and(not_include(key))
      expect(File.exist?(path)).to be(false)
    end
  end
end
