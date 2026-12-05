# frozen_string_literal: true

require "net/http"

# Gating for the :llama_server tag -- examples that hit a REAL patched llama-server.
#
# Same shape as ollama_tag.rb: skipped unless LAIN_LLAMA_SERVER=1, reaching the
# network only through ExampleNetwork so a cassette-backed example keeps its cassette.
#
#   bin/llama-rdna start
#   LAIN_LLAMA_SERVER=1 bundle exec rspec spec/integration/provider/llama_server_spec.rb
#
# LLAMA_SERVER_API_BASE is a spec-level knob only; the library reads no such variable.
LLAMA_SERVER_ENABLED = ENV["LAIN_LLAMA_SERVER"] == "1"
LLAMA_SERVER_API_BASE = ENV.fetch("LLAMA_SERVER_API_BASE", "http://127.0.0.1:8099")

# A server that is down, or still loading its model (503 on /health), is an environment
# gap, so an enabled example skips with a reason rather than failing.
module LlamaServerTestServer
  def self.unreachable_reason(base: LLAMA_SERVER_API_BASE)
    return nil if healthy?(base)

    "llama-server not answering /health at #{base} -- start it with `bin/llama-rdna start`"
  end

  def self.healthy?(base)
    uri = URI.join(base, "/health")
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = 2
    http.read_timeout = 5
    http.get(uri.request_uri).is_a?(Net::HTTPSuccess)
  rescue SystemCallError, SocketError, Timeout::Error, IOError
    false
  end
end

module LlamaServerTagPosture
  # A replayed cassette needs no server, and a recording against a dead one must fail
  # loudly rather than skip into a cassette that was never written.
  def self.unreachable_reason(metadata)
    LlamaServerTestServer.unreachable_reason unless ExampleNetwork.cassette_backed?(metadata)
  end
end

RSpec.configure do |config|
  config.around(:each, :llama_server) do |example|
    ExampleNetwork.permit(example.metadata) { example.run }
  end

  config.before(:each, :llama_server) do |example|
    reason = LlamaServerTagPosture.unreachable_reason(example.metadata)
    skip(reason) if reason
  end

  unless LLAMA_SERVER_ENABLED
    config.filter_run_excluding(:llama_server)

    config.before(:suite) do
      RSpec.configuration.reporter.message(
        "Skipping :llama_server specs. Set LAIN_LLAMA_SERVER=1 (with `bin/llama-rdna start`) to run them."
      )
    end
  end
end
