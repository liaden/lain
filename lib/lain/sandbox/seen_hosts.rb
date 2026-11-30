# frozen_string_literal: true

module Lain
  module Sandbox
    # The hostnames each lineage has been shown, and the ones the human named. A leave to a host that only a
    # tool result showed is foreign: text a file or a page carried is not an instruction. A host the human
    # typed is never foreign, whatever a tool result also says.
    #
    # A child's lineage is the spawn its tool calls carry, never the label, which the model may give to 2
    # children. It takes what its parent had been shown at the spawn, so a set it shares with its parent is an
    # edge to the parent's and never a copy. Whatever cannot be placed counts for more lineages, never fewer:
    # what an unplaced call was shown counts for all of them, and a child whose parent cannot be told takes
    # every set. What a child is handed as its task is not folded. 2 cases still answer not foreign wrongly: a
    # child whose start for an id another child also started is lost, since its own result, or the spawn its
    # call made, then counts as the other's, and a child whose turn is byte for byte main's, since the scribe
    # writes that turn as main's alone and a spawn made from it takes main's set.
    class SeenHosts < Journal::Projection
      MAIN = "main"
      UNPLACED = "unplaced"
      EVERY = "every"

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

      # Which children started a call id. A provider that mints ids repeats them, so an id names no one agent.
      #
      # @!attribute [r] child
      #   @return [String, nil] the first spawn that started it, or {UNPLACED}
      # @!attribute [r] shared
      #   @return [Integer, nil] when a second spawn started it
      Call = Data.define(:child, :shared) do
        # @return [String] the lineage a child turn's result of this id was shown to
        def child_lineage = shared || child.nil? ? UNPLACED : child

        # Only the main chat's calls write an output, and they journal no start, so one whose id a child
        # started too may be main's.
        #
        # @return [String] the lineage an output of this id was shown to
        def output_lineage = child.nil? ? MAIN : UNPLACED

        def started_by(lineage, now)
          return with(child: lineage) if child.nil?

          child == lineage ? self : with(shared: shared || now)
        end
      end

      NOT_STARTED = Call.new(child: nil, shared: nil)

      # One host shown to one lineage, by which call and when in the fold.
      Sighting = Data.define(:call, :at)

      # A lineage holding what another had been shown before a moment in the fold.
      Edge = Data.define(:to, :at)

      NOTHING = { now: 0, seen: {}, named: [], calls: {}, turns: {}, edges: {}, child_spawner: false }.freeze

      # @return [SeenHosts]
      def self.unit = new

      # @param state [Hash] the fold so far; none for the fold over no records
      def initialize(state = NOTHING)
        super
      end

      # @param record [Telemetry::Journalable, Telemetry::Untyped, Hash]
      # @return [SeenHosts] self for a record that shows no host and names no lineage
      def step(record)
        case record
        when Telemetry::ToolCalled then called(record)
        when Telemetry::ToolOutput then output(record)
        when Telemetry::ChildTurn then child_turn(record.digest, record.payload)
        when Telemetry::Message then record.kind == :spawn ? spawned(record) : self
        when Telemetry::Untyped then untyped(record.fields)
        when Hash then untyped(record)
        else self
        end
      end

      # @param host [String]
      # @param lineage [String] {MAIN} or a child's spawn digest
      # @return [Boolean] whether a tool result showed the host to the lineage and the human never named it
      def foreign?(host, lineage:)
        host = self.class.normalize(host)
        !named.include?(host) && sightings(host, lineage).any?
      end

      # @return [String, nil] the first call that showed the host to the lineage
      def shown_by(host, lineage:) = sightings(self.class.normalize(host), lineage).min_by(&:at)&.call

      # @param text [String]
      # @param shapes [Array<Regexp>]
      # @return [Array<String>] each host in the text, in the order first met
      def self.hosts_in(text, shapes)
        shapes.flat_map { |shape| text.scan(shape).flatten }.map { normalize(_1) }.uniq
      end

      # @return [String]
      def self.normalize(host) = host.downcase.chomp(".")

      protected

      def shown(lineage, call, text)
        own = seen.fetch(lineage, {})
        fresh = self.class.hosts_in(text.to_s, SHOWN).reject { own.key?(_1) }
        return self if fresh.empty?

        moved(seen: seen.merge(lineage => own.merge(fresh.to_h { [_1, Sighting.new(call:, at: now)] })))
      end

      def typed_by_human(text)
        hosts = self.class.hosts_in(text, TYPED) - named
        hosts.empty? ? self : with(named: [*named, *hosts])
      end

      def holding(lineage, owners)
        added = owners.uniq.map { |owner| Edge.new(to: owner, at: now) }
        moved(edges: edges.merge(lineage => [*edges[lineage], *added]))
      end

      def started(id, before, after) = after == before ? self : moved(calls: calls.merge(id => after))

      # The scribe writes 2 children's identical turns once, so a later starter of an id may have been shown
      # what is on record only for the first. A lineage with no spawn record already holds every set.
      def sharing(lineage, call)
        return self unless call.shared && edges.key?(lineage) && lineage != call.child
        return self if edges.fetch(lineage).any? { _1.to == call.child && _1.at >= call.shared }

        holding(lineage, [call.child])
      end

      private

      def now = state.fetch(:now)

      def seen = state.fetch(:seen)

      def named = state.fetch(:named)

      def calls = state.fetch(:calls)

      def turns = state.fetch(:turns)

      def edges = state.fetch(:edges)

      def call(id) = calls.fetch(id, NOT_STARTED)

      def with(**changes) = self.class.new(state.merge(changes))

      def moved(**changes) = with(**changes, now: now + 1)

      def sightings(host, lineage)
        reach(lineage).filter_map { |owner, before| sighting(host, owner, before) }
      end

      def sighting(host, owner, before)
        found = seen.dig(owner, host)
        found if found && found.at < before
      end

      # Each lineage whose set this one holds, and the moment it holds it up to. A set held to a later moment
      # includes the set held to an earlier one, so only a later visit is walked again, and 2 lineages that
      # hold each other's sets end.
      def reach(lineage)
        found = { UNPLACED => now }
        pending = [Edge.new(to: lineage, at: now)]
        until pending.empty?
          edge = pending.shift
          if edge.at > found.fetch(edge.to, -1)
            found[edge.to] = edge.at
            pending.concat(held(edge))
          end
        end
        found
      end

      # A lineage no spawn record named has no known parent, so it holds every set.
      def held(edge)
        return [] if edge.to == MAIN
        return seen.keys.map { |owner| edge.with(to: owner) } unless edges.key?(edge.to)

        edges.fetch(edge.to).select { |one| one.at < edge.at }
      end

      def called(record)
        lineage = lineage_of(record)
        return self if record.phase != "start" || lineage == MAIN

        before = call(record.tool_use_id)
        after = before.started_by(lineage, now)
        fold = edges.key?(lineage) ? self : with(child_spawner: true)
        fold.started(record.tool_use_id, before, after).sharing(lineage, after)
      end

      def lineage_of(record)
        return record.spawn unless record.spawn.empty?

        record.who.empty? ? MAIN : UNPLACED
      end

      def output(record) = shown(call(record.tool_use_id).output_lineage, record.tool_use_id, record.bytes)

      def spawned(record)
        resumed = record.payload["resumed_from"]
        fold = spawner?(record.payload["only"]) ? with(child_spawner: true) : self
        return fold.holding(record.digest, [owner(record.payload["spawned_from"])]) unless resumed

        fold.holding(record.digest, [resumed, resumer(record)])
      end

      # A spawn names the root of its spawner's chain, which an inherit child and a child given main's opening
      # prompt share with main, so it names main only while no child can have held the tool that resumes.
      def resumer(record) = state.fetch(:child_spawner) ? EVERY : owner(record.from)

      # A policy that names no tools withholds none.
      def spawner?(only) = only.nil? || only.empty? || only.include?(Tools::Subagent::NAME)

      # The lineage that committed a turn. A child's turn names no spawn, so it is read off the starts of the
      # calls the turn made.
      def owner(digest)
        ids = turns.fetch(digest, [])
        return MAIN if ids == MAIN

        children = ids.map { call(_1) }.select(&:child).map(&:child_lineage).uniq
        children.one? && children != [UNPLACED] ? children.first : EVERY
      end

      def untyped(fields)
        type = fields["type"] || fields[:type]
        return self unless %w[turn child_turn].include?(type.to_s)

        fields = fields.deep_stringify_keys
        type.to_s == "turn" ? main_turn(fields) : child_turn(fields["digest"], fields["payload"])
      end

      def main_turn(fields)
        fold = committed(fields["digest"], MAIN)
        return fold unless fields["role"] == "user"

        blocks(fields, "text").inject(told(fold, fields) { MAIN }) do |folded, block|
          folded.typed_by_human(block["text"].to_s)
        end
      end

      def child_turn(digest, body)
        ids = blocks(body, "tool_use").map { _1["id"] }
        fold = ids.empty? ? self : committed(digest, ids)
        told(fold, body) { |id| call(id).child_lineage }
      end

      # A turn main and a child both committed names neither.
      def committed(digest, by)
        return self if digest.nil? || turns[digest] == by

        with(turns: turns.merge(digest => turns.key?(digest) ? [] : by))
      end

      def told(fold, body)
        blocks(body, "tool_result").inject(fold) do |folded, block|
          id = block["tool_use_id"]
          folded.shown(yield(id), id, flatten(block["content"]))
        end
      end

      def blocks(body, type) = Array(body["content"]).select { _1["type"] == type }

      # Read apart and joined, since the model reads a host split over 2 blocks as 1.
      def flatten(content)
        return content.to_s unless content.is_a?(Array)

        texts = content.map { _1["text"] }
        "#{texts.join("\n")}\n#{texts.join}"
      end
    end
  end
end
