# frozen_string_literal: true

require "json"

module Lain
  module Telemetry
    module Carriers
      # `plan` and `observed` are untyped: the trace lists inside them can be large, which interning would pin.
      class Exec < Declarative::Carrier
        attribute :tool_use_id, :lain_interned
        attribute :plan
        attribute :observed
        validates :tool_use_id, presence: { message: "must name the call this record is about, got nil" }
        validate :names_known_values

        private

        # The shell tier's own names, held verbatim here so a fourth added there and not here refuses loudly.
        def names_known_values
          { "verdict" => %w[allow deny abstain], "arm" => %w[term string] }.each do |key, known|
            named = plan[key]
            next if named.nil? || known.include?(named)

            errors.add(:plan, "#{key} must be #{known[0..-2].join(", ")} or #{known.last}, got #{named}")
          end
        end
      end
    end

    # The one record of a bash call's execution, on either boundary arm: what was decided and set up before the
    # command ran (`plan`: the shell verdict and arm, the resolved stages, the profile or the sandbox's parts, the
    # grants) and what the call did (`observed`: the programs it started, the refusals, the connects, what a
    # scan held). Both halves are string-keyed JSON, so a record reads back equal to the one written.
    #
    # A call run unsandboxed because the human allowed it says `"sandbox" => "none"` and why in `"reason"`.
    #
    # Under a traced profile the trace is an audit trail and not tamper-proof; `observed["incomplete"]` and
    # `["truncated"]` say the lists are a prefix, and then absence proves nothing.
    Exec = Data.define(:tool_use_id, :plan, :observed) do
      include Journalable

      def initialize(tool_use_id:, plan: {}, observed: {})
        super(**Carriers::Exec.settle!(tool_use_id:, plan: self.class.plain(plan),
                                       observed: self.class.plain(observed)))
      end

      # @param value [Hash]
      # @return [Hash{String=>Object}] frozen, with every key and symbol value a String
      def self.plain(value) = Ractor.make_shareable(JSON.parse(JSON.generate(cleaned(value))))

      # A path need not be UTF-8, and the generator refuses one that is not; the bad bytes are named instead, as
      # Utf8.escaped names them, so the record of a call that ran is never lost to a spelling.
      def self.cleaned(value)
        case value
        when Hash then value.to_h { |key, item| [cleaned(key), cleaned(item)] }
        when Array then value.map { cleaned(_1) }
        when String then value.dup.force_encoding(Encoding::UTF_8).scrub { |bad| bad.bytes.map { format("\\x%02X", _1) }.join }
        else value
        end
      end
      private_class_method :cleaned
    end

    class Exec
      # Collects the halves of one call's {Exec} while the call runs. The bash tool opens it with the plan, and
      # the exec backend under it adds what it set up and saw, reaching it through {.current} as {CallContext}
      # is reached, so no exec signature carries it.
      class Draft
        KEY = :lain_exec_draft

        # What an exec outside a bash call adds to: nothing is kept.
        module Null
          def self.plan(**) = self
          def self.observe(**) = self
          def self.null? = true
        end

        # @return [Draft, Null] the call this fiber is inside, or {Null}
        def self.current = Fiber[KEY] || Null

        # @param draft [Draft]
        # @yield with the draft current
        # @return the block's value
        def self.within(draft)
          previous = Fiber[KEY]
          Fiber[KEY] = draft
          yield
        ensure
          Fiber[KEY] = previous
        end

        # Joins the draft a bash call opened, or opens one and writes it when the block ends, so a backend run
        # outside a bash call still leaves its record. A journal that cannot take the record fails a call that
        # ran, and never replaces the error of one that raised.
        #
        # @param tool_use_id [String]
        # @param journal [#<<]
        # @yieldparam draft [Draft]
        # @return the block's value
        def self.joined(tool_use_id, journal)
          return yield(current) unless current.null?

          draft = new(tool_use_id:)
          ran = false
          result = within(draft) { yield draft }
          ran = true
          result
        ensure
          settle(draft, journal, ran:)
        end

        def self.settle(draft, journal, ran:)
          journal << draft.record if draft
        rescue StandardError => e
          raise if ran

          draft.lost(journal, e)
        end
        private_class_method :settle

        # @param tool_use_id [String]
        # @raise [ArgumentError] for a call that names no id, before anything runs
        def initialize(tool_use_id:)
          @tool_use_id = Exec.new(tool_use_id:).tool_use_id
          @plan = {}
          @observed = {}
        end

        # @param fields [Hash] set on the plan half; a list joins the one already there, any other value replaces
        # @return [self]
        def plan(**fields) = add(@plan, fields)

        # @param fields [Hash] as {#plan}, on the observed half
        # @return [self]
        def observe(**fields) = add(@observed, fields)

        def null? = false

        # Says in the journal that this call's record could not be written, since a record that fails to build must
        # not cost the call its result and must not vanish either. A journal that cannot take this has no one to tell.
        #
        # @param journal [#<<]
        # @param error [StandardError] what stopped the record
        # @return [void]
        def lost(journal, error)
          journal << ObserverFailed.new(hook: :exec_record, digest: @tool_use_id,
                                        message: "#{error.class}: #{error.message}")
        rescue StandardError
          nil
        end

        # @return [Exec]
        def record = Exec.new(tool_use_id: @tool_use_id, plan: @plan, observed: @observed)

        private

        def add(half, fields)
          fields.each do |name, value|
            key = name.to_s
            half[key] = value.is_a?(Array) && half[key].is_a?(Array) ? (half[key] + value).uniq : value
          end
          self
        end
      end
    end
  end
end
