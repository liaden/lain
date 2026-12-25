# frozen_string_literal: true

# Ollama's failure mode is silence: HTTP 200, `done_reason: "stop"`, and a
# message whose every speaking field is blank -- which the wire calls an
# ordinary end of turn and nothing above the provider can tell from one. So the
# decoder that knows this model family reads it as a typed outcome: a record
# carrying the evidence, and a stop reason that fails the turn.
#
# Driven through the mixin rather than through {Lain::Provider::Ollama}, the way
# {Lain::Provider::Ollama::Encoding} is: the round trip, the retry ladder and the
# path-parity assertions belong to the class, and none of them is what these
# examples are about.
RSpec.describe Lain::Provider::Ollama::Decoding do
  # The journal is handed to each decode rather than read off the includer, so
  # an includer with no journal of its own can decode -- an Array is the whole
  # of the `#<<` the decoder sends.
  def decoder = Class.new { include Lain::Provider::Ollama::Decoding }.new

  def decode(body, journal = [], ceiling = nil)
    decoder.send(:build_response, body, ceiling, journal)
  end

  def body(done_reason: "stop", **message)
    { "model" => "qwen3:4b", "done" => true, "done_reason" => done_reason,
      "message" => { "role" => "assistant" }.merge(message.transform_keys(&:to_s)),
      "prompt_eval_count" => 11, "eval_count" => 0 }
  end

  def records(body)
    journal = []
    decode(body, journal)
    journal
  end

  describe "a reply that says nothing at all" do
    it "reads as malformed rather than as a finished turn" do
      expect(decode(body(content: ""))).to stop_with(Lain::StopReason::MALFORMED)
    end

    it "journals an empty_answer record naming the model that produced it" do
      expect(records(body(content: ""))).to eq(
        [Lain::Telemetry::MalformedResponse.new(kind: :empty_answer, model: "qwen3:4b")]
      )
    end

    # The stop reason is what fails the turn and the record is what a human
    # checks the reading against, so a truncated reply owes BOTH: the wire's own
    # `:max_tokens` survives, which is how a caller tells a spent ceiling from a
    # model that chose to stop, and the silence is still on the record.
    it "keeps the wire's :max_tokens for a truncated reply, and records the silence anyway" do
      truncated = body(content: "", done_reason: "length")

      expect(decode(truncated)).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(records(truncated).map(&:kind)).to eq([:empty_answer])
    end

    # `String#strip` and byte-equality both call U+00A0 content, and it is
    # exactly what a model spends its budget thinking and then emits. Blankness
    # is the one definition of "nothing at all" in this codebase.
    it "counts a single non-breaking space as nothing, not as a text block" do
      response = decode(body(content: " "))

      expect(response.content).to be_empty
      expect(response).to stop_with(Lain::StopReason::MALFORMED)
    end
  end

  # Three controls, because a reading that fires on an ordinary turn costs more
  # than the silence it was built to catch: the run lands in `:failed`.
  describe "a reply that says something" do
    it "leaves an honest :end_turn, and journals nothing, for a text answer" do
      answer = body(content: "Start with the Gemfile.")

      expect(decode(answer)).to stop_with(Lain::StopReason::END_TURN)
      expect(records(answer)).to be_empty
    end

    it "leaves a tool call alone even when it carries no text" do
      called = body(content: "", tool_calls: [{ "function" => { "name" => "bash", "arguments" => {} } }])

      expect(decode(called)).to stop_with(Lain::StopReason::TOOL_USE)
      expect(records(called)).to be_empty
    end

    # A model that reasons and then answers with nothing has still said nothing;
    # a model whose whole turn is its reasoning has spoken through the field
    # ollama gives it, and the thinking block reaches the Timeline.
    it "leaves a turn whose only speech is its thinking alone" do
      thought = body(content: "", thinking: "weighing the options")

      expect(decode(thought)).to stop_with(Lain::StopReason::END_TURN)
      expect(records(thought)).to be_empty
    end
  end

  describe "a tool call cut off by the token ceiling" do
    let(:cut) { "<tool_call>\n<function=list_files" }
    let(:truncated) { body(content: "Checking.\n#{cut}", done_reason: "length") }

    it "keeps max_tokens and drops the cut tail from the text" do
      response = decode(truncated)

      expect(response).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(response.text).to eq("Checking.")
    end

    it "journals one cut_tool_call record quoting the tail" do
      expect(records(truncated)).to eq(
        [Lain::Telemetry::MalformedResponse.new(kind: :cut_tool_call, model: "qwen3:4b", excerpt: cut)]
      )
    end

    it "leaves ordinary prose at the ceiling whole and unrecorded" do
      prose = body(content: "Start with the Gemfile and then", done_reason: "length")

      expect(decode(prose).text).to eq("Start with the Gemfile and then")
      expect(records(prose)).to be_empty
    end

    it "leaves a function= quoted mid-sentence at the ceiling as prose" do
      quoted = body(content: "see <function= syntax", done_reason: "length")

      expect(decode(quoted).text).to eq("see <function= syntax")
      expect(records(quoted)).to be_empty
    end

    it "records a cut that opens at the start of the text, with nothing kept" do
      bare = body(content: cut, done_reason: "length")
      response = decode(bare)

      expect(response.content).to be_empty
      expect(response).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(records(bare).map(&:kind)).to eq([:cut_tool_call])
    end

    it "records the cut envelope that follows a closed one" do
      closed = "<tool_call>\n<function=bash>\n</function>\n</tool_call>\nthen\n#{cut}"
      two = body(content: closed, done_reason: "length")

      expect(records(two).map(&:excerpt)).to eq([cut])
    end

    it "strips a cut that follows complete calls, and reads the length cut rather than a tool turn" do
      calls = %w[read_file grep glob].map { |name| { "function" => { "name" => name, "arguments" => {} } } }
      after_calls = body(content: "Reading.\n<tool_call>\n<function=bash", tool_calls: calls, done_reason: "length")
      response = decode(after_calls)

      expect(response).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(response.text).to eq("Reading.")
      expect(records(after_calls).map(&:kind)).to eq([:cut_tool_call])
    end
  end

  describe "a length cut that holds complete tool calls" do
    let(:calls) { %w[bash bash bash].map { |name| { "function" => { "name" => name, "arguments" => {} } } } }

    def cut_body(eval_count)
      body(content: "", tool_calls: calls, done_reason: "length").merge("eval_count" => eval_count)
    end

    it "is a context_full stop below the ceiling, so no call runs" do
      expect(decode(cut_body(40), [], 64)).to stop_with(Lain::StopReason::CONTEXT_FULL)
    end

    it "is a max_tokens stop at the ceiling" do
      expect(decode(cut_body(64), [], 64)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "leaves a finished tool turn a tool turn" do
      two = calls.first(2)
      expect(decode(body(content: "", tool_calls: two, done_reason: "stop"), [], 64))
        .to stop_with(Lain::StopReason::TOOL_USE)
    end
  end

  describe "a reply no Timeline could carry" do
    def call(name: "bash", arguments: {}, **rest)
      { "function" => { "name" => name, "arguments" => arguments } }.merge(rest.transform_keys(&:to_s))
    end

    def malformed_kind(*calls) = decode(body(content: "", tool_calls: calls)).malformed

    it "makes a non-finite number in the arguments malformed, and runs no call" do
      response = decode(body(content: "", tool_calls: [call(arguments: { "n" => [Float::NAN] })]))

      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect([response.malformed, response.tool_uses]).to eq([:unparsable_tool_arguments, []])
    end

    it "makes arguments that are invalid UTF-8 malformed" do
      bad = (+"caf\xE9").force_encoding(Encoding::UTF_8)

      expect(malformed_kind(call(arguments: { "text" => bad }))).to eq(:unparsable_tool_arguments)
    end

    it "makes arguments that are a String and not JSON malformed instead of raising" do
      expect(malformed_kind(call(arguments: "{nope"))).to eq(:unparsable_tool_arguments)
    end

    it "makes arguments that parse to something other than an object malformed" do
      expect([malformed_kind(call(arguments: [1])), malformed_kind(call(arguments: nil))])
        .to eq(%i[unparsable_tool_arguments unparsable_tool_arguments])
    end

    it "makes a wire id that is blank or not a String an unusable call" do
      expect([malformed_kind(call(id: "")),
              malformed_kind(call(id: 5))]).to eq(%i[unusable_tool_call unusable_tool_call])
    end

    it "makes a tool name that is invalid UTF-8 an unusable call" do
      expect(malformed_kind(call(name: (+"ba\xFFsh").force_encoding(Encoding::UTF_8)))).to eq(:unusable_tool_call)
    end

    it "makes two calls carrying one wire id malformed, and runs neither" do
      response = decode(body(content: "", tool_calls: [call(id: "x"), call(id: "x")]))

      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect([response.malformed, response.tool_uses]).to eq([:duplicate_tool_call, []])
    end

    it "scrubs text and reasoning that are invalid UTF-8 so the Timeline can carry them" do
      bad = (+"caf\xE9").force_encoding(Encoding::UTF_8)
      response = decode(body(content: bad, thinking: bad, tool_calls: [call]))

      expect(response.content.filter_map { |block| block["text"] || block["thinking"] })
        .to all(eq("caf\uFFFD"))
    end

    it "still reads a clean tool turn as one" do
      expect(decode(body(content: "", tool_calls: [call, call]))).to stop_with(Lain::StopReason::TOOL_USE)
    end
  end

  # A model that stops on its own just after opening a call has written markup
  # no parser will act on, and left in the text it is replayed as speech.
  describe "a bare tool_call opener at a normal stop" do
    let(:trailing) { body(content: "42.\n<tool_call>") }

    it "keeps the answer, drops the opener, and still settles as an answer" do
      response = decode(trailing)

      expect(response.text).to eq("42.")
      expect(response).to stop_with(Lain::StopReason::END_TURN)
    end

    it "journals one bare_tool_call record quoting the opener" do
      expect(records(trailing)).to eq(
        [Lain::Telemetry::MalformedResponse.new(kind: :bare_tool_call, model: "qwen3:4b", excerpt: "<tool_call>")]
      )
    end

    it "drops an opener the model began naming a function in" do
      named = body(content: "Checking.\n<tool_call>\n<function=list_files")

      expect(decode(named).text).to eq("Checking.")
      expect(records(named).map(&:kind)).to eq([:bare_tool_call])
    end

    it "judges silence on what is left, so markup alone is an empty answer" do
      alone = body(content: "<tool_call>")
      response = decode(alone)

      expect(response.content).to be_empty
      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect(response.failure.message).to eq(Lain::Response::Failure::SILENT)
      expect(response.malformed).to eq(:empty_answer)
      expect(records(alone).map(&:kind)).to eq(%i[bare_tool_call empty_answer])
    end

    # The shape QA caught, and most of the leaks the recorded corpus holds.
    it "drops an opener written on the answer's own line" do
      same_line = body(content: "42.<tool_call>")

      expect(decode(same_line).text).to eq("42.")
      expect(records(same_line).map(&:excerpt)).to eq(["<tool_call>"])
    end

    it "drops every opener repeated at the end, under one record" do
      repeated = body(content: "x\n<tool_call>\n<tool_call>")

      expect(decode(repeated).text).to eq("x")
      expect(records(repeated).map(&:kind)).to eq([:bare_tool_call])
    end

    it "drops an envelope begun with arguments and never closed, and records it" do
      unclosed = body(content: "Ok.\n<tool_call>\n<function=bash>\n<parameter=command>\nls")

      expect(decode(unclosed).text).to eq("Ok.")
      expect(records(unclosed)).to eq(
        [Lain::Telemetry::MalformedResponse.new(kind: :bare_tool_call, model: "qwen3:4b",
                                                excerpt: "<tool_call>\n<function=bash>\n<parameter=command>\nls")]
      )
    end

    # Recorded verbatim in shape: the opener on the prose's own line, a hyphenated name.
    it "drops an unclosed envelope opened at the end of a line of prose" do
      mid_line = body(content: "Final assessment:<tool_call>\n<function=qa-answer>\n{\"verdict\": 1}\n</parameter>")

      expect(decode(mid_line).text).to eq("Final assessment:")
      expect(records(mid_line).map(&:kind)).to eq([:bare_tool_call])
    end

    it "drops an envelope that ends at a closed parameter" do
      closed = body(content: "Ok.\n<function=bash>\n<parameter=command>ls</parameter>")

      expect(decode(closed).text).to eq("Ok.")
    end

    # An answer ABOUT the envelope format ends in prose or a fence, never in
    # argument markup, and every word of it is the answer.
    where(:case_name, :prose) do
      [
        ["an example the model talked past",
         "Example:\n<function=bash>\n<parameter=command>ls</parameter>\n\nThat is the format."],
        ["a line-start mention of the opener", "Write the opener as\n<function=name> then arguments, and close it."],
        ["a fenced example", "Example:\n```\n<function=bash>\n<parameter=command>ls\n```\nThat is the format."]
      ]
    end
    with_them do
      it "keeps the whole of it" do
        expect(decode(body(content: prose)).text).to eq(prose)
        expect(records(body(content: prose))).to be_empty
      end
    end

    it "leaves a line-start tool_call tag the model talked past alone" do
      talked_past = body(content: "Calls look like:\n<tool_call>\nand the parser reads them.")

      expect(decode(talked_past).text).to eq("Calls look like:\n<tool_call>\nand the parser reads them.")
      expect(records(talked_past)).to be_empty
    end

    it "leaves a tool_call tag discussed mid-answer alone" do
      discussed = body(content: "Wrap it in a <tool_call> tag and the parser reads it.")

      expect(decode(discussed).text).to eq("Wrap it in a <tool_call> tag and the parser reads it.")
      expect(records(discussed)).to be_empty
    end
  end

  # Left in the text, the envelope is replayed to the model as something it
  # said and teaches it the very shape that failed.
  describe "a tool call written as prose" do
    let(:envelope) { "<tool_call>\n<function=bash>\n<parameter=command>\nls\n</parameter>\n</function>\n</tool_call>" }

    it "withholds the envelope and names the kind on the response" do
      response = decode(body(content: "Listing.\n#{envelope}"))

      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect(response.malformed).to eq(:prose_tool_call)
      expect(response.text).to eq("Listing.")
    end

    it "withholds every opener the envelope was written under" do
      response = decode(body(content: "Listing.\n<tool_call>\n#{envelope}"))

      expect(response.text).to eq("Listing.")
    end

    it "says the call was withheld when the envelope was all the model wrote" do
      response = decode(body(content: envelope))

      expect(response.text).to eq("(a tool call written as text was withheld)")
      expect(response.failure.message).to eq(Lain::Response::Failure::PROSE_CALL)
    end

    it "keeps a text block beside the thinking, so the turn is never thinking alone" do
      response = decode(body(content: envelope, thinking: "I should list the files"))

      expect(response.content.map { |block| block["type"] }).to eq(%w[thinking text])
    end

    it "quotes the envelope it withheld" do
      expect(records(body(content: envelope)).map(&:excerpt)).to all(include("<function=bash>"))
    end
  end

  # The override is keyed on the reason the decode ARRIVES AT, never on the
  # wire string that suggested it. `StopReason.normalize` admits the whole of
  # `KNOWN`, so an ollama-compatible server answering `"end_turn"` or
  # `"stop_sequence"` reaches a reason the loop machine settles as `:done` --
  # and a run reporting success over an `empty_answer` record is the exact
  # failure this decode exists to abolish.
  describe "a done_reason the wire is free to spell any way it likes" do
    where(:spelling) { [["end_turn"], ["stop_sequence"]] }
    with_them do
      it "refuses to settle silence as an answer under that done_reason spelling" do
        silent = body(content: "", done_reason: spelling)

        expect(decode(silent)).to stop_with(Lain::StopReason::MALFORMED)
        expect(records(silent).map(&:kind)).to eq([:empty_answer])
      end

      it "leaves that done_reason spelling alone when the turn actually said something" do
        spoken = body(content: "Start with the Gemfile.", done_reason: spelling)

        expect(decode(spoken)).to stop_with(spelling.to_sym)
        expect(records(spoken)).to be_empty
      end
    end
  end

  # One file, two readings of the same text: the anchor that decides a prose
  # envelope ENDED the turn, and the predicate that decides the turn said
  # nothing. `\s` left them disagreeing about the zero-width set, so a model
  # that closed its envelope and emitted a U+200B was read as having talked
  # past it -- the narrowing firing on exactly the turn it was not for.
  it "still reads an envelope the model closed and then padded with a zero-width character" do
    padded = body(content: "<function=bash>\n<parameter=command>\nls\n</parameter>\n</function>​")

    expect(decode(padded)).to stop_with(Lain::StopReason::MALFORMED)
    expect(records(padded).map(&:kind)).to eq([:prose_tool_call])
  end

  # The other half of the same rule: a reason that already says something a
  # caller can act on keeps saying it. "" is a connection that closed and
  # already fails the turn as `:unknown`, under the diagnostic that names what
  # actually happened; replacing it would trade a cause for a consequence.
  it "leaves an unrecognized done_reason its own :unknown, and still records the silence" do
    closed = body(content: "", done_reason: "")

    expect(decode(closed)).to stop_with(Lain::StopReason::UNKNOWN)
    expect(records(closed).map(&:kind)).to eq([:empty_answer])
  end

  # ollama says `length` for two different cuts: the request's own num_predict
  # spent, or the context window filled (the shift is refused). Only the count
  # tells them apart, and only the provider knows the ceiling it sent.
  describe "a length stop" do
    def cut(eval_count) = body(content: "x", done_reason: "length").merge("eval_count" => eval_count)

    it "is a context_full stop when it fell short of the ceiling" do
      expect(decode(cut(300), [], 1024)).to stop_with(Lain::StopReason::CONTEXT_FULL)
    end

    it "is still max_tokens when the ceiling itself was spent" do
      expect(decode(cut(1024), [], 1024)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "is max_tokens when no count was reported" do
      expect(decode(cut(0), [], 1024)).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "is max_tokens when no ceiling is known" do
      expect(decode(cut(300))).to stop_with(Lain::StopReason::MAX_TOKENS)
    end

    it "is not a window cut on a stop that was not a length" do
      expect(decode(body(content: "x").merge("eval_count" => 5), [], 1024))
        .to stop_with(Lain::StopReason::END_TURN)
    end
  end

  describe "reasoning under another field name, through the provider" do
    def fixture(name) = File.read(File.join(__dir__, "../../../fixtures/ollama/reasoning", name))

    def complete(name, journal: [])
      stub_request(:post, %r{/api/chat})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: fixture(name))
      request = Lain::Request.new(model: "qwen3:4b", max_tokens: 64, stream: false,
                                  messages: [{ role: "user", content: "hi" }])
      Lain::Provider::Ollama.new(config: zero_retry_config, journal:).complete(request)
    end

    it "decodes reasoning_content as a thinking block before the text" do
      expect(complete("reasoning_content.json").content).to eq(
        [{ "type" => "thinking", "thinking" => "let me think" }, { "type" => "text", "text" => "42" }]
      )
    end

    it "skips a blank thinking field for a real reasoning_content" do
      response = decode(body(content: "", thinking: "", reasoning_content: "real"))

      expect(response.content).to eq([{ "type" => "thinking", "thinking" => "real" }])
    end

    it "treats a whitespace-only field as absent" do
      response = decode(body(content: "ok", thinking: " \n ", reasoning: "real"))

      expect(response.content.first).to eq({ "type" => "thinking", "thinking" => "real" })
    end

    it "prefers thinking when 2 fields are set" do
      response = decode(body(content: "ok", thinking: "first", reasoning: "second"))

      expect(response.content.first).to eq({ "type" => "thinking", "thinking" => "first" })
    end

    it "does not call a turn whose only speech is reasoning an empty answer" do
      journal = []
      response = complete("reasoning_only.json", journal:)

      expect(journal.grep(Lain::Telemetry::MalformedResponse)).to be_empty
      expect(response.content).to eq([{ "type" => "thinking", "thinking" => "x" }])
      expect(response).to stop_with(Lain::StopReason::END_TURN)
    end

    it "fails reasoning that spent max_tokens as max_tokens and keeps the thinking" do
      response = complete("spent_on_thinking.json")

      expect(response).to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(response.content).to eq([{ "type" => "thinking", "thinking" => "still weighing the options" }])
    end
  end

  describe "usage, with the prompt cache's share of the prompt" do
    def usage_of(**counts) = decode(body(content: "hi").merge(counts.transform_keys(&:to_s))).usage

    it "splits a warm prompt into fresh input and cache reads that sum to the prompt" do
      usage = usage_of(prompt_eval_count: 7353, prompt_eval_cached_count: 6998)

      expect([usage.input_tokens, usage.cache_read_input_tokens, usage.total_input_tokens]).to eq([355, 6998, 7353])
    end

    it "reads a frame with no cached count as all fresh input" do
      usage = usage_of(prompt_eval_count: 7353)

      expect([usage.input_tokens, usage.cache_read_input_tokens]).to eq([7353, 0])
    end

    it "never reports a negative input when the cached count exceeds the prompt" do
      expect(usage_of(prompt_eval_count: 10, prompt_eval_cached_count: 12).input_tokens).to eq(0)
    end
  end
end
