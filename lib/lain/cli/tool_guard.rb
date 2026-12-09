# frozen_string_literal: true

require "delegate"

module Lain
  module CLI
    # The one builder of an agent's tool stack -- a chat's, each of its
    # children's, and a run's with no chat: the guards on what a tool may write,
    # read and list, then the gate that decides whether a call runs at all.
    #
    # {Middleware::ConfineToScope} goes first: while the board's scope confines,
    # a write or a command aimed outside its directory is refused before any
    # other guard, or any human, is asked about it. It reads the board's scope
    # per call, so a flip reaches a stack built before it, and every session
    # judged through the board is confined, whichever way it was spawned.
    #
    # {Middleware::RefuseSecretWrites} sits in the TOOL phase so a
    # credential-shaped memory_write is withheld before it ever reaches the
    # recorder: a memory, once indexed, replays into every future context, and
    # there is no un-indexing it. {Middleware::RedactSecretReads} is its mirror
    # on the read side -- a region masked out of a `read_file`, `grep` or
    # `ast_search` result never reaches an Event, a digest or the prompt-cache
    # prefix. It and {Middleware::WithholdSecretPaths} both see `grep` and
    # `ast_search`, and it runs outside that filter so it scans only the rows
    # the filter kept.
    #
    # {Middleware::GuardTestLayout} holds the writing tools against the
    # project's test layout, and is disjoint from all three.
    #
    # {Middleware::WithholdAutomaticOutput} sits before the gate's two layers,
    # because what it reads is the gate's decision: a `bash` result is scanned
    # only when no human approved the call. {Middleware::RememberedDenials}
    # sits after it, ahead of the gate's two layers, refusing a call on a path
    # a human already denied its requester before the gate can park it again.
    #
    # Then the gate's two layers: {Middleware::Sensitivity} refuses a path no
    # approval can lift, and {Middleware::Gate} asks about what a human may
    # still allow. The guards run first, so a secret write is refused before a
    # human is ever asked about it, and the gate runs LAST: it approves the
    # tool the runner resolved and the input it was shown, so a layer after it
    # could rewrite what was approved.
    #
    # Ahead of all of them runs what a user's or a project's config.rb
    # registers for the tool phase ({.configured}): every guard then judges
    # whatever that middleware passes on, and it sees a result only after the
    # guards have masked it. Ahead even of that, {Middleware::RestoreIdentity}
    # turns the placeholders a model was sent back into the real home path,
    # account and host, so every layer reads the call that will run.
    #
    # A child runs the same stack: the spawn seam carries a builder over it
    # ({Spawned}), so every child is guarded and gated over its parent's board
    # ({.child_stack}). A run with no chat to borrow a board from builds its own
    # through {.detached}. This module is the one place an agent's tool stack is
    # assembled.
    module ToolGuard
      # One freshness per lease, keyed by its checkout: an arm that spawns an
      # agent per step builds a guard per step, and a resumed child is handed a
      # rebuilt environment for the same checkout, and each must still read
      # what an earlier one wrote as written. Strong, because a WeakMap's
      # values are weak, so a GC restarted the clock. Each clock is kept for
      # the life of the process; only a bench run creates many.
      #
      # A file's ctime comes from the kernel's coarse clock, which trails the
      # real one by up to a tick, so a write just after the start could stamp a
      # ctime before it. The start is taken once the checkout exists, then the
      # coarse clock is waited past it: everything the checkout wrote is no
      # later than the start, and everything written after the wait is later.
      class LeaseFreshness
        LINEAGE = ::Lain::Shell::Executable::Fresh
        # `start` in nanoseconds, the unit the coarse clock is read in.
        Begun = Data.define(:fresh, :start)

        def initialize
          @by_lease = {}
          @observing = ObjectSpace::WeakKeyMap.new
          @lock = Mutex.new
        end

        # The wait is outside the lock, so one lease's tick never holds up another's build.
        #
        # A lease cut from no path keeps a clock of its own rather than sharing one keyed by nil.
        #
        # @param worker_env [WorkerEnv] the lease's environment, naming its checkout
        # @param journal [#<<] where the lease's tools record what they wrote and what a package manager built;
        #   the clock observes one that can be observed, once
        # @return [Shell::Executable::Fresh]
        def for(worker_env, journal: Channel::Null.instance)
          start(worker_env.checkout || worker_env).tap { observed(_1, journal) }
        end

        # A {::Lain::Journal} observer: the one record a lease's clock does not read for itself is a config the sandbox
        # vetted, which goes to each lease that holds it.
        #
        # @param event [Object] any journal entry
        # @return [self]
        def <<(event)
          return self unless event.is_a?(::Lain::Telemetry::ConfigVetted)

          leases = @lock.synchronize { @by_lease.select { |checkout, _| held?(checkout, event.path) }.values }
          leases.each { _1.fresh << event }
          self
        end

        # Begins the checkout's clock now unless it has begun, so a write made after this returns reads as fresh.
        #
        # @param checkout [String, WorkerEnv] the absolute checkout, or a pathless lease's environment
        # @return [Shell::Executable::Fresh]
        def start(checkout)
          begun = @lock.synchronize { @by_lease[checkout] ||= begin_now }
          LINEAGE.past_coarse_clock(begun.start)
          begun.fresh
        end

        private

        # A pathless lease holds nothing the journal could name.
        def held?(checkout, path) = checkout.is_a?(String) && ::Lain::Landing.under?(path, checkout)

        # Keyed weakly, so a finished agent's journal is not held for the life of the process.
        def observed(fresh, journal)
          return unless journal.respond_to?(:observe)

          first = @lock.synchronize { (@observing[journal] ||= Set.new.compare_by_identity).add?(fresh) }
          journal.observe(fresh) if first
        end

        def begin_now
          start = Time.now
          Begun.new(fresh: LINEAGE.for_lineage([], clock: -> { start }), start: LINEAGE.nanoseconds(start))
        end
      end

      # The one a run with no chat reads, so every guard built over a lease shares its clock.
      LEASES = LeaseFreshness.new

      # Everything the stack is built over, as ONE value: the run's one region
      # ledger, its approval queue (nil when nobody attends), its path policy,
      # its test layout run, the gate's policy, the policy a worker's gate asks
      # (`policy_for`, `worker_env -> #rule`), the sentence a refused call is
      # reported in (`%<name>s` standing for the tool), and the commands barred
      # from automatic approval. A {Switchboard} holds one
      # ({Switchboard#guard_inputs}); a run with no chat builds its own.
      #
      # `policy_for` has no default: a board that forgot it would judge every
      # leased child by its parent's policy, in silence. `scope` answers
      # `#current`, the session scope the board is in; a run that can never
      # enter plan scope confines nothing, which is its default. `middleware`
      # is what the chat's config.rb files registered; a run with no chat
      # reads no config, which is its default. `denied_tools` are the tools its
      # config refuses outright, which the gate refuses whatever their tier.
      # `secrets` is the one {Sensitivity::Secrets::Source} the result masker and
      # the live display read: the launch's child environment and what the
      # project's sensitive paths hold in git history; a run with no project
      # reads the process default and no history. `stops` is who the tripwire
      # stopped, and `mode` the approval level a paused main is held under; a
      # run with no tripwire stop stops no one. `fresh` is the lineage the
      # sandbox reads; a run with no lineage bars no build. `identity` restores the placeholders
      # a model was sent: the process's one {Sensitivity::Secrets::Identity.session}. `resolver` is the run's one,
      # which the disclosure asks whether `ls` is the system's. `paths` is the chat's, whose state
      # home and runtime dir hold the directories a command's output may name without being a secret.
      # `readable` is which paths the chat's sandbox shows the file tools; the ladder arm shows all.
      # `known_paths` is those directories and the path policy's root as 1 value, so the read guard and the
      # board's judge mask over the same one; a run that names none derives it from `paths`.
      Inputs = Data.define(:ledger, :approvals, :sensitivity, :test_layout, :policy, :policy_for, :denial, :bar,
                           :scope, :middleware, :secrets, :denied_tools, :stops, :mode, :fresh,
                           :identity, :resolver, :paths, :readable, :known_paths) do
        def initialize(scope: UNSCOPED, middleware: Config::Middleware.empty,
                       secrets: Lain::Sensitivity::Secrets::Source::DEFAULT, denied_tools: Set[].freeze,
                       stops: Tripwire::Stops::None,
                       mode: Middleware::TripwireStop::NoMode, fresh: Shell::Executable::Fresh::Unmarked,
                       identity: Lain::Sensitivity::Secrets::Identity.session,
                       resolver: Shell::Executable::Resolver::NULL, paths: Lain::Paths.new,
                       readable: Lain::Sandbox::Readable::ALL, known_paths: nil, **rest)
          known_paths ||= Lain::Sensitivity::KnownPaths.of(paths, root: rest.fetch(:sensitivity).root)
          super
        end
      end

      # The scope of a run with no board that can enter plan.
      module UNSCOPED
        def self.current = Session::Unconfined
      end

      Held = Data.define(:current)

      # The board's scope, read through the thunk a spawn seam holds, so a
      # child built before the board existed still reads the scope in force.
      BoardScope = Data.define(:board) do
        def current = board.call.guard_inputs.scope.current
      end

      # The gate policy a child is asked through: the board's own, adapted the way the Gate adapts what it
      # is handed, since the Gate only ever sees this wrapper. Who is asking rides the call the tool runner is
      # inside ({Lain::CallContext}), and whose bounds a path is judged against rides the policy, seated on the
      # agent's cell as the stack is built ({.seated}), because the ladder the board holds is shared and holds
      # nobody's leases ({Sensitivity::Policy.confined_at}).
      Asking = Data.define(:policy) do
        def initialize(policy:) = super(policy: Middleware::Gate::Callable.of(policy))

        def call(effect, context) = rule(effect, context).allow?

        # What the Gate asks, so a child is told why a refusal was made in the
        # same words its parent is.
        def rule(effect, context) = policy.rule(effect, context)
      end

      # What a chat's spawn seam carries as its tool middleware: a builder over
      # the board, for the children of whoever the spawn names.
      #
      # The board arrives as a THUNK, because the seam is built while the toolset
      # is, and the board requires that toolset. It is read when a child is
      # built, by which time the board exists and cannot change -- so the
      # stack a child gets holds the board's own objects, not delegators over
      # it, and a board still nil then raises rather than gating a child over
      # nothing.
      #
      # A child whose lease cut a checkout is held inside it ({.child_stack}):
      # outside plan the board's scope confines nothing.
      #
      # `cell` is where the next stack it builds is cut into, nil until a
      # spawn tells it ({#holding}), so a cell is per child and never per builder.
      Spawned = Data.define(:chronicle, :board, :cell) do
        def initialize(chronicle:, board:, cell: nil) = super

        # @param worker_env [WorkerEnv] the environment the child runs in
        # @return [Middleware::Stack] a fresh one per child
        def call(worker_env) = ToolGuard.child_stack(chronicle, board.call, worker_env, cell:)

        # @param cell [Sensitivity::Bounds::Cell] where the child's bounds are held, for its spawner to grow
        # @return [Spawned] this builder, cutting its next stack into that cell
        def holding(cell) = with(cell:)

        # Read off the board as a child is built, never before.
        def guard_inputs = board.call.guard_inputs

        # @return [NeverParking]
        def never_parking = NeverParking.new(guard: self)
      end

      # What {.detached} answers: a builder over the inputs a run with no chat
      # built for itself, once. A child whose lease cut a checkout is held
      # inside it ({.leased}).
      Detached = Data.define(:chronicle, :guard_inputs, :cell) do
        def initialize(chronicle:, guard_inputs:, cell: nil) = super

        # @param cell [Sensitivity::Bounds::Cell] as {Spawned#holding}
        # @return [Detached]
        def holding(cell) = with(cell:)

        # @param worker_env [WorkerEnv] the environment the child runs in
        # @return [Middleware::Stack] a fresh one per child, over the one board
        def call(worker_env)
          return leased(worker_env) if worker_env.checkout

          ToolGuard.working(chronicle, guard_inputs, worker_env,
                            ToolGuard.seated(guard_inputs.policy_for.call(worker_env), cell), cell:)
        end

        # @return [NeverParking]
        def never_parking = NeverParking.new(guard: self)

        private

        def leased(worker_env)
          fresh = LEASES.for(worker_env, journal: chronicle.instrumentation.journal)
          # A run with no project root classes a program by the lease, which is a copy of the project.
          resolver = ::Lain::Shell::Executable::Resolver.new(root: worker_env.checkout, fresh:)
          ToolGuard.leased(chronicle, write_held, worker_env, fresh:, resolver:, cell:)
        end

        # Null otherwise, so only a run-later write is added to what the gate asks the lease about.
        def write_held
          policy = Lain::Sensitivity::Policy::Null.holding_writes(home: Lain::Paths.new.home_or_nil)
          guard_inputs.with(sensitivity: policy.confined(guard_inputs.sensitivity.bounds))
        end
      end

      # A seam's builder as a spawner that waits on its child spawns through it:
      # an approval judge, a gate adjudicator, a document reviewer. The spawner
      # waits on its child's answer with its own call still parked, so a child
      # that parked in turn would wait on the very answer it was spawned to serve.
      # Every approval such a child needs refuses instead, in words: its gate
      # asks the one {Unasked} rung whatever the board would have allowed, and
      # a masked region stays masked. The ledger, the layout and the bar are
      # the guard's own, and so is the path policy, confined as every child's is.
      #
      # This is a property of the spawn site, not of the role: a docent is
      # unattended too, and its read still parks, because nothing that could
      # answer that park is waiting on the docent.
      NeverParking = Data.define(:guard) do
        # @param worker_env [WorkerEnv] the environment the child runs in
        # @return [Middleware::Stack] a fresh one per child
        def call(worker_env) = ToolGuard.working(chronicle, refused, worker_env, asking)

        def asking = Asking.new(policy: refused.policy)

        def refused = ToolGuard.refusing(chronicle, guard.guard_inputs)

        def chronicle = guard.chronicle

        def never_parking = self
      end

      # What {.stack} reads off a chronicle, for a run that holds only a journal.
      Journaled = Data.define(:journal) do
        def instrumentation = Lain::Agent::Instrumentation.new(journal:)
      end

      # The approval queue out of chat, which releases nothing: nobody is at a
      # surface to answer, so a masked region stays masked.
      module Unreleased
        # The messages the read guard asks of a settled answer.
        module Verdict
          def self.approved? = false
          def self.timed_out? = false
          def self.postponed? = false
        end

        # `outstanding:` is a KEYWORD, so the name is the duck and cannot take
        # the unused-argument underscore.
        def self.adjudicate(_effect, _context, outstanding: nil) = Verdict # rubocop:disable Lint/UnusedMethodArgument

        # Nobody was asked, so nobody denied anything.
        def self.denied(**) = nil
        def self.denied_call(**) = nil
      end

      # The whole ladder a judge's child's gate asks: one rung, refusing.
      # {Switchboard::Unattended}'s shape and name, so a reader tallying
      # refusals by rung counts both as "nobody could be asked", but its own
      # reason: the chat has a human, and the record must not say otherwise.
      class Unasked
        NAME = Switchboard::Unattended::NAME
        BECAUSE = "this child cannot ask a human: the call that spawned it is waiting on its answer"

        def initialize = freeze

        def name = NAME

        def call(_effect, _context) = Approval::Escalation::Ruling.deny(rung: NAME, because: BECAUSE)
      end

      # The gate policy of a leased run with no chat: what only a tool's tier
      # gates runs, as {Middleware::Gate::ApproveAll} would run it, and what
      # the lease's path policy gates is refused. The gate cannot say which
      # axis gated a call, so this asks the path policy the same question.
      # Final, because no human is attached to lift it.
      #
      # A command whose paths cannot be read is refused too: the lease's hold
      # checks only the paths a command names, and a loop, an expansion or an
      # inline script names none, so nothing else stands between it and a
      # write outside the lease. So is one whose stages cannot be told.
      #
      # So is code the run wrote, written spec included: the hold never reads
      # a file's body, and no human is attached to vouch for it. The check
      # covers the program a command runs, the files that program is known to
      # run, and the regular files it hands an interpreter as an operand or a
      # `-r` feature; it does not follow what those files load or require.
      class LeasedPolicy
        RUNG = "lease"
        ALLOW = Middleware::Gate::ApproveAll.new.freeze
        LEASED_READ = "this run is leased to %<lease>s and no human is attached to approve a call outside it; " \
                      "work inside %<lease>s"
        LEASED_RUNS_LATER = "this file runs or steers something later, and no human is attached to approve the " \
                            "write; leave it as it is and report the change you wanted"
        LEASED_OPAQUE = "this run is leased to %<lease>s and no human is attached, so a command whose paths " \
                        "cannot be read is refused (a loop, $(...), cd then ;, sh -c, ruby -e, xargs, a glob); " \
                        "send the steps as separate calls"
        LEASED_UNKNOWN_OPTION = "this run is leased to %<lease>s and no human is attached: this command gives a " \
                                "launcher, wrapper or interpreter an option or setting lain does not read, so lain " \
                                "cannot tell what it makes it run; drop that option or setting, or run the file " \
                                "itself by its path"
        LEASED_CROWDED = "this run is leased to %<lease>s and no human is attached: the tests %<runner>s would " \
                         "collect are too many to check; name the test files or directories to run"
        LEASED_FRESH = "this run is leased to %<lease>s and no human is attached: %<written>s was written during " \
                       "this run; a leased run cannot execute code it wrote"

        # What a command would execute that this run wrote: each stage's
        # program and the files it runs, and the regular files an interpreter
        # is handed as an operand or as a `-r` feature under its `-I`
        # directories, a launcher such as `uv run` peeled first. A directory is
        # never itself code, so `-I.` over a directory the run added a file to,
        # or one a script is handed to work in, refuses nothing alone; but a
        # directory an interpreter is handed to run picks its own entry point,
        # and a wrapper whose options cannot be read hides what it hands on, so
        # either stage cannot be told.
        class WrittenCode
          INTERPRETERS = ::Lain::Shell::Executable::RunFiles::INTERPRETERS
          SHELLS = ::Lain::Shell::Programs::SHELLS
          PEEL = ::Lain::Shell::Executable::Resolver::Peel
          UNKNOWN_OPTION = PEEL::UNKNOWN_OPTION
          INCLUDE = "-I"
          REQUIRES = %w[-r --require].freeze
          VALUED = [INCLUDE, *REQUIRES].freeze
          SUFFIXES = ["", ".rb"].freeze
          SOURCES = %w[source .].freeze
          NODE = "node"
          NODE_OPTIONS = "NODE_OPTIONS"
          NODE_LOADS = %w[-r --require --import --loader --experimental-loader].freeze
          NODE_SUFFIXES = ["", ".js", ".mjs", ".cjs"].freeze
          CODE_SUFFIXES = { "ruby" => SUFFIXES, "python" => ["", ".py"], NODE => NODE_SUFFIXES }.freeze
          QUOTED = /'([^'\n]*)'|"([^"\n]*)"/
          PYTHON_IMPORT = /\b(?:import|from)\s+([A-Za-z_][\w.]*)/

          # @param fresh [#fresh?]
          # @param roots [Array<String>] the project root and any lease, as the resolver gets them
          def initialize(fresh, roots: [])
            @fresh = fresh
            @roots = roots
            @stat = ::Lain::Shell::Executable::Stat.new
            freeze
          end

          # @param roots [Array<String>] as the resolver holds them for the worker
          # @return [WrittenCode] the same check, its test runners looked for a config up to those roots
          def rooted(roots) = self.class.new(@fresh, roots:)

          # @param stages [Array<Shell::Stages::Stage>]
          # @param env [Hash{String=>String}] what each stage inherits
          # @return [Array<String>] the test runners among them whose tests are too many to check
          def crowded(stages, env)
            stages.filter_map do |stage|
              runner = runner_words(stage.argv, env)
              if runner && run_files(stage).crowded?(runner)
                ::Lain::Shell::Programs.canonical(File.basename(runner.first))
              end
            end.uniq
          end

          # @param stages [Array<Shell::Stages::Stage>] every one placed
          # @param env [Hash{String=>String}] what each stage inherits
          # @return [Array<String>] the written paths, each once
          def in(stages, env) = stages.flat_map { |stage| [*programs(stage), *handed(stage, env)] }.uniq

          # @param stages [Array<Shell::Stages::Stage>]
          # @param env [Hash{String=>String}] what each stage inherits
          # @return [Boolean] whether an interpreter is handed a directory to run
          def untellable?(stages, env) = stages.any? { |stage| runs_directory?(stage, env) }

          # @param stages [Array<Shell::Stages::Stage>]
          # @return [Boolean] whether a stage reads a file that was not resolved, such as the config of a git dir whose
          #   common dir lies where nothing here looks after it
          def unread?(stages)
            stages.flat_map { _1.executable.programs.flat_map(&:run_files) }.any? { |entry| entry.klass == :unresolved }
          end

          # @param stages [Array<Shell::Stages::Stage>]
          # @param env [Hash{String=>String}] what each stage inherits
          # A runner whose tests cannot be listed is left to the written files the stage already names, which refuse it
          # for the reason that names them.
          #
          # @return [Boolean] whether a wrapper is given an option or a setting this does not read, an
          #   interpreter one that moves or hides its script, or a launcher a config that can move its virtualenv
          def unknown_option?(stages, env)
            stages.any? do |stage|
              unknown_option_peel?(stage.argv, env) || unplaced?(stage, env) ||
                (unreadable_runner?(stage, env) && programs(stage).empty?) ||
                !run_files(stage).venvs.placed?(stage.argv, env)
            end
          end

          # @param paths [Array<String>] absolute
          # @return [Array<String>] those written during this run
          def written_among(paths) = paths.select { written?(_1) }

          # @param argv [Array<String>] a stage's words, its own assignments left off
          # @param env [Hash{String=>String}] what it inherits
          # @param directory [String, nil] where it runs
          # @return [Boolean] whether an interpreter reads its program from stdin, wrappers peeled
          def stdin_stage?(argv, env, directory)
            interpreter = interpreted(argv, env)
            !interpreter.nil? && run_files_in(directory).stdin?(interpreter)
          end

          # @param stage [Shell::Stages::Stage]
          # @param env [Hash{String=>String}] what it inherits
          # @return [String, nil] the command string it hands a shell to run, wrappers peeled
          def command_string(stage, env)
            interpreter = interpreted(stage.argv, env)
            interpreter && ::Lain::Shell::Executable::RunFiles::Inline.command_string(interpreter)
          end

          # @param stage [Shell::Stages::Stage]
          # @param env [Hash{String=>String}] what it inherits
          # @return [Boolean] whether a shell is what it runs, wrappers peeled
          def shell?(stage, env)
            interpreter = interpreted(stage.argv, env)
            !interpreter.nil? && SHELLS.include?(::Lain::Shell::Programs.canonical(File.basename(interpreter.first)))
          end

          private

          def programs(stage) = stage.executable.programs.flat_map { |program| fresh_in(program, stage.directory) }

          # A program behind `bundle exec` is named but not resolved, so a path it names is checked as written.
          def fresh_in(program, directory)
            [(program.realpath || program.resolved if program.fresh), *named_path(program, directory),
             *program.run_files.select(&:fresh).map(&:path)].compact
          end

          def named_path(program, directory)
            return [] unless program.klass == :unresolved && program.name.include?("/")

            [File.expand_path(program.name, directory)].select { |path| written?(path) }
          end

          def handed(stage, env)
            argv, inherited = peeled(stage.argv, env)
            return [] unless argv

            directory = stage.directory
            [*operands(argv.drop(1), directory), *required(argv.drop(1), directory),
             *node_loads(argv, inherited, directory), *inline_named(argv, directory)].select { |path| written?(path) }
          end

          def inline_named(argv, directory)
            return [] unless directory

            program = ::Lain::Shell::Programs.canonical(File.basename(argv.first.to_s))
            ::Lain::Shell::Executable::RunFiles::Inline.code(argv).flat_map do |code|
              [*quoted(code, CODE_SUFFIXES.fetch(program, [""])), *(imports(code) if program == "python")]
                .map { File.expand_path(_1, directory) }
            end
          end

          def quoted(code, suffixes) = code.scan(QUOTED).flatten.compact.reject(&:empty?).product(suffixes).map(&:join)

          def imports(code)
            code.scan(PYTHON_IMPORT).flatten.map { _1.tr(".", "/") }.flat_map { ["#{_1}.py", "#{_1}/__init__.py"] }
          end

          def interpreted(argv, env) = peeled(argv, env)&.first

          def peeled(argv, env)
            program = ::Lain::Shell::Programs.canonical(File.basename(argv.first.to_s))
            return [argv, env] if INTERPRETERS.include?(program) || SOURCES.include?(program)

            peel = PEEL.of(argv, env)
            peeled(peel.command, peel.env) if peel&.command&.any?
          end

          # Node reads its options from the env as well as from its words.
          def node_loads(argv, env, directory)
            return [] unless ::Lain::Shell::Programs.canonical(File.basename(argv.first.to_s)) == NODE

            words = env[NODE_OPTIONS].to_s.split
            NODE_LOADS.flat_map { values(words, _1) }.product(NODE_SUFFIXES)
                      .map { |feature, suffix| File.expand_path("#{feature}#{suffix}", directory) }
          end

          def unknown_option_peel?(argv, env)
            peel = PEEL.of(argv, env)
            !peel.nil? && (peel.outcome == UNKNOWN_OPTION || unknown_option_peel?(peel.command, peel.env))
          end

          # A test runner whose options or lineage leave what it loads unknown, wrappers peeled.
          def unreadable_runner?(stage, env)
            runner = runner_words(stage.argv, env)
            !runner.nil? && !run_files(stage).crowded?(runner) && !run_files(stage).placed?(runner)
          end

          def runner_words(argv, env)
            return argv if ::Lain::Shell::Executable::TestRunner::PROGRAMS.include?(
              ::Lain::Shell::Programs.canonical(File.basename(argv.first.to_s))
            )

            peel = PEEL.of(argv, env)
            runner_words(peel.command, peel.env) if peel&.command&.any?
          end

          def unplaced?(stage, env)
            interpreter = interpreted(stage.argv, env)
            !interpreter.nil? && !run_files(stage).placed?(interpreter)
          end

          # Only the script is asked, so a directory handed to the script as its own argument is not.
          def runs_directory?(stage, env)
            interpreter = interpreted(stage.argv, env)
            script = interpreter && run_files(stage).script_of(interpreter)
            !script.nil? && File.directory?(script)
          end

          def run_files(stage) = run_files_in(stage.directory)

          def run_files_in(directory)
            ::Lain::Shell::Executable::RunFiles.new(cwd: directory, stat: @stat, roots: @roots, written: @fresh)
          end

          def operands(args, directory)
            args.each_with_index.reject { |word, at| word.start_with?("-") || value?(args, at) }
                .map { |word, _| File.expand_path(word, directory) }
          end

          def value?(args, at) = at.positive? && VALUED.include?(args[at - 1])

          def required(args, directory)
            searched = [directory, *values(args, INCLUDE).map { File.expand_path(_1, directory) }]
            REQUIRES.flat_map { values(args, _1) }.product(searched, SUFFIXES)
                    .map { |feature, under, suffix| File.expand_path("#{feature}#{suffix}", under) }
          end

          def values(args, option)
            [*args.each_cons(2).filter_map { |word, after| after if word == option },
             *args.filter_map { |word| word.delete_prefix(option).delete_prefix("=") if attached?(word, option) }]
          end

          def attached?(word, option) = word.start_with?(option) && word != option

          def written?(path) = File.file?(path) && @fresh.fresh?(path)
        end

        # @param sensitivity [#gates?] the path policy the run's gate asks
        # @param lease [String] the checkout the run was leased
        # @param allow [#rule] who rules a call inside the lease; approves it by default
        # @param home [String, nil] what a `~` in a command names; with none, such a command is unreadable
        # @param resolver [#for] what a command's programs and the files they run resolve to
        # @param fresh [#fresh?] whether a path was written during this run; nothing is by default
        def initialize(sensitivity:, lease:, allow: ALLOW, home: nil,
                       resolver: ::Lain::Shell::Executable::Resolver::NULL,
                       fresh: ::Lain::Shell::Executable::Resolver::NeverFresh)
          @sensitivity = sensitivity
          @lease = lease
          @allow = allow
          @home = home
          @runs = WrittenRuns.new(fresh:, resolver:, home:)
          freeze
        end

        def call(effect, context) = rule(effect, context).allow?

        # @return [Approval::Escalation::Ruling]
        def rule(effect, context)
          wording = refusal(effect, context)
          return @allow.rule(effect, context) unless wording

          Approval::Escalation::Ruling.deny(rung: RUNG, because: wording, final: true)
        end

        private

        def refusal(effect, context)
          return LEASED_RUNS_LATER if runs_later?(effect, context)
          return format(LEASED_READ, lease: @lease) if outside?(effect, context)

          command_refusal(effect, context) if effect.tool_call? && effect.name == "bash"
        end

        def command_refusal(effect, context)
          return format(LEASED_OPAQUE, lease: @lease) if opaque?(effect, context)

          runs = @runs.call(effect, context)
          return format(LEASED_OPAQUE, lease: @lease) unless runs.known?
          return format(LEASED_UNKNOWN_OPTION, lease: @lease) if runs.unknown_option?
          return format(LEASED_CROWDED, lease: @lease, runner: runs.crowded.first) if runs.crowded.any?
          return format(LEASED_OPAQUE, lease: @lease) if runs.untellable?

          format(LEASED_FRESH, lease: @lease, written: runs.paths.join(", ")) if runs.paths.any?
        end

        def opaque?(effect, context) = Middleware::ParsedCommand.named_in(effect, context, home: @home).opaque?

        # A landing that cannot be resolved is gated as well, and nothing is known of what it runs.
        def runs_later?(effect, context)
          @sensitivity.runs_later?(effect, **where(context))
        end

        def outside?(effect, context) = @sensitivity.gates?(effect, **where(context))

        def where(context)
          { cwd: ::Lain::Session.cwd_of(context), within: ::Lain::Sensitivity::Policy.base_of(context) }
        end
      end

      # What a bash call would execute that this run wrote, by {LeasedPolicy::WrittenCode}'s rule. A leased run
      # with no chat refuses it, and a chat nobody attends never lets its judge settle it
      # ({Switchboard#judged}): either way no human is there to vouch for code the model just wrote.
      class WrittenRuns
        # What one call would execute: the paths this run wrote, whether a stage hands an interpreter a directory
        # whose entry point cannot be told, whether a stage gives a wrapper an option or a setting that is not read,
        # the test runners whose tests are too many to check, and whether its stages could be read at all.
        Runs = Data.define(:paths, :untellable, :unknown_option, :known, :crowded) do
          def untellable? = untellable
          def unknown_option? = unknown_option
          def known? = known

          # @param other [Runs]
          # @return [Runs] what both would execute, known only when both are
          def +(other)
            Runs.new(paths: (paths + other.paths).uniq, untellable: untellable || other.untellable,
                     unknown_option: unknown_option || other.unknown_option, known: known && other.known,
                     crowded: (crowded + other.crowded).uniq)
          end

          # @return [Runs] the same paths, its stages no longer read
          def unread = with(known: false)
        end
        NONE = Runs.new(paths: [].freeze, untellable: false, unknown_option: false, known: true, crowded: [].freeze)
        UNKNOWN = Runs.new(paths: [].freeze, untellable: false, unknown_option: false, known: false, crowded: [].freeze)

        SHELLS = ::Lain::Shell::Programs::SHELLS
        SCRIPT = ::Lain::Approval::Judge::Facts::Script
        # Each level is a re-parse, so a string nested past this is left unread rather than followed.
        DEPTH = 4
        LOADS_A_BUILTIN = /\A-\w*f/
        COPROC = "coproc"
        CALLBACKS = %w[mapfile readarray].freeze
        CALLBACK_OPTION = /\A-[A-Za-z]*C/

        # @param fresh [#fresh?] whether a path was written during this run
        # @param resolver [#for] what a command's programs and the files they run resolve to
        # @param home [String, nil] what a `~` in a command names
        def initialize(fresh:, resolver:, home:)
          @written = LeasedPolicy::WrittenCode.new(fresh)
          @resolver = resolver
          @home = home
          freeze
        end

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil] as the gate threads it through
        # @return [Runs] {NONE} for a call that is not bash, {UNKNOWN} when its stages cannot be read
        def call(effect, context)
          return NONE unless effect.tool_call? && effect.name == "bash"

          worker_env = ::Lain::Session.worker_env_of(context)
          command = command_of(effect)
          script = SCRIPT.of(command)
          parsed = script ? script_parse(command, context) : carried(effect, context) || parse(command)
          read = ::Lain::Shell::Stages.for_input(effect.input, worker_env:, resolver: @resolver, home: @home, parsed:)
          return UNKNOWN unless read.known? && parsed

          placed = worker_env.with(cwd: ::Lain::Shell::Named.directory_of(effect.input, cwd: worker_env.cwd,
                                                                                        home: @home))
          script ? scripted(read.stages, placed, script, parsed) : ran(read.stages, placed, parsed, depth: 0)
        end

        private

        # The lone `-` the grammar leaves uncovered is the heredoc's, so the stage reads as the judge's script does.
        def script_parse(command, context)
          (Middleware::ParsedCommand.carried(command, context) || parse(command)).with(uncovered: [])
        end

        def parse(command) = (::Lain::Shell::Parse.new.call(command) if command.is_a?(String))

        # A quoted heredoc script feeds its interpreter on stdin, which only the judge reads; a shell's is still
        # read here for what it runs, though one this cannot read is left to that judge.
        def scripted(stages, worker_env, script, parsed)
          runs = ran(stages, worker_env, parsed, depth: 0, scripted: true)
          return runs unless SHELLS.include?(script.interpreter)

          body = parsed.heredocs.first.lines[...-1].join("\n")
          runs + (readable?(body, stages.first.directory) ? read_string(body, stages.first, worker_env, 1) : UNKNOWN)
        end

        def readable?(string, directory)
          directory.nil? || !::Lain::Shell::Named.from(parse(string), cwd: directory, home: @home).opaque?
        end

        # A stage with no directory ran where a `cd`, a `source`, an `eval` or an unread command may have moved the
        # shell, so nothing it names resolves.
        def ran(stages, worker_env, parsed, depth:, scripted: false)
          return UNKNOWN if stages.any? { |stage| stage.directory.nil? } || loads_a_builtin?(parsed) ||
                            defers_a_command?(parsed)

          read_runs(stages, worker_env, parsed, depth:, scripted:)
        end

        # `enable -f` loads a shared object into the shell, which runs its constructor; a builtin is no program the
        # stages list, so it is read off the parse, behind `command`, `builtin`, `time` and `!` as well.
        def loads_a_builtin?(parsed)
          parsed.stages.any? do |stage|
            words = stage.argv.map { ::Lain::Shell::Named::Word.literal_text(_1) || _1 }
            rest = ::Lain::Shell::Named::UnreadMoves.inside(words)
            rest.first == "enable" && rest.drop(1).any?(LOADS_A_BUILTIN)
          end
        end

        # A trap's action, a `mapfile -C` callback and a `coproc` are strings or commands the shell runs on its own
        # later, which no stage lists.
        def defers_a_command?(parsed)
          parsed.stages.any? do |stage|
            words = stage.argv.map { ::Lain::Shell::Named::Word.literal_text(_1) || _1 }
            deferred?(::Lain::Shell::Named::UnreadMoves.inside(words))
          end
        end

        def deferred?(words)
          ::Lain::Shell::Named::UnreadMoves.sets_a_trap?(words) || words.first == COPROC ||
            (CALLBACKS.include?(words.first) && words.any?(CALLBACK_OPTION))
        end

        def read_runs(stages, worker_env, parsed, depth:, scripted:)
          env = env_of(worker_env)
          written = @written.rooted(@resolver.for(worker_env).roots)
          own = Runs.new(paths: written.in(stages, env), untellable: written.untellable?(stages, env),
                         unknown_option: written.unknown_option?(stages, env), known: !written.unread?(stages),
                         crowded: written.crowded(stages, env))
          fed = scripted ? NONE : Fed.new(written, parsed, env).runs(stages, worker_env.cwd)
          stages.inject(own + fed) { |runs, stage| runs + strings_in(stage, env, worker_env, depth, written) }
        end

        def strings_in(stage, env, worker_env, depth, written)
          string = written.command_string(stage, env)
          return NONE unless string

          runs = read_string(string, stage, worker_env, depth + 1)
          written.shell?(stage, env) ? runs : runs.unread
        end

        def read_string(string, stage, worker_env, depth)
          return UNKNOWN if depth > DEPTH || stage&.directory.nil?

          placed = worker_env.with(cwd: stage.directory)
          parsed = parse(string)
          read = ::Lain::Shell::Stages.from(parsed, worker_env: placed, resolver: @resolver, home: @home)
          read.known? ? ran(read.stages, placed, parsed, depth:) : UNKNOWN
        end

        def command_of(effect) = ::Lain::Shell::Named.field_of(effect.input, ::Lain::Shell::Named::COMMAND)

        # As the resolver lays the worker's env over the host's.
        def env_of(worker_env) = ENV.to_h.merge(worker_env.env).compact

        def carried(effect, context) = Middleware::ParsedCommand.carried(command_of(effect), context)
      end

      # The files an interpreter reads its program from on stdin: a `<` redirect's literal target, or the literal
      # operands of a bare `cat` piped into it. Anything else feeding it, or a stage run where a `cd` left it,
      # cannot be read. Named already marks these stages opaque; this only picks the refusal shown, as defence in depth.
      class Fed
        PIPE = "|"
        CAT = "cat"
        FROM_STDIN = ["", "0"].freeze

        # @param written [LeasedPolicy::WrittenCode]
        # @param parsed [Shell::Parse::Result] the command the stages were read from
        # @param env [Hash{String=>String}] what each stage inherits
        def initialize(written, parsed, env)
          @written = written
          @parsed = parsed
          @env = env
          freeze
        end

        # @param stages [Array<Shell::Stages::Stage>] read from the same command
        # @param directory [String] where the command starts
        # @return [WrittenRuns::Runs] the written files it is fed, or unread when one feeding cannot be read
        def runs(stages, directory)
          count = stages.count { @written.stdin_stage?(_1.argv, @env, _1.directory) }
          return WrittenRuns::NONE if count.zero?
          return WrittenRuns::UNKNOWN unless stages.all? { _1.directory == directory }

          sources = @parsed.stages.each_index.filter_map { source(_1, directory) }
          return WrittenRuns::UNKNOWN unless sources.size == count && sources.all?(Array)

          WrittenRuns::NONE.with(paths: @written.written_among(sources.flatten.uniq))
        end

        private

        # @return [Array<String>, :unread, nil] nil for a stage that reads no program from stdin
        def source(at, directory)
          stage = @parsed.stages[at]
          placed = ::Lain::Shell::Named::Descriptors.placed(@parsed, stage)
          words = words_of(stage, placed.argv)
          return unless words.all? && @written.stdin_stage?(words, @env, directory)

          files = fed_files(at, placed.redirects)
          files&.all? ? files.map { File.expand_path(_1, directory) } : :unread
        end

        def fed_files(at, redirects)
          onto_stdin = redirects.select { FROM_STDIN.include?(_1.descriptor) }
          return unless onto_stdin.all? { _1.operator == "<" }

          onto_stdin.one? ? [literal(onto_stdin.first.target)] : catted(at)
        end

        def catted(at)
          before = @parsed.stages[at - 1] if at.positive? && piped?(at)
          words = before && before.redirects.empty? ? words_of(before) : []
          operands = words.drop(1)
          operands if words.first == CAT && operands.any? && operands.none? { _1.nil? || _1.start_with?("-") }
        end

        def piped?(at)
          after = @parsed.stages[at - 1].byte_range.end
          @parsed.separators.find { _1.byte_range.begin >= after }&.text == PIPE
        end

        def words_of(stage, argv = stage.argv)
          assigned = @parsed.assignments.count { stage.byte_range.cover?(_1.begin) }
          argv.drop(assigned).map { literal(_1) }
        end

        def literal(raw) = ::Lain::Shell::Named::Word.literal_text(raw)
      end

      # What a judge's child is told when its gate refuses, on {Switchboard#denial}'s
      # rule: say that nobody said no and that retrying cannot help. What to do
      # instead is to report the gap, never to work around it: a judge settling
      # on evidence it never saw is the approval deny-when-unsure exists to stop.
      UNPARKED = "tool %<name>s was refused: this child cannot ask a human, so nothing it needs approved can " \
                 "be approved. This is not somebody answering no -- retrying will fail the same way every time. " \
                 "Whatever this call would have shown you is missing evidence: report it as missing, and do not " \
                 "reach any conclusion as though you had seen it."

      module_function

      # @param chronicle [CLI::Chronicle] resolves where a refusal is recorded
      # @param board [#guard_inputs] the run's {CLI::Switchboard}, whose one
      #   {Inputs} holds the run's ONE region ledger and approval queue --
      #   passed whole because "one ledger per run" is the board's invariant,
      #   not this module's.
      # @return [Middleware::Stack] the tool-phase stack, for the instrumentation
      def stack(chronicle, board)
        inputs = board.guard_inputs
        layered(chronicle, inputs, [inputs.test_layout.root], inputs.policy)
      end

      # A child's stack: the parent's, layer for layer, except that a child
      # leased into a checkout of its own writes and runs commands THERE. Its
      # layout guard holds that checkout's root beside the project's, and its
      # gate asks the policy the board answers for its environment -- whose
      # rungs read a command's words in that checkout -- on behalf of the child
      # the child's origin names, as its read guard asks a release. The ledger and
      # listing filter stay the board's one, and the path policy is the board's
      # confined to the child's bounds ({.bounded}). A child whose environment
      # names a checkout is held inside it, as plan scope holds one inside the
      # spike; one that names none is held nowhere.
      #
      # @param chronicle [CLI::Chronicle] as on {.stack}
      # @param board [CLI::Switchboard] as on {.stack}
      # @param worker_env [WorkerEnv] the environment the child runs in
      # @param cell [Sensitivity::Bounds::Cell, nil] where its bounds are held, so its spawner can grow them
      # @return [Middleware::Stack]
      def child_stack(chronicle, board, worker_env, cell: nil)
        inputs = board.guard_inputs
        asking = Asking.new(policy: seated(inputs.policy_for.call(worker_env), cell))
        bounded = bounded(inputs, worker_env)
        layered(chronicle, confined(inputs, bounded, cell), inputs.test_layout.roots_for(worker_env), asking,
                held: held_for(bounded, home: inputs.sensitivity.home), cell:)
      end

      # The board's ladder is shared by every agent and holds nobody's leases, so a child's stack asks a copy
      # of it judging paths by the child's own cell, which its spawner keeps growing.
      #
      # @param policy [#rule, #call] the board's policy for the child's environment
      # @param cell [Sensitivity::Bounds::Cell, nil] nil leaves the policy as it is
      # @return [#rule, #call]
      def seated(policy, cell) = cell && policy.respond_to?(:holding) ? policy.holding(cell) : policy

      # Cut once, as the child is built, so its path policy and its hold read one value.
      #
      # @param inputs [Inputs] whose path policy's bounds the child's are cut from
      # @param worker_env [WorkerEnv] the child's
      # @return [WorkerEnv] the child's, carrying its bounds
      def bounded(inputs, worker_env)
        worker_env.with(bounds: Lain::Sensitivity::Policy.bounds_for(inputs.sensitivity, worker_env))
      end

      # @param worker_env [WorkerEnv] the child's
      # @param home [String, nil] what a `~` in a command names
      # @return [Array<Middleware::ConfineToScope>] the hold on its checkout,
      #   or none for an environment whose lease cut no checkout
      def held_for(worker_env, home:) = worker_env.checkout ? [held_in(worker_env, home:)] : []

      # Read once, as the child is built: the checkout is the lease's, and a
      # lease never moves.
      #
      # @param worker_env [WorkerEnv] the leased child's, naming its checkout
      # @param home [String, nil] what a `~` in a command names
      # @return [Middleware::ConfineToScope]
      def held_in(worker_env, home:)
        scope = Session::Confined.new(worker_env:, reminder: "")
        Middleware::ConfineToScope.new(scope: Held.new(current: scope), wording: Middleware::ConfineToScope::LEASE,
                                       reach: Middleware::ConfineToScope::Reach.new(home:))
      end

      # A worker's stack, over the inputs it is guarded by, the checkout its
      # environment names if its lease cut one, the policy its gate asks, and
      # the cell its bounds are held in.
      #
      # Its path policy is confined to the worker's bounds and its related
      # directories, so a read anywhere else asks first. The main agent's stack
      # is built by {.stack} and reads where it likes.
      def working(chronicle, inputs, worker_env, policy = inputs.policy, held: [], cell: nil)
        layered(chronicle, confined(inputs, bounded(inputs, worker_env), cell),
                inputs.test_layout.roots_for(worker_env), policy, held:, cell:)
      end

      # A child of a run with no chat, leased a checkout: held inside it as a
      # chat's leased child is, and its gate refuses what that hold leaves to
      # a human, because nobody is attached to answer ({LeasedPolicy}).
      #
      # @param chronicle [CLI::Chronicle] as on {.stack}
      # @param inputs [Inputs] the guard's own
      # @param worker_env [WorkerEnv] the leased child's, naming its checkout
      # @param fresh [Shell::Executable::Fresh] the lease's lineage: whether a path was written during the lease,
      #   and the build bar's unread mark, which no journal sets on a lease
      # @param resolver [#for] what a command's programs resolve to, over `fresh`
      # @param cell [Sensitivity::Bounds::Cell, nil] as on {.child_stack}
      # @return [Middleware::Stack]
      def leased(chronicle, inputs, worker_env, fresh:, resolver:, cell: nil)
        bounded = bounded(inputs, worker_env)
        held = confined(inputs, bounded, cell)
        allow = seated(inputs.policy_for.call(worker_env), cell)
        policy = LeasedPolicy.new(sensitivity: held.sensitivity, lease: worker_env.checkout, allow:,
                                  home: inputs.sensitivity.home, resolver:, fresh:)
        layered(chronicle, held.with(fresh:, resolver:), inputs.test_layout.roots_for(worker_env),
                policy, held: held_for(bounded, home: inputs.sensitivity.home), cell:)
      end

      # The worker's bounds are cut into the cell its spawner was given, so the leases that
      # spawner takes for its children grow the bounds this path policy reads.
      def confined(inputs, bounded, cell)
        held = cell || Lain::Sensitivity::Bounds::Cell.new(Lain::Sensitivity::Bounds::NONE)
        held.swap { _1 | bounded.bounds }
        inputs.with(sensitivity: inputs.sensitivity.confined(held),
                    readable: inputs.readable.including(bounded.checkout))
      end

      # The configured members, the input check, then the nine guards over one set of inputs,
      # the layout held at `roots`, and the gate's two layers asking `policy`
      # -- checked closed as it is built, the one check a child's stack from
      # any builder is also held to.
      def layered(chronicle, inputs, roots, policy, held: [], cell: nil)
        journal = chronicle.instrumentation.journal
        Middleware::Gate.closes!(
          Middleware::Stack.new([Middleware::RestoreIdentity.new(identity: inputs.identity),
                                 *configured_then_parsed(inputs, journal),
                                 Middleware::ConfineToScope.new(scope: inputs.scope), *held,
                                 Middleware::RefuseSecretWrites.new(**kwargs(chronicle)),
                                 Middleware::RedactSecretReads.new(**read_kwargs(chronicle, inputs)),
                                 withheld(inputs),
                                 Middleware::GuardTestLayout.new(run: inputs.test_layout, roots:, journal:),
                                 Middleware::WithholdAutomaticOutput.new(bar: inputs.bar, journal:),
                                 *closing(inputs, policy, journal, cell)])
        )
      end

      # Built over {Tripwire::Stops::None} too, so the stack's shape does not depend on the tripwire arm.
      def closing(inputs, policy, journal, cell)
        stopping = Middleware::TripwireStop.new(stops: inputs.stops, journal:, mode: inputs.mode,
                                                attended: !inputs.approvals.nil?)
        [stopping, remembered(inputs, journal), *gating(inputs, stopping.over(policy), journal, cell)]
      end

      def withheld(inputs)
        Middleware::WithholdSecretPaths.new(filter: path_filter(inputs), file_facts: inputs.sensitivity.file_facts)
      end

      # Over the board's one queue, so a deny given through any stack is held
      # by every stack asking for the same requester.
      def remembered(inputs, journal)
        Middleware::RememberedDenials.new(queue: inputs.approvals || Middleware::RememberedDenials::Unattended,
                                          sensitivity: inputs.sensitivity, denial: inputs.denial, journal:)
      end

      def gating(inputs, policy, journal, cell)
        [Middleware::Sensitivity.new(sensitivity: inputs.sensitivity, journal:, readable: inputs.readable),
         Middleware::Gate.new(policy:, sensitivity: inputs.sensitivity, denial: inputs.denial,
                              denied_tools: inputs.denied_tools, journal:, cell:)]
      end

      # The parse follows the configured members, which may rewrite the command, so every
      # guard below reads the text that will run; validation follows them for the same reason
      # and precedes the parse, so a call that cannot run is never parsed or asked about.
      def configured_then_parsed(inputs, journal)
        parsed = Middleware::ParsedCommand.new(home: inputs.sensitivity.home,
                                               scan: Approval::Disclosure::Scanner.over(inputs.sensitivity),
                                               resolver: inputs.resolver)
        [*configured(inputs), Middleware::ValidInput.new(journal:), parsed]
      end

      # Fresh instances on every call, so no two stacks share one.
      #
      # @param inputs [Inputs]
      # @return [Array] the tool members the run's config registered, in written order
      def configured(inputs) = inputs.middleware.members(:tool)

      # The guard for a run with no chat, as the builder a spawn seam carries.
      # The board is built ONCE, here, so every child the run spawns releases
      # into one ledger.
      #
      # Its gate APPROVES, deliberately against {Middleware::Gate}'s own
      # fail-closed default: a run with no chat has no surface for a question
      # to reach, so the roles it spawns unattended would park or refuse
      # forever -- and none of them holds a gated tool, which
      # `subagent_gate_spec` audits from the spawn sites. A child leased a
      # checkout is the exception, held to it by {LeasedPolicy}: a bench arm
      # holds the writing tools.
      #
      # Its path policy is the Null confined to `roots`, and the gate reads the
      # same one: a listing filtered through a policy the gate never consults
      # would hide a path the child can still read by name. The read guard
      # needs no path policy to mask a credential region, which is the half
      # this run can enforce. It reads no `tests` table either: with no chat
      # no project config is read, so a leased child's writes are held by its
      # lease rather than by a layout.
      #
      # Its inputs carry the null resolver, so no call counts as only a listing and each file an `ls` names is
      # scanned; a child leased a checkout gets a resolver of its own.
      #
      # @param journal [#<<] where a refusal or a mask is recorded
      # @param roots [Array<String>] absolute; the run's own trees, in scope
      #   for every child wherever it stands
      # @param policy_for [#call, nil] `worker_env -> #rule`, who rules a call a child may make;
      #   approves every one when nil
      # @return [Detached] `worker_env -> stack`, a fresh one per call, every
      #   one over the same board
      def detached(journal:, roots: [], policy_for: nil)
        approve_all = Middleware::Gate::ApproveAll.new
        policy_for ||= ->(_worker_env) { approve_all }
        inputs = Inputs.new(ledger: Lain::Sensitivity::Ledger.new, approvals: Unreleased,
                            sensitivity: Lain::Sensitivity::Policy::Null.instance.confined(
                              Lain::Sensitivity::Bounds.of(writes: roots)
                            ),
                            test_layout: Middleware::GuardTestLayout::Run.undeclared,
                            policy: approve_all, policy_for:,
                            denial: Middleware::Gate::DENIAL, bar: Middleware::WithholdAutomaticOutput::Bar.new)
        Detached.new(chronicle: Journaled.new(journal:), guard_inputs: inputs)
      end

      # `inputs` with every approval refused: the gate policy is a ladder of the
      # one refusing rung, journaled where the chronicle records every other
      # ruling, and nothing releases a masked region.
      #
      # @param chronicle [CLI::Chronicle] as on {.stack}
      # @param inputs [Inputs] the guard's own
      # @return [Inputs]
      def refusing(chronicle, inputs)
        ladder = Approval::Escalation.new([Unasked.new], journal: chronicle.instrumentation.journal,
                                                         label: Unasked::NAME, tools: Lain::Toolset.new([]))
        inputs.with(approvals: Unreleased, policy: ladder, policy_for: ->(_worker_env) { ladder }, denial: UNPARKED)
      end

      # The third guard covers the LISTING tools, which the other two do not
      # touch: dropping a row out of an enumeration is a different result shape
      # from masking a region inside one file's content.
      #
      # The filter is the BOARD's own, never one built here. A filter over a
      # freshly built classifier would judge a DIFFERENT set of paths than the
      # gate, so a run would enumerate paths its own gate refuses to read; the
      # discipline that keeps that out is that `Filter.new` happens in exactly
      # one place in `lib/`, inside {Sensitivity::Policy}, and every reader
      # takes the filter that came with the gate.
      #
      # It SNAPSHOTS the filter, as the gate's two layers snapshot the policy
      # beside it, so that agreement rests on the slot being construction-fixed:
      # {Switchboard} exposes no writer for it and does not re-bind it. Should
      # it ever become re-bindable, all three have to become late together.
      def path_filter(inputs) = inputs.sensitivity.filter

      # An unattended run wires NO queue ({Switchboard#approvals} is nil), and
      # the stand-in is named HERE rather than defaulted inside the middleware:
      # a `queue:` with a default is how a forgotten injection becomes silent
      # approval. With nobody to ask, {Middleware::RedactSecretReads::Unqueued}
      # masks without parking.
      def read_kwargs(chronicle, inputs)
        { ledger: inputs.ledger,
          queue: inputs.approvals || Middleware::RedactSecretReads::Unqueued,
          journal: chronicle.instrumentation.journal, related: inputs.sensitivity,
          secrets: inputs.secrets, file_facts: inputs.sensitivity.file_facts, identity: inputs.identity,
          known_paths: inputs.known_paths }
      end

      # The journal is READ off the chronicle's {Agent::Instrumentation}, whose
      # value carries a Channel::Null under --no-journal: an explicit
      # `journal: nil` crashes on `<<` at refusal time, the worst possible
      # moment.
      #
      # The `oracle:` arm is a CONTENTLESSNESS FLOOR, not a second secret
      # detector ({Oracle::MemorySave}): it declines an empty save under its
      # own name rather than a PATTERNS one, and abstains entirely for a
      # guarded tool carrying no `body`, which is what keeps improvement_write
      # from being refused wholesale.
      def kwargs(chronicle)
        { oracle: Oracle::MemorySave::Gate.new, journal: chronicle.instrumentation.journal }
      end
    end
  end
end
