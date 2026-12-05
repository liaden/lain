# frozen_string_literal: true

require "ipaddr"

module Lain
  # One classifier for a literal IP address, shared by every caller that must
  # decide whether a destination is on the public web. Names are the caller's:
  # classifying after a second resolution would reintroduce DNS rebinding.
  module AddressClass
    CLASSES = %i[loopback unspecified private link_local metadata reserved public].freeze

    # cidr is a String; the parsed IPAddr lives in PAIRS beside the table, so Row stays plain data.
    Row = Data.define(:cidr, :label, :klass)

    # Order decides which row names a nested address, so the specific rows come first.
    ROWS = Ractor.make_shareable(
      [
        # Alibaba Cloud serves credentials from 100.100.100.200 inside carrier-grade NAT, and
        # Oracle Cloud Classic from 192.0.0.192 inside the IETF protocol block; neither sits in a
        # range the private rows cover.
        ["100.100.100.200", "cloud metadata", :metadata],
        ["168.63.129.16", "cloud metadata", :metadata],
        ["192.0.0.192", "cloud metadata", :metadata],
        ["169.254.169.254", "cloud metadata", :metadata],
        ["fd00:ec2::254", "cloud metadata", :metadata],
        ["127.0.0.0/8", "loopback", :loopback],
        ["::1", "loopback", :loopback],
        ["169.254.0.0/16", "link-local", :link_local],
        ["fe80::/10", "link-local", :link_local],
        ["10.0.0.0/8", "private", :private],
        ["172.16.0.0/12", "private", :private],
        ["192.168.0.0/16", "private", :private],
        ["fc00::/7", "unique-local", :private],
        ["0.0.0.0/8", "unspecified", :unspecified],
        ["::", "unspecified", :unspecified],
        ["100.64.0.0/10", "carrier-grade NAT", :reserved],
        ["192.0.0.0/24", "IETF protocol assignment", :reserved],
        # A multicast group and the broadcast address are not hosts, 240.0.0.0/4 is IANA's
        # "reserved for future use" (nothing has ever routed there), and 198.18.0.0/15 is for benchmark rigs.
        ["224.0.0.0/4", "multicast", :reserved],
        ["240.0.0.0/4", "reserved", :reserved],
        ["255.255.255.255", "broadcast", :reserved],
        ["198.18.0.0/15", "benchmarking", :reserved],
        # The 5 IPv6 transition prefixes each embed a v4 address (measured: 4 carry
        # 169.254.169.254), so each is one more spelling of a refused destination; 64:ff9b::/96 is the
        # NAT64 well-known prefix and reaches the metadata service on a NAT64 network. They go whole,
        # not only their blocked embeddings, since a model writing one as a literal is not making an
        # ordinary fetch. fec0::/10 embeds nothing: it is deprecated site-local unicast, the v6 private row.
        ["::/96", "IPv4-compatible IPv6", :reserved],
        ["::ffff:0:0:0/96", "IPv4-translated", :reserved],
        ["64:ff9b::/96", "NAT64", :reserved],
        ["64:ff9b:1::/48", "local NAT64", :reserved],
        ["fec0::/10", "site-local", :private],
        ["2002::/16", "6to4", :reserved],
        # Reserved for examples, relays and tunnels, never a public host; Teredo embeds a v4 address.
        ["192.0.2.0/24", "documentation", :reserved],
        ["198.51.100.0/24", "documentation", :reserved],
        ["203.0.113.0/24", "documentation", :reserved],
        ["192.88.99.0/24", "6to4 relay", :reserved],
        ["2001:db8::/32", "documentation", :reserved],
        ["ff00::/8", "multicast", :reserved],
        ["2001::/32", "Teredo", :reserved],
        ["100::/64", "discard", :reserved]
      ].map { |cidr, label, klass| Row.new(cidr, label, klass) }
    )

    PAIRS = ROWS.map { |row| [row, IPAddr.new(row.cidr).freeze] }.freeze
    private_constant :PAIRS

    # A host whose every dot-separated part is numeric is what the C resolver hands to inet_aton, and inet_aton
    # accepts spellings IPAddr does not: measured through getaddrinfo, `2130706433`, `0177.0.0.1` and `127.1` are
    # all 127.0.0.1, while IPAddr raises on all three. Where the resolver and the parse disagree it is the parse that
    # is wrong, so an address-shaped host is held to be an address rather than a name.
    ADDRESS_SHAPED = /\A(0[xX]\h+|\d+)(\.(0[xX]\h+|\d+))*\z/

    # @param address [IPAddr, String] a literal address, any spelling IPAddr reads; never a name
    # @return [Symbol] a member of CLASSES; :public when no row holds it
    # @raise [ArgumentError] when a String is not an address
    def self.of(address) = row(address)&.klass || :public

    # @param address [IPAddr, String]
    # @return [Row, nil] the first row holding the address (a v4-mapped v6 is narrowed first); nil for :public
    # @raise [ArgumentError] when a String is not an address
    def self.row(address)
      ip = address.is_a?(IPAddr) ? address : IPAddr.new(address)
      ip = ip.native if ip.ipv4_mapped?
      PAIRS.find { |_row, net| net.include?(ip) }&.first
    end

    # @param address [IPAddr, String]
    # @return [Boolean] of(address) == :public
    def self.public?(address) = of(address) == :public
  end
end
