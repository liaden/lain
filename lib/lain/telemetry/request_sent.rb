# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # `stream` must be a real boolean so it round-trips through the journal. A
      # required boolean is validated by inclusion in [true, false], because
      # `presence: true` would reject `false` (the Tool::Input idiom).
      #
      # Every member is declared so the carrier names the whole line a reader rebuilds.
      class RequestSent < Declarative::Carrier
        attribute :digest, :lain_interned
        attribute :payload
        attribute :stream
        attribute :extra
        attribute :prefix_digests, default: nil
        attribute :prefix_chain_version, default: nil
        attribute :requester, default: nil
        attribute :stands_on, default: nil
        # %<value>s echoes the offender un-inspected ("got yes", not 'got "yes"')
        # -- the one diagnostic byte lost versus the hand-rolled guard.
        validates :stream, inclusion: { in: [true, false], message: "must be true or false, got %<value>s" }
      end
    end

    RequestSent = Data.define(:digest, :payload, :stream, :extra, :prefix_digests, :prefix_chain_version,
                              :requester, :stands_on)

    # One Request as it left for the model, recorded losslessly. The digest
    # deliberately EXCLUDES `stream` and `extra` (transport concerns, not prompt
    # identity), so digest equality alone cannot prove a recorded request can be
    # replayed -- which is why the event carries both alongside the payload:
    # everything `Request.new` needs to rebuild the exact request. `stream` must
    # be a real boolean, because a truthy stand-in would journal as something
    # JSON cannot round-trip back into `Request.new` unchanged.
    #
    # Known trade-off: each record embeds the FULL message history, so an
    # n-turn session journals O(n^2) payload bytes. Accepted while sessions are
    # short; if it bites, the fix is content-addressed dedupe (journal digests,
    # store the blocks once), not trimming the record.
    #
    # `prefix_digests` is carried rather than recomputed from `payload`, since
    # recomputation would need the ORIGINAL Request object rather than the
    # JSON-shaped Hash. It defaults to nil, meaning NOT COMPUTED, where a
    # computed chain over a marker-free request journals `[]`: an offline
    # rewrite projection must not read "nobody measured" as "zero markers", so
    # absence IS the signal and nil is a value rather than a missing Null
    # Object.
    #
    # `requester` names who sent the request (agent, summarizer, handoff,
    # secret_oracle) so readers that pair a request with the agent's own usage
    # can skip the rest; nil is an older record and reads as the agent.
    #
    # `stands_on` is the turn digest the sender rendered over ({EventLog::Guards.stands_on}),
    # which joins a request to the timeline even after a cut rewrote its messages; nil is an
    # older record, or a sender with no timeline, and is left off the line.
    #
    # `prefix_chain_version` names the chain's FORMAT, and a computed chain
    # must carry it: {Bench::Rewrites} reads one format and refuses the rest,
    # since two formats' digests never agree and a comparison across them
    # would misread the change of format as a rewrite. A not-computed chain
    # carries none.
    class RequestSent
      include Journalable

      # The journaling constructor: every field is read off a live {Lain::Request},
      # whose members are already canonical, so this path asserts `normalized:`
      # and skips the deep re-walk of the full message history the keyword
      # constructor performs on arbitrary input -- one normalize pass per
      # payload, the only remaining walk being the digest's own.
      #
      # @param request [Lain::Request] the request as it left
      # @param requester [#to_s, nil] who sent it
      # @param prefix_chain [#seed, #entry] the sender's memo of its last walk, see {Lain::Request::PrefixChain}
      # @param stands_on [String, nil] the turn digest the request was rendered over
      def self.from(request, requester: nil, prefix_chain: Request::PrefixChain::NONE, stands_on: nil)
        new(digest: request.digest, payload: request.cache_payload, stream: request.stream,
            extra: request.extra, prefix_digests: request.prefix_digests(chain: prefix_chain),
            prefix_chain_version: Request::PREFIX_CHAIN_VERSION, requester:, stands_on:, normalized: true)
      end

      # A journaled record with no requester predates the field and was the
      # agent's, so nil reads as the agent.
      def self.agent?(record) = record["requester"].nil? || record["requester"] == "agent"

      # An unset requester or anchor is left off the line so the agent's own records stay
      # byte-identical to the journals written before the fields existed.
      def to_journal = omitting_defaults(super, Carriers::RequestSent, :requester, :stands_on)

      # `normalized: true` is a trust assertion, not an optimization hint: the
      # caller vouches that payload and extra are ALREADY canonical wire form
      # (String keys, sorted, deeply frozen). Only {.from} may make it -- a
      # wrong assertion corrupts journal bytes with no error anywhere. The
      # chain is normalized regardless: it arrives as small fresh Arrays that
      # still need freezing, at O(markers) cost.
      def initialize(digest:, payload:, stream:, extra:, prefix_digests: nil, prefix_chain_version: nil,
                     requester: nil, stands_on: nil, normalized: false)
        # check! and the hand freeze, not settle!: it runs on every round trip, and settling doubled the
        # cost of .from on a 64 KB request.
        Carriers::RequestSent.check!(stream:)
        raise ArgumentError, "prefix_digests needs a prefix_chain_version" if prefix_digests && !prefix_chain_version

        super(
          digest: digest.dup.freeze,
          payload: normalized ? payload : Canonical.normalize(payload),
          stream:,
          extra: normalized ? extra : Canonical.normalize(extra),
          prefix_digests: Canonical.normalize(prefix_digests),
          prefix_chain_version:,
          requester: requester&.then { -_1.to_s },
          stands_on: stands_on&.then { -_1.to_s }
        )
      end
    end
  end
end
