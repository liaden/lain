# frozen_string_literal: true

module Lain
  module CLI
    Arms = Data.define(:confine, :judge_facts, :tripwire, :judge_denials, :boundary, :judge_history)

    # The bench arms a run is started with, parsed from the chat flags once so
    # every consumer reads one answer. The workspace sandbox is on unless a flag
    # turns it off, and the observe-only tripwire is always on: neither refuses a
    # call the ladder would allow, and the sandbox degrades loudly where the
    # kernel lacks a layer. The bash boundary is the sandbox unless --boundary
    # ladder says otherwise, and it does refuse: a root that is or holds the home
    # or lain's state, and a hidden directory a call asks to run in. Judge facts
    # stay off because they change what the judge decides. Judge denials stay
    # off: both other values change who answers a call the judge refused.
    class Arms
      # A flag value outside an arm's set, loud and naming the allowed values. It
      # subclasses {Lain::Error} so the exe maps it to a clean Thor::Error.
      class Unknown < Error; end

      CONFINE = %i[off classes reader workspace].freeze
      # The confine arms that put bash in a sandbox; the others leave it to the approval ladder.
      SANDBOXED = %i[reader workspace].freeze
      JUDGE_FACTS = %i[off facts request].freeze
      TRIPWIRE = %i[observe stop].freeze
      JUDGE_DENIALS = %i[off escalate_only].freeze
      BOUNDARY = %i[ladder sandbox].freeze
      JUDGE_HISTORY = %i[off calls calls_and_grants].freeze
      # Each arm's values, weakest first.
      SETS = { confine: CONFINE, judge_facts: JUDGE_FACTS, tripwire: TRIPWIRE, judge_denials: JUDGE_DENIALS,
               boundary: BOUNDARY, judge_history: JUDGE_HISTORY }.freeze

      # @param options [Hash] the parsed chat flags; an unset arm takes its value from `over`
      # @param over [Arms] what an unset arm runs: the launch defaults, a
      #   resumed session's recorded arms, or {UNSET} to keep only what was
      #   typed. Positional, because callers pass the flags as a braceless
      #   hash, which Ruby would read as keywords.
      # @option options [String, nil] :confine one of {CONFINE}
      # @option options [String, nil] :judge_facts one of {JUDGE_FACTS}
      # @option options [String, nil] :tripwire one of {TRIPWIRE}
      # @option options [String, nil] :judge_denials one of {JUDGE_DENIALS}
      # @option options [String, nil] :boundary one of {BOUNDARY}
      # @option options [String, nil] :judge_history one of {JUDGE_HISTORY}
      # @return [Arms]
      # @raise [Unknown] on a value outside an arm's set
      def self.from(options, over = DEFAULT) = resolve(options, over) { |arm| "unknown #{flag(arm)} value" }

      # An arm the header left out was off, because {#to_header} writes only
      # the arms that are on; a header older than the arms reads as {OFF}, the
      # weakest value of each arm, which for the tripwire is still observe.
      #
      # @param header [Hash] a session header record
      # @return [Arms]
      # @raise [Unknown] on a recorded value outside an arm's set
      def self.from_header(header)
        recorded = (header["arms"] || {}).transform_keys(&:to_sym)
        resolve(recorded, OFF) { |arm| "the session header records #{arm}" }
      end

      # @param arm [Symbol] one of {SETS}' keys
      # @return [String] the chat flag that sets it
      def self.flag(arm) = "--#{arm.to_s.tr("_", "-")}"

      def self.resolve(values, over)
        new(**SETS.to_h { |arm, allowed| [arm, pick(values[arm], allowed, over.public_send(arm)) { yield arm }] })
      end
      private_class_method :resolve

      def self.pick(value, allowed, default)
        return default if value.nil?
        return value.to_sym if allowed.map(&:to_s).include?(value.to_s)

        raise Unknown, "#{yield} #{value.to_s.inspect}, expected one of #{allowed.join(", ")}"
      end
      private_class_method :pick

      # @return [Hash{String=>String}] the arms that are on. An unset arm is
      #   dropped, so a typed-only view ({UNSET} laid under the flags) cannot
      #   write an empty value.
      def to_header
        to_h.reject { |_arm, value| value.nil? || value == :off }
            .to_h { |arm, value| [arm.to_s, value.to_s] }
      end

      # @param recorded [Arms] the arms a session recorded
      # @return [Arms] these typed arms, each unset one taken from the recording
      def over(recorded) = self.class.from(to_h.compact, recorded)

      # @return [Array<Symbol>] the arms set weaker than the launch default
      def differs_from_default
        SETS.select { |arm, set| set.index(public_send(arm)) < set.index(DEFAULT.public_send(arm)) }.keys
      end

      # @return [Boolean] whether bash runs in a sandbox
      def sandboxed? = SANDBOXED.include?(confine)

      # @return [Boolean] whether a gate-approved call runs in the workspace profile
      def workspace? = confine == :workspace

      # @return [Boolean] whether approval uses the command classes; an unset arm reads as off
      def classes? = !confine.nil? && confine != :off

      # @return [Boolean] whether a tripped wire stops the run
      def tripwire_stops? = tripwire == :stop

      # @return [Boolean] whether the judge is given facts
      def judge_facts? = !judge_facts.nil? && judge_facts != :off

      # @return [Boolean] whether the judge is told the lineage's earlier calls; an unset arm reads as off
      def judge_history? = !judge_history.nil? && judge_history != :off

      # @return [Boolean] whether that history also tells the leave grants the requester holds
      def judge_history_grants? = judge_history == :calls_and_grants

      # @return [Boolean] whether the judge may ask for more
      def judge_requests? = judge_facts == :request

      # @return [Boolean] whether bash runs in the sandbox rather than behind the approval ladder alone
      def sandbox_boundary? = boundary == :sandbox

      OFF = new(**SETS.transform_values { :off }, tripwire: :observe, boundary: :ladder)
      DEFAULT = new(confine: :workspace, judge_facts: :off, tripwire: :observe, judge_denials: :off, boundary: :sandbox,
                    judge_history: :off)
      # No arm typed: laid under the flags, it keeps only what the human typed.
      UNSET = new(**SETS.transform_values { nil })
    end
  end
end
