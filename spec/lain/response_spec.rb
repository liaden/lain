# frozen_string_literal: true

RSpec.describe Lain::Response do
  subject(:response) { described_class.new(content: blocks, stop_reason: :tool_use) }

  let(:blocks) do
    [
      { "type" => "thinking", "thinking" => "hmm" },
      { "type" => "text", "text" => "let me look" },
      { "type" => "tool_use", "id" => "tu_1", "name" => "read_file", "input" => { "path" => "a.rb" } }
    ]
  end

  it "is frozen" do
    expect(response).to be_deeply_frozen
  end

  # Correctness gate 1: the FULL block list is what gets appended to the
  # Timeline. Extracting only text and discarding thinking or tool_use corrupts
  # the very next turn.
  it "retains thinking and tool_use blocks, not just text" do
    expect(response.content.map { |b| b["type"] }).to eq(%w[thinking text tool_use])
  end

  it "defaults usage to the monoid identity" do
    expect(described_class.new(content: [], stop_reason: :end_turn).usage).to eq(Lain::Usage.zero)
  end

  describe "#tool_uses" do
    it "returns only tool_use blocks" do
      expect(response.tool_uses.map { |b| b["name"] }).to eq(["read_file"])
    end

    # Nothing above the Provider should have to know that Anthropic's streaming
    # path hands back `input` as a raw JSON String.
    it "exposes input as a parsed Hash" do
      expect(response.tool_uses.first["input"]).to eq({ "path" => "a.rb" })
    end

    it "is empty when there are none" do
      expect(described_class.new(content: [], stop_reason: :end_turn).tool_uses).to eq([])
    end

    # The lens is a VIEW: named readers for the runner, Hash-duck reads for
    # everyone else, and the underlying block hash untouched.
    it "hands back ToolUse lenses over the raw blocks" do
      use = response.tool_uses.first

      expect(use).to be_a(Lain::Response::ToolUse)
      expect(use.id).to eq("tu_1")
      expect(use.to_h).to be(response.content.last)
    end
  end

  it "answers tool_use?" do
    expect(response).to be_tool_use
    expect(described_class.new(content: [], stop_reason: :end_turn)).not_to be_tool_use
  end

  describe "#text" do
    it "concatenates text blocks only" do
      expect(response.text).to eq("let me look")
    end

    it "is empty when the model only thought and called a tool" do
      quiet = described_class.new(content: [blocks.first, blocks.last], stop_reason: :tool_use)
      expect(quiet.text).to eq("")
    end
  end

  describe "#held_text" do
    it "is the last block of a held turn, which the human has not yet been shown" do
      held = described_class.new(content: [{ "type" => "text", "text" => "submitted" },
                                           { "type" => "text", "text" => "\n\n" },
                                           { "type" => "text", "text" => "wait for me" }], stop_reason: :held)

      expect(held.held_text).to eq("wait for me")
    end

    it "is empty for any other stop" do
      expect(described_class.new(content: [{ "type" => "text", "text" => "hi" }], stop_reason: :end_turn).held_text)
        .to eq("")
    end
  end

  describe "stop_details" do
    def refused(details) = described_class.new(content: [], stop_reason: :refusal, stop_details: details)

    let(:details) { { "type" => "refusal", "category" => "cyber", "explanation" => "no" } }

    it "is a frozen hash on a refusal, and the response stays shareable" do
      response = refused(details)

      expect(response.stop_details).to eq(details).and be_frozen
      expect(Ractor.shareable?(response)).to be(true)
    end

    it "is nil for any other stop, whatever was passed" do
      response = described_class.new(content: [], stop_reason: :end_turn, stop_details: details)

      expect(response.stop_details).to be_nil
      expect(Ractor.shareable?(response)).to be(true)
    end

    it "names the category in the failure message" do
      expect(refused(details).failure.message).to eq("model refused to continue (category: cyber)")
    end

    it "keeps the plain message for a null category or no details" do
      expect(refused({ "type" => "refusal", "category" => nil }).failure.message).to eq("model refused to continue")
      expect(refused(nil).failure.message).to eq("model refused to continue")
    end
  end

  describe "#failure" do
    def stopped(reason, text: "")
      described_class.new(content: [{ "type" => "text", "text" => text }], stop_reason: reason)
    end

    it "is nil for an answer that finished or is still mid-loop" do
      failures = %i[end_turn stop_sequence tool_use pause_turn].map { |reason| stopped(reason).failure }

      expect(failures).to all(be_nil)
    end

    it "says a max_tokens stop before finishing, and keeps the text" do
      failure = stopped(:max_tokens, text: "partial").failure

      expect(failure.message).to eq("model hit max_tokens before finishing")
      expect(failure.withholds_text?).to be(false)
    end

    it "names a refusal and an unrecognized wire reason" do
      expect(stopped(:refusal).failure.message).to include("refused")
      expect(stopped("coined_in_2099").failure.message).to include("unrecognized")
    end

    it "withholds the text of a malformed turn and says it was a tool call written as prose" do
      failure = stopped(:malformed, text: "<function=bash>").failure

      expect(failure.withholds_text?).to be(true)
      expect(failure.message).to include("malformed", "written as prose", "malformed_response journal record")
    end

    it "says a malformed turn with no text said nothing at all" do
      expect(stopped(:malformed).failure.message).to include("said nothing at all")
    end

    it "keeps a prose call a prose call when its text was stripped" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :prose_tool_call)

      expect(response.failure.message).to eq(Lain::Response::Failure::PROSE_CALL)
    end

    it "keeps silence silent when the decoder found nothing to name" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :empty_answer)

      expect(response.failure.message).to eq(Lain::Response::Failure::SILENT)
    end

    it "tells the model its call's arguments were not a JSON object" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :unparsable_tool_arguments)

      expect(response.failure.message).to eq(Lain::Response::Failure::BAD_ARGUMENTS)
      expect(response.failure.message).to include("arguments were not a JSON object")
    end

    it "says a duplicated id left no call to run" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :duplicate_tool_call)

      expect(response.failure.message).to eq(Lain::Response::Failure::DUPLICATE_CALL)
    end

    it "says an unusable call is one with no name or id" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :unusable_tool_call)

      expect(response.failure.message).to eq(Lain::Response::Failure::UNUSABLE_CALL)
    end

    it "keeps the arguments reading when the reply also spoke" do
      response = described_class.new(content: [{ "type" => "text", "text" => "hi" }],
                                     stop_reason: :malformed, malformed: :unparsable_tool_arguments)

      expect(response.failure.message).to eq(Lain::Response::Failure::BAD_ARGUMENTS)
    end

    it "reads a malformed reply that said something as a prose call whatever kind the decoder named" do
      response = described_class.new(content: [{ "type" => "text", "text" => "hi" }],
                                     stop_reason: :malformed, malformed: :cut_tool_call)

      expect(response.failure.message).to eq(Lain::Response::Failure::PROSE_CALL)
    end

    it "reports no failure for a finding on a reply that is not malformed" do
      response = described_class.new(content: [], stop_reason: :tool_use, malformed: :cut_tool_call)

      expect(response.failure).to be_nil
    end

    it "stays shareable with a malformed kind" do
      response = described_class.new(content: [], stop_reason: :malformed, malformed: :prose_tool_call)

      expect(response).to be_deeply_frozen
    end

    it "names a truncated stream and points at its journal record, keeping the partial text" do
      failure = stopped(:truncated, text: "The answ").failure

      expect(failure.message).to include("truncated stream", "truncated_stream journal record")
      expect(failure.withholds_text?).to be(false)
    end

    it "names a reply that filled the context window, keeping the text" do
      failure = stopped(:context_full, text: "par").failure

      expect(failure.message).to include("filled the context window")
      expect(failure.message).not_to include("max_tokens")
      expect(failure.withholds_text?).to be(false)
    end

    it "stays deeply frozen" do
      expect(stopped(:malformed).failure).to be_deeply_frozen
    end
  end

  describe "#digest" do
    it "ignores the provider's raw object" do
      a = described_class.new(content: blocks, stop_reason: :tool_use, raw: Object.new)
      b = described_class.new(content: blocks, stop_reason: :tool_use, raw: nil)
      expect(a).to have_same_digest_as(b)
    end

    it "changes with stop_reason" do
      other = described_class.new(content: blocks, stop_reason: :end_turn)
      expect(response).not_to have_same_digest_as(other)
    end
  end

  # The reading lain makes of a wire reply has to survive construction: a
  # Response that rewrote it to :unknown would still fail the turn, under the
  # wrong diagnostic.
  describe "stop_reason admission" do
    it "keeps a malformed reading the provider already typed" do
      expect(described_class.new(content: [], stop_reason: Lain::StopReason::MALFORMED).stop_reason)
        .to eq(:malformed)
    end

    it "reads a wire String spelling malformed as unrecognized, not as lain's own reading" do
      expect(described_class.new(content: [], stop_reason: "malformed").stop_reason).to eq(:unknown)
    end
  end
end
