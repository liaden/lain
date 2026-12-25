# frozen_string_literal: true

require "socket"

RSpec.describe Lain::LlamaRdna::Probe do
  subject(:probe) { described_class.new(api_base: "http://127.0.0.1:8099") }

  let(:fixtures) { File.expand_path("../../fixtures/llama_server", __dir__) }
  let(:json) { { "Content-Type" => "application/json" } }

  def stub_props(body, headers: json)
    stub_request(:get, "http://127.0.0.1:8099/props").to_return(status: 200, headers:, body:)
  end

  describe "#health", :webmock do
    it "reads a ready server" do
      stub_request(:get, "http://127.0.0.1:8099/health")
        .to_return(status: 200, headers: json, body: File.read("#{fixtures}/health_ready.json"))

      expect(probe.health).to eq(:ready)
    end

    it "reads the 503 of a loading server as loading" do
      stub_request(:get, "http://127.0.0.1:8099/health")
        .to_return(status: 503, headers: json, body: File.read("#{fixtures}/health_loading.json"))

      expect(probe.health).to eq(:loading)
    end

    it "reads a refused connection as down" do
      stub_request(:get, "http://127.0.0.1:8099/health").to_raise(Errno::ECONNREFUSED)

      expect(probe.health).to eq(:down)
    end

    it "reads a probe that times out as down" do
      stub_request(:get, "http://127.0.0.1:8099/health").to_timeout

      expect(probe.health).to eq(:down)
    end
  end

  describe "#window", :webmock do
    it "reads the served window from the parsed props" do
      stub_props(File.read("#{fixtures}/props.json"))

      expect(probe.window).to eq(32_768)
    end

    it "reads it from a body that arrived as text" do
      stub_props(File.read("#{fixtures}/props.json"), headers: { "Content-Type" => "text/plain" })

      expect(probe.window).to eq(32_768)
    end

    it "reads a window given as a string of digits" do
      stub_props('{"default_generation_settings":{"n_ctx":"4096"}}')

      expect(probe.window).to eq(4096)
    end

    where(:body) do
      [
        ['{"default_generation_settings":{"n_ctx":"\u001b]0;pwn\u0007"}}'],
        ['{"default_generation_settings":{"n_ctx":3.5}}'],
        ['{"default_generation_settings":{"n_ctx":true}}'],
        ['{"default_generation_settings":{"n_ctx":-1}}'],
        ['{"default_generation_settings":{"n_ctx":[1]}}'],
        ['{"default_generation_settings":[]}'],
        ["[]"],
        ["<html>"]
      ]
    end
    with_them do
      it "has no window for the body" do
        stub_props(body)

        expect(probe.window).to be_nil
      end
    end

    it "has no window when nothing answers" do
      stub_request(:get, "http://127.0.0.1:8099/props").to_raise(Errno::ECONNREFUSED)

      expect(probe.window).to be_nil
    end
  end

  describe "through a proxy environment" do
    def listener(answers)
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        loop do
          client = server.accept
          client.gets
          answers << :hit
          client.write "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\n" \
                       "Connection: close\r\n\r\n{\"status\":\"ok\"}"
          client.close
        end
      end
      [server, thread]
    end

    it "dials the loopback server itself, never the proxy" do
      reached = Queue.new
      proxied = Queue.new
      server, server_thread = listener(reached)
      proxy, proxy_thread = listener(proxied)
      env = %w[HTTP_PROXY http_proxy ALL_PROXY all_proxy].to_h { |name| [name, "http://127.0.0.1:#{proxy.addr[1]}"] }

      NetworkAccess.permit_loopback(server.addr[1]) do
        NetworkAccess.permit_loopback(proxy.addr[1]) do
          with_env(env) { expect(described_class.new(api_base: "http://127.0.0.1:#{server.addr[1]}").health).to eq(:ready) }
        end
      end

      expect([reached.size, proxied.size]).to eq([1, 0])
    ensure
      [server_thread, proxy_thread].compact.each(&:kill)
      [server, proxy].compact.each(&:close)
    end
  end
end
