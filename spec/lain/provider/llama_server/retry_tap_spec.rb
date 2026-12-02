# frozen_string_literal: true

RSpec.describe Lain::Provider::LlamaServer::RetryTap do
  around do |example|
    Dir.mktmpdir("wal") { |dir| @path = File.join(dir, "s.wal") and example.run }
  end

  def wire_of(stream)
    wal = Lain::Provider::ResponseWal.new(@path)
    described_class.new(channel: RecordingChannel.new, spool: wal)
                   .open_frame(request_digest: "d", stream:).close(complete: true)
    wal.frames.to_a.fetch(0).wire
  end

  it("names a streamed frame llama-server-sse") { expect(wire_of(true)).to eq("llama-server-sse") }
  it("names a sync body's frame llama-server-json") { expect(wire_of(false)).to eq("llama-server-json") }

  it "rotates the frame on a retry, under the llama-server wire" do
    wal = Lain::Provider::ResponseWal.new(@path)
    tap = described_class.new(channel: RecordingChannel.new, spool: wal)
    frame = tap.open_frame(request_digest: "d", stream: true)
    env = { request: Data.define(:context).new(context: { wal_frame: frame }), status: nil }

    tap.retry_block.call(env:, retry_count: 0, exception: Faraday::ConnectionFailed.new("x"), will_retry_in: 0.5)
    frame.close(complete: true)

    entries = wal.frames.to_a
    expect(entries.map(&:complete?)).to eq([false, true])
    expect(entries.map(&:wire).uniq).to eq(%w[llama-server-sse])
  end
end
