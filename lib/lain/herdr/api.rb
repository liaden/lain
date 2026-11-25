# frozen_string_literal: true

require "json"
require "socket"

module Lain
  module Herdr
    # herdr's JSON API over its Unix socket: one newline-delimited request per connection, as
    # herdr's own CLI sends it. {Reporter} and {CLI::HerdrSurface} drive the herdr binary instead;
    # this exists because `layout.apply` and `layout.set_split_ratio` have no CLI verb.
    class Api
      # The protocol this client was written against. herdr has 1 maintainer and ships often, so a
      # server on any other protocol is refused rather than guessed at.
      PROTOCOL_VERSION = 22
      TIMEOUT = 10
      # How long a connect waits before asking again while herdr's backlog is full.
      RETRY = 0.01

      # herdr refused, answered something unreadable, or could not be reached.
      class Refused < Error
        # @return [String, nil] herdr's own error code, when herdr answered with one
        attr_reader :code

        # @param message [String]
        # @param code [String, nil] herdr's error code
        def initialize(message = nil, code: nil)
          super(message)
          @code = code
        end
      end

      # @param env [Hash{String=>String}] the launching process's environment
      # @return [Api] a client for the server herdr names in `HERDR_SOCKET_PATH`
      # @raise [Refused] the environment names no herdr socket
      def self.from_env(env)
        socket = env["HERDR_SOCKET_PATH"].to_s
        if socket.empty?
          raise Refused, "herdr names no API socket: HERDR_SOCKET_PATH is unset -- run lain up inside a herdr pane, " \
                         "or use the tmux cockpit (`lain up --host tmux`)"
        end

        new(socket:)
      end

      # @param socket [String] the herdr server's API socket
      # @param timeout [Numeric] seconds a request may take, so a hung server cannot hang `lain up`
      def initialize(socket:, timeout: TIMEOUT)
        @socket = socket
        @timeout = timeout
        @sequence = 0
      end

      # @return [void]
      # @raise [Refused] the server speaks another protocol, or did not answer
      def require_protocol
        pong = call("ping")
        spoken = pong["protocol"] if pong.is_a?(Hash)
        return if spoken == PROTOCOL_VERSION

        spoken = spoken ? "API protocol #{spoken}" : "no protocol lain can read"
        raise Refused, "herdr speaks #{spoken}, and lain was written for protocol #{PROTOCOL_VERSION} -- " \
                       "use the tmux cockpit (`lain up --host tmux`) until lain supports this herdr"
      end

      # @param method [String] the API method, such as `layout.apply`
      # @param params [Hash] its parameters
      # @return [Hash] the reply's `result`
      # @raise [Refused] herdr answered an error, or could not be reached
      def call(method, params = {})
        reply = exchange(request(method, params))
        raise Refused, "herdr #{method} answered #{reply.class}, not an object: #{reply}" unless reply.is_a?(Hash)

        error = reply["error"]
        if error.is_a?(Hash)
          raise Refused.new("herdr #{method} failed: #{error["code"]}: #{error["message"]}", code: error["code"])
        end

        reply.fetch("result") { raise Refused, "herdr #{method} answered no result: #{reply}" }
      end

      private

      def request(method, params)
        JSON.generate({ "id" => "lain:#{@sequence += 1}", "method" => method, "params" => params })
      rescue JSON::GeneratorError => e
        raise Refused, "herdr's API carries only UTF-8, and #{method} named something that is not " \
                       "(#{e.message}) -- use the tmux cockpit (`lain up --host tmux`) for this directory"
      end

      # The timeout bounds the connect and every read and write, so a server that never accepts,
      # stalls mid-line or never reads a large request cannot hang `lain up`.
      def exchange(line)
        connection = connected
        connection.timeout = @timeout
        connection.write("#{line}\n")
        JSON.parse(connection.gets || raise(Refused, "herdr closed #{@socket} without answering"))
      rescue IO::TimeoutError
        raise Refused, "herdr did not answer in #{@timeout}s on #{@socket}"
      rescue SystemCallError, IOError => e
        raise Refused, "herdr's API socket #{@socket} could not be reached: #{e.message} -- " \
                       "use the tmux cockpit (`lain up --host tmux`) while herdr is down"
      rescue JSON::ParserError => e
        raise Refused, "herdr answered something unreadable: #{e.message}"
      ensure
        connection&.close
      end

      def connected
        socket = Socket.new(:UNIX, :STREAM)
        connect(socket, Socket.sockaddr_un(@socket), RunClock::MONOTONIC.call + @timeout)
        socket
      rescue StandardError
        socket&.close
        raise
      end

      # A Unix socket whose backlog is full answers EAGAIN rather than waiting, so the connect is
      # asked again until the deadline.
      def connect(socket, address, deadline)
        socket.connect_nonblock(address)
      rescue IO::WaitWritable, Errno::EAGAIN
        raise IO::TimeoutError if RunClock::MONOTONIC.call >= deadline

        sleep(RETRY)
        retry
      end
    end
  end
end
