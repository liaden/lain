# frozen_string_literal: true

require "json"
require "tmpdir"

RSpec.describe Lain::CLI::Resume::Salvager do
  let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse") }
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }
  let(:timeline) { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }

  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  def session_file
    chronicle = Lain::CLI::Chronicle.for(enabled: true,
                                         paths: Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @dir })),
                                         root: Dir.pwd)
    chronicle.start(context:, toolset:, sections: SessionSections.complete)
    chronicle.close
    chronicle.journal_path
  end

  # The first turn landed, so its frame was dropped; the second response streamed and the session
  # died before its turn record. Only the second frame is left, and it is the one salvage wants.
  describe "#outcome after a landed turn emptied the response log" do
    let(:reply) { Lain::Response.new(content: [{ "type" => "text", "text" => "salvaged" }], stop_reason: :end_turn) }
    let(:request) do
      Lain::Request.new(model: "claude-opus-4-8", max_tokens: 1024, messages: [{ role: "user", content: "second" }])
    end

    def spool_frame(chronicle, digest, body)
      frame = chronicle.spool.open_frame(request_digest: digest, wire: "anthropic-sse")
      frame.append(body)
      frame.close(complete: true)
    end

    def first_turn_landed
      chronicle = Lain::CLI::Chronicle.for(enabled: true, root: Dir.pwd,
                                           paths: Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @dir })))
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      spool_frame(chronicle, "blake3:first", AnthropicSSE.body(reply))
      chronicle.turn_landed
      chronicle.sync
    end

    def killed_after_the_second_response
      chronicle = first_turn_landed
      chronicle.durable_journal << Lain::Telemetry::RequestSent.from(request).to_journal
      chronicle.sync
      spool_frame(chronicle, request.digest, AnthropicSSE.body(reply))
      chronicle.spool.close
      chronicle.durable_journal.close
      chronicle.journal_path
    end

    it "recovers the response that streamed after the log was emptied" do
      path = killed_after_the_second_response

      outcome = described_class.new(path:, timeline:).outcome

      expect(Lain::Provider::ResponseWal.new(Lain::Paths.wal_for(path)).frames.map(&:request_digest))
        .to eq([request.digest])
      expect(outcome).to be_recovered
      expect(outcome.response.text).to eq("salvaged")
    end
  end

  describe "#outcome when a clean close compressed the response log" do
    let(:reply) { Lain::Response.new(content: [{ "type" => "text", "text" => "kept" }], stop_reason: :end_turn) }
    let(:request) do
      Lain::Request.new(model: "claude-opus-4-8", max_tokens: 1024, messages: [{ role: "user", content: "q" }])
    end

    it "reads the same salvageable frames from the .wal.gz" do
      chronicle = Lain::CLI::Chronicle.for(enabled: true, root: Dir.pwd,
                                           paths: Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @dir })))
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      chronicle.durable_journal << Lain::Telemetry::RequestSent.from(request).to_journal
      chronicle.sync
      frame = chronicle.spool.open_frame(request_digest: request.digest, wire: "anthropic-sse")
      frame.append(AnthropicSSE.body(reply))
      frame.close(complete: true)
      path = chronicle.journal_path
      chronicle.spool.retire
      chronicle.durable_journal.close

      expect(File.exist?(Lain::Paths.wal_for(path))).to be(false)
      outcome = described_class.new(path:, timeline:).outcome

      expect(outcome).to be_recovered
      expect(outcome.response.text).to eq("kept")
    end
  end

  describe "#close!" do
    it "continues the session file's chain from its previous last line" do
      path = session_file
      before = File.read(path).lines.last

      described_class.new(path:, timeline:).close!(head_before: nil)

      closing = JSON.parse(File.read(path).lines.last)
      expect(closing).to include("type" => "session_closed", "reason" => "salvaged",
                                 "prev" => Lain::Journal::Line.link(before))
    end

    # Two resumes of one dead session would each keep their own tip and fork the chain.
    it "refuses, naming the file, while another process holds the session file" do
      path = session_file
      holder = Lain::Journal.open(path, chain: true)

      expect { described_class.new(path:, timeline:).close!(head_before: nil) }
        .to raise_error(Lain::CLI::Resume::Refusal, /cannot resume #{File.basename(path)}: .*another process/)
    ensure
      holder&.close
    end
  end
end
