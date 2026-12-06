# frozen_string_literal: true

require "net/http"
require "openssl"

module Lain
  module Sandbox
    class Packages
      # Reads a registry's page from the host process. This is lain's own fact-finding, not the model's egress, so it
      # goes by neither the unit's proxy nor its grants and parks no host: it asks only the registry API hosts below,
      # over verified TLS, follows no redirect, and reads no more than {LARGEST} bytes.
      class Lookup
        HOSTS = %w[rubygems.org crates.io registry.npmjs.org api.npmjs.org].freeze
        LARGEST = 4 * 1024 * 1024
        TIMEOUT = 10

        # @param timeout [Numeric] what one page has, whole
        # @param store [OpenSSL::X509::Store, nil] the certificates trusted; the system's when nil
        # @param route [#call, nil] `(host) -> [address, port]` to dial instead of the host's own, for a stand-in
        def initialize(timeout: TIMEOUT, store: nil, route: nil)
          @timeout = timeout
          @store = store
          @route = route
        end

        # @param url [String]
        # @return [String] the body of a 200 answer
        # @raise [Registry::Unreadable] for a host off the list, a refused or slow connection, a certificate that does
        #   not verify, any other status, or a body over the limit
        def call(url)
          uri = URI.parse(url)
          unless uri.is_a?(URI::HTTPS) && HOSTS.include?(uri.host)
            raise Registry::Unreadable,
                  "#{uri.host} is not a registry API host"
          end

          fetch(uri)
        rescue URI::InvalidURIError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, SocketError => e
          raise Registry::Unreadable, "#{url[%r{//([^/]+)}, 1]} could not be read (#{e.class})"
        end

        private

        def fetch(uri)
          body = +""
          http(uri).request(request(uri)) do |reply|
            raise Registry::Unreadable, status(uri, reply) unless reply.is_a?(Net::HTTPOK)

            reply.read_body do |chunk|
              body << chunk
              raise Registry::Unreadable, "the reply from #{uri.host} is too large to read" if body.bytesize > LARGEST
            end
          end
          body
        end

        def request(uri) = Net::HTTP::Get.new(uri.request_uri, "User-Agent" => "lain", "Accept" => "application/json")

        def status(uri, reply) = "#{uri.host} answered #{reply.code} for #{uri.path}"

        def http(uri)
          address, port = @route&.call(uri.host)
          Net::HTTP.new(uri.host, port || uri.port).tap do |http|
            http.ipaddr = address if address
            http.use_ssl = true
            http.verify_mode = OpenSSL::SSL::VERIFY_PEER
            http.cert_store = @store if @store
            http.open_timeout = http.read_timeout = http.write_timeout = @timeout
          end
        end
      end
    end
  end
end
