# frozen_string_literal: true

RSpec.describe Lain::Provider::AnthropicWire do
  # A bare includer: the module is the whole subject, so nothing here needs a
  # transport, a config, or a network. `wire_payload` is the only method that
  # reaches outside the module -- it calls #encode -- so the double supplies it.
  let(:includer) do
    Class.new do
      include Lain::Provider::AnthropicWire

      def initialize(encoded = {})
        @encoded = encoded
      end

      def encode(_request) = @encoded.dup

      # The module's methods are private in every real includer; these are the
      # doors the examples drive them through.
      def wire(request) = wire_payload(request)
      def respond(assembled) = build_response(assembled)
      def backoff(config) = apply_rate_limit_backoff(config)
    end
  end

  let(:request) { Struct.new(:stream, :digest).new(true, "d1") }

  def assembled(content:, usage: {}, id: "msg_1", model: "claude-opus-4-8", stop_reason: "end_turn", stop_details: nil)
    Lain::Provider::Anthropic::StreamAssembler::Assembled.new(id:, model:, stop_reason:, content:, usage:,
                                                              stop_details:)
  end

  describe "the hosted backend includes it" do
    it "is in Provider::Anthropic's ancestry" do
      expect(Lain::Provider::Anthropic.ancestors).to include(described_class)
    end

    # The class reads the constants unqualified from its own body, and that
    # spec's `described_class::RATE_LIMIT_RESET_HEADER` must keep resolving --
    # constant lookup walks ancestors, so the move is invisible.
    it "keeps the reset header resolvable through its includer" do
      expect(Lain::Provider::Anthropic::RATE_LIMIT_RESET_HEADER).to eq(described_class::RATE_LIMIT_RESET_HEADER)
    end

    # Pinned rather than left to the class body: the two hand-written copies of
    # this open question ("which rate-limit header governs backoff") agreed on
    # `anthropic-ratelimit-tokens-reset`, and the collapse into one constant
    # must not quietly pick a different side.
    it "governs backoff by the tokens reset, the header both copies already named" do
      expect(described_class::RATE_LIMIT_RESET_HEADER).to eq("anthropic-ratelimit-tokens-reset")
    end
  end

  # faraday-retry's own parser understands seconds or an RFC2822 date; Anthropic
  # sends RFC3339 resets AND a plain-seconds `retry-after`, so one lambda has to
  # answer both. Neither hand-written copy had a spec on it.
  describe "RESET_HEADER_PARSER" do
    let(:parse) { described_class::RESET_HEADER_PARSER }

    it "reads a bare integer as seconds" do
      expect(parse.call("2")).to eq(2.0)
    end

    it "reads a bare decimal as seconds" do
      expect(parse.call("1.5")).to eq(1.5)
    end

    it "turns an RFC3339 timestamp into seconds from now" do
      expect(parse.call((Time.now + 30).iso8601)).to be_within(2.0).of(30.0)
    end

    # A reset already in the past must never become a negative sleep.
    it "floors a past timestamp at zero rather than going negative" do
      expect(parse.call((Time.now - 60).iso8601)).to eq(0.0)
    end

    it "is nil for an absent header, so faraday-retry falls back to its schedule" do
      expect(parse.call(nil)).to be_nil
      expect(parse.call("")).to be_nil
    end

    it "is nil for an unparseable value rather than raising inside the retry loop" do
      expect(parse.call("whenever")).to be_nil
    end
  end

  describe "#apply_rate_limit_backoff" do
    it "sets both the header name and the parser on the config" do
      config = includer.new.backoff(Lain::Provider::HTTP::Configuration.new)

      expect(config.rate_limit_reset_header).to eq(described_class::RATE_LIMIT_RESET_HEADER)
      expect(config.header_parser_block).to eq(described_class::RESET_HEADER_PARSER)
    end
  end

  describe "#wire_payload" do
    it "rewrites the system_ kwarg to the wire's system and adds the stream flag" do
      payload = includer.new({ model: "m", system_: "be terse" }).wire(request)

      expect(payload).not_to have_key(:system_)
      expect(payload[:system]).to eq("be terse")
      expect(payload[:stream]).to be(true)
    end

    it "leaves a system-less payload without a system key" do
      payload = includer.new({ model: "m" }).wire(request)

      expect(payload).not_to have_key(:system)
      expect(payload[:stream]).to be(true)
    end
  end

  describe "#build_response" do
    it "carries a refusal's stop_details onto the response and its failure message" do
      details = { "type" => "refusal", "category" => "cyber", "explanation" => "no" }

      response = includer.new.respond(assembled(content: [], stop_reason: "refusal", stop_details: details))

      expect(response.stop_details).to eq(details)
      expect(response.failure.message).to eq("model refused to continue (category: cyber)")
    end

    it "has no stop_details when the wire sent null" do
      response = includer.new.respond(assembled(content: [], stop_details: nil))

      expect(response.stop_details).to be_nil
    end

    it "retains every block in order, thinking signatures included" do
      blocks = [{ "type" => "thinking", "thinking" => "...", "signature" => "sig" },
                { "type" => "text", "text" => "hi" }]

      response = includer.new.respond(assembled(content: blocks))

      expect(response.content).to eq(blocks)
      expect(response.id).to eq("msg_1")
      expect(response.stop_reason).to eq(:end_turn)
    end

    it "records the window stop as context_full" do
      blocks = [{ "type" => "text", "text" => "cut" }]

      response = includer.new.respond(assembled(content: blocks, stop_reason: "model_context_window_exceeded"))

      expect(response.stop_reason).to eq(:context_full)
    end

    # Belt-and-suspenders on Response#tool_uses: a String input must never
    # reach the Timeline. Both hand-written copies carried this; the shared one
    # keeps it.
    it "parses a tool_use input that arrived as a JSON String" do
      blocks = [{ "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => '{"path":"a.rb"}' }]

      response = includer.new.respond(assembled(content: blocks))

      expect(response.content.first["input"]).to eq({ "path" => "a.rb" })
    end

    it "leaves an already-parsed tool_use input untouched" do
      blocks = [{ "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => { "path" => "a.rb" } }]

      expect(includer.new.respond(assembled(content: blocks)).content).to eq(blocks)
    end

    it "scrubs invalid UTF-8 in text and thinking to the replacement character" do
      bad = (+"ab\xFFcd").force_encoding(Encoding::UTF_8)
      blocks = [{ "type" => "thinking", "thinking" => bad.dup, "signature" => "sig" },
                { "type" => "text", "text" => bad.dup }]

      response = includer.new.respond(assembled(content: blocks))

      expect(response.content.map { |block| block["text"] || block["thinking"] }).to eq(["ab\uFFFDcd"] * 2)
    end

    describe "every other field a block carries" do
      let(:bad) { (+"ab\xFFcd").force_encoding(Encoding::UTF_8) }

      def swap_bad(value)
        case value
        when :bad then bad.dup
        when Hash then value.transform_values { |item| swap_bad(item) }
        when Array then value.map { |item| swap_bad(item) }
        else value
        end
      end

      def decode(blocks, **extra) = includer.new.respond(assembled(content: blocks, **extra))

      where(:case_name, :block) do
        [
          ["a thinking signature", { "type" => "thinking", "thinking" => "x", "signature" => :bad }],
          ["redacted thinking data", { "type" => "redacted_thinking", "data" => :bad }],
          ["a citation's cited_text", { "type" => "text", "text" => "x", "citations" => [{ "cited_text" => :bad }] }],
          ["a text block's extra field",
           { "type" => "text", "text" => "x", "extra" => { "k" => [:bad] } }]
        ]
      end
      with_them do
        it "repairs invalid UTF-8 in it" do
          repaired = decode([swap_bad(block)]).content

          expect(Lain::Provider::Plain.plain?(repaired)).to be(true)
          expect(repaired.to_s).to include("ab\uFFFDcd")
        end
      end

      it "drops a NaN float in a field outside a tool input" do
        response = decode([{ "type" => "text", "text" => "x", "extra" => Float::NAN }])

        expect(response.content.first["extra"]).to be_nil
      end

      it "repairs the stop_details" do
        response = decode([], stop_reason: "refusal", stop_details: { "explanation" => bad.dup })

        expect(response.stop_details).to eq({ "explanation" => "ab\uFFFDcd" })
      end

      where(:field) { [["name"], ["id"]] }
      with_them do
        it "reads a tool call whose given field is invalid UTF-8 as an unusable call" do
          block = { "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => {}, field => bad.dup }

          response = decode([block], stop_reason: "tool_use")

          expect(response).to have_attributes(stop_reason: :malformed, malformed: :unusable_tool_call)
          expect(response.tool_uses).to be_empty
        end
      end

      it "reads a tool call with no name as an unusable call" do
        response = decode([{ "type" => "tool_use", "id" => "tu_1", "input" => {} }], stop_reason: "tool_use")

        expect(response).to have_attributes(stop_reason: :malformed, malformed: :unusable_tool_call)
      end

      it "keeps max_tokens for a turn cut inside a tool call, with the call dropped" do
        cut = { "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => '{"cmd": "ec' }

        response = decode([{ "type" => "text", "text" => "ok" }, cut], stop_reason: "max_tokens")

        expect(response).to have_attributes(stop_reason: :max_tokens, malformed: nil)
        expect(response.content).to eq([{ "type" => "text", "text" => "ok" }])
      end
    end

    [["a non-finite number", { "n" => Float::INFINITY }],
     ["invalid UTF-8", { "s" => (+"\xFF").force_encoding(Encoding::UTF_8) }],
     ["a non-object", [1]]].each do |label, input|
      it "reads a tool call carrying #{label} as a malformed turn, with no call left on it" do
        blocks = [{ "type" => "text", "text" => "ok" },
                  { "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => input }]

        response = includer.new.respond(assembled(content: blocks, stop_reason: "tool_use"))

        expect(response).to have_attributes(stop_reason: :malformed, malformed: :unparsable_tool_arguments)
        expect(response.tool_uses).to be_empty
      end
    end

    where(:json) { [['{"n":NaN}'], ['{"n":1e999}'], ['{"n":']] }
    with_them do
      it "reads a tool input String of that JSON the same way" do
        blocks = [{ "type" => "tool_use", "id" => "tu_1", "name" => "t", "input" => json }]

        response = includer.new.respond(assembled(content: blocks, stop_reason: "tool_use"))

        expect(response).to have_attributes(stop_reason: :malformed, malformed: :unparsable_tool_arguments)
      end
    end

    it "decodes usage through the one Anthropic-wire decoder" do
      wire = { "input_tokens" => 7, "output_tokens" => 3, "cache_read_input_tokens" => 11 }

      response = includer.new.respond(assembled(content: [], usage: wire))

      expect(response.usage).to eq(Lain::Usage.from_anthropic_wire(wire))
      expect(response.usage.cache_read_input_tokens).to eq(11)
    end
  end
end
