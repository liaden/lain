# frozen_string_literal: true

require "json"
require "tmpdir"

# Real llama-server round trips, committed as cassettes and replayed offline through the
# REAL Faraday stack, the REAL SSE assembler and the REAL decode path. The sibling of
# spec/lain/provider/ollama_recorded_spec.rb for the patched llama-server.
#
# Recorded against the container `bin/llama-rdna switch` starts, with:
#
#     LAIN_RECORD=llama-server LAIN_LLAMA_SERVER=1 LAIN_SPEC_BUDGET=900 \
#       bundle exec rspec spec/lain/provider/llama_server_recorded_spec.rb -e "<one group>"
#
# Delete a cassette before re-recording it, and take one group at a time: `:new_episodes`
# records only requests the file does not already answer, so a re-recording over a live
# file is a silent no-op. The prompts are short and the token caps small on purpose: the
# model streams its reasoning, one SSE frame per token, and the cassette has to stay
# readable.
#
# WebMock hands a stubbed body back as ONE CHUNK, so every recording replays as a single
# write: these pin decode, tool-call correlation, usage and the served-window read, and do
# not cover a frame split across two reads.
module RecordedLlamaServer
  module_function

  API_BASE = "http://127.0.0.1:8099"
  MODEL = Lain::Provider::LlamaServer::DEFAULT_MODEL

  def provider = Lain::Provider::LlamaServer.new(api_base: API_BASE)

  def chat_request
    Lain::Request.new(model: MODEL, max_tokens: 400, stream: true, extra: { "temperature" => 0, "seed" => 1 },
                      system: "You are a terse assistant. Answer in one short sentence.",
                      messages: [{ "role" => "user", "content" => "What does a compiler do?" }])
  end

  NOTES = "# Cartogram\n\nA study bench for agent harnesses.\n"

  Run = Data.define(:answer, :records)

  def drive
    Dir.mktmpdir("lain-run", SocketTmpdir::BASE) do |runtime|
      Dir.mktmpdir("lain-llama-state") do |state|
        Dir.mktmpdir("lain-llama-project") do |project|
          File.write(File.join(project, "NOTES.md"), NOTES)
          journaled(state) { |chronicle| ask(chronicle, state, project, runtime) }
        end
      end
    end
  end

  def journaled(state)
    paths = Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => state })
    chronicle = Lain::CLI::Chronicle.for(enabled: true, paths:, root: Dir.pwd)
    path = chronicle.journal_path
    answer = begin
      yield chronicle
    ensure
      chronicle.close(reason: :exit)
    end
    Run.new(answer:, records: File.readlines(path).map { |line| JSON.parse(line) })
  end

  def ask(chronicle, state, project, runtime)
    wiring = Lain::CLI::Wiring.new(human: Lain::Sandbox::Human.new(kind: :terminal), options: { grace: 5 }, chronicle:,
                                   status_feed: Lain::StatusFeed.new(path: File.join(state, "state.json")),
                                   paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => state, "HOME" => state,
                                                                 "XDG_RUNTIME_DIR" => runtime }),
                                   project: Lain::Project.new(root: project, cwd: project,
                                                              kind: :project, detected_by: :flag))
    recorder, session = wiring.run_state(nil)
    agent = wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend: backend(project))
    agent.ask("read_file NOTES.md")
  end

  def backend(root)
    Lain::CLI::Backend.new({ provider: "llama-server", model: MODEL, api_base: API_BASE,
                             max_tokens: 400, temperature: 0, seed: 1 }, root:)
  end

  def turns(run) = run.records.select { |record| record["type"] == "turn" }
  def blocks(run) = turns(run).flat_map { |record| record["content"] }

  def payloads(run)
    run.records.select { |record| record["type"] == "request_sent" }.map { |record| record["payload"] }
  end

  def cassette_dir = File.expand_path("../../fixtures/vcr_cassettes", __dir__)

  def cassettes = Dir.glob(File.join(cassette_dir, "llama_server_*.yml"))
end

RSpec.describe Lain::Provider::LlamaServer, :seam, records: :llama_server do
  describe "a recorded streaming chat", vcr: { cassette_name: "llama_server_chat_streaming" } do
    it "decodes the reasoning and the answer" do
      response = RecordedLlamaServer.provider.complete(RecordedLlamaServer.chat_request)

      expect(response.content.map { |block| block["type"] }).to eq(%w[thinking text])
      expect(response).to stop_with(:end_turn)
      expect(response.text).to start_with("A compiler translates source code into machine code")
      expect([response.usage.input_tokens, response.usage.output_tokens]).to eq([71, 49])
    end

    it "refuses a request the cassette does not hold, rather than reaching the live server" do
      expect(VCR.current_cassette.recording?).to be(false)

      expect { Net::HTTP.get(URI("#{RecordedLlamaServer::API_BASE}/slots")) }
        .to raise_error(VCR::Errors::UnhandledHTTPRequestError)
    end
  end

  describe "the served context window", vcr: { cassette_name: "llama_server_props" } do
    it "answers the window the one slot was started with" do
      expect(RecordedLlamaServer.provider.context_window_tokens(RecordedLlamaServer::MODEL)).to eq(32_768)
    end
  end

  describe "a whole run through the agent loop", vcr: { cassette_name: "llama_server_tool_loop" } do
    once(:run) { Ractor.make_shareable(RecordedLlamaServer.drive) }

    it "answers with the recorded reply" do
      expect(run.answer.text).to start_with("NOTES.md contains:")
      expect(run.answer).to stop_with(:end_turn)
      expect([run.answer.usage.input_tokens, run.answer.usage.output_tokens]).to eq([60, 97])
    end

    it "dispatched the tool, and fed the file's bytes back under the call's own id" do
      call = RecordedLlamaServer.blocks(run).find { |block| block["type"] == "tool_use" }
      result = RecordedLlamaServer.blocks(run).find { |block| block["type"] == "tool_result" }

      expect(call.values_at("name", "input")).to eq(["read_file", { "path" => "NOTES.md" }])
      expect(result.values_at("tool_use_id", "content")).to eq([call["id"], RecordedLlamaServer::NOTES])
    end

    it "asked the second turn with the whole conversation, tool result included" do
      payloads = RecordedLlamaServer.payloads(run)

      expect(payloads.map { |payload| payload["messages"].map { |message| message["role"] } })
        .to eq([%w[user], %w[user assistant user]])
    end
  end
end

RSpec.describe "the committed llama-server cassettes" do
  it "exist, all three of them" do
    expect(RecordedLlamaServer.cassettes.map { |path| File.basename(path) })
      .to contain_exactly("llama_server_chat_streaming.yml", "llama_server_props.yml", "llama_server_tool_loop.yml")
  end

  it "carry no local path, address, hostname or credential" do
    expect(CassetteHygiene.findings_in(RecordedLlamaServer.cassettes).map(&:to_s)).to be_empty
  end

  it "stay small enough to read" do
    expect(CassetteHygiene.oversized(RecordedLlamaServer.cassettes)).to be_empty
  end
end
