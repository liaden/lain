# frozen_string_literal: true

module Lain
  module Tripwire
    # What each lineage has done that makes a later leave worth a human's eye, as a fold over the session's records.
    # A mark never decays. A child starts with the marks its parent held at the spawn, and its parent takes the
    # child's when a completion message ends the spawn.
    #
    # The state is the ordered set of facts the records told, replayed to read a lineage's marks. Facts that place a
    # record (a call's start, a turn's calls, a park's call) replay first, since the call may sit in the other half of
    # a split journal. `combine` is associative and idempotent, and a homomorphism over concatenation in time order;
    # it does not commute, since whether a read came before a spawn decides what the child holds. A call no start
    # placed is main's; one several children started counts for each; a record naming no call counts for every
    # lineage. `foreign_target` is set by a park, or a session admit, that says its host first appeared in tool
    # output. `leave_refused` is a policy refusal of a grant or host a human had said no to: in the lineage that
    # asked, or, when the refusal names no lineage, in each lineage that holds that no. A park naming no grant asks
    # nothing.
    class Marks < Journal::Projection
      NAMES = %i[touched_secret foreign_target leave_refused host_run_write].freeze

      MAIN = Sandbox::SeenHosts::MAIN
      UNPLACED = Sandbox::SeenHosts::UNPLACED
      NO_MARKS = {}.freeze
      PLACING = %i[start turn placed at].freeze
      POLICY_REFUSALS = %i[ungranted judge_denied].freeze
      UNMASK = "unmask:"

      # What a mark says of the record that set it, for a human reading why a call was held.
      Held = Data.define(:kind, :subject, :at) do
        def initialize(kind:, subject:, at: nil) = super(kind: -kind.to_s, subject: -subject.to_s, at: at && -at.to_s)

        # @param record [Telemetry::Journalable, Telemetry::Untyped]
        # @param at [String, nil] when the record was written, where the fold was told
        def self.of(record, at)
          new(kind: record.journal_type, subject: subject_of(record), at:)
        end

        def self.subject_of(record)
          case record
          when Telemetry::SourceMasked then record.key
          when Telemetry::SearchRedacted, Telemetry::ReadReleased, Telemetry::ReadRefused then record.path
          when Telemetry::LeaveRequested then Sandbox::Grants::Subject.new(kind: record.kind, name: record.subject)
          when Telemetry::ProxyRefused then Sandbox::Grants::Subject.new(kind: :host, name: record.host.to_s)
          when Telemetry::Park then record.subject["grant"] || record.summary
          else ""
          end.to_s
        end
      end

      # @param homes [Array<String>] the state homes of lain; only the directories lain itself writes in them are
      #   exempt, since a read of what it keeps there marks nothing
      # @return [Marks]
      def self.unit(homes: []) = new({ log: {}.freeze, homes: LainHomes.new(homes) })

      # @param state [Hash] the facts so far and the homes; none for the fold over no records
      def initialize(state = { log: {}.freeze, homes: LainHomes.new([]) }) = super

      # @param record [Telemetry::Journalable, Telemetry::Untyped]
      # @param at [String, #call, nil] when the record was written, or what answers it; {#held} says it of the marks
      # @return [Marks] self for a record that tells no fact
      def step(record, at: nil)
        facts = Facts.new(record, homes, at).to_a
        fresh = facts.reject { log.key?(_1) }
        fresh.empty? ? self : joined(log.merge(fresh.to_h { [_1, true] }))
      end

      # @param other [Marks]
      # @return [Marks]
      def combine(other) = joined(log.merge(other.log))

      # @param lineage [String] {MAIN} or a child's spawn digest
      # @return [Hash{Symbol=>Telemetry::Journalable}] each mark held, with the first record that set it
      def for(lineage) = Replay.new(log.keys).marks(lineage)

      # @param lineage [String] {MAIN} or a child's spawn digest
      # @return [Hash{Symbol=>Held}] each mark held, with what the record that set it says
      def held(lineage) = Replay.new(log.keys).held(lineage)

      # @return [Hash{Symbol=>Hash}] every lineage's marks
      def value = Replay.new(log.keys).all

      protected

      def log = state.fetch(:log)

      def homes = state.fetch(:homes)

      private

      def joined(merged) = self.class.new({ log: merged, homes: })

      # Folding keeps the facts, not the lineages they land in, because placing needs a record the other half may hold.
      class Facts
        def initialize(record, homes, at)
          @record = record
          @homes = homes
          @at = at
        end

        # @return [Array<Array>]
        def to_a
          told = tell
          (told.empty? || !(stamp = stamped) ? told : [*told, [:at, @record, stamp]]).map(&:freeze)
        end

        private

        # A clock is read only for a record that tells a fact, so a reader sharing one is not made to tick for the rest.
        def stamped = @at.respond_to?(:call) ? @at.call : @at

        def tell
          case @record
          when Telemetry::ToolCalled then called
          when Telemetry::ChildTurn then turn_calls
          when Telemetry::Message then message
          when Telemetry::SourceMasked then secret(@record.key)
          when Telemetry::SearchRedacted, Telemetry::ReadReleased, Telemetry::ReadRefused then secret(@record.path)
          when Telemetry::LeaveRequested then left
          when Telemetry::ProxyRefused then proxied
          when Telemetry::ProxyAdmitted then admitted
          when Telemetry::Park then parked
          when Telemetry::Answer then human_no? ? [[:denied, @record.park_id]] : []
          else []
          end
        end

        def secret(path) = @homes.own?(path) ? [] : [mark(:touched_secret, by_call(@record.tool_use_id))]

        def mark(name, scope) = [:mark, name, scope, @record]

        def by_call(id) = [:call, id]

        def by_spawn(spawn) = [:spawn, spawn.to_s]

        def called
          return [] unless @record.phase == "start"

          lineage = placed(@record)
          lineage ? [[:start, @record.tool_use_id, lineage]] : []
        end

        def placed(record)
          return record.spawn unless record.spawn.empty?

          UNPLACED unless record.who.empty?
        end

        def human_no? = @record.verdict == "deny" && @record.answered_by == "human"

        def turn_calls
          uses = Array(@record.payload["content"]).select { _1.is_a?(Hash) && _1["type"] == "tool_use" }
          uses.empty? ? [] : [[:turn, @record.digest, uses.map { _1["id"] }]]
        end

        def message
          return [[:spawn, @record.digest, @record.payload["spawned_from"].to_s]] if @record.kind == :spawn

          ended = @record.causal_parents.select { Journal::Projection::Lineage::NOT_FOLLOWED.with(@record, _1).complete? }
          ended.empty? ? [] : [[:done, ended]]
        end

        def left
          scope = by_call(@record.tool_use_id)
          own = @record.kind == :host_run_write ? [mark(:host_run_write, scope)] : []
          return own unless @record.refused

          key = Sandbox::Grants::Subject.new(kind: @record.kind, name: @record.subject).to_s
          [*own, [:ask, key, scope, @record], [:refuse, key, scope]]
        end

        def admitted = @record.foreign ? [mark(:foreign_target, by_spawn(@record.spawn))] : []

        def proxied
          return [] unless @record.host && POLICY_REFUSALS.include?(@record.klass)

          scope = [:call_id, @record.call]
          key = Sandbox::Grants::Subject.new(kind: :host, name: @record.host.to_s).to_s
          [[:ask, key, scope, @record]]
        end

        def parked
          return [] unless @record.kind == "approval"

          scope = by_spawn(@record.spawn)
          key = @record.subject["grant"] || @record.grant_subject
          asks = key ? [[:ask, key, scope, @record], [:parked, @record.park_id, key, scope]] : []
          [*unmasking(scope), *foreign(scope), *placing, *asks]
        end

        def unmasking(scope)
          grant = @record.subject["grant"].to_s
          return [] unless grant.start_with?(UNMASK)

          @homes.own?(grant.delete_prefix(UNMASK)) ? [] : [mark(:touched_secret, scope)]
        end

        def foreign(scope) = @record.foreign ? [mark(:foreign_target, scope)] : []

        def placing
          call = @record.subject["call_id"]
          call ? [[:placed, call, @record.spawn.to_s]] : []
        end
      end
      private_constant :Facts

      # What lain writes under its state home and a user's secret never lands in: reading it all day marked most
      # lineages. Anything else under the home, a checkout kept there included, is the user's. A path is judged by its
      # lexical form, so one climbing out of a directory is not its own. A researcher's scratch counts, but `research`
      # is no kind of its own, since that would also exempt research/<key>/worktrees, the user's repos checked out
      # for a spike.
      class LainHomes
        SCRATCH = %r{\Aresearch/[^/]+/scratch/}

        def initialize(homes)
          @homes = homes.map { -File.join(_1) }.freeze
          @directories = ProjectDir.written_by_lain(@homes).map(&:-@).freeze
          freeze
        end

        def ==(other) = other.is_a?(self.class) && homes == other.homes

        alias eql? ==

        def hash = homes.hash

        def own?(path)
          text = path.to_s
          return false unless text.start_with?("/")

          full = File.expand_path(text)
          @directories.any? { full.start_with?("#{_1}/") } || scratch?(full)
        end

        protected

        attr_reader :homes

        private

        def scratch?(full) = @homes.any? { full.start_with?("#{_1}/") && SCRATCH.match?(full.delete_prefix("#{_1}/")) }
      end
      private_constant :LainHomes

      # Placing facts go first so where a mark lands never depends on whether its call's start was read before it.
      class Replay
        def initialize(log)
          @starts = Hash.new { |hash, id| hash[id] = [] }
          @turns = {}
          @parents = {}
          @held = Hash.new { |hash, lineage| hash[lineage] = {} }
          @placed = {}
          @refused = Set.new
          @parked = {}
          @at = {}
          placing, told = log.partition { PLACING.include?(_1.first) }
          (placing + told).each { |fact| play(fact) }
        end

        def marks(lineage)
          @held.fetch(UNPLACED, NO_MARKS).merge(@held.fetch(lineage, NO_MARKS)) { |_, a, _| a }.freeze
        end

        def held(lineage) = marks(lineage).transform_values { Held.of(_1, @at[_1]) }

        def all = @held.keys.to_h { [_1, marks(_1)] }

        private

        def play(fact)
          kind, *rest = fact
          case kind
          when :start then @starts[rest[0]] |= [rest[1]]
          when :turn then @turns[rest[0]] = rest[1]
          when :at then @at[rest[0]] ||= rest[1]
          when :placed then @placed[rest[0]] = [rest[1].empty? ? MAIN : rest[1]]
          else told(kind, rest)
          end
        end

        def told(kind, rest)
          case kind
          when :spawn then spawned(*rest)
          when :done then completed(rest[0])
          when :mark then marked(*rest)
          when :ask then asked(*rest)
          when :refuse then refuse(*rest)
          when :parked then @parked[rest[0]] = rest[1..]
          when :denied then denied(rest[0])
          end
        end

        def spawned(spawn, head)
          parent = spawning_lineage(head)
          @parents[spawn] = parent
          @held[spawn] = held_from(parent)
        end

        def completed(cited)
          cited.select { @parents.key?(_1) }.each { join(@parents.fetch(_1), @held[_1]) }
        end

        def marked(name, scope, record) = lineages(scope).each { @held[_1][name] ||= record }

        def asked(key, scope, record)
          asking(key, scope).select { @refused.include?([_1, key]) }.each { @held[_1][:leave_refused] ||= record }
        end

        def asking(key, scope)
          here = lineages(scope)
          return here unless here == [UNPLACED]

          @refused.filter_map { |lineage, refused| lineage if refused == key && lineage != UNPLACED }
        end

        def refuse(key, scope) = lineages(scope).each { @refused << [_1, key] }

        def denied(park_id)
          key, scope = @parked[park_id]
          refuse(key, scope) if scope
        end

        def lineages(scope)
          kind, id = scope
          case kind
          when :call then call_lineages(id)
          when :call_id then @placed.fetch(id, [UNPLACED])
          else [id.empty? ? MAIN : id]
          end
        end

        def call_lineages(id)
          return [UNPLACED] if id.to_s.empty?

          @starts.key?(id) ? @starts.fetch(id) : [MAIN]
        end

        def join(parent, marks)
          into = parent == :every ? [MAIN, *@held.keys].uniq : [parent]
          into.each { |lineage| marks.each { |name, record| @held[lineage][name] ||= record } }
        end

        def held_from(parent)
          parent == :every ? @held.values.inject({}) { |all, held| held.merge(all) } : @held.fetch(parent, NO_MARKS).dup
        end

        def spawning_lineage(head)
          ids = @turns[head]
          return MAIN unless ids

          owners = ids.flat_map { call_lineages(_1) }.uniq
          owners.one? && owners != [UNPLACED] ? owners.first : :every
        end
      end
      private_constant :Replay
    end
  end
end
