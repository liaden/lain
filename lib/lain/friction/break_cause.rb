# frozen_string_literal: true

module Lain
  module Friction
    # Names why a prompt prefix broke between two calls, from what a
    # `request_sent` record kept of the prefix. Anthropic's cache is a prefix
    # match over tools, then system, then messages, so the first layer that
    # differs is the cause and the checks run in that order.
    module BreakCause
      CAUSES = %i[tools_changed tool_order_changed system_changed effort_changed
                  render_changed rewound history_edited ttl_expired unknown].freeze

      NO_COMMON_TURN = "no common turn found"

      LABELS = { history_edited: "earlier messages edited", ttl_expired: "TTL expired",
                 render_changed: "the render changed (compaction, recall or workspace)",
                 rewound: "history rewound" }.freeze

      # Names and digests only: a Shape is held per call for a whole session,
      # so it must never keep payload bytes.
      Shape = Data.define(:tool_names, :tools_digest, :system_digest, :effort_digest, :at)

      # The cache TTL is not in the journal, so the 5 minute default is assumed.
      DEFAULT_TTL = 300

      # @param record [Hash] a `request_sent` journal record
      # @return [Shape, nil] nil when the payload was not recorded
      def self.shape_of(record)
        payload = record["payload"]
        return nil unless payload.is_a?(Hash)

        tools = Array(payload["tools"])
        Shape.new(tool_names: tools.map { |tool| tool.is_a?(Hash) ? tool["name"].to_s : "" }.freeze,
                  tools_digest: Canonical.digest(tools), system_digest: Canonical.digest(payload["system"]),
                  effort_digest: Canonical.digest(payload["reasoning"]), at: Stamp.iso8601(record["ts"]))
      end

      # @param before [Shape, nil]
      # @param after [Shape, nil]
      # @param from [String, nil] the turn digest the earlier request stood on
      # @param to [String, nil] the turn digest the later request stood on
      # @param store [Ext::Store] where both anchors live; an anchor it lacks is nothing to go on
      # @param ttl [Numeric] seconds a cache entry lives
      # @param cold [Boolean] whether the later call read nothing from the cache
      # @param rewound [Boolean] whether the journal holds a `rewound` record between the two requests;
      #   both then stand on the last journaled turn, so equal anchors cannot tell a rewind from growth
      # @return [Symbol] one of {CAUSES}
      def self.between(before, after, from: nil, to: nil, store: Dag::Factory.store, ttl: DEFAULT_TTL, cold: true,
                       rewound: false)
        return :unknown if before.nil? || after.nil?

        changed_layer(before, after) ||
          (expired?(before, after, ttl, cold) ? :ttl_expired : unexpired_cause(rewound, from, to, store))
      end

      def self.unexpired_cause(rewound, from, to, store)
        rewound ? :rewound : history_cause(from, to, store)
      end
      private_class_method :unexpired_cause

      # @return [String, nil] where a rewound session went back to, or that the two anchors share no
      #   turn; nil when the store lacks an anchor
      def self.rewind_point(from, to, store)
        earlier, later = anchors(store, from, to)
        return unless earlier

        common = earlier.diverge_at(later)
        common ? rewound_to(common, later) : NO_COMMON_TURN
      end

      def self.rewound_to(common, later)
        "rewound to #{Canonical.abbreviate(common.digest)}, turn #{later.checkout(common.digest).length}"
      end
      private_class_method :rewound_to

      def self.history_cause(from, to, store)
        earlier, later = anchors(store, from, to)
        return :history_edited unless earlier

        earlier.ancestor_of?(later) ? :render_changed : :rewound
      end
      private_class_method :history_cause

      # Both anchors as timelines over the one store, or nil when it lacks either. `key?` is true
      # for any object, not only events; an anchor is always an event digest, so holding it means
      # the checkout will not raise.
      def self.anchors(store, from, to)
        return unless held?(store, from) && held?(store, to)

        base = Dag::Factory.timeline(store:)
        [base.checkout(from), base.checkout(to)]
      end
      private_class_method :anchors

      def self.held?(store, digest) = !digest.nil? && store.key?(digest)
      private_class_method :held?

      def self.changed_layer(before, after)
        return tools_cause(before, after) if before.tools_digest != after.tools_digest
        return :system_changed if before.system_digest != after.system_digest

        :effort_changed if before.effort_digest != after.effort_digest
      end
      private_class_method :changed_layer

      def self.tools_cause(before, after)
        reordered = before.tool_names != after.tool_names && before.tool_names.sort == after.tool_names.sort
        reordered ? :tool_order_changed : :tools_changed
      end
      private_class_method :tools_cause

      def self.expired?(before, after, ttl, cold)
        cold && before.at && after.at && after.at - before.at > ttl
      end
      private_class_method :expired?
    end
  end
end
