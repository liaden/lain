# frozen_string_literal: true

require "ipaddr"

module Lain
  module Sandbox
    module Proxy
      # The on-link prefixes in the kernel's routing tables, read afresh on every walk: /proc/net/route lists only
      # the main table, /proc/net/ipv6_route every table. A device on the same global IPv6 /64 holds a public
      # address, so only the route says it is a neighbour.
      class Routes
        include Enumerable

        UP = 0x1
        GATEWAY = 0x2
        REJECT = 0x200
        private_constant :UP, :GATEWAY, :REJECT

        # @param ipv4 [String] a file in /proc/net/route's shape
        # @param ipv6 [String] a file in /proc/net/ipv6_route's shape
        def initialize(ipv4: "/proc/net/route", ipv6: "/proc/net/ipv6_route")
          @ipv4 = ipv4
          @ipv6 = ipv6
          freeze
        end

        # A zero-length on-link route (a full-tunnel VPN's `default dev wg0`) names no neighbour, so it is left out
        # rather than refusing every address.
        # @yieldparam prefix [IPAddr]
        # @return [Enumerator<IPAddr>] without a block
        def each(&block)
          return enum_for(__method__) unless block_given?

          (v4_prefixes + v6_prefixes).each(&block)
        end

        private

        # Columns: Destination 1, Flags 3, Mask 7 in /proc/net/route; dest 0, length 1, flags 8 in ipv6_route.
        def v4_prefixes
          rows(@ipv4).drop(1).map { _1.values_at(1, 3, 7) }.filter_map do |destination, flags, mask|
            on_link?(flags.hex) && mask.hex.positive? ? IPAddr.new(v4_word(destination)).mask(v4_word(mask)) : nil
          end
        end

        def v6_prefixes
          rows(@ipv6).map { _1.values_at(0, 1, 8) }.filter_map do |destination, length, flags|
            on_link?(flags.hex) && length.hex.positive? ? IPAddr.new(v6_words(destination)).mask(length.hex) : nil
          end
        end

        def on_link?(flags) = flags.allbits?(UP) && flags.nobits?(GATEWAY | REJECT)

        # /proc/net/route prints each IPv4 word in host byte order, little-endian on every box lain runs on.
        def v4_word(hex) = [hex.to_i(16)].pack("V").unpack("C4").join(".")

        def v6_words(hex) = hex.scan(/\h{4}/).join(":")

        def rows(path)
          File.readlines(path, chomp: true).map(&:split).reject(&:empty?)
        rescue Errno::ENOENT
          []
        end
      end
    end
  end
end
