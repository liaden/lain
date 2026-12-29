# frozen_string_literal: true

require "workflow"

module Lain
  # A lifecycle's legal moves, declared through the `workflow` gem's DSL and
  # kept as a frozen, Ractor-shareable table. The gem's Specification is only
  # read while declaring and is not kept, so nothing mutable outlives it.
  class TransitionTable
    # A move or an edge the table does not hold.
    class IllegalMove < Lain::Error
      # @return [Object, nil] what was moving, as the caller named it
      attr_reader :subject
      # @return [Symbol] the state the move started from
      attr_reader :state
      # @return [Symbol, nil] the event asked for; nil for an edge check
      attr_reader :event
      # @return [Symbol, nil] the state asked for; nil for a move
      attr_reader :to
      # @return [Object, nil] where the move was read, such as a record digest
      attr_reader :at

      # @param state [Symbol]
      # @param event [Symbol, nil]
      # @param to [Symbol, nil]
      # @param subject [Object, nil]
      # @param at [Object, nil]
      def initialize(state:, event: nil, to: nil, subject: nil, at: nil)
        @subject = subject
        @state = state
        @event = event
        @to = to
        @at = at
        super(sentence)
      end

      private

      def sentence
        [subject && "#{subject}: ", refused, at && " (at #{at})"].join
      end

      def refused
        event ? "no move #{event.inspect} from #{state.inspect}" : "no edge from #{state.inspect} to #{to.inspect}"
      end
    end

    # Refuses what the table would otherwise drop in silence: workflow keeps
    # only the last of a duplicated state or event, and a table holds no
    # guards, effects or callbacks to carry the rest.
    class Declaration < Workflow::Specification
      CALLBACKS = %i[before_transition after_transition on_transition on_error].freeze
      TARGETS = %i[transitions_to transition_to].freeze

      def initialize(&declarations)
        raise ArgumentError, "a transition table is declared with a block of states" unless declarations

        super({}, &declarations)
      end

      private

      def state(name, *meta, **keywords, &events)
        refusal = state_refusal(name.to_sym, meta, keywords)
        raise ArgumentError, "state #{name.to_sym.inspect} #{refusal}" if refusal

        super(name, &events)
        @scoped_state = nil
      end

      def state_refusal(name, meta, keywords)
        if @scoped_state then "is declared inside state #{@scoped_state.to_sym.inspect}"
        elsif states.key?(name) then "is declared twice"
        elsif meta.any? || keywords.any? then "carries meta, and a table holds none"
        end
      end

      def event(name, args = {}, &action)
        raise ArgumentError, "event #{name.to_sym.inspect} is declared outside a state" unless @scoped_state

        refusal = event_refusal(name.to_sym, args, action)
        raise ArgumentError, "state #{@scoped_state.to_sym.inspect} event #{name.to_sym.inspect} #{refusal}" if refusal

        super
      end

      def event_refusal(name, args, action)
        if @scoped_state.events.key?(name) then "is declared twice"
        elsif args.key?(:if) then "carries if:, and a table holds no guards"
        elsif args.key?(:meta) then "carries meta:, and a table holds no effects"
        elsif action then "carries a block, and a table holds no actions"
        else option_refusal(args)
        end
      end

      def option_refusal(args)
        unknown = args.keys - TARGETS
        return "carries #{unknown.map(&:inspect).join(", ")}, and a table reads only transitions_to:" if unknown.any?

        case (args.keys & TARGETS).size
        when 0 then "has no transitions_to:"
        when 2 then "names its target as both transitions_to: and transition_to:"
        end
      end

      def on_entry = refuse_state_callback(:on_entry)

      def on_exit = refuse_state_callback(:on_exit)

      def refuse_state_callback(hook)
        raise ArgumentError, "#{hook} on state #{@scoped_state&.to_sym.inspect}: a table holds no callbacks"
      end

      CALLBACKS.each do |hook|
        define_method(hook) { raise ArgumentError, "#{hook}: a table holds no callbacks" }
      end
    end
    private_constant :Declaration

    NONE = {}.freeze
    private_constant :NONE

    # @param initial [Symbol] a declared state; the order of declaration does not pick it
    # @yield the `workflow` DSL: `state(:name) { event :go, transitions_to: :next }`
    # @return [TransitionTable]
    # @raise [ArgumentError] on no block, an undeclared initial or target state, a state or event declared
    #   twice, a state inside another, state meta, an event outside a state, an event without exactly 1
    #   target key or with any other option, or any guard, effect, action or callback
    def self.declare(initial:, &block)
      spec = Declaration.new(&block)
      moves = spec.states.to_h { |name, state| [name, state.events.flat.to_h { [_1.name.to_sym, _1.transitions_to] }] }
      new(initial:, moves:)
    end
    private_class_method :new

    # @return [Symbol]
    attr_reader :initial

    # @param initial [Symbol]
    # @param moves [Hash{Symbol => Hash{Symbol => Symbol}}] each state's events and their targets
    def initialize(initial:, moves:)
      @initial = initial
      @moves = moves
      @states = moves.keys
      @edges = moves.flat_map { |from, events| events.map { |event, to| [from, event, to] } }
      check_declared
      Ractor.make_shareable(self)
    end

    # @return [Array<Symbol>]
    attr_reader :states

    # @return [Array<Array(Symbol, Symbol, Symbol)>] each edge as from, event, to
    attr_reader :edges

    # @param state [Symbol]
    # @param event [Symbol]
    # @return [Boolean]
    def legal?(state, event) = @moves.fetch(state, NONE).key?(event)

    # @param state [Symbol]
    # @param event [Symbol]
    # @param subject [Object, nil] named in the error
    # @param at [Object, nil] named in the error
    # @return [Symbol] the next state
    # @raise [IllegalMove]
    def move(state, event, subject: nil, at: nil)
      @moves.fetch(state, NONE).fetch(event) { raise IllegalMove.new(state:, event:, subject:, at:) }
    end

    # The first declared event from one state to the other.
    # @param from [Symbol]
    # @param to [Symbol]
    # @param subject [Object, nil] named in the error
    # @param at [Object, nil] named in the error
    # @return [Symbol]
    # @raise [IllegalMove]
    def event_for(from, to, subject: nil, at: nil)
      found = @moves.fetch(from, NONE).key(to)
      found || raise(IllegalMove.new(state: from, to:, subject:, at:))
    end

    private

    def check_declared
      raise ArgumentError, "initial state #{initial.inspect} is not declared" unless @moves.key?(initial)

      stray = edges.reject { |_, _, to| @moves.key?(to) }.map { |from, event, to| "#{from} --#{event}--> #{to}" }
      raise ArgumentError, "#{stray.join(", ")} names an undeclared state" unless stray.empty?
    end
  end
end
