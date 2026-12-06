# frozen_string_literal: true

require "json"
require "net/http"

module Lain
  module LlamaRdna
    # Frees the card from ollama's resident models, then starts the container. It only asks
    # ollama to unload through its API: ollama's process and environment are never touched.
    class Switch
      UNLOAD_WAIT = 10
      POLL = 0.2
      STAYED = "the card stayed in use after the unload: ollama reloading a model (an open chat?) " \
               "or another program holds it; the unloaded models are not restored"
      HELP = <<~TEXT
        usage: bin/llama-rdna switch
        Unloads every model ollama holds (keep_alive 0), waits for the card's VRAM to fall, then starts the container.
        Ollama reloads a model on its next request, so close any chat on ollama first or it takes the card back.
        To switch back: bin/llama-rdna stop, then the next ollama request reloads its model.
      TEXT

      # ollama's API, as the two calls the switch needs. Loopback only.
      class Ollama
        DEFAULT_API_BASE = "http://127.0.0.1:11434"
        TIMEOUT = 30

        # ollama answered something other than 200.
        class Failed < Lain::Error; end

        # @param api_base [String] a loopback URL
        def initialize(api_base: DEFAULT_API_BASE)
          @base = URI(api_base)
        end

        # @return [Array<String>] the models ollama holds in memory
        def resident_models
          body = JSON.parse(request(Net::HTTP::Get.new("/api/ps")))
          Array(body["models"]).map { |model| model.fetch("name") }
        rescue JSON::ParserError, KeyError
          raise Failed, "ollama's /api/ps was not a model list"
        end

        # keep_alive 0 on a prompt-less generate is how ollama is told to drop a model now.
        def unload(name)
          post = Net::HTTP::Post.new("/api/generate", "Content-Type" => "application/json")
          post.body = JSON.generate(model: name, keep_alive: 0)
          request(post)
        end

        private

        def request(req)
          http = Net::HTTP.new(@base.host, @base.port)
          http.open_timeout = http.read_timeout = TIMEOUT
          http.max_retries = 0
          answer = http.request(req)
          return answer.body if answer.is_a?(Net::HTTPOK)

          raise Failed, "ollama answered #{answer.code}"
        rescue SystemCallError, SocketError, IOError, Timeout::Error, Net::ProtocolError => e
          raise Failed, "#{e.class}: #{e.message}"
        end
      end

      # @param ollama [Ollama]
      # @param gate [VramGate]
      # @param commands [Commands] only its start and container_state are called
      # @param out [#puts]
      # @param err [#puts]
      # @param clock [#call] monotonic seconds
      # @param sleeper [#call] waits the given seconds
      def initialize(ollama:, gate:, commands:, out:, err:,
                     clock: RunClock::MONOTONIC, sleeper: ->(seconds) { sleep(seconds) })
        @ollama = ollama
        @gate = gate
        @commands = commands
        @out = out
        @err = err
        @clock = clock
        @sleeper = sleeper
      end

      # @return [Integer] the exit status
      def call
        return say("#{Container::NAME} is already running") if @commands.container_state == :running

        release
        held = still_held
        return refuse(held) if held

        @commands.start
      rescue Ollama::Failed, VramGate::NoGpu, Commands::Failed => e
        refuse(e.message)
      end

      private

      # An ollama that cannot be reached holds nothing; the gate still decides.
      def release
        resident.each do |name|
          @ollama.unload(name)
          @out.puts("released #{name}")
        end
      end

      def resident
        @ollama.resident_models
      rescue Ollama::Failed => e
        @err.puts("ollama not reached (#{e.message}); assuming nothing is loaded")
        []
      end

      def still_held
        deadline = @clock.call + UNLOAD_WAIT
        loop do
          @gate.check!
          return nil
        rescue VramGate::VramHeld => e
          return "#{e.message}; #{STAYED}" if @clock.call >= deadline

          @sleeper.call(POLL)
        end
      end

      def say(text)
        @out.puts(text)
        0
      end

      def refuse(text)
        @err.puts(text)
        1
      end
    end
  end
end
