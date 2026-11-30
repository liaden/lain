# frozen_string_literal: true

require "json"

RSpec.describe Lain::Provider::LlamaServer::StreamAssembler do
  fixtures = Pathname(__dir__).join("../../../fixtures/llama_server")

  def frame(delta: {}, finish: nil, **extra)
    choices = delta.nil? ? [] : [{ "index" => 0, "delta" => delta, "finish_reason" => finish }]
    "data: #{JSON.generate({ "choices" => choices, "model" => "m" }.merge(extra.transform_keys(&:to_s)))}\n\n"
  end

  def tool_frame(index, **function)
    call = { "index" => index, "function" => function }
    call = call.merge("id" => "id#{index}", "type" => "function") if function.key?(:name)
    frame(delta: { "tool_calls" => [call] })
  end

  def fold(bytes, step: nil)
    assembler = described_class.new
    step ? bytes.b.each_char.each_slice(step) { |piece| assembler.feed(piece.join) } : assembler.feed(bytes)
    assembler
  end

  def message_of(body) = body.fetch("choices").first.fetch("message")

  describe "#result" do
    it "folds reasoning and content deltas with the last frames' finish_reason and usage" do
      body = fold(fixtures.join("chat_reasoning_stream.sse").binread).result

      expect(message_of(body)).to include(
        "role" => "assistant",
        "content" => a_string_matching(/\S/),
        "reasoning_content" => a_string_matching(/\S/)
      )
      expect(body["choices"].first["finish_reason"]).to eq("stop")
      expect(body["usage"]).to include("prompt_tokens", "completion_tokens")
    end

    it "keeps the whole of every delta, in order" do
      raw = fixtures.join("chat_reasoning_stream.sse").read
      deltas = raw.scan(/^data: (\{.*\})$/).filter_map { |(json)| JSON.parse(json).dig("choices", 0, "delta") }
      body = fold(raw).result

      expect(message_of(body)["content"]).to eq(deltas.filter_map { |delta| delta["content"] }.join)
      expect(message_of(body)["reasoning_content"]).to eq(deltas.filter_map { |delta| delta["reasoning_content"] }.join)
    end

    it "carries timings and the model from the empty-choices frame" do
      body = fold(fixtures.join("chat_stream.sse").read).result

      expect(body).to include("timings" => include("draft_n"), "model" => start_with("/models/"))
    end

    it "joins streamed tool arguments by index, in index order" do
      stream = tool_frame(1, name: "b", arguments: "{") + tool_frame(0, name: "a", arguments: "{") +
               tool_frame(0, arguments: "\"x\":1") +
               tool_frame(1, arguments: "}") + tool_frame(0, arguments: "}") + frame(finish: "tool_calls")
      calls = message_of(fold(stream).result)["tool_calls"]

      expect(calls.map { |call| call.dig("function", "name") }).to eq(%w[a b])
      expect(calls.map { |call| call["id"] }).to eq(%w[id0 id1])
    end

    it "joins 5 fragments for index 0 and 3 for index 1 whole" do
      zero = ["{", '"k":', '"v', 'w"', "}"]
      one = ['{"n":', " 2", "}"]
      stream = tool_frame(0, name: "a", arguments: zero.first) + tool_frame(1, name: "b", arguments: one.first)
      zero.drop(1).each { |part| stream += tool_frame(0, arguments: part) }
      one.drop(1).each { |part| stream += tool_frame(1, arguments: part) }
      calls = message_of(fold(stream + frame(finish: "tool_calls")).result)["tool_calls"]

      expect(calls.map { |call| call.dig("function", "arguments") }).to eq([zero.join, one.join])
      expect(calls.map { |call| call["type"] }).to eq(%w[function function])
    end

    it "folds the same body from the tool stream fixture whole and 1 byte at a time" do
      raw = fixtures.join("chat_tool_stream.sse").binread

      expect(fold(raw, step: 1).result).to eq(fold(raw).result)
    end

    it "parses the fixture's tool arguments as JSON once joined" do
      calls = message_of(fold(fixtures.join("chat_tool_stream.sse").read).result)["tool_calls"]

      expect(JSON.parse(calls.first.dig("function", "arguments"))).to be_a(Hash)
      expect(calls.first).to include("id" => a_string_matching(/\S/))
    end

    it "folds every fixture fed 1 byte at a time to the whole-feed body" do
      %w[chat_stream.sse chat_tool_stream.sse chat_reasoning_stream.sse].each do |name|
        raw = fixtures.join(name).binread

        expect(fold(raw, step: 1).result).to eq(fold(raw).result), name
      end
    end

    # A 1-byte feed makes every position a read boundary, but only a 2-chunk split puts a
    # whole prefix in one chunk; the 2 large fixtures stride because each position re-parses them.
    it "folds the tool fixture split in 2 at every byte position, and the others at a stride" do
      {
        "chat_tool_stream.sse" => 1, "chat_stream.sse" => 211, "chat_reasoning_stream.sse" => 211
      }.each do |name, stride|
        raw = fixtures.join(name).binread
        whole = fold(raw).result
        (0..raw.bytesize).step(stride) do |at|
          split = described_class.new.feed(raw.byteslice(0, at)).feed(raw.byteslice(at..))
          expect(split.result).to eq(whole), "#{name} split at #{at}"
        end
      end
    end

    it "keeps a multibyte codepoint cut across chunks" do
      raw = frame(delta: { "content" => "café" }) + frame(finish: "stop")
      cut = raw.b.index("\xC3".b) + 1

      body = described_class.new.feed(raw.byteslice(0, cut)).feed(raw.byteslice(cut..)).result

      expect(message_of(body)["content"]).to eq("café")
    end

    it "accepts CRLF line ends, comments and fields other than data" do
      raw = ": keepalive\r\nevent: x\r\n#{frame(delta: { "content" => "hi" }).gsub("\n", "\r\n")}"

      expect(message_of(fold(raw).result)["content"]).to eq("hi")
    end

    it "takes a final frame that arrived without its newline" do
      last = JSON.generate({ "choices" => [{ "delta" => {}, "finish_reason" => "stop" }] })
      raw = "#{frame(delta: { "content" => "hi" })}data: #{last}"

      expect(fold(raw).result["choices"].first["finish_reason"]).to eq("stop")
    end

    it "raises JSON::ParserError for a data line that is not JSON" do
      expect { described_class.new.feed("data: {not json\n\n").result }.to raise_error(JSON::ParserError)
    end

    it "raises the provider error with the message of an error frame" do
      error = JSON.parse(fixtures.join("error_window_exceeded.json").read)
      assembler = described_class.new

      expect { assembler.feed("data: #{JSON.generate(error)}\n\n") }
        .to raise_error(Lain::Provider::HTTP::Error, /exceeds the available context size/)
    end

    it "refuses a line that never ends past the buffer bound" do
      assembler = described_class.new

      expect { assembler.feed("data: #{"x" * (described_class::MAX_PENDING_BYTES + 1)}") }
        .to raise_error(Lain::Provider::HTTP::Error, /line/)
    end

    it "refuses accumulated text past the bound" do
      stub_const("#{described_class}::MAX_ACCUMULATED_BYTES", 10)
      assembler = described_class.new

      expect { assembler.feed(frame(delta: { "content" => "x" * 11 })) }
        .to raise_error(Lain::Provider::HTTP::Error, /exceeds/)
    end
  end

  describe "an untrusted peer's frames" do
    def data(payload) = "data: #{payload.is_a?(String) ? payload : JSON.generate(payload)}\n\n"

    def choice(delta: {}, **rest)
      { "choices" => [{ "index" => 0, "delta" => delta, "finish_reason" => nil }.merge(rest)] }
    end

    def call_frame(**call) = data(choice(delta: { "tool_calls" => [call] }))

    let(:whole) { frame(delta: { "content" => "ok" }) + frame(finish: "stop", usage: { "prompt_tokens" => 1 }) }

    with_call = ->(call) { { "choices" => [{ "delta" => { "tool_calls" => [call] } }] } }

    refused = {
      "a number" => "5",
      "an array" => "[]",
      "null" => "null",
      "a string" => '"text"',
      "a boolean" => "true",
      "choices a string" => { "choices" => "x" },
      "choices a hash" => { "choices" => {} },
      "choice a number" => { "choices" => [5] },
      "choice null" => { "choices" => [nil] },
      "delta a string" => { "choices" => [{ "delta" => "x" }] },
      "delta an array" => { "choices" => [{ "delta" => [] }] },
      "tool_calls a string" => { "choices" => [{ "delta" => { "tool_calls" => "x" } }] },
      "tool_calls a hash" => { "choices" => [{ "delta" => { "tool_calls" => {} } }] },
      "a call a number" => { "choices" => [{ "delta" => { "tool_calls" => [5] } }] },
      "function a string" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => 0,
                                                                               "function" => "f" }] } }] },
      "content a hash" => { "choices" => [{ "delta" => { "content" => { "a" => 1 } } }] },
      "content a number" => { "choices" => [{ "delta" => { "content" => 5 } }] },
      "reasoning an array" => { "choices" => [{ "delta" => { "reasoning_content" => [1] } }] },
      "finish_reason a number" => { "choices" => [{ "delta" => {}, "finish_reason" => 5 }] },
      "name a number" => with_call.call("index" => 0, "function" => { "name" => 5 }),
      "arguments a hash" => with_call.call("index" => 0, "function" => { "arguments" => {} }),
      "id a number" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => 0, "id" => 5 }] } }] },
      "index a string" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => "0" }] } }] },
      "index negative" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => -1 }] } }] },
      "index a float" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => 1.5 }] } }] },
      "index a boolean" => { "choices" => [{ "delta" => { "tool_calls" => [{ "index" => true }] } }] },
      "index huge" => '{"choices":[{"delta":{"tool_calls":[{"index":1000000000000000000000000000000}]}}]}',
      "an error frame" => { "error" => { "message" => "boom" } },
      "an error that is a string" => { "error" => "boom" }
    }

    refused.each do |label, payload|
      it "refuses #{label} as a provider error, and a reset assembler then reads a whole stream clean" do
        assembler = described_class.new.feed(frame(delta: { "content" => "stale" }))

        expect { assembler.feed(data(payload)) }.to raise_error(Lain::Provider::HTTP::Error)
        expect(assembler.reset.feed(whole).result).to eq(fold(whole).result)
      end
    end

    it "refuses bytes that are not UTF-8 in a data line" do
      assembler = described_class.new.feed(frame(delta: { "content" => "stale" }))

      expect { assembler.feed("data: {\"choices\":[],\"model\":\"\xFF\xFE\"}\n\n") }
        .to raise_error(Lain::Provider::HTTP::Error, /UTF-8/)
      expect(assembler.reset.feed(whole).result).to eq(fold(whole).result)
    end

    it "refuses bytes that are not UTF-8 in a trailing line read by result" do
      expect { described_class.new.feed("data: \xFF").result }.to raise_error(Lain::Provider::HTTP::Error, /UTF-8/)
    end

    it "refuses nesting past the parser's default as JSON::ParserError, and a reset reads clean" do
      deep = "#{"[" * 101}#{"]" * 101}"
      assembler = described_class.new

      expect { assembler.feed(data("{\"choices\":[],\"x\":#{deep}}")) }.to raise_error(JSON::ParserError)
      expect(assembler.reset.feed(whole).result).to eq(fold(whole).result)
    end

    it "refuses a call index that is not an Integer from 0 below the call bound" do
      expect { described_class.new.feed(call_frame(index: described_class::MAX_TOOL_CALLS)) }
        .to raise_error(Lain::Provider::HTTP::Error, /index/)
    end

    it "refuses a second type of index after a first, instead of failing to sort" do
      assembler = described_class.new.feed(call_frame(index: 0, id: "a"))

      expect { assembler.feed(call_frame(index: "1", id: "b")) }.to raise_error(Lain::Provider::HTTP::Error)
    end

    it "bounds the number of calls by the index range, though a frame with nothing in it is free" do
      stub_const("#{described_class}::MAX_TOOL_CALLS", 3)
      assembler = described_class.new
      3.times { |at| assembler.feed(call_frame(index: at)) }
      1000.times { assembler.feed(data(choice)) }

      expect { assembler.feed(call_frame(index: 3)) }.to raise_error(Lain::Provider::HTTP::Error, /index/)
      expect(assembler.truncation).to include(tool_calls: 3, frames: be > 1000)
    end

    it "folds a call with no index by position: an id opens the next call, a bare fragment extends the last" do
      raw = call_frame(id: "a", function: { name: "f", arguments: "{" }) + call_frame(function: { arguments: "}" }) +
            call_frame(id: "b", function: { name: "g", arguments: "[]" })
      calls = message_of(fold(raw).result)["tool_calls"]

      expect(calls.map { |call| call.dig("function", "arguments") }).to eq(["{}", "[]"])
      expect(calls.map { |call| call["id"] }).to eq(%w[a b])
    end

    it "counts tool call arguments in the accumulated bytes" do
      stub_const("#{described_class}::MAX_ACCUMULATED_BYTES", 10)

      expect { described_class.new.feed(call_frame(index: 0, function: { arguments: "a" * 11 })) }
        .to raise_error(Lain::Provider::HTTP::Error, /exceeds/)
    end

    it "keeps the first type and refuses a different later one" do
      assembler = described_class.new.feed(call_frame(index: 0, type: "function"))

      expect { assembler.feed(call_frame(index: 0, type: "other")) }.to raise_error(Lain::Provider::HTTP::Error, /type/)
      expect(message_of(fold(call_frame(index: 0, type: "custom")).result)["tool_calls"].first["type"]).to eq("custom")
    end

    it "says what an error frame said, whatever its shape" do
      expect { described_class.new.feed(data("error" => "boom")) }.to raise_error(Lain::Provider::HTTP::Error, "boom")
      expect { described_class.new.feed(data("error" => { "message" => "bad" })) }
        .to raise_error(Lain::Provider::HTTP::Error, "bad")
      expect { described_class.new.feed(data("error" => { "code" => 5 })) }
        .to raise_error(Lain::Provider::HTTP::Error, /code/)
    end

    it "reads a stream after a reset that followed [DONE]" do
      assembler = described_class.new.feed("#{whole}data: [DONE]\n\n")

      expect(assembler.reset.feed(whole).result).to eq(fold(whole).result)
    end

    it "reads the same truncation before result for a finish frame cut without its newline" do
      last = JSON.generate({ "choices" => [{ "delta" => {}, "finish_reason" => "stop" }], "usage" => { "a" => 1 } })
      assembler = described_class.new.feed("data: #{last}")

      expect(assembler.truncation).to be_nil
    end

    it "reads lines fed after a trailing line was flushed by result" do
      line = frame(delta: { "content" => "a" * 40 })
      assembler = described_class.new.feed(line.chomp.chomp)
      assembler.result

      expect(assembler.feed(frame(delta: { "content" => "b" }) * 2).result.dig("choices", 0, "message", "content"))
        .to eq("#{"a" * 40}bb")
    end

    it "counts a call's id and name in the accumulated bytes" do
      stub_const("#{described_class}::MAX_ACCUMULATED_BYTES", 10)

      expect { described_class.new.feed(call_frame(index: 0, id: "i" * 11)) }.to raise_error(Lain::Provider::HTTP::Error)
      expect { described_class.new.feed(call_frame(index: 0, function: { name: "n" * 11 })) }
        .to raise_error(Lain::Provider::HTTP::Error)
    end

    it "keeps the first id and name and refuses a later one that differs" do
      assembler = described_class.new.feed(call_frame(index: 0, id: "a", function: { name: "f" }))

      expect { assembler.feed(call_frame(index: 0, id: "b")) }.to raise_error(Lain::Provider::HTTP::Error, /id/)
      expect do
        assembler.feed(call_frame(index: 0, function: { name: "g" }))
      end.to raise_error(Lain::Provider::HTTP::Error, /name/)
    end

    it "takes a repeat of the same id and name without counting it twice" do
      assembler = described_class.new
      2.times { assembler.feed(call_frame(index: 0, id: "a", function: { name: "f", arguments: "x" })) }
      call = message_of(assembler.result)["tool_calls"].first

      expect(call).to include("id" => "a")
      expect(call["function"]).to eq("name" => "f", "arguments" => "xx")
    end

    it "ignores every frame after [DONE]" do
      raw = whole + "data: [DONE]\n\n#{frame(delta: { "content" => "late" })}"

      expect(message_of(fold(raw).result)["content"]).to eq("ok")
    end

    it "keeps an envelope field only when it has the right type" do
      raw = data(choice.merge("model" => 5, "id" => 6, "created" => "x", "usage" => "u", "timings" => [1]))

      expect(fold(raw).result).to include("model" => nil, "id" => nil, "created" => nil, "usage" => nil,
                                          "timings" => nil)
    end

    it "keeps the envelope fields of the right type" do
      raw = data(choice.merge("model" => "m", "id" => "i", "created" => 7, "usage" => { "a" => 1 },
                              "timings" => { "b" => 2 }))

      expect(fold(raw).result).to include("model" => "m", "id" => "i", "created" => 7,
                                          "usage" => { "a" => 1 }, "timings" => { "b" => 2 })
    end
  end

  describe "the cost of a chunk holding many lines" do
    let(:whole) { frame(delta: { "content" => "ok" }) + frame(finish: "stop", usage: { "prompt_tokens" => 1 }) }

    # Counted, not timed: a cut of the consumed prefix per line is what made a big chunk quadratic.
    let(:counting_buffer) do
      Class.new(String) do
        attr_reader :cuts

        def slice!(*)
          @cuts = cuts.to_i + 1
          super
        end
      end
    end

    def counted(assembler)
      assembler.instance_variable_set(:@buffer, counting_buffer.new("".b))
      assembler
    end

    it "cuts the consumed prefix once per feed, however many lines it held" do
      assembler = counted(described_class.new)

      assembler.feed(frame(delta: { "content" => "a" }) * 500)

      expect(assembler.instance_variable_get(:@buffer).cuts).to eq(1)
      expect(message_of(assembler.result)["content"]).to eq("a" * 500)
    end

    it "cuts once when a line raises, and does not ingest the consumed lines again" do
      assembler = counted(described_class.new)
      chunk = [frame(delta: { "content" => "a" }) * 3, "data: 5\n\n", frame(delta: { "content" => "b" })].join

      expect { assembler.feed(chunk) }.to raise_error(Lain::Provider::HTTP::Error)
      expect(assembler.instance_variable_get(:@buffer).cuts).to eq(1)
      assembler.feed(frame(delta: { "content" => "c" }))

      expect(message_of(assembler.result)["content"]).to eq("aaabc")
    end

    it "rescans the lines left behind a raising one, whatever the cursor stood at before the feed" do
      head = %(data: {"choices":[{"delta":{"content":"#{"a" * 60}"}}],"model":"m)
      short = frame(delta: { "content" => "b" })
      assembler = described_class.new.feed(head)

      expect { assembler.feed("\"}\n\ndata: 5\n\n#{short}") }.to raise_error(Lain::Provider::HTTP::Error)
      assembler.feed(short)

      expect(message_of(assembler.result)["content"]).to eq("#{"a" * 60}bb")
    end

    it "reads a whole stream clean after a raise in the middle of a chunk and a reset" do
      assembler = described_class.new
      expect { assembler.feed([frame(delta: { "content" => "a" }), "data: 5\n\n", whole].join) }
        .to raise_error(Lain::Provider::HTTP::Error)

      expect(assembler.reset.feed(whole).result).to eq(fold(whole).result)
    end

    it "keeps a partial line across feeds that held complete ones" do
      raw = frame(delta: { "content" => "ab" }) + frame(delta: { "content" => "cd" })
      cut = raw.bytesize - 7
      assembler = described_class.new.feed(raw.byteslice(0, cut)).feed(raw.byteslice(cut..))

      expect(message_of(assembler.result)["content"]).to eq("abcd")
    end
  end

  describe "#truncation" do
    it "answers nil for a stream that finished with its usage" do
      expect(fold(fixtures.join("chat_stream.sse").read).truncation).to be_nil
    end

    it "names the kind, frames and tool calls of a stream cut before its finish frame" do
      raw = fixtures.join("chat_tool_stream.sse").read
      cut = raw[0, raw.index('"finish_reason":"tool_calls"')]
      assembler = fold(cut[0, cut.rindex("data: ")])

      expect(assembler.truncation).to include(kind: :unterminated, tool_calls: 1, frames: be >= 2)
      expect(assembler.result["choices"].first["finish_reason"]).to be_nil
    end

    it "says counts_absent when the finish arrived without usage" do
      expect(fold(frame(delta: { "content" => "a" }, finish: "stop")).truncation).to include(kind: :counts_absent)
    end

    it "reads the same before and after result" do
      assembler = fold(frame(delta: { "content" => "a" }))
      before = assembler.truncation
      assembler.result

      expect(assembler.truncation).to eq(before)
    end
  end

  describe "#reset" do
    it "leaves a retried attempt out of the whole stream's body" do
      raw = fixtures.join("chat_reasoning_stream.sse").binread
      assembler = described_class.new.feed(raw.byteslice(0, raw.bytesize / 2))

      expect(assembler.reset.feed(raw).result).to eq(fold(raw).result)
    end

    it "clears content, reasoning, tool calls and metadata of the abandoned attempt" do
      partial = frame(delta: { "content" => "old" }) + frame(delta: { "reasoning_content" => "old" }) +
                tool_frame(0, name: "stale", arguments: "{") + frame(finish: "stop", usage: { "prompt_tokens" => 1 })
      fresh = frame(delta: { "content" => "new" }) + frame(finish: "stop")

      expect(described_class.new.feed(partial).reset.feed(fresh).result).to eq(fold(fresh).result)
    end

    it "clears a half-fed line" do
      assembler = described_class.new.feed("data: {\"choi")

      body = assembler.reset.feed(frame(delta: { "content" => "ok" })).result

      expect(message_of(body)["content"]).to eq("ok")
    end
  end
end
