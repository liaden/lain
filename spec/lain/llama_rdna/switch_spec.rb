# frozen_string_literal: true

require "json"
require "socket"
require "stringio"

RSpec.describe Lain::LlamaRdna::Switch do
  subject(:switch) do
    described_class.new(ollama:, gate:, commands:, out:, err:, clock: -> { time.first }, sleeper:)
  end

  let(:events) { [] }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:time) { [0.0] }
  let(:sleeper) { ->(seconds) { events << :wait and time[0] += seconds } }
  let(:resident) { ["qwen3:4b"] }
  let(:readings) { [18_000, 18_000, 300] }
  let(:start_status) { 0 }
  let(:name_state) { :absent }
  let(:ollama) do
    Class.new do
      def initialize(resident, events) = (@resident = resident) && (@events = events)

      def resident_models = @resident

      def unload(name) = @events << [:unload, name]
    end.new(resident, events)
  end
  let(:gate) do
    Class.new do
      def initialize(readings, events) = (@readings = readings) && (@events = events)

      def check!(limit_mib: Lain::LlamaRdna::VramGate::DEFAULT_LIMIT_MIB)
        used = @readings.length > 1 ? @readings.shift : @readings.first
        @events << [:gate, used]
        return used if used <= limit_mib

        raise Lain::LlamaRdna::VramGate::VramHeld, "GPU VRAM is held: #{used} MiB used, limit #{limit_mib} MiB"
      end
    end.new(readings, events)
  end
  let(:commands) do
    state = name_state
    Class.new do
      define_method(:initialize) { |events, status| (@events = events) && (@status = status) }
      define_method(:container_state) { state.is_a?(Exception) ? raise(state) : state }
      define_method(:start) { (@events << :start) && @status }
    end.new(events, start_status)
  end

  describe "#call" do
    it "unloads the resident model, waits for VRAM to fall, then starts the container" do
      expect(switch.call).to eq(0)

      expect(events).to eq([[:unload, "qwen3:4b"], [:gate, 18_000], :wait, [:gate, 18_000], :wait, [:gate, 300],
                            :start])
      expect(out.string).to include("released qwen3:4b")
    end

    context "when the container is already running" do
      let(:name_state) { :running }

      it "says so, exits 0 and touches neither ollama nor the gate nor podman" do
        expect(switch.call).to eq(0)

        expect(out.string).to include("rdnaboost is already running")
        expect(events).to be_empty
      end
    end

    context "when a dead container of ours holds the name" do
      let(:name_state) { :dead }

      it "carries on, because start removes it" do
        expect(switch.call).to eq(0)

        expect(events).to include(:start)
      end
    end

    context "when something else runs under the container's name" do
      let(:name_state) { Lain::LlamaRdna::Commands::Failed.new("rdnaboost is not the one this script starts") }

      it "refuses like start and touches nothing" do
        expect(switch.call).to eq(1)

        expect(err.string).to include("rdnaboost is not the one this script starts")
        expect(events).to be_empty
      end
    end

    context "with nothing resident" do
      let(:resident) { [] }
      let(:readings) { [300] }

      it "sends no unload and starts the container" do
        expect(switch.call).to eq(0)

        expect(events).to eq([[:gate, 300], :start])
      end
    end

    context "when something else holds the card" do
      let(:readings) { [21_000] }

      it "exits 1 naming the used MiB and starts nothing" do
        expect(switch.call).to eq(1)

        expect(err.string).to include("21000 MiB used")
        expect(err.string).to include(
          "the card stayed in use after the unload: ollama reloading a model (an open chat?) " \
          "or another program holds it; the unloaded models are not restored"
        )
        expect(events).not_to include(:start)
        expect(time.first).to be >= described_class::UNLOAD_WAIT
      end
    end

    context "when the container refuses" do
      let(:resident) { [] }
      let(:readings) { [300] }
      let(:start_status) { 1 }

      it "returns the start status" do
        expect(switch.call).to eq(1)
      end
    end

    context "when ollama cannot be reached" do
      let(:ollama) do
        Class.new { def resident_models = raise(Lain::LlamaRdna::Switch::Ollama::Failed, "connection refused") }.new
      end
      let(:readings) { [300] }

      it "says so, treats it as nothing resident and lets the gate decide" do
        expect(switch.call).to eq(0)

        expect(err.string).to include("ollama not reached (connection refused); assuming nothing is loaded")
        expect(events).to eq([[:gate, 300], :start])
      end
    end

    context "when no card exposes its VRAM" do
      let(:gate) do
        Class.new { def check!(**) = raise(Lain::LlamaRdna::VramGate::NoGpu, "no card under /x") }.new
      end

      it "exits 1 naming the cause and starts nothing" do
        expect(switch.call).to eq(1)

        expect(err.string).to include("no card under /x")
        expect(events).not_to include(:start)
      end
    end

    context "when ollama refuses an unload" do
      let(:ollama) do
        Class.new do
          def resident_models = ["qwen3:4b"]

          def unload(_name) = raise(Lain::LlamaRdna::Switch::Ollama::Failed, "ollama answered 500")
        end.new
      end

      it "stops there and starts nothing" do
        expect(switch.call).to eq(1)

        expect(err.string).to include("ollama answered 500")
        expect(events).to be_empty
      end
    end
  end

  describe Lain::LlamaRdna::Switch::Ollama do
    let(:requests) { [] }
    let(:ps_body) { { models: [{ name: "qwen3:4b" }, { name: "lfm2.5:latest" }] }.to_json }
    let(:server) { TCPServer.new("127.0.0.1", 0) }
    let(:client) { described_class.new(api_base: "http://127.0.0.1:#{server.addr[1]}") }
    let(:status) { "200 OK" }

    def serve(count)
      Thread.new do
        count.times do
          socket = server.accept
          requests << read_request(socket)
          body = requests.last.first.start_with?("GET /api/ps") ? ps_body : "{}"
          socket.write("HTTP/1.1 #{status}\r\nContent-Type: application/json\r\n" \
                       "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          socket.close
        end
      end
    end

    def through(&) = NetworkAccess.permit_loopback(server.addr[1], &)

    def read_request(socket)
      head = +""
      head << socket.gets until head.end_with?("\r\n\r\n")
      length = head[/content-length: (\d+)/i, 1].to_i
      [head.lines.first, length.zero? ? "" : socket.read(length)]
    end

    after { server.close }

    it "raises Failed when nothing listens" do
      port = server.addr[1]
      server.close

      expect { NetworkAccess.permit_loopback(port) { described_class.new(api_base: "http://127.0.0.1:#{port}").resident_models } }
        .to raise_error(described_class::Failed, /Connection refused|refused/i)
    end

    it "raises Failed when ollama hangs up without answering" do
      serving = Thread.new { server.accept.close }

      expect { through { client.resident_models } }.to raise_error(described_class::Failed)
      serving.join
    end

    it "never retries a request after the hang up" do
      serving = Thread.new { server.accept.close }

      expect { through { client.resident_models } }.to raise_error(described_class::Failed)
      serving.join
      expect(server.accept_nonblock(exception: false)).to eq(:wait_readable)
    end

    it "lists the resident models from /api/ps" do
      serving = serve(1)

      expect(through { client.resident_models }).to eq(["qwen3:4b", "lfm2.5:latest"])
      serving.join
    end

    it "unloads with a generate request whose keep_alive is 0 and nothing else" do
      serving = serve(1)

      through { client.unload("qwen3:4b") }
      serving.join

      line, body = requests.first
      expect(line).to start_with("POST /api/generate")
      expect(JSON.parse(body)).to eq("model" => "qwen3:4b", "keep_alive" => 0)
    end

    context "when ollama answers an error" do
      let(:status) { "500 Internal Server Error" }

      it "raises Failed" do
        serving = serve(1)

        expect { through { client.unload("qwen3:4b") } }.to raise_error(described_class::Failed, /500/)
        serving.join
      end
    end
  end

  describe "the script's help" do
    it "says an open ollama chat reloads a model, and how to switch back" do
      expect(described_class::HELP).to include("reloads").and include(
        "To switch back: bin/llama-rdna stop, then the next ollama request reloads its model."
      )
    end
  end
end
