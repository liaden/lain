# frozen_string_literal: true

require "ipaddr"

module Lain
  module Sandbox
    module Proxy
      # The first line of a request to the proxy. A CONNECT is read whole or not at all, so nothing a later reader
      # could take for another host is ever passed over. Plain http is known by its start alone, since it is refused
      # whatever follows.
      module ConnectLine
        # A host is the name a grant is about: lower case, with no root dot. An IPv6 address has no brackets.
        Connect = Data.define(:host, :port)
        # host is nil where it cannot be read.
        PlainHttp = Data.define(:host)

        # RFC 1035's limits on a whole name and on 1 label. An underscore is taken, as a grant takes it: a name such as
        # _dmarc.example is no hostname, but it resolves, and it can be granted.
        NAME = 253
        LABEL = /[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?/i
        AUTHORITY = /(?:(?<name>#{LABEL}(?:\.#{LABEL})*)\.?|\[(?<v6>[\h:.]+)\])/
        CONNECT = %r{\ACONNECT #{AUTHORITY}:(?<port>\d{1,5}) HTTP/1\.[01]\z}
        PLAIN = %r{\A[!#$%&'*+.^_`|~0-9A-Za-z-]+ (?i:http)://(?<authority>[^/?# \r]*)(?<ending>[/?# \r])?}
        PLAIN_HOST = /\A#{AUTHORITY}(?::\d*)?\z/
        PORTS = 1..65_535
        private_constant :NAME, :LABEL, :AUTHORITY, :CONNECT, :PLAIN, :PLAIN_HOST, :PORTS

        class << self
          # @param line [String] without its line ending
          # @return [Connect, PlainHttp, nil] nil for any other line
          def parse(line) = plain(line) || connect(CONNECT.match(line.b))

          # @param bytes [String] a request's first bytes, however many
          # @return [PlainHttp, nil] nil unless they begin a plain http request
          def plain(bytes)
            match = PLAIN.match(bytes.b) or return
            PlainHttp.new(host: host(PLAIN_HOST.match(match[:authority].rpartition("@").last)))
          end

          # @param bytes [String] as {.plain} took them
          # @return [Boolean] whether more bytes could change the host {.plain} reads
          def unended?(bytes) = PLAIN.match(bytes.b)&.[](:ending).nil?

          private

          def connect(match)
            host = host(match)
            port = match && match[:port].to_i
            Connect.new(host:, port:) if host && PORTS.cover?(port)
          end

          def host(match)
            return unless match
            return address(match[:v6]) if match[:v6]

            name = match[:name]
            -name.downcase.encode(Encoding::UTF_8) if name.bytesize <= NAME
          end

          def address(text)
            -IPAddr.new(text, Socket::AF_INET6).to_s.encode(Encoding::UTF_8)
          rescue IPAddr::Error
            nil
          end
        end
      end
    end
  end
end
