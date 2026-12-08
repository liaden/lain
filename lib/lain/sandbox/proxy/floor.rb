# frozen_string_literal: true

require "ipaddr"
require "resolv"
require "socket"

module Lain
  module Sandbox
    module Proxy
      # The address floor under every proxied connect: it resolves a name once and answers the addresses it checked,
      # so the caller connects to one of those and never resolves again. Only a public address passes, and not one
      # this host holds or one on a link this host is on.
      class Floor
        # Every checked public answer, in the system resolver's order; the caller tries them in turn, because this
        # box can answer an AAAA first with no IPv6 route.
        Public = Data.define(:addresses) do
          # @return [String]
          def address = addresses.first
        end

        # klass is an AddressClass class, or :host_own, :on_link or :unresolved.
        Refused = Data.define(:klass, :address)

        # An IP literal names no host a rule can be about, so a person decides it. A number spelling such as
        # 1572395042 is a literal too; address is the one it spells, checked.
        Human = Data.define(:address)

        SYSTEM = ->(name) { Addrinfo.getaddrinfo(name, nil, nil, :STREAM).map(&:ip_address).uniq }
        UNRESOLVED = Refused.new(klass: :unresolved, address: nil)
        private_constant :SYSTEM, :UNRESOLVED

        # The families take turns, the resolver's first family first, so a cap on the list keeps both: a name with
        # more AAAA answers than the cap would otherwise never reach its A records on a box with no IPv6 route.
        #
        # @param addresses [Array<String>] in the resolver's order
        # @return [Array<String>]
        def self.alternating(addresses)
          v6, v4 = addresses.partition { _1.include?(":") }
          first, second = addresses.first&.include?(":") ? [v6, v4] : [v4, v6]
          (first.zip(second).flatten.compact + second.drop(first.size)).freeze
        end

        # @param resolver [#call] name -> Array<String> of addresses
        # @param routes [#to_a] -> Array<IPAddr> on-link prefixes, read once per check, so a route added since
        #   construction counts
        # @param own [#call] -> Array<Addrinfo>, the host's interface addresses, read on every check
        def initialize(resolver: SYSTEM, routes: Routes.new, own: -> { Socket.ip_address_list })
          @resolver = resolver
          @routes = routes
          @own = own
          freeze
        end

        # @param target [String] a host, or a CONNECT target with its port ("name:443", "[v6]:443")
        # @return [Public, Refused, Human]
        def check(target)
          host = host_of(target)
          return human(answer([host])) if literal?(host)
          return human(answer(addresses(host))) if AddressClass::ADDRESS_SHAPED.match?(host)

          answer(addresses(host))
        end

        private

        def human(checked) = checked.is_a?(Public) ? Human.new(address: checked.address) : checked

        def answer(addresses)
          own = own_addresses
          on_link = @routes.to_a
          refusals, passed = addresses.map { |address| [address, refusal(address, own, on_link)] }.partition(&:last)
          return Public.new(addresses: self.class.alternating(passed.map { -_1.first }).freeze) unless passed.empty?

          refusals.first&.last || UNRESOLVED
        end

        def refusal(address, own, on_link)
          ip = native(IPAddr.new(address))
          klass = AddressClass.of(ip)
          klass = :host_own if klass == :public && own.include?(ip)
          klass = :on_link if klass == :public && on_link.any? { |prefix| prefix.include?(ip) }
          Refused.new(klass:, address: -address) unless klass == :public
        end

        def own_addresses = @own.call.map { |info| native(IPAddr.new(info.ip_address.sub(/%.*/, ""))) }

        def native(ip) = ip.ipv4_mapped? ? ip.native : ip

        def addresses(host)
          @resolver.call(host)
        rescue SocketError
          []
        end

        def literal?(host) = Resolv::IPv4::Regex.match?(host) || Resolv::IPv6::Regex.match?(host)

        def host_of(target)
          return target[/\A\[(.*)\]/, 1] if target.start_with?("[")
          return target.sub(/:\d+\z/, "") if target.count(":") == 1

          target
        end
      end
    end
  end
end
