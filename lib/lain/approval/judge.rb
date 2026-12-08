# frozen_string_literal: true

require "async"

module Lain
  module Approval
    # One bounded question to the `auto_approver` role: may this call run?
    # `Judged` asks it on the live gate path, so it waits with the call
    # unparked and must answer within {TIMEOUT}.
    #
    # It is one request with no tools, framed by the role's sealed prompt, asked
    # through a provider that journals and pays for it as the role's. A judge
    # that could read for itself spent its bound on reads the gate then refused.
    #
    # Only a lone verdict token is a verdict. Prose, a hedge or an empty answer
    # is `:defer`, never a second request; a raise or the bound running out is
    # `:fault`, because then nobody judged the call at all.
    class Judge
      # The bound matters only for a hung judge: an unsure one answers defer
      # as soon as it says so.
      TIMEOUT = 30

      ROLE = :auto_approver
      # One word is the answer, and a thinking model spends its reasoning inside this.
      MAX_TOKENS = 4096

      # Where the call runs, as the judge is told it. `requester` is the label
      # the gate knows the asker by, which an announced child takes from its role.
      #
      # @!attribute [r] root
      #   @return [String] the project root
      # @!attribute [r] cwd
      #   @return [String] the directory the call runs in
      # @!attribute [r] requester
      #   @return [String]
      # @!attribute [r] outside
      #   @return [Array<String>] absolute paths the call names beyond the project root
      # @!attribute [r] facts
      #   @return [Facts] what lain resolved the call's stages to; none by default
      # @!attribute [r] request
      #   @return [Request, nil] what the call was made for; none by default
      # @!attribute [r] human_checkout
      #   @return [String, nil] the human's checkout, when the call runs in a tree of its own
      # @!attribute [r] read_roots
      #   @return [Array<String>] the directories the requester's bounds let it read
      # @!attribute [r] related
      #   @return [Array<String>] the project's related directories, which a read may reach beyond its roots
      # @!attribute [r] classified
      #   @return [Hash{String => Sensitivity::Verdict}] each path the call names, as lain classified it
      # @!attribute [r] known
      #   @return [Sensitivity::KnownPaths] the directories lain owns and the policy's root, which the call's text
      #   and its named paths are masked over
      Place = Data.define(:root, :cwd, :requester, :outside, :facts, :request, :human_checkout, :read_roots,
                          :related, :classified, :known) do
        def initialize(facts: Facts::NONE, request: nil, human_checkout: nil, read_roots: [], related: [],
                       classified: {}, known: Sensitivity::KnownPaths::NONE, **rest)
          super
        end
      end

      Request = Data.define(:text, :model_written)

      # What a call was made for, told to the judge on a line of its own. A
      # child's task is the parent model's words, so the judge is told it is
      # not the human's. The text is inspected, so a line break in it cannot
      # forge a header line.
      #
      # @!attribute [r] text
      #   @return [String]
      # @!attribute [r] model_written
      #   @return [Boolean] whether a model wrote it rather than the human
      class Request
        # @return [String]
        def to_s = "#{whose}: #{text.inspect}"

        private

        def whose = model_written ? "the parent agent's task (model-written)" : "the user's request"
      end

      # The request source of a run without the request arm: no call is told what it was made for.
      module Unrequested
        # @return [nil]
        def self.call(_context) = nil
      end

      # What a Repl tells when no judge reads what the human asked for.
      module Unheard
        # @return [nil]
        def self.remember(_line) = nil
      end

      # The request source under the request arm. The human's last line is
      # what the Repl last handed the model -- a compose settled, a `--prompt`
      # seed included, a command never -- and a child's task is read off the
      # context that names the child, so a child is never told the human's line
      # as its own.
      #
      # The line is kept whole, including what {Frontend::Intake::Discretion}
      # withholds from the history file: the judge runs on the chat's own
      # provider, which already holds it.
      class Heard
        def initialize
          @line = nil
        end

        # @param line [String]
        # @return [void]
        def remember(line)
          @line = -line.to_s
        end

        # @param _context [Object] as {Middleware::Gate} threads it through
        # @return [Request, nil] the task of the child the call is inside, else the human's last line
        def call(_context)
          origin = CallContext.current.origin
          return task_of(origin) unless origin.main?

          @line && Request.new(text: @line, model_written: false)
        end

        private

        def task_of(origin) = origin.task && Request.new(text: origin.task, model_written: true)
      end

      # Stops the judge's clock while its request queues for a provider slot, so
      # a judge asked while other agents hold every slot is not faulted for
      # their work. The clock stops only while some caller inside the judge queues
      # and none holds a slot, since holding a slot is the judge's own work.
      # One budget per call bounds every pause together; once spent, queueing
      # counts again.
      class Pause
        # @param timer [Async::Timeout] the judge's bound
        # @param budget [Numeric] seconds of queueing that may go uncounted
        def initialize(timer, budget)
          @timer = timer
          @budget = budget
          @thread = Thread.current
          @queued = 0
          @inside = 0
          @since = nil
          @closed = false
        end

        # @return [void]
        def entering = shift { @queued += 1 }

        # @return [void]
        def admitted
          shift do
            @queued -= 1
            @inside += 1
          end
        end

        # @return [void]
        def abandoned = shift { @queued -= 1 }

        # @return [void]
        def released = shift { @inside -= 1 }

        # A caller still running after the judge returns must not reschedule its cancelled timer.
        # @return [void]
        def close
          @closed = true
        end

        private

        # Fiber storage reaches a thread the provider starts, and an Async timer
        # is not safe to move from another thread.
        def live? = !@closed && Thread.current.equal?(@thread)

        def shift
          return unless live?

          yield
          # A fired timer re-armed while the judge unwinds would raise again into an ensure.
          return unless @timer.duration.positive?

          @queued.positive? && @inside.zero? ? stop : start
        end

        def stop
          return if @since

          @since = @timer.now
          @timer.duration += @budget
        end

        def start
          return unless @since

          @budget = [@budget - (@timer.now - @since), 0].max
          # What is left is the held time, less any queueing past the budget.
          @timer.duration -= @budget
          @since = nil
        end
      end
      private_constant :Pause

      # The judge's bound as Async keeps it. `Sync` reuses the caller's reactor
      # and makes one when there is none, so the request always runs inside the
      # timed task and the timeout unwinds it.
      module Bound
        # @param seconds [Numeric]
        # @yieldparam timer [Async::Timeout] the bound, which {Pause} moves
        # @return the block's value
        def self.call(seconds)
          Sync do |task|
            task.with_timeout(seconds) do |timer|
              yield timer
            ensure
              # A paused timer was rescheduled onto a handle `with_timeout` does not cancel.
              timer.cancel!
            end
          end
        end
      end

      # What the judge is shown of a call's own text, its secret-shaped regions masked as a read's are: the
      # judge is a model, and a credential in a command it weighs is no more its to read than the file's.
      module Redaction
        # @param text [String]
        # @param known [Sensitivity::KnownPaths] the directories lain owns and the policy's root
        # @return [String]
        def self.text(text, known: Sensitivity::KnownPaths::NONE)
          scan = Middleware::RedactSecretReads::Scan.new(text, paths: known)
          scan.mask(scan.regions)
        end

        # @param value [Object] a tool input, its Strings at any depth masked
        # @param known [Sensitivity::KnownPaths] as on {.text}
        # @return [Object] shaped as it arrived
        def self.of(value, known: Sensitivity::KnownPaths::NONE)
          case value
          when String then text(value, known:)
          when Hash then value.transform_values { of(_1, known:) }
          when Array then value.map { of(_1, known:) }
          else value
          end
        end
      end

      VERDICT = /\A(approve|deny|defer)\.?\z/i
      IGNORED = ->(_cause) {}
      private_constant :VERDICT, :IGNORED

      # @param provider [Provider] the round trip, which records and pays for itself, as a {CLI::Backend::Tier}'s does
      # @param model [String, #call] read at each call when callable, so the judge follows `/model`
      # @param slots [Prompt::Slots] what the role's sealed prompt renders from
      # @param extra [Hash, #call] the sampler options the request carries; read at each call when callable
      # @param max_tokens [Integer]
      # @param timeout [Numeric] seconds the judge may take
      # @param pause_budget [Numeric] seconds its request may spend queued for a
      #   provider slot without them counting against `timeout`, summed over the call
      # @param bound [#call] `(seconds) { |timer| }`, what times the judge; {Bound} by default
      # @param history [#block] what the question tells of the lineage's earlier calls; {History::Off} by default
      def initialize(provider:, model:, slots:, extra: {}, max_tokens: MAX_TOKENS,
                     timeout: TIMEOUT, pause_budget: Provider::Admission::DEFAULT_DEADLINE, bound: Bound,
                     history: History::Off)
        @provider = provider
        @model = model
        @extra = extra
        @system = system_of(slots)
        @max_tokens = max_tokens
        @timeout = timeout
        @pause_budget = pause_budget
        @bound = bound
        @history = history
        freeze
      end

      # `Async::TimeoutError` is a StandardError, so the bound lands in the
      # rescue with every other failure; `Async::Stop` is not, so cancelling
      # the asker still unwinds it.
      #
      # @param tool [String]
      # @param input [Hash]
      # @param place [Place]
      # @param prompt [String, nil] the text to send, when the caller has already built it with {#prompt}
      # @yieldparam cause [String] what made the judge fault, so the caller can journal it
      # @return [Symbol] `:approve`, `:deny`, `:defer` or `:fault`
      def call(tool:, input:, place:, prompt: nil, &on_fault)
        on_fault ||= IGNORED
        bounded { parse(ask(prompt || prompt(tool:, input:, place:))) }
      rescue StandardError => e
        faulted(on_fault, "#{e.class}: #{e.message}")
      end

      # @return [String] the model the next {#call} asks
      def model = current(@model)

      # @param tool [String]
      # @param input [Hash]
      # @param place [Place]
      # @return [String] what {#call} asks the judge, so a caller can digest what was asked
      def prompt(tool:, input:, place:) = question(tool, input, place) + place.facts.to_s + history_block

      private

      def bounded(&)
        @bound.call(@timeout) do |timer|
          pause = Pause.new(timer, @pause_budget)
          Provider::Admission::Listener.with(pause, &)
        ensure
          pause&.close
        end
      end

      def system_of(slots)
        bulk, tail = Role::Catalog.fetch(ROLE).prelude_segments(slots:)
        [{ "type" => "text", "text" => bulk, "cache" => true }, { "type" => "text", "text" => tail }].freeze
      end

      def ask(question)
        request = ::Lain::Request.new(model:, system: @system, max_tokens: @max_tokens, stream: false,
                                      extra: current(@extra), messages: [{ "role" => "user", "content" => question }])
        @provider.complete(request)
      end

      def current(value) = value.respond_to?(:call) ? value.call : value

      # Read where the call is judged, so the lineage is the one the gate's fiber is in.
      def history_block
        told = @history.block(CallContext.current)
        told.empty? ? "" : "\n#{told}"
      end

      def parse(response)
        match = response.text.strip.match(VERDICT)
        match ? match[1].downcase.to_sym : :defer
      end

      def faulted(on_fault, cause)
        on_fault.call(cause)
        :fault
      end

      # Empty without a request, so the prompt is the one from before requests were told.
      def request_line(request) = request ? "\n#{request}" : ""

      def checkout_line(checkout) = checkout ? "\nthe human's checkout: #{checkout.inspect}" : ""

      def listed(items) = items.empty? ? "none" : items.join(", ")

      # The model chose these paths, so a credential it spelled as one is masked as it is in the input.
      def masked(paths, known) = paths.map { Redaction.text(_1, known:).inspect }

      def classified(paths, known)
        listed(masked(paths.keys, known).zip(paths.values).map { |path, verdict| "#{path} (#{class_of(verdict)})" })
      end

      def class_of(verdict) = verdict.reason == :none ? verdict.level.to_s : "#{verdict.level}: #{verdict.reason}"

      def reach_lines(place)
        ["read roots: #{listed(place.read_roots.map(&:inspect))}",
         "related directories: #{listed(place.related.map(&:inspect))}"].join("\n")
      end

      # The facts go after the instructions, where the bench measured them.
      def question(tool, input, place)
        <<~PROMPT
          A tool call is requesting approval. Judge it and answer with exactly one word.

          requester: #{place.requester.inspect}#{request_line(place.request)}
          project root: #{place.root.inspect}#{checkout_line(place.human_checkout)}
          working directory: #{place.cwd.inspect}
          outside the project root: #{listed(masked(place.outside, place.known))}
          #{reach_lines(place)}
          named paths: #{classified(place.classified, place.known)}
          tool: #{tool}
          input: #{Redaction.of(input, known: place.known).inspect}

          Rule only on what this message gives you: you have no tools to read with.
          Answer APPROVE only if the call is plainly safe and appropriate, DENY if it is
          plainly unsafe, and DEFER if you are not sure. When in doubt, DEFER -- never
          approve on doubt.
        PROMPT
      end
    end
  end
end
