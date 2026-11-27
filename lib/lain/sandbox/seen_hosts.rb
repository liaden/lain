# frozen_string_literal: true

module Lain
  module Sandbox
    # The hostnames each lineage has been shown, and the ones the human named. A leave to a host that only a
    # tool result showed is foreign: text a file or a page carried is not an instruction. A host the human
    # typed is never foreign, whatever a tool result also says.
    #
    # A spawn record names no child, so a child's lineage is the label its tool calls carry, and it takes
    # what the main lineage had seen at its first call. What a child is handed as its task is not folded.
    class SeenHosts < Journal::Projection
      MAIN = "main"

      URL = %r{[a-z][a-z0-9+.-]*://(?:[^/\s?#@]*@)?(?<host>[a-z0-9.-]+)}i
      HOST_PORT = %r{(?<![\w.@/-])(?<host>(?:[a-z0-9-]+\.)+[a-z0-9-]+):\d{1,5}\b}i
      BARE = %r{(?<![\w.@/-])(?<host>(?:[a-z0-9-]+\.)+[a-z]{2,})\b}i
      SHOWN = [URL, HOST_PORT].freeze
      TYPED = [URL, HOST_PORT, BARE].freeze

      # Folds the journal the chat is writing, so a reader holding the chat's observers always asks the fold
      # up to the record just written. The chronicle tells one observer from 2 journals under 2 monitors, so
      # the read and the step take this object's own lock.
      class Live
        # @param projection [SeenHosts] the fold to continue
        def initialize(projection = SeenHosts.unit)
          @projection = projection
          @lock = Mutex.new
        end

        # @return [SeenHosts]
        def projection = @lock.synchronize { @projection }

        # @param entry [Hash, #to_journal]
        # @return [self]
        def <<(entry)
          @lock.synchronize { @projection = @projection.step(entry) }
          self
        end
      end

      # @return [SeenHosts]
      def self.unit = new

      # @param state [Hash] the fold so far; none for the fold over no records
      def initialize(state = { seen: {}, named: [], calls: {} })
        super
      end

      # @param record [Telemetry::Journalable, Telemetry::Untyped, Hash]
      # @return [SeenHosts] self for a record that shows no host and names no lineage
      def step(record)
        case record
        when Telemetry::ToolCalled then called(record)
        when Telemetry::ToolOutput then shown(calls.fetch(record.tool_use_id, MAIN), record.tool_use_id, record.bytes)
        when Telemetry::Untyped then turn(record.fields)
        when Hash then turn(record)
        else self
        end
      end

      # @param host [String]
      # @param lineage [String] {MAIN} or a child's label
      # @return [Boolean] whether a tool result showed the host to the lineage and the human never named it
      def foreign?(host, lineage:)
        host = self.class.normalize(host)
        seen_by(lineage).key?(host) && !named.include?(host)
      end

      # @return [String, nil] the first call that showed the host to the lineage
      def shown_by(host, lineage:) = seen_by(lineage)[self.class.normalize(host)]

      # @param text [String]
      # @param shapes [Array<Regexp>]
      # @return [Array<String>] each host in the text, in the order first met
      def self.hosts_in(text, shapes)
        shapes.flat_map { |shape| text.scan(shape).flatten }.map { normalize(_1) }.uniq
      end

      # @return [String]
      def self.normalize(host) = host.downcase.chomp(".")

      private

      def seen = state.fetch(:seen)

      def named = state.fetch(:named)

      def calls = state.fetch(:calls)

      def seen_by(lineage) = seen.fetch(lineage, {})

      # A lineage's first record takes main's set as it stands then, and it never reads main again.
      def held(lineage) = seen.fetch(lineage) { seen.fetch(MAIN, {}) }

      def with(**changes) = self.class.new(state.merge(changes))

      def called(record)
        return self if record.phase != "start" || record.who.empty? || calls.key?(record.tool_use_id)

        with(calls: calls.merge(record.tool_use_id => record.who),
             seen: seen.key?(record.who) ? seen : seen.merge(record.who => held(record.who)))
      end

      def shown(lineage, call, text)
        found = self.class.hosts_in(text.to_s, SHOWN)
        known = held(lineage)
        fresh = found.reject { known.key?(_1) }
        return self if fresh.empty?

        with(seen: seen.merge(lineage => known.merge(fresh.to_h { [_1, call] })))
      end

      def turn(fields)
        fields = fields.deep_stringify_keys
        body = fields["type"] == "child_turn" ? fields["payload"] : fields
        return self unless %w[turn child_turn].include?(fields["type"]) && body["role"] == "user"

        typed = fields["type"] == "turn"
        Array(body["content"]).inject(self) { |folded, block| folded.block(block, typed) }
      end

      protected

      def block(block, typed)
        case block["type"]
        when "tool_result" then shown(calls.fetch(block["tool_use_id"], MAIN), block["tool_use_id"],
                                      flatten(block["content"]))
        when "text" then typed ? typed_by_human(block["text"].to_s) : self
        else self
        end
      end

      private

      def typed_by_human(text)
        hosts = self.class.hosts_in(text, TYPED) - named
        hosts.empty? ? self : with(named: [*named, *hosts])
      end

      def flatten(content) = content.is_a?(Array) ? content.map { _1["text"] }.join("\n") : content.to_s
    end
  end
end
