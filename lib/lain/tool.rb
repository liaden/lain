# frozen_string_literal: true

module Lain
  # The abstract base every tool subclasses.
  #
  # A tool is a *capability*: possessing one (via a `Lain::Toolset`) is the
  # authorization to use it, so a tool carries no permission logic of its own.
  # What it carries instead is a description the model reads, a schema the input
  # is checked against, and -- optionally -- design-by-contract predicates that
  # make an invariant structurally enforceable rather than merely hoped for.
  #
  # The motivating contract is `edit_file` requiring "this file was read this
  # session": an invariant a free-form `bash` tool cannot express, but a
  # structured tool can, because it owns its own precondition. See {.requires}.
  #
  # A tool that *fails* returns a {Result} with `is_error: true` -- it does not
  # raise as a matter of course. When it does raise (a bug, a contract
  # violation, a bad input), the executing `Lain::Effect::Handler` converts that
  # into an error {Result} so nothing propagates past the loop. The two concerns
  # are kept apart on purpose: the contract mechanism stays Eiffel-honest (a
  # violation raises), while loop totality is the handler's job.
  class Tool
    class InvalidInput < Error; end
    class InvalidResult < Error; end
    class ContractViolation < Error; end

    # A single design-by-contract predicate paired with the message shown when
    # it is violated -- either a String, or, when the declaration named a
    # `subject:`, an `(input, invocation)` thunk that builds the sentence
    # against the call that failed. `Tool::Contracts` resolves the two into one
    # String at violation time; every contract in `lib/` is currently a thunk,
    # because each one names the file it is refusing. Kept as data so contracts
    # are inspectable, not just runnable.
    Contract = Data.define(:message, :predicate)

    include Contracts

    class << self
      # Declare (or read) the `Tool::Input` subclass describing this tool's input.
      # When present it supplies both the JSON Schema the model sees and the local
      # validation, so the two cannot drift. Inherited, so a subclass of a tool
      # keeps its parent's input unless it declares its own.
      def input_model(klass = nil)
        @input_model = klass unless klass.nil?
        return @input_model if defined?(@input_model) && @input_model

        superclass.respond_to?(:input_model) ? superclass.input_model : nil
      end
    end

    # The model-facing identifier. Must be overridden; there is no sensible
    # default name for an abstract capability.
    def name
      raise Error, "#{self.class} must define #name"
    end

    # The model-facing description. This string is the single highest-leverage
    # lever on tool-call accuracy, which is the whole reason the bench exists, so
    # it is required rather than defaulted to something vacuous.
    def description
      raise Error, "#{self.class} must define #description"
    end

    # The upfront-catalog-safe projection of {#description}: its first line only,
    # and the SINGLE source both halves of deferred disclosure share --
    # `Toolset::Disclosure::Deferred` renders it, and `Tools::ToolSearch` both
    # renders AND matches queries against it. A search that matched the fuller
    # `#description` while only ever rendering this truncation would let a caller
    # binary-search substrings to infer text the catalog never shows; routing
    # both through one method makes "search never discloses more than the catalog
    # would" structural rather than two truncation rules that could drift.
    def one_line_description
      description.to_s.lines.first.to_s.strip
    end

    # The `Tool::Input` class for this tool, or nil when it declares a raw schema.
    def input_model
      self.class.input_model
    end

    # The JSON-schema Hash describing valid input. Derived from {#input_model}
    # when one is declared -- the preferred path, since it keeps the wire schema
    # and the local validation in one declaration. Otherwise a raw Hash, e.g.
    # `{ type: :object, properties: { path: { type: :string } }, required: [:path] }`,
    # checked by a small hand-rolled validator. Defaults to an object taking no
    # arguments, so a nullary tool needs no boilerplate.
    def input_schema
      return input_model.to_json_schema if input_model

      { type: :object, properties: {}, required: [] }
    end

    # Whether the provider should enforce the schema strictly. Defaults to true:
    # a loose schema is a silent source of malformed tool calls, so strictness is
    # opt-out, not opt-in.
    def strict?
      true
    end

    # Whether this tool is safe to run concurrently with others. Defaults to
    # false: `Agent::ToolRunner#gather` fans a turn of parallel_safe? tools out
    # as sibling fibers, and opting a tool *in* is a claim about its side
    # effects (no Session write-set mutation, no process-global state) that
    # must be made deliberately, not inherited. The full-toolset partition is
    # pinned in spec/lain/tools/parallel_safety_spec.rb.
    def parallel_safe?
      false
    end

    # Whether a call to this tool must pass through an approval gate
    # (Middleware::Gate) before it runs. Defaults to false: tier 1 (direct
    # Ruby, no subprocess) and tier 2 (an argv Array through Shell::Out)
    # tools have no model-controlled command string to approve. Tier 3 tools --
    # a String command through `sh -c` -- override this to true. The axis that
    # predicts danger is whether the model controls the command string, not
    # read-versus-write, so this is a property each tool declares about itself
    # rather than a list maintained by the gate (see the plan's "Tool tiers").
    def requires_approval?
      false
    end

    # Whether a call can be asked again in a later round with nothing lost but
    # the round: a read. Defaults to false, because a `RoundBudget` withholds
    # only these, and a result that cannot be asked for again (a subagent's
    # answer, a command's output) is lost if withheld.
    def rerunnable?
      false
    end

    # Whether a call can change anything outside lain's own memory. Defaults to
    # true, so a tool that says nothing is treated as one that does; only an
    # audited reader answers false (spec/lain/tools/side_effects_spec.rb).
    def side_effects?
      true
    end

    # Whether what a call may write is decided by the sandbox profile its exec
    # applies, so the exec, not a before-effect hook, primes the round's snapshot.
    def writes_by_profile?
      false
    end

    # Whether this is a tool a `Toolset` holds: always, for a real one.
    # `Toolset::Unheld` is the stand-in that answers no, so the approval gate
    # can decline to ask a human about a call that will run nothing.
    def held?
      true
    end

    # The public entry point: validate, check preconditions, dispatch.
    # Subclasses implement {#perform}, not this. Returning the checked {Result}
    # here (rather than letting `#perform` be called directly) is what
    # guarantees the contract and schema checks cannot be skipped.
    # When an {#input_model} is declared, `checked` is a coerced Input instance
    # (`input.timeout` is an Integer whether the model sent 30 or "30"); otherwise
    # it is the raw Hash. Contracts and #perform both see the checked value.
    def call(input, context = nil)
      checked = validate_input!(input)
      check_preconditions!(checked, context)
      result = perform(checked, context)
      unless result.is_a?(Result)
        raise InvalidResult, "#{self.class}#perform must return a Tool::Result, got #{result.class}"
      end

      result
    end

    # What is wrong with `input`, without running anything or raising: exactly what {#call} would refuse
    # it for, so a layer ahead of the tool never turns away input the tool would have coerced and run.
    #
    # @param input [Hash] what the model sent
    # @return [String, nil] the {InvalidInput} message, nil when the input validates
    def invalid(input)
      validate_input!(input)
      nil
    rescue InvalidInput => e
      e.message
    end

    # The provider-neutral schema for this one tool. `Lain::Toolset` sorts and
    # serializes an array of these through `Lain::Canonical` for cache stability;
    # here we only assemble the fields. Keys are stable and always present so two
    # constructions never differ by a missing optional.
    def to_schema
      {
        "name" => name,
        "description" => description,
        "input_schema" => input_schema,
        "strict" => strict?
      }
    end

    protected

    # The subclass's actual work. Receives the validated input and the runtime
    # context (read-set, channel, cwd -- whatever the caller threads through) and
    # must return a {Result}. Never call this directly; go through {#call} so the
    # checks run.
    def perform(_input, _context)
      raise Error, "#{self.class} must define #perform"
    end

    # The session a tool records reads and writes against rides
    # `Tool::Invocation#context`, which is documented-nullable (a bare unit
    # call threads no context). Coalesce that one legitimate nil to the Null
    # session HERE, in one named place, so no subclass -- nor any contract
    # predicate -- ever guards on nil at the point it wants the session.
    def session_of(invocation)
      invocation&.context || Session::Null.instance
    end

    private

    # @return [Tool::Input, Hash] the checked, possibly coerced input
    def validate_input!(input)
      return validate_with_model(input) if input_model

      errors = SchemaValidator.new(input_schema).errors_for(input)
      invalid!(errors.join("; ")) unless errors.empty?

      input
    end

    def validate_with_model(input)
      unknown = unknown_keys(input)
      invalid!(unknown_detail(unknown, input)) unless unknown.zero?

      model = built_input(input)
      return model if model.valid?

      invalid!(model.errors.full_messages.join("; "))
    end

    # `Input.build` raises rather than returning an invalid model whenever the
    # failure has no per-attribute home -- a malformed array ELEMENT is the
    # motivating case, since only the raw input knows its index -- so the
    # tool-name prefix every other failure carries has to be added here too.
    # An unknown key is counted, never named: the model's key may be a secret
    # it pasted, and this text is journaled and shown back.
    def built_input(input)
      input_model.build(input)
    rescue InvalidInput => e
      invalid!(e.message)
    end

    def unknown_keys(input)
      return 0 unless input.is_a?(Hash)

      (input.keys.map(&:to_s) - input_model.fields.keys).size
    end

    def unknown_detail(count, input)
      missing = input_model.required_fields - input.keys.map(&:to_s)
      [pluralized(count), *missing.map { "#{_1} is required" }].join("; ")
    end

    def pluralized(count) = "#{count} unknown #{count == 1 ? "key" : "keys"}"

    def invalid!(detail) = raise(InvalidInput, "invalid input for #{name}: #{detail}")
  end

  class Tool
    # The value a tool call resolves to: content plus an explicit error flag.
    #
    # There is deliberately NO error inference. A tool that failed says so by
    # returning `is_error: true`; success and failure are never guessed from the
    # shape of `content`. `content` is either a String or an Array of provider
    # content blocks, matching what a `tool_result` block accepts on the wire.
    # Defined in a reopened `Tool` to keep the behavioral core measurably small.
    #
    # `ends_turn` is the one way a tool stops its agent's loop without failing:
    # the round's results are committed and the agent waits for the next human
    # line rather than asking the model again. Only {.held} sets it.
    #
    # `human` is the one line a person is shown for a failure in place of the model's
    # own text, which is written to be acted on and runs to several lines. It is
    # display only: it never reaches the wire, so the model's result is unchanged.
    Result = Data.define(:content, :is_error, :ends_turn, :human) do
      include Declarative

      # `content` is either a String or an Array of provider content blocks --
      # what a `tool_result` block accepts on the wire, and nothing else. Written
      # as a `validate` rather than an `inclusion:` over classes, because the
      # rule is "is one of these two", which no stock validator states.
      #
      # `check!` and never `settle!`: settling deep-FREEZES what it hands back,
      # and a caller's content Array is theirs to keep -- {.ok} has always
      # answered a Result holding the very object it was given.
      declare raising: InvalidResult do
        attribute :content
        validate :content_is_string_or_array

        private

        def content_is_string_or_array
          return if content.is_a?(String) || content.is_a?(Array)

          errors.add(:content, "must be a String or an Array, got #{content.class}")
        end
      end

      # A successful result carrying `content`.
      def self.ok(content)
        new(content:, is_error: false)
      end

      # A failed result carrying an error message or blocks. This is what a
      # raising or contract-violating tool is turned into, and what a tool that
      # detects its own failure should return directly.
      def self.error(content, human: nil)
        new(content:, is_error: true, human:)
      end

      # A successful result that ends the agent's turn once its round is
      # committed.
      def self.held(content)
        new(content:, ends_turn: true)
      end

      def initialize(content:, is_error: false, ends_turn: false, human: nil)
        self.class.check!(content:)

        # Coerce to a strict Boolean so `is_error` is never a truthy-but-not-true
        # value that a `== true` check downstream would miss.
        super(content:, is_error: is_error ? true : false, ends_turn: ends_turn ? true : false,
              human: human && -human)
      end

      # What a middleware answers in place of a tool's own result, still ending
      # the turn the tool's result ended.
      #
      # @param prior [Result, nil] the result this one replaces
      # @return [Result]
      def replacing(prior) = prior&.ends_turn && !ends_turn ? with(ends_turn: true) : self

      def error?
        is_error
      end

      def ok?
        !is_error
      end

      # The content as one String: a String whole, an Array reduced to its text
      # blocks. Both key spellings, since a block built in-process may carry
      # Symbols while one off the wire carries Strings.
      def text
        return content if content.is_a?(String)

        content.filter_map { |block| block["text"] || block[:text] }.join("\n")
      end
    end

    # A deliberately small type/required validator for raw JSON-schema Hashes.
    #
    # It exists so the loop never dispatches a tool on structurally wrong input
    # and so those failures surface as a clear {InvalidInput} rather than a
    # `NoMethodError` deep inside `#perform`. NOT a full JSON-schema
    # implementation on purpose -- a json-schema gem would be a dependency
    # serving a validator this loop does not need. Lenient about extra keys,
    # since the provider's own strict-schema enforcement covers those.
    #
    # Defined in a reopened `Tool` so the validator's size is measured on its own
    # rather than inflating the main class it logically belongs to.
    class SchemaValidator
      # Maps a JSON-schema type name to a predicate over Ruby values. `integer`
      # is stricter than `number`; `boolean` and `null` are spelled out because
      # Ruby has no single class for either.
      TYPE_CHECKS = {
        "object" => ->(value) { value.is_a?(Hash) },
        "array" => ->(value) { value.is_a?(Array) },
        "string" => ->(value) { value.is_a?(String) },
        "integer" => ->(value) { value.is_a?(Integer) },
        "number" => ->(value) { value.is_a?(Numeric) },
        "boolean" => ->(value) { [true, false].include?(value) },
        "null" => lambda(&:nil?)
      }.freeze

      # The JSON-schema name for a Ruby value's type, for readable error messages.
      RUBY_TYPE_NAMES = {
        Hash => "object", Array => "array", String => "string",
        Integer => "integer", Float => "number", NilClass => "null"
      }.freeze

      def initialize(schema)
        @schema = schema || {}
      end

      # @return [Array<String>] one message per problem; empty means valid.
      def errors_for(value)
        errors = []
        validate(@schema, value, "input", errors)
        errors
      end

      private

      def validate(schema, value, path, errors)
        type = lookup(schema, :type)
        if type && !type_ok?(type, value)
          errors << "#{path} must be #{Array(type).join(" or ")}, got #{ruby_type(value)}"
          return # once the type is wrong, deeper checks would only add noise.
        end

        case scalar_type(type)
        when "object" then validate_object(schema, value, path, errors)
        when "array" then validate_array(schema, value, path, errors)
        end
      end

      def validate_object(schema, value, path, errors)
        return unless value.is_a?(Hash)

        Array(lookup(schema, :required)).each do |key|
          errors << "#{path}.#{key} is required" unless key?(value, key)
        end

        present = (lookup(schema, :properties) || {}).select { |name, _| key?(value, name) }
        present.each { |name, subschema| validate(subschema, dig(value, name), "#{path}.#{name}", errors) }
      end

      def validate_array(schema, value, path, errors)
        return unless value.is_a?(Array)

        items = lookup(schema, :items)
        return unless items

        value.each_with_index { |element, i| validate(items, element, "#{path}[#{i}]", errors) }
      end

      # A schema `type` may be a single name or an array of alternatives.
      def type_ok?(type, value)
        Array(type).any? { |name| (TYPE_CHECKS[name.to_s] || ->(_) { true }).call(value) }
      end

      def scalar_type(type)
        type.is_a?(Array) ? nil : type&.to_s
      end

      # Schema keys and model-supplied input keys are each freely Symbol or
      # String (Anthropic parses tool input with `symbolize_names: true`), so
      # every lookup tries both spellings rather than assuming one.
      def lookup(schema, key)
        return nil unless schema.is_a?(Hash)

        schema.fetch(key) { schema[key.to_s] }
      end

      def key?(hash, key)
        hash.key?(key) || hash.key?(key.to_s) || hash.key?(key.to_sym)
      end

      def dig(hash, key)
        return hash[key] if hash.key?(key)
        return hash[key.to_s] if hash.key?(key.to_s)

        hash[key.to_sym]
      end

      def ruby_type(value)
        return "boolean" if [true, false].include?(value)

        RUBY_TYPE_NAMES.fetch(value.class, value.class.name)
      end
    end
  end
end
