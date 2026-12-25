# frozen_string_literal: true

# Driven through the mixin, the way the Ollama decoding spec is: the round trip
# belongs to the class, and these examples are the readings made of one
# already-assembled chat.completion body.
RSpec.describe Lain::Provider::LlamaServer::Decoding do
  def decoder = Class.new { include Lain::Provider::LlamaServer::Decoding }.new

  def decode(body, ceiling = nil, journal = [])
    decoder.send(:build_response, body, ceiling, journal)
  end

  def fixture(name) = JSON.parse(File.read(File.join(__dir__, "../../../fixtures/llama_server", name)))

  def body(finish_reason: "stop", completion_tokens: 5, cached: 0, **message)
    { "id" => "chatcmpl-x", "model" => "/models/sha256-abc",
      "choices" => [{ "index" => 0, "finish_reason" => finish_reason,
                      "message" => { "role" => "assistant" }.merge(message.transform_keys(&:to_s)) }],
      "usage" => { "completion_tokens" => completion_tokens, "prompt_tokens" => 24,
                   "prompt_tokens_details" => { "cached_tokens" => cached } } }
  end

  def call(arguments, id: "call-1")
    { "type" => "function", "id" => id, "function" => { "name" => "lookup", "arguments" => arguments } }
  end

  describe "a plain answer" do
    subject(:response) { decode(fixture("chat_sync.json"), 300) }

    it "is one text block that ends the turn" do
      expect(response.content.map { _1["type"] }).to eq(%w[text])
      expect(response).to stop_with(Lain::StopReason::END_TURN)
    end

    it "counts the prompt the server counted, keeping the model's blob path as its name" do
      expect(response.usage.total_input_tokens).to eq(24)
      expect(response.usage.output_tokens).to eq(177)
      expect(response.model).to start_with("/models/sha256-")
    end

    it "splits cached prompt tokens out of the input count" do
      usage = decode(body(content: "hi", cached: 10)).usage

      expect([usage.input_tokens, usage.cache_read_input_tokens, usage.total_input_tokens]).to eq([14, 10, 24])
    end
  end

  it "puts reasoning in a thinking block ahead of the text" do
    response = decode(body(content: "answer", reasoning_content: "pondering"))

    expect(response.content).to eq([{ "type" => "thinking", "thinking" => "pondering" },
                                    { "type" => "text", "text" => "answer" }])
  end

  describe "tool calls" do
    it "decodes the fixture's call with the server's id and a parsed Hash" do
      response = decode(fixture("chat_tool_sync.json"))

      expect(response.content).to eq([{ "type" => "tool_use", "id" => "9tSxLCmZAe6x7XqQIEHIEdy6MQMUqUN9",
                                        "name" => "lookup_zorbel_price", "input" => { "market" => "Quillfen" } }])
      expect(response).to stop_with(Lain::StopReason::TOOL_USE)
    end

    it "reads the calls over a finish_reason of stop" do
      expect(decode(body(content: "", tool_calls: [call("{}")]))).to stop_with(Lain::StopReason::TOOL_USE)
    end

    it "keeps a cut turn cut, whatever calls it holds" do
      cut = body(content: "", finish_reason: "length", tool_calls: [call("{}")])

      expect(decode(cut, 5)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "is malformed, raising nothing, when the arguments are not JSON" do
      response = decode(body(content: "", tool_calls: [call("{oops")]))

      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect(response.malformed).to eq(:unparsable_tool_arguments)
      expect(response.raw.dig("choices", 0, "message", "tool_calls", 0, "function", "arguments")).to eq("{oops")
      expect(response.tool_uses).to be_empty
    end
  end

  describe "arguments that are not a JSON object" do
    where(:arguments) { [["5"], ["[1]"], ["null"], ["\"text\""], ["true"]] }
    with_them do
      it "treats those arguments as unparsable, as a String that is not JSON is" do
        response = decode(body(content: "", tool_calls: [call(arguments)]))

        expect(response).to stop_with(Lain::StopReason::MALFORMED)
        expect(response.malformed).to eq(:unparsable_tool_arguments)
        expect(response.tool_uses).to be_empty
      end
    end

    it "treats an Array that is not a String as unparsable" do
      response = decode(body(content: "", tool_calls: [call([1])]))

      expect(response.malformed).to eq(:unparsable_tool_arguments)
    end

    it "takes an object that arrives already parsed" do
      response = decode(body(content: "", tool_calls: [call({ "a" => 1 })]))

      expect(response.tool_uses.map(&:input)).to eq([{ "a" => 1 }])
    end

    it "reads no arguments key, nil and an empty String as no arguments" do
      calls = [call(nil, id: "a"), call("", id: "b"),
               { "id" => "c", "function" => { "name" => "lookup" } }]
      response = decode(body(content: "", tool_calls: calls))

      expect(response.tool_uses.map(&:input)).to eq([{}, {}, {}])
      expect(response).to stop_with(Lain::StopReason::TOOL_USE)
    end
  end

  describe "a body of the wrong shape" do
    # Each of these used to be a NoMethodError or TypeError. A body with no
    # usable choice carries no finish_reason, so it reads as a cut-off turn.
    where(:choices) { [[nil], [[]], [{}], ["x"], [[nil]], [["x"]], [[{}]]] }
    with_them do
      it "reads those choices as a silent turn cut off in transit" do
        journal = []
        response = decode({ "model" => "m", "choices" => choices }, nil, journal)

        expect(response).to stop_with(Lain::StopReason::TRUNCATED)
        expect(response.content).to eq([])
        expect(journal.map(&:kind)).to eq([:empty_answer])
      end
    end

    it "reads a missing choices key the same way" do
      expect(decode({})).to stop_with(Lain::StopReason::TRUNCATED)
    end

    where(:message) { [[nil], ["words"], [[1]]] }
    with_them do
      it "reads that message as no message" do
        shaped = { "choices" => [{ "finish_reason" => "stop", "message" => message }] }

        expect(decode(shaped)).to stop_with(Lain::StopReason::MALFORMED)
      end
    end

    where(:usage) { [[nil], ["x"], [[1]]] }
    with_them do
      it "reads that usage as zero tokens" do
        shaped = body(content: "hi").merge("usage" => usage)

        expect(decode(shaped).usage.total_input_tokens).to eq(0)
      end
    end

    it "reads a finish_reason that is not a String as an unseen reason" do
      expect(decode(body(content: "x", finish_reason: 5))).to stop_with(Lain::StopReason::UNKNOWN)
    end

    it "ignores content that is not text" do
      expect(decode(body(content: ["x"])).content).to eq([])
    end

    it "reads tool_calls that is not an Array as holding no calls" do
      response = decode(body(content: "hi", tool_calls: { "id" => "a" }))

      expect(response.content.map { _1["type"] }).to eq(%w[text])
      expect(response).to stop_with(Lain::StopReason::END_TURN)
    end

    where(:entry) { [[nil], ["x"], [5], [[1]], [{}]] }
    with_them do
      it "makes that entry of tool_calls a malformed turn and no tool_use" do
        response = decode(body(content: "", tool_calls: [entry]))

        expect(response).to stop_with(Lain::StopReason::MALFORMED)
        expect(response.malformed).to eq(:unusable_tool_call)
        expect(response.tool_uses).to be_empty
      end
    end

    where(:entry) do
      [
        [{ "id" => "a" }],
        [{ "id" => "a", "function" => { "name" => "" } }],
        [{ "id" => "a", "function" => { "name" => 5 } }],
        [{ "id" => "a", "function" => "x" }],
        [{ "function" => { "name" => "n" } }],
        [{ "id" => "", "function" => { "name" => "n" } }],
        [{ "id" => 7, "function" => { "name" => "n" } }]
      ]
    end
    with_them do
      it "refuses that call with no usable name or id" do
        response = decode(body(content: "kept", tool_calls: [entry]))

        expect(response).to stop_with(Lain::StopReason::MALFORMED)
        expect(response.malformed).to eq(:unusable_tool_call)
        expect(response.content).to eq([{ "type" => "text", "text" => "kept" }])
      end
    end

    it "leaves every call out when one of them is defective, so none is left unanswered" do
      response = decode(body(content: "", tool_calls: [call("{}", id: "ok"), call("{oops", id: "bad")]))

      expect(response.tool_uses).to be_empty
      expect(response).to stop_with(Lain::StopReason::MALFORMED)
    end
  end

  it "leaves a good call out beside one with no name, so none is left unanswered" do
    nameless = { "id" => "bad", "function" => { "arguments" => "{}" } }

    expect(decode(body(content: "", tool_calls: [call("{}", id: "ok"), nameless])).tool_uses).to be_empty
  end

  it "refuses an already parsed argument of a type the Timeline cannot carry" do
    expect(decode(body(content: "", tool_calls: [call({ "a" => :sym })])).malformed)
      .to eq(:unparsable_tool_arguments)
  end

  it "says that none of the turn's calls were run, whichever defect it was" do
    expect(Lain::Response::Failure::BY_KIND.values).to all(end_with("so none of the turn's calls were run"))
  end

  describe "two calls with one id" do
    let(:duplicated) do
      body(content: "kept", tool_calls: [call("{}", id: "dup"), call("{}", id: "other"), call("{}", id: "dup")])
    end

    it "is a malformed turn that leaves every call of the turn out" do
      response = decode(duplicated)

      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect(response.malformed).to eq(:duplicate_tool_call)
      expect(response.content).to eq([{ "type" => "text", "text" => "kept" }])
      expect(response.failure.message).to eq(Lain::Response::Failure::DUPLICATE_CALL)
    end

    it "still lets a cut win, and a missing finish_reason win over that" do
      cut = duplicated.merge("choices" => [duplicated["choices"][0].merge("finish_reason" => "length")])
      unfinished = duplicated.merge("choices" => [duplicated["choices"][0].merge("finish_reason" => nil)])

      expect(decode(cut, 5)).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(decode(unfinished, 5)).to stop_with(Lain::StopReason::TRUNCATED)
    end

    describe "through the agent" do
      let(:toolset) { CoreGraph.toolset([EchoTool.new]) }

      def agent_over(*responses)
        provider = CoreGraph.provider(*responses)
        [Lain::Agent.new(provider:, toolset:, context: CoreGraph.context), provider]
      end

      def echo_call(id) = { "id" => id, "function" => { "name" => "echo", "arguments" => '{"text":"x"}' } }

      def unanswered_calls(provider)
        provider.last_request.messages.flat_map { |message| Array(message["content"]) }
                .select { |block| block.is_a?(Hash) && block["type"] == "tool_use" }
      end

      it "ends the ask as a failure and sends no unanswered call on the next one" do
        malformed = decode(body(content: "p", tool_calls: [echo_call("d"), echo_call("d")]), 300)
        agent, provider = agent_over(malformed, text_response("fine"))

        first = agent.ask("hi")
        agent.ask("again")

        expect(first.failure.message).to eq(Lain::Response::Failure::DUPLICATE_CALL)
        expect(unanswered_calls(provider)).to be_empty
      end
    end
  end

  describe "counts" do
    def usage_of(fields) = decode(body(content: "hi").merge("usage" => fields)).usage

    [-1, 3.5, "7", nil, [2]].each do |bad|
      it "reads #{bad.inspect} as 0 for each count" do
        usage = usage_of("prompt_tokens" => bad, "completion_tokens" => bad,
                         "prompt_tokens_details" => { "cached_tokens" => bad })

        expect([usage.total_input_tokens, usage.output_tokens, usage.cache_read_input_tokens]).to eq([0, 0, 0])
      end
    end

    it "clamps cached tokens to the prompt, and a negative to none" do
      over = usage_of("prompt_tokens" => 24, "prompt_tokens_details" => { "cached_tokens" => 30 })
      under = usage_of("prompt_tokens" => 24, "prompt_tokens_details" => { "cached_tokens" => -3 })

      expect([over.input_tokens, over.cache_read_input_tokens]).to eq([0, 24])
      expect([under.input_tokens, under.cache_read_input_tokens]).to eq([24, 0])
    end

    it "reads a cut that reports no generated tokens as a spent ceiling, not a full window" do
      cut = body(content: "x", finish_reason: "length", completion_tokens: 0)

      expect(decode(cut, 300)).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(decode(body(content: "x", finish_reason: "length", completion_tokens: -4), 300))
        .to stop_with(Lain::StopReason::MAX_TOKENS)
    end
  end

  describe "numbers that cannot be canonicalized" do
    where(:arguments) { [['{"a":1e999}'], ['{"a":[1,{"b":-1e999}]}']] }
    with_them do
      it "makes those arguments unparsable" do
        response = decode(body(content: "", tool_calls: [call(arguments)]))

        expect(response.malformed).to eq(:unparsable_tool_arguments)
        expect(response).to stop_with(Lain::StopReason::MALFORMED)
      end
    end

    it "makes an already-parsed non-finite Float unparsable, nested or not" do
      [{ "a" => Float::INFINITY }, { "a" => [Float::NAN] }].each do |arguments|
        expect(decode(body(content: "", tool_calls: [call(arguments)])).malformed)
          .to eq(:unparsable_tool_arguments)
      end
    end

    it "makes an already-parsed key that is not a String unparsable" do
      [{ 1 => "a" }, { nil => 1 }, { sym: 1 }, { "a" => { 2 => 3 } }].each do |arguments|
        expect(decode(body(content: "", tool_calls: [call(arguments)])).malformed)
          .to eq(:unparsable_tool_arguments)
      end
    end

    it "keeps finite numbers, nested arrays, booleans and nulls as they came" do
      arguments = '{"a":[1,2.5,{"b":null,"c":true,"d":[false]}]}'

      expect(decode(body(content: "", tool_calls: [call(arguments)])).tool_uses.map(&:input))
        .to eq([{ "a" => [1, 2.5, { "b" => nil, "c" => true, "d" => [false] }] }])
    end

    it "keeps such a body whole in raw without raising" do
      shaped = body(content: "hi").merge("extra" => { "x" => Float::INFINITY })

      expect(decode(shaped).raw).to equal(shaped)
    end
  end

  describe "invalid UTF-8" do
    def bad(text = "a\xFFb") = text.dup.force_encoding("UTF-8")

    it "scrubs text and reasoning with the replacement character" do
      response = decode(body(content: bad, reasoning_content: bad("t\xFF")))

      expect(response.content).to eq([{ "type" => "thinking", "thinking" => "t\uFFFD" },
                                      { "type" => "text", "text" => "a\uFFFDb" }])
    end

    it "reads a finish_reason that is not valid UTF-8 as an unseen reason" do
      expect(decode(body(content: "x", finish_reason: bad("s\xFF")))).to stop_with(Lain::StopReason::UNKNOWN)
    end

    it "scrubs the body's model and id, and journals the scrubbed model" do
      journal = []
      response = decode({ "id" => bad("i\xFF"), "model" => bad("m\xFF"),
                          "choices" => [{ "finish_reason" => "stop", "message" => { "content" => "" } }] },
                        nil, journal)

      expect([response.id, response.model]).to eq(["i\uFFFD", "m\uFFFD"])
      expect(journal.map(&:model)).to eq(["m\uFFFD"])
    end

    it "makes a call with an invalid id or name unusable" do
      id = decode(body(content: "", tool_calls: [call("{}", id: bad("c\xFF"))]))
      name = decode(body(content: "", tool_calls: [{ "id" => "c", "function" => { "name" => bad("n\xFF") } }]))

      expect([id.malformed, name.malformed]).to eq(%i[unusable_tool_call unusable_tool_call])
    end

    it "makes an argument String or key that is invalid unparsable" do
      [{ "a" => bad }, { bad => 1 }, { "a" => [bad] }].each do |arguments|
        expect(decode(body(content: "", tool_calls: [call(arguments)])).malformed)
          .to eq(:unparsable_tool_arguments)
      end
      expect(decode(body(content: "", tool_calls: [call(%({"a":"#{bad}"}))])).malformed)
        .to eq(:unparsable_tool_arguments)
    end
  end

  describe "which reading wins when two compete" do
    it "puts a missing finish_reason above the calls the body holds" do
      expect(decode(body(content: "", finish_reason: nil, tool_calls: [call("{}")])))
        .to stop_with(Lain::StopReason::TRUNCATED)
    end

    it "puts a missing finish_reason above unparsable arguments" do
      expect(decode(body(content: "", finish_reason: nil, tool_calls: [call("{oops")])))
        .to stop_with(Lain::StopReason::TRUNCATED)
    end

    it "puts a spent ceiling above unparsable arguments, which a cut explains" do
      cut = body(content: "", finish_reason: "length", completion_tokens: 5, tool_calls: [call("{oops")])

      expect(decode(cut, 5)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "puts a full window above the calls it holds" do
      cut = body(content: "", finish_reason: "length", completion_tokens: 5, tool_calls: [call("{}")])

      expect(decode(cut, 300)).to stop_with(Lain::StopReason::CONTEXT_FULL)
    end

    it "puts a cut above silence, so a spent ceiling is not called an empty answer" do
      cut = body(content: "", finish_reason: "length", completion_tokens: 5)

      expect(decode(cut, 5)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "puts unparsable arguments above the calls and a finish_reason of stop" do
      expect(decode(body(content: "", tool_calls: [call("{oops")]))).to stop_with(Lain::StopReason::MALFORMED)
    end

    it "puts the calls above a finish_reason the wire never sends for them" do
      expect(decode(body(content: "", finish_reason: "something_new", tool_calls: [call("{}")])))
        .to stop_with(Lain::StopReason::TOOL_USE)
    end

    it "lets silence turn only a settling reason into malformed" do
      expect(decode(body(content: "", finish_reason: "something_new"))).to stop_with(Lain::StopReason::UNKNOWN)
    end

    it "lets silence turn a tool_calls finish_reason with no calls into malformed" do
      expect(decode(body(content: "", finish_reason: "tool_calls"))).to stop_with(Lain::StopReason::UNKNOWN)
    end
  end

  describe "the record a silent turn leaves" do
    it "is exactly one empty_answer record naming the model, and none for a spoken turn" do
      journal = []
      decode(body(content: " "), nil, journal)
      decode(body(content: "hi"), nil, journal)

      expect(journal).to eq([Lain::Telemetry::MalformedResponse.new(kind: :empty_answer, model: "/models/sha256-abc")])
      expect(journal.first.to_h).to include(kind: :empty_answer, model: "/models/sha256-abc", tool_name: nil)
    end

    it "is left even when the turn is cut, so a quiet cut is on the record" do
      journal = []
      decode(body(content: "", finish_reason: "length"), 5, journal)

      expect(journal.map(&:kind)).to eq([:empty_answer])
    end
  end

  describe "a cut generation" do
    it "is a spent ceiling when the tokens generated reach it" do
      expect(decode(fixture("chat_length.json"), 8)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "is a full window when fewer tokens than the ceiling were generated" do
      expect(decode(fixture("chat_length.json"), 300)).to stop_with(Lain::StopReason::CONTEXT_FULL)
    end

    it "is a spent ceiling when no ceiling is known" do
      expect(decode(fixture("chat_length.json"))).to stop_with(Lain::StopReason::MAX_TOKENS)
    end
  end

  it "normalizes a finish_reason it has not seen" do
    expect(decode(body(content: "x", finish_reason: "something_new"))).to stop_with(Lain::StopReason::UNKNOWN)
  end

  it "reads a body with no finish_reason as a turn cut off in transit" do
    expect(decode(body(content: "x", finish_reason: nil))).to stop_with(Lain::StopReason::TRUNCATED)
  end

  describe "an empty answer" do
    it "does not settle, and journals the silence naming the model" do
      journal = []

      expect(decode(body(content: ""), nil, journal)).to stop_with(Lain::StopReason::MALFORMED)
      expect(journal).to eq([Lain::Telemetry::MalformedResponse.new(kind: :empty_answer, model: "/models/sha256-abc")])
    end

    it "is not silent when only reasoning was spoken" do
      expect(decode(body(content: "", reasoning_content: "hm"))).to stop_with(Lain::StopReason::END_TURN)
    end
  end
end
