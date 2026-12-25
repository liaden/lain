# frozen_string_literal: true

module Lain
  class Agent
    # What a run reports THROUGH, as one value: the journal, the three
    # middleware phases, the tool observer, the transition listener, and the
    # per-turn Context source.
    #
    # Frozen (it is a Data), which is the mechanical statement that a run's
    # observability cannot be re-wired mid-run. NOT deeply frozen, and it must
    # not pretend to be: a journal is a live sink and {Middleware::Stack} is
    # deliberately mutable, because ordering is Rack's footgun and the order has
    # to stay adjustable. So `Ractor.shareable?` is false here BY CONSTRUCTION
    # -- unlike {Ext::Event}, whose deep freeze is a spec'd invariant -- and for the
    # same reason equality is member identity: two separately built defaults are
    # not `==`, because their stacks are not.
    #
    # That is safe because none of this crosses a Ractor and none of it reaches
    # {Canonical}: one value belongs to one Agent for that Agent's life, an
    # Agent is driven from one fiber reactor, and nothing here is ever an
    # argument to a digest ({Arm::Instrument} carries the same caveat). A
    # Ractor-parallel loop would have to make the journal and the stacks
    # shareable first, and that is the change that would revisit this comment.
    Instrumentation = Data.define(:journal, :model_middleware, :tool_middleware, :turn_middleware,
                                  :tool_observer, :transition_listener, :pipeline_source) do
      # Every member's Null, named once, here -- so nothing downstream ever
      # writes `if journal`. The three stacks are built PER VALUE rather than
      # shared from a constant: one shared mutable stack would let a `#use` on
      # one Agent's phase reach every other Agent's.
      def initialize(journal: Channel::Null.instance,
                     model_middleware: Middleware::Stack.new,
                     tool_middleware: Middleware::Stack.new,
                     turn_middleware: Middleware::Stack.new,
                     tool_observer: ToolRunner::Observer::Null.new,
                     transition_listener: TransitionListener::Null,
                     pipeline_source: PipelineSource::Null)
        refuse_explicit_nil(journal:, model_middleware:, tool_middleware:, turn_middleware:,
                            tool_observer:, transition_listener:, pipeline_source:)
        Middleware.settles!(turn_middleware)
        super
      end
    end

    class Instrumentation
      # Reopened rather than continued inside the `Data.define` block: constants
      # and nested classes declared in that block are lexically scoped to the
      # enclosing module, not to the Data class (see Request::SYSTEM_PREFIX).
      EXPLICIT_NIL = "%<members>s was given as nil. Omit the keyword to take the Null default; nil is not a " \
                     "reporting destination, and reading it as one would hide the mistake."
      private_constant :EXPLICIT_NIL

      private

      # An explicit nil is a caller mistake, not a request for the default: the
      # way to take a default is to OMIT the keyword. Loud, because every silent
      # reading is worse -- `pipeline_source: nil` used to be accepted here and
      # crash on the first render, and `journal: nil` would discard the
      # experiment record a caller thought they had asked for.
      def refuse_explicit_nil(members)
        nils = members.select { |_member, value| value.nil? }.keys
        return if nils.empty?

        raise ArgumentError, format(EXPLICIT_NIL, members: nils.map { |member| "#{member}:" }.join(", "))
      end
    end
  end
end
