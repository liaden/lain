# frozen_string_literal: true

module Lain
  class Sensitivity
    Denial = Data.define(:tool_use_id, :tool, :path, :verdict, :advice)

    # What {Policy#denial} answers with: which call, which tool, the path as
    # that call wrote it, and the {Verdict} that refused it.
    #
    # It lives at THIS level rather than under the handler that consults it,
    # because the arrow has to point away from the consumers: {Telemetry} and a
    # later masking arm read a verdict too, and none of them should have to name
    # a handler's constant to do it.
    #
    # The verdict travels whole rather than collapsed to a Boolean, because the
    # model's message and the journaled record both want the REASON --
    # `:protected` and `:configured` are different findings, and reporting a
    # project's own rule as ours makes "why is my file denied?" unanswerable.
    #
    # `tool_use_id` and `tool` ride along rather than being read back off the
    # effect, which is what keeps the {Effect::Approval} unwrapping in ONE
    # place: {Middleware::Sensitivity} sits ahead of the Gate, so it sees
    # wrappers, which carry neither field.
    #
    # Frozen but deliberately NOT deeply so: `path` is whatever the model's
    # input held, and coercing it here would duplicate the normalization
    # {Telemetry::ReadRefused} already does on the way into the record.
    class Denial
      # @param tool_use_id [String]
      # @param tool [String]
      # @param path [String]
      # @param verdict [Verdict]
      # @param advice [String, nil] where the model should look instead, when
      #   the refusing layer knows
      def initialize(tool_use_id:, tool:, path:, verdict:, advice: nil) = super

      def reason = verdict.reason
    end

    # The run's path boundary, at every moment somebody needs one: does this
    # tool call name a sensitive path ({#gates?}), is it refused outright
    # ({#denial}), which rows may a listing keep ({#filter}), and what is this
    # one path ({#classify}) -- four phrasings of one question over one table.
    # The first three judge a path where it lands as well as by its name
    # ({#judge}); {#classify} is the name alone, for a caller that judges a
    # link's target itself ({Survey::Walk}).
    #
    # {#gates?} is the one {Middleware::Gate} asks, so a `read_file` on
    # `.env` reaches a human although `read_file` declares itself tier 1. The
    # whole three-place boundary, and the measured detector behind it, is in
    # docs/devs/architecture.md's "The secret boundary".
    #
    # The gate already turns on `Tool#requires_approval?`, which is the TIER
    # axis: whether the model controls the command string. This is the second
    # axis, and it is a property of the ARGUMENT rather than of the tool, so it
    # cannot live on the tool -- `read_file` is tier 1 for `README.md` and worth
    # asking about for `.env`, and nothing a tool can declare about itself
    # separates those two calls.
    #
    # == It is the PATH boundary, and it is pre-read
    #
    # The path is judged before the file is opened, twice: as the call wrote it,
    # and where it lands ({Landing}), and the stricter verdict wins. A link's
    # name says nothing about what it opens, so `notes.txt -> ~/.ssh/id_rsa`
    # judged by name alone would be read as ordinary. {Sensitivity} itself
    # stays lexical; the filesystem is asked here and, for the links it walks,
    # by {Survey::Walk}.
    #
    # A dangling link is judged where its target would be created, because a
    # write through it creates that file, and is at least {MALFORMED}. A landing
    # that cannot be resolved at all -- a loop, a directory it may not enter --
    # answers {MALFORMED} rather than raising, because the repair a raise here
    # invites is a rescue that fails open.
    #
    # Whether the BYTES look like a credential is post-read, cannot withhold the
    # read that already happened, and lives in its own arm. This one makes no
    # claim about content.
    #
    # == Not ordinary, rather than gated
    #
    # {Verdict#gated?} is false for a DENIED path, so a policy asking that
    # question would wave `~/.ssh/id_rsa` through -- ungating the most sensitive
    # class of path there is. Anything the classifier does not call ordinary
    # reaches the approval policy here. A denial is refused outright further
    # out; gating it as well costs at most one prompt for a file already
    # refused, and is the direction this boundary has to err in.
    class Policy
      # tool name => the input field that names a path for that tool, and the
      # whole of what this class knows about tools. Pinned by a spec that fails
      # BY NAME when a new path-taking tool ships, with no allowlist to land in;
      # see docs/devs/architecture.md's "The secret boundary" for why a `path`-shaped
      # field sniffed off any input was rejected.
      PATH_FIELDS = {
        "read_file" => "path",
        "glob" => "path",
        "grep" => "path",
        "list_files" => "path",
        "edit_file" => "path",
        "write_file" => "path",
        # The AST readers. Each opens the file its `path` names and returns
        # what it found there, so each is a `read_file` with a query attached.
        "ast_search" => "path",
        "file_symbols" => "path",
        # A path in a ref rather than on disk, judged as read_file's is: by its
        # name, and by where that name lands on disk, the stricter verdict winning.
        "git_show" => "path",
        "bash" => "cwd"
      }.freeze

      # The tools above that only read what their path names, and so the ones
      # a confined child may run anywhere in its scope and nowhere else unasked.
      READ_TOOLS = %w[read_file glob grep list_files ast_search file_symbols git_show].freeze

      # A file a sandbox hides from a call, and the verdict reason that hid it.
      Mask = Data.define(:path, :reason)
      LOCATIONS = %i[outside_project out_of_scope].freeze
      RUBY = ".rb"

      OUTSIDE_PROJECT = Verdict.new(level: :gated, reason: :outside_project)
      TAINTED = Verdict.new(level: :gated, reason: Taint::REASON)
      ACCOUNT_DATABASE = Verdict.new(level: :denied, reason: :account_database)
      RUNS_LATER = Verdict.new(level: :gated, reason: :runs_later)
      EPIC_HOME_WRITE = Verdict.new(level: :denied, reason: :protected)
      EPIC_HOME_ADVICE = "the epic home changes through epic_write and epic_graph"
      # Bash is not here on purpose: a shell write into the epic home parks as an outside-project
      # write, and an approved one skips epic_write's journaling.
      FILE_WRITERS = %w[write_file edit_file].freeze

      # What an in-process write is held to because of what later runs or reads the file. A path is asked of the
      # disk once for where it lands, and the directories it might belong to are looked up only for a path some
      # part of which could name such a file, so an ordinary write costs the same however many there are.
      class Writes
        DOT_GIT = ".git"
        IN_GIT = "#{DOT_GIT}/".freeze

        # Holds nothing, for a policy that judges no path.
        module None
          def self.verdict(*, **) = ORDINARY.verdict
        end

        # 1 name a write passes through. A link on the way may be a directory, and what is written beneath it is
        # known only by where it lands, so a link holds wherever something under its name would.
        Name = Data.define(:path, :link) do
          def suffixes
            parts = path.split(File::SEPARATOR).reject(&:empty?)
            parts.each_index.map { parts.drop(_1).join(File::SEPARATOR) }
          end

          def runs?(relative) = run_later.match?(relative) || (link && beneath?("#{relative}/"))

          # Whether any base at all could hold it; a git dir kept elsewhere names its files as `.git` would.
          def candidate? = in_git? || suffixes.any? { runs?(_1) || runs?("#{IN_GIT}#{_1}") }

          def in_git? = path.split(File::SEPARATOR).include?(DOT_GIT)

          private

          def beneath?(directory)
            run_later.match?(directory) || directory.start_with?(IN_GIT) ||
              run_later::SEALED.any? { _1.start_with?(directory) }
          end

          def run_later = ::Lain::Sandbox::RunLater
        end

        # A directory later runs read from, and what its own files are called there.
        Base = Data.define(:dir, :as) do
          def initialize(dir:, as: "") = super

          def holds?(name)
            prefix = "#{dir.chomp(File::SEPARATOR)}#{File::SEPARATOR}"
            name.path.start_with?(prefix) && name.runs?("#{as}#{name.path.delete_prefix(prefix)}")
          end
        end

        # A `.git` file nothing vouches for could name any git dir, so every one is held: anywhere for the project's
        # own, and for a related directory's only beneath that directory.
        UnreadPointer = Data.define(:under) do
          def holds?(name) = name.in_git? && under.any? { Landing.under?(name.path, _1) }
        end

        # @param home [String, nil] where the walk up to a repository's top stops
        # @param root [String, nil] the project root
        # @param related [#call] answers the related directories
        # @param facts [FileFacts::Live, FileFacts::Recorded]
        def initialize(home:, root:, related:, facts:)
          @home = home
          @root = root
          @related = related
          @facts = facts
          freeze
        end

        # @param effect [Lain::Effect] as {Policy#write_verdict}
        # @param cwd [String] absolute
        # @param within [String] absolute
        # @return [Verdict]
        def verdict(effect, cwd:, within:)
          path = Policy.path_in(effect) if effect.tool_call? && FILE_WRITERS.include?(effect.name)
          path ? judged(*[path, cwd, within].map { Policy.text_of(_1) }) : ORDINARY.verdict
        end

        private

        def judged(path, cwd, within)
          candidates = names(File.expand_path(path, cwd)).select(&:candidate?)
          return ORDINARY.verdict if candidates.empty?

          held = bases(within).any? { |base| candidates.any? { base.holds?(_1) } }
          held ? RUNS_LATER : ORDINARY.verdict
        rescue SystemCallError, ArgumentError, EncodingError
          MALFORMED
        end

        # A path that lands on itself passed through no link.
        def names(named)
          return [Name.new(path: named, link: false)] if landing(named) == named

          walk = Landing.walk(named, facts: @facts)
          landed = Landing.lexical(File.join(walk.path, *walk.tail))
          [named, landed].map { Name.new(path: _1, link: false) } + walk.hops.map { Name.new(path: _1, link: true) }
        end

        def landing(named)
          Landing.of(named, cwd: File::SEPARATOR, facts: @facts).first
        rescue Landing::Dangling
          nil
        end

        def bases(within)
          own = [@root, within].compact.uniq
          related = @related.call
          [*[*own, *related].flat_map { spelled(_1) }, *own.flat_map { enclosing(_1) },
           *related.flat_map { git_bases(_1, unread: Roots.spellings(_1, @facts)) }]
        end

        def spelled(dir) = Roots.spellings(dir, @facts).uniq.map { Base.new(dir: _1) }

        # Each repository a directory sits in, whose top and git dir are read from below it too. Git passes over a
        # `.git` that is no repository, so the nearest one is not always the one it uses.
        def enclosing(dir)
          tops_of(Roots.spellings(dir, @facts).last)
            .flat_map { |top| [*spelled(top), *git_bases(top, unread: [File::SEPARATOR])] }
        end

        # A `.git` in the home or at `/` belongs to no project beneath it, only to 1 rooted there.
        def tops_of(dir)
          stops = [File::SEPARATOR, *(Roots.spellings(@home, @facts) if @home)]
          inside = Pathname(dir).ascend.map(&:to_s).take_while { !stops.include?(_1) }
          [dir, *inside].uniq.select { marker?(_1) }
        end

        def marker?(dir)
          marker = File.join(dir, DOT_GIT)
          @facts.file?(marker) || @facts.directory?(marker)
        end

        def git_bases(dir, unread:)
          marker = File.join(dir, DOT_GIT)
          return pointed(dir, unread) if @facts.file?(marker)

          @facts.directory?(marker) ? [*Isolation::Clone::Guard.upstream(dir)].flat_map { kept_in(_1) } : []
        end

        def pointed(dir, unread)
          admin = Isolation::GitPointer.linked_admin(dir)
          return [UnreadPointer.new(under: unread)] unless admin

          common = Isolation::GitPointer.common_of(admin)
          [*kept_in(common), *(spelled(File.dirname(common)) if File.basename(common) == DOT_GIT)]
        end

        # Either a checkout, which names its own files, or a git dir kept apart from one.
        def kept_in(dir)
          @facts.exist?(File.join(dir, DOT_GIT)) ? spelled(dir) : [Base.new(dir:, as: IN_GIT)]
        end
      end

      # Gates nothing, so a chat that wired no classifier behaves byte-for-byte
      # as it did before this boundary existed and no gate writes `if
      # sensitivity`. A shared frozen instance for
      # {Middleware::RefuseSecretWrites::NullOracle}'s reason: a fresh one per
      # default would make two otherwise identical {Tools::Subagent::Seam}s
      # compare unequal.
      class Null
        DIGEST = Canonical.digest(null: true)

        # A lease with no chat to ask still holds its writes, and nothing else about its policy differs.
        #
        # @param home [String, nil] see {Writes#initialize}
        # @param facts [FileFacts::Live, FileFacts::Recorded]
        # @return [Null] judging no path, and holding a write by the checkout it is made in
        def self.holding_writes(home: nil, facts: FileFacts::LIVE)
          new(writes: Writes.new(home:, root: nil, related: -> { NONE }, facts:), taint: INSTANCE.taint)
        end

        def gates?(effect, cwd:, within: cwd) = !write_verdict(effect, cwd:, within:).ordinary?
        def denial(_effect, **) = nil
        def write_verdict(effect, cwd:, within: cwd) = @writes.verdict(effect, cwd:, within:)

        def runs_later?(effect, cwd:, within: cwd) = write_verdict(effect, cwd:, within:).reason == :runs_later

        def classify(_path, **) = ORDINARY.verdict
        def judge(_path, **) = ORDINARY.verdict

        # @return [String] one address for every null policy, since none holds a rule
        def digest = DIGEST

        # Still confined: a never-parking child over a run with no chat
        # refuses what it would otherwise have read outside its tree.
        #
        # @param bounds [Bounds] what the confined policy holds
        # @return [Confined]
        def confined(bounds) = Confined.new(policy: self, bounds:, anchors: {})

        # @return [Bounds] none: with no project, nothing is held
        def bounds = Bounds::NONE

        # @param worker_env [WorkerEnv] where the worker runs
        # @return [Bounds] the worker's, cut from none
        def bounds_at(worker_env) = Policy.cut(self, worker_env)

        # @return [nil] no home was configured
        def home = nil

        # @return [nil] no root was configured
        def root = nil

        # @return [Array] none, frozen
        def read_roots = NONE

        # @return [FileFacts::Live] the live disk, which a policy confined over this one reads
        def file_facts = FileFacts::LIVE

        # Nothing is related, so a flagged region still asks.
        def related?(_path) = false

        # No lockfile is known, so the entropy arm reads every file.
        def checksums?(_path, **) = false

        def in_related_tree?(_path) = false

        # @return [Array] none, frozen
        def related_directories = NONE

        # {Filter::Null}, which already means "withholds nothing" -- so the
        # Null's third answer needs no third object. A policy that gates
        # nothing listing everything is the same posture said once more.
        def filter = Filter::Null.instance

        def mask_paths(_files, **) = []

        # @return [Array] none: with no classifier, no spelling judges apart from its landing
        def marks(_path) = NONE
        def lifts(_path) = NONE

        # No rule names a path, so no directory shows one.
        def exposes?(_dir) = false

        # A run's writes are still scanned, so a sandbox over this policy masks what one tainted, though
        # this policy gates none of it.
        #
        # @return [Taint] the shared instance's, so every chat wired with the Null holds the same one
        attr_reader :taint

        def initialize(writes: Writes::None, taint: Taint.new)
          @writes = writes
          @taint = taint
          super()
        end

        NONE = [].freeze
        INSTANCE = new.freeze

        def self.instance = INSTANCE
      end

      # A policy as a spawned child is judged by: the policy's own answers, and
      # a read tool aimed outside every root gated too, so a researcher's look
      # around the operator's home reaches a human whatever the names it finds.
      #
      # Only {#gates?}, {#judge}, {#confined} and {#bounds} differ from the policy's own
      # answers. The listing filter stays the policy's own, so a read a human
      # approved outside lists what it found, and {Filter} is still built in
      # one place.
      #
      # What is judged is the path a call names and, for `glob`, the directory
      # its walk starts from ({Tools::Glob.walk_root}), each where {Landing}
      # says it lands. What a walk meets below that is not: `grep` follows a
      # file link it walks into, so a link in the project pointing out is read
      # through unasked.
      #
      # A child's read of the account database is refused rather than gated,
      # whether a read tool or a bash command names it:
      # a researcher looking for its own home there is told where that is
      # instead, rather than parking a human on a question it can answer
      # itself. The main agent's read of the same files still asks.
      class Confined
        ACCOUNT_FILES = %w[/etc/passwd /etc/group /etc/passwd- /etc/group-].freeze

        attr_reader :policy

        # @param policy [Policy] what every other answer is
        # @param bounds [Bounds, Bounds::Cell] what is in scope; a cell is held as it is, so
        #   the spawner that grows an agent's bounds and the policy that reads them share it
        # @param anchors [Hash] the policy's home and root as configured, so a
        #   landing is also spelled under them
        def initialize(policy:, bounds:, anchors:)
          @policy = policy
          @anchors = anchors
          @cell = Bounds::Cell.of(bounds)
          freeze
        end

        # @return [Bounds] a path it reads is in scope for a read, and one it writes for a write
        def bounds = @cell.current

        # A confined policy is already cut to its own worker, and its cell has
        # grown with the leases that worker handed out, which a recut would drop.
        #
        # @param _worker_env [WorkerEnv]
        # @return [Bounds] its own, as they are now
        def bounds_at(_worker_env) = bounds

        # @param bounds [Bounds] held in place of these, over the same policy
        # @return [Confined]
        def confined(bounds) = Confined.new(policy: @policy, bounds:, anchors: @anchors)

        # @return [String, nil] the policy's home as configured
        def home = @anchors[:home]

        # @return [String, nil] the policy's project root as configured
        def root = @anchors[:root]

        # @return [FileFacts::Live, FileFacts::Recorded] the policy's own
        def file_facts = @policy.file_facts

        # The policy's own: classify is delegated to it, and a confinement adds no rule.
        #
        # @return [String]
        def digest = @policy.digest

        # @param effect [Lain::Effect]
        # @param cwd [String] absolute
        # @param named [Shell::Named, nil] the command's parse when a caller already holds it
        # @return [Denial, nil] the policy's own, else one for a read that
        #   names or walks from the account database
        def denial(effect, cwd:, named: nil)
          @policy.denial(effect, cwd:) || own_denial(Policy.unwrapped(effect), cwd, named)
        end

        def classify(path, within: nil) = @policy.classify(path, within:)
        delegate :related?, :in_related_tree?, :related_directories, :filter, :mask_paths, :marks, :lifts, :exposes?,
                 :checksums?, :read_roots, :taint, :write_verdict, :runs_later?, to: :@policy

        # Asked by where a path lands, never by the reason its name is judged
        # for: a home directory gated by name is still outside every root.
        #
        # @param path [String] as the call wrote it
        # @param cwd [String] absolute
        # @return [Boolean] whether it lands outside every root and related directory
        def outside?(path, cwd:) = !held?(File.expand_path(path, cwd))

        # {#outside?} for a write, which a read root does not hold.
        #
        # @param path [String] as the call wrote it
        # @param cwd [String] absolute
        # @return [Boolean] whether it lands outside every write root and related directory
        def writes_outside?(path, cwd:) = !held?(File.expand_path(path, cwd), :write?)

        # @param effect [Lain::Effect]
        # @param cwd [String] absolute; the call's own base
        # @param within [String] absolute; see {Policy.base_of}
        # @return [Boolean]
        def gates?(effect, cwd:, within: cwd)
          @policy.gates?(effect, cwd:, within:) || walked(effect, cwd).any? { !held?(_1) }
        end

        # @param path [String] as the call wrote it
        # @param cwd [String] absolute
        # @param within [String] absolute
        # @param memo [Hash{String => String}] as {Policy#judge}
        # @return [Verdict] the policy's own verdict for a denied path or one
        #   inside a root, and the stricter of it and {OUTSIDE_PROJECT} for any other
        def judge(path, cwd:, within: cwd, memo: {})
          verdict = @policy.judge(path, cwd:, within:, memo:)
          verdict.denied? || held?(File.expand_path(path, cwd)) ? verdict : verdict | OUTSIDE_PROJECT
        end

        private

        def walked(effect, cwd)
          return [] unless effect.tool_call? && READ_TOOLS.include?(effect.name)

          base = File.expand_path(Policy.path_in(effect) || ".", cwd)
          effect.name == "glob" ? [base, glob_root(effect.input, base)].compact : [base]
        end

        def own_denial(call, cwd, parsed)
          named = shell_named(call, cwd, parsed)
          account_denial(call, cwd, named) || shell_denial(call, cwd, named)
        end

        def account_denial(call, cwd, named)
          hit = (walked(call, cwd) + named).find { account_file?(_1) }
          hit && Denial.new(tool_use_id: call.tool_use_id, tool: call.name, path: Policy.path_in(call) || hit,
                            verdict: ACCOUNT_DATABASE, advice: home_advice)
        end

        # A project's own configured denial is left to the shell rung, which
        # refuses it in words that say no approval will lift it.
        def shell_denial(call, cwd, named)
          path, verdict = named.lazy.map { |named_path| [named_path, @policy.judge(named_path, cwd:)] }
                               .find { |_, judged| judged.denied? && judged.reason != :configured }
          verdict && Denial.new(tool_use_id: call.tool_use_id, tool: call.name, path:, verdict:)
        end

        def shell_named(call, cwd, parsed)
          return [] unless call.tool_call? && call.name == "bash" && call.input.is_a?(Hash)
          return parsed.paths.map(&:resolved) if parsed

          Shell::Named.for_input(call.input, cwd:, home:).paths.map(&:resolved)
        end

        def home_advice = home && "the agent's home directory is #{home}".freeze

        def account_file?(named)
          ACCOUNT_FILES.include?(named) || landings(named).intersect?(ACCOUNT_FILES)
        end

        def landings(named)
          Landing.of(named, cwd: File::SEPARATOR, **@anchors, facts: file_facts)
        rescue Landing::Dangling, SystemCallError, ArgumentError, EncodingError
          []
        end

        def glob_root(input, base)
          pattern = input.is_a?(Hash) && (input["pattern"] || input[:pattern])
          pattern.is_a?(String) ? ::Lain::Tools::Glob.walk_root(pattern, base) : nil
        end

        # Every spelling is of where the path lands, so a link that leaves is
        # judged at its target; a related directory is matched as configured.
        def held?(named, question = :read?)
          held = bounds
          landings(named).any? { held.public_send(question, _1) || @policy.in_related_tree?(_1) }
        end
      end

      # The listing half of the same boundary: what {Middleware::WithholdSecretPaths}
      # sifts a `grep`/`glob`/`list_files` result through.
      #
      # It is one of THIS object's answers rather than something a caller builds
      # beside it, and that is the whole point. A gate that refuses a path while
      # the listing that found it enumerates the same path is the one
      # disagreement this boundary cannot have, so `Filter.new` happens in
      # exactly one place in `lib/` -- here -- and every caller takes the filter
      # that came with the gate. The discipline is what holds: {Filter} is a
      # public constructor over anything answering `#classify`.
      attr_reader :filter

      # @param sensitivity [Sensitivity] the classifier, injected -- its home,
      #   cwd and project rules are all somebody else's to resolve
      # @param home [String, nil] the classifier's home as configured, so a
      #   landing under its real path is judged under this spelling too
      # @param root [String, nil] the project root as configured, likewise
      # @param file_facts [FileFacts::Live, FileFacts::Recorded] what a landing is judged by
      # @param read_roots [Array<String>] absolute; the session's directories
      #   outside the project that a confined child reads without asking, and never writes
      # @param epic_home [String, nil] absolute; the epic home outside the project, which only
      #   the epic tools write; nil when epics live in the repository
      # @param taint [Taint] the files a run left holding a secret, gated as {TAINTED}; its own by default
      # @raise [ArgumentError] when a read root or the epic home is not absolute
      def initialize(sensitivity:, home: nil, root: nil, file_facts: FileFacts::LIVE, read_roots: [], epic_home: nil,
                     taint: Taint.new)
        @sensitivity = sensitivity
        @taint = taint
        @file_facts = file_facts
        @read_roots = read_roots.map { absolute!(_1) }.freeze
        @epic_home = epic_home && absolute!(epic_home, "an epic home")
        @epic_roots = Roots.of(*@epic_home, facts: file_facts)
        @anchors = { home:, root: }.freeze
        @landing_anchors = @anchors.transform_values { self.class.text_of(_1) }.freeze
        @bounds = own_bounds(file_facts)
        @writes = Writes.new(**@landing_anchors, related: -> { related_directories }, facts: file_facts)
        # Built HERE, not memoized in the reader: this object freezes itself, so
        # a lazy `@filter ||=` raises FrozenError the first time anybody asks --
        # and the first asker is the tool phase, mid-run.
        @filter = Filter.new(sensitivity: Rows.new(self))
        freeze
      end

      # What {#classify} reads; {#judge} reads the live disk and is not covered. The taint is live
      # state, so this is recomputed on each call rather than kept.
      #
      # @return [String] a blake3 content address of the rules, anchors, read roots, epic home and taint
      def digest
        Canonical.digest(sensitivity: @sensitivity.digest, anchors: @anchors.transform_values(&:to_s),
                         read_roots: @read_roots, epic_home: @epic_home, taint: @taint.paths.sort)
      end

      # @return [String, nil] the home as configured, nil when none was
      def home = @anchors[:home]

      # @return [String, nil] the project root as configured, nil when none was
      def root = @anchors[:root]

      # The session's own: it reads the project and the read roots, writes the
      # project, and runs the project's build output.
      #
      # @return [Bounds]
      attr_reader :bounds

      # Asked by {Confine::MaskList}, so the reader sandbox mounts what a child reads.
      #
      # @return [Array<String>] absolute and expanded, frozen
      attr_reader :read_roots

      # What every landing this boundary judges is read through: the live disk, or a session's
      # record of it in a replay. Triage, the judge's rung and the queue read the same one.
      #
      # @return [FileFacts::Live, FileFacts::Recorded]
      attr_reader :file_facts

      # Asked by {Confine::MaskList}, which masks what it holds, and by the sandbox, which adds to it.
      #
      # @return [Taint]
      attr_reader :taint

      # What {#filter} classifies a listing row by. A readable row reaching the
      # filter is already absolute ({Middleware::WithholdSecretPaths#judged}
      # joins it to its base, or reads it as the single file searched); an
      # unreadable one is handed over unjoined and is {MALFORMED} by name, so
      # the root stands in for a cwd nothing reads.
      class Rows
        def initialize(policy)
          @policy = policy
          freeze
        end

        def classify(row, within: nil) = @policy.judge(row, cwd: within || File::SEPARATOR)
      end

      # A message rather than a reader handing the classifier out, so a
      # {Lain::Survey::Walk} classifies through the run's own boundary.
      #
      # @param path [String] as a caller spells it; the classifier resolves it
      # @param within [String, nil] a directory outside the project whose own
      #   directory names count as secret names, as a survey root's do
      # @return [Sensitivity::Verdict]
      def classify(path, within: nil) = @sensitivity.classify(path, within:)

      # Asked by {Middleware::RedactSecretReads}, so the mask reads the same
      # `sensitivity` table the gate does.
      #
      # @!method related?(path)
      #   @param path [String] absolute
      #   @return [Boolean] whether it lies under a `related` directory
      #
      # @!method in_related_tree?(path)
      #   @param path [String] absolute
      #   @return [Boolean] whether it is a `related` directory or lies under one
      #
      # Asked by {Confine::MaskList}, which lists masks under each one.
      #
      # @!method related_directories
      #   @return [Array<String>] absolute and expanded
      #
      # Asked by {Confine::MaskList}, whose walk follows a link only where its
      # spelling carries a mark its landing does not.
      #
      # @!method marks(path)
      #   @param path [String] an absolute directory, as spelled
      #   @return [Array] frozen; see {Sensitivity#marks}
      #
      # @!method lifts(path)
      #   @param path [String] an absolute directory, as spelled
      #   @return [Array] frozen; see {Sensitivity#lifts}
      #
      # @!method exposes?(dir)
      #   @param dir [String, Pathname] an absolute directory, as written
      #   @return [Boolean] whether binding it would show a path a denied or gated rule names, as
      #     {Sensitivity#exposes?} answers
      delegate :related?, :in_related_tree?, :related_directories, :marks, :lifts, :exposes?, to: :@sensitivity

      # Asked by {Middleware::RedactSecretReads} before it scans a file's
      # bytes. Judged where the path lands, so a link named `go.sum` that opens
      # another file is scanned as that file.
      #
      # @param path [String] absolute
      # @param within [String] absolute; the reading worker's base, as the gate judges by, see {.base_of}
      # @return [Boolean] whether the path's verdict is the checksums one
      def checksums?(path, within:) = judge(path, cwd: within, within:).reason == :checksums

      # The stricter of the path as written and every spelling of where it
      # lands. The literal is asked first, so a denied name costs no syscall.
      #
      # @param path [String] as the call wrote it
      # @param cwd [String] absolute; what the tool resolves a relative path against
      # @param within [String] absolute; where directory names start counting
      #   outside the root, see {.base_of}
      # @param memo [Hash{String => String}] where each path already resolved in one call landed, shared by the paths
      #   that call names; never kept between calls, since a link can change in between
      # @return [Sensitivity::Verdict]
      def judge(path, cwd:, within: cwd, memo: {})
        path, cwd, within = [path, cwd, within].map { self.class.text_of(_1) }
        written = [@sensitivity.classify(path, within:), *from_cwd(path, cwd, within)]
        denied = written.find(&:denied?)
        return denied if denied

        verdict = strictest([*written, *landed(path, cwd, within, memo), *checkout_ruby(path, cwd, within)])
        tainted?(path, cwd) ? verdict | TAINTED : verdict
      end

      # A leased worker or a `/mode plan` spike runs in a checkout that may
      # mirror a subdirectory, so the checkout is the base and not the cwd
      # below it: the names between them count as they do below the root.
      #
      # @param context [Session, #worker_env, nil] as a middleware env carries it
      # @return [String] the checkout, or the cwd for a session without one
      def self.base_of(context) = checkout_of(context) || ::Lain::Session.cwd_of(context)

      # @param context [Session, #worker_env, nil] as a middleware env carries it
      # @return [String, nil] the checkout a leased worker or a spike runs in; nil for a session without one
      def self.checkout_of(context) = ::Lain::Session.worker_env_of(context).checkout

      # The same boundary for an agent that asks before it reads outside its
      # bounds and its related directories, and before it writes outside its
      # bounds' writes.
      #
      # @param bounds [Bounds] the agent's own, see {.bounds_for}
      # @return [Confined]
      def confined(bounds) = Confined.new(policy: self, bounds:, anchors: @anchors)

      # Bounds the environment already carries are the worker's, and answered
      # as they are. Otherwise a worker a lease cut a checkout for is lent that
      # checkout from the policy's bounds, so it writes there alone and never
      # reaches a sibling's; it still runs the policy's own exec rules, the
      # project's build output, which it reads and does not write. Any other
      # worker writes where it stands as well.
      #
      # @param policy [Policy, Confined, Null] whose bounds the worker's are cut from
      # @param worker_env [WorkerEnv] where the worker runs
      # @return [Bounds]
      def self.bounds_for(policy, worker_env) = worker_env.bounds || cut(policy, worker_env)

      # @param policy [Policy, Confined, Null] whose bounds the worker's are cut from
      # @param worker_env [WorkerEnv]
      # @return [Bounds]
      def self.cut(policy, worker_env)
        facts = policy.file_facts
        checkout = worker_env.checkout
        return policy.bounds | Bounds.of(writes: [worker_env.cwd], facts:) unless checkout

        policy.bounds.with_child(checkout, facts:).lend(checkout, facts:)
      end

      # @param worker_env [WorkerEnv] where the worker runs
      # @return [Bounds] this worker's, cut from these
      def bounds_at(worker_env) = Policy.cut(self, worker_env)

      # @param policy [Policy, Confined, Null]
      # @param context [Session, #worker_env, nil] as a middleware env carries it
      # @param cell [Bounds::Cell, nil] the asking agent's, which holds the leases it has handed its children
      # @return [Confined] the policy held to the bounds of the agent, else of the worker the context runs in
      def self.confined_at(policy, context, cell = nil)
        worker_env = ::Lain::Session.worker_env_of(context)
        policy.confined(cell || worker_env.bounds || policy.bounds_at(worker_env))
      end

      # The path a call names, read off {PATH_FIELDS}, and nil for a call that
      # names none.
      #
      # @param effect [Lain::Effect::ToolCall]
      # @return [String, nil]
      def self.path_in(effect)
        field = PATH_FIELDS[effect.name]
        field && path(at(effect.input, field))
      end

      # Recursive rather than a single unwrap: {Effect::Approval} takes any
      # effect, including another Approval, and one level of unwrapping would
      # make a double wrap the bypass a single wrap no longer is.
      #
      # @param effect [Lain::Effect]
      # @return [Lain::Effect] the innermost effect under every Approval
      def self.unwrapped(effect) = effect.approval? ? unwrapped(effect.effect) : effect

      # @param effect [Lain::Effect] any effect at all; the question is total
      #   over the vocabulary, so no caller guards on kind first
      # @param cwd [String] absolute; the call's own base, see {Session.cwd_of}
      # @param within [String] absolute; see {.base_of}
      # @return [Boolean]
      def gates?(effect, cwd:, within: cwd)
        return false unless effect.tool_call?

        path = self.class.path_in(effect)
        !path.nil? && !(judge(path, cwd:, within:).ordinary? && write_verdict(effect, cwd:, within:).ordinary?)
      end

      # What an in-process write is held to beyond {#judge}. The classifier sees no tool, and a file that runs
      # later is read, listed and mounted freely, so this is asked of the call rather than of its path.
      #
      # @param effect [Lain::Effect] any effect; only a write_file or an edit_file is anything but ordinary
      # @param cwd [String] absolute; the call's own base
      # @param within [String] absolute; see {.base_of}
      # @return [Verdict]
      def write_verdict(effect, cwd:, within: cwd)
        @writes.verdict(effect, cwd:, within:)
      end

      # @param effect [Lain::Effect] as {#write_verdict}
      # @param cwd [String] absolute; the call's own base
      # @param within [String] absolute; see {.base_of}
      # @return [Boolean] whether the write is held for what later runs the file, which no approval level lifts
      def runs_later?(effect, cwd:, within: cwd) = write_verdict(effect, cwd:, within:).reason == :runs_later

      # The DENIAL half of the same question, for {Middleware::Sensitivity},
      # which refuses a denied path outright rather than gating it. It reads the
      # SAME table {#gates?} does -- one extraction, so the two axes cannot drift
      # about which field names a path -- and hands back the whole verdict,
      # because the refusal message and {Telemetry::ReadRefused} both want the
      # REASON.
      #
      # == Why this unwraps an Approval and {#gates?} does not
      #
      # The asymmetry is real and is not an oversight, so do not "fix" it by
      # adding an unwrap to {#gates?} -- that would change WHEN the gate fires.
      # {Middleware::Gate#call} unwraps before it evaluates its own axis,
      # so `gates?` only ever sees the inner call.
      # {Middleware::Sensitivity} sits AHEAD of the gate and sees the
      # wrapper, and without this an {Effect::Approval} around a denied
      # `read_file` would pass there, be unwrapped by the gate, and approved --
      # wrapping would lift a denial nothing is supposed to lift. It belongs
      # HERE, not in that layer, because this class already owns "which
      # effects name paths".
      #
      # @param effect [Lain::Effect] any effect at all; the question is total
      #   over the vocabulary, so no caller guards on kind first
      # @param cwd [String] absolute; the call's own base, see {Session.cwd_of}
      # @param named [Shell::Named, nil] accepted so a caller holding a confined policy's parse can pass it here too
      # @return [Denial, nil] nil when nothing here refuses
      def denial(effect, cwd:, named: nil)
        _ = named
        call = self.class.unwrapped(effect)
        # {.path_in} reads `effect.name`, which an effect kind that names no tool
        # has not got. Without this guard the boundary raises NoMethodError on the
        # synchronous dispatch path, and the repair a crash there invites is a
        # `rescue` answering "not denied" -- this class failing OPEN to quiet an
        # exception, which is the worst shape a security control can take.
        return nil unless call.tool_call?

        path = self.class.path_in(call)
        verdict = path && judge(path, cwd:)
        return epic_home_denial(call, path, cwd) unless verdict&.denied?

        Denial.new(tool_use_id: call.tool_use_id, tool: call.name, path:, verdict:)
      end

      # The files or directories a sandbox must hide. Each name is judged as the listing
      # filter judges it, and masked where it lands. So a link whose name
      # alone is sensitive (`readme.key -> README.md`) masks its landing,
      # although the filter keeps the landing's own row.
      #
      # @param files [Enumerable<String>] as listed, relative to `cwd` or absolute
      # @param cwd [String] absolute
      # @param within [String] absolute; see {.base_of}
      # @return [Array<Mask>] one per landing, in listing order
      def mask_paths(files, cwd:, within: cwd)
        cwd, within = [cwd, within].map { self.class.text_of(_1) }
        listed = Listed.new(anchors: @landing_anchors)
        same_cwd = @sensitivity.cwd == File.expand_path(cwd)
        files.filter_map { |file| mask(self.class.text_of(file), cwd, within, listed, same_cwd) }.uniq(&:path)
      end

      # A path as the classifier holds one, see {Sensitivity.text_of}, so a
      # binary listing name and a UTF-8 cwd resolve together. Anything
      # unreadable is left as it is, for the classifier to call malformed.
      #
      # @param path [String, Object]
      # @return [String, Object]
      def self.text_of(path) = path.is_a?(String) && Sensitivity.readable?(path) ? Sensitivity.text_of(path) : path

      # A listing pays one realpath per directory rather than three per name.
      # `git ls-files` lists a linked directory as one leaf, and a stale name
      # below one still resolves, since its directory is the link.
      class Listed
        # @param anchors [Hash{Symbol => String, nil}] the lexical home and root
        def initialize(anchors:)
          @real = {}
          @anchors = anchors.values_at(:home, :root).compact.filter_map { |lexical| anchor(lexical) }
        end

        # @param named [String] absolute and expanded
        # @return [Array<String>, nil] where it lands, respelled as {Landing.of}
        #   respells it; nil for a link or anything lstat refuses, which the
        #   caller resolves the long way
        def spellings(named)
          return nil if File.lstat(named).symlink?

          real = File.join(real(File.dirname(named)), File.basename(named))
          [real, *@anchors.filter_map { |lexical, anchor| Landing.respelled(real, lexical, anchor) }].uniq
        rescue SystemCallError
          nil
        end

        private

        def real(dir) = @real.fetch(dir) { @real[dir] = File.realpath(dir) }

        def anchor(lexical)
          [lexical, real(lexical)]
        rescue SystemCallError
          nil
        end
      end
      private_constant :Listed

      # A location verdict says where a call reached, not what a file holds,
      # so a sandbox has nothing to hide there.
      #
      # @param verdict [Verdict]
      # @return [Boolean] whether a sandbox hides a file judged so
      def self.masks?(verdict) = !verdict.ordinary? && !LOCATIONS.include?(verdict.reason)

      private

      def own_bounds(facts)
        root = @landing_anchors[:root]
        execs = root ? Confine::ExecRules.project(root, facts:) : Confine::ExecRules::NONE
        Bounds.of(reads: [*root, *@read_roots], writes: [*root], execs:, facts:)
      end

      # A relative root would resolve against whatever directory the process sits in.
      def absolute!(dir, what = "a read root")
        raise ArgumentError, "#{what} must be absolute: #{dir.inspect}" unless dir.start_with?(File::SEPARATOR)

        -File.expand_path(dir)
      end

      def epic_home_denial(call, path, cwd)
        return nil unless FILE_WRITERS.include?(call.name) && lands_in_epic_home?(path, cwd)

        Denial.new(tool_use_id: call.tool_use_id, tool: call.name, path:, verdict: EPIC_HOME_WRITE,
                   advice: EPIC_HOME_ADVICE)
      end

      def lands_in_epic_home?(path, cwd)
        named = File.expand_path(self.class.text_of(path), cwd)
        [named, *Landing.of(named, cwd:, **@landing_anchors, facts: @file_facts)].any? { @epic_roots.held?(_1) }
      rescue Landing::Dangling
        Landing.eventual(named, cwd:, **@landing_anchors, facts: @file_facts).any? { @epic_roots.held?(_1) }
      rescue SystemCallError, ArgumentError, EncodingError
        @epic_roots.held?(named)
      end

      # On the resolved path, because bwrap aborts on a symlink mask target,
      # and only where the file exists, since bwrap creates a missing mask
      # target on the host. Never in a git dir, whose files git needs to run
      # at all; a linked worktree's lies outside the project.
      def mask(listed_name, cwd, within, listed, same_cwd)
        file = literal(listed_name, cwd)
        verdict = listed_judge(file, cwd, within, listed, same_cwd)
        return nil unless self.class.masks?(verdict)

        landing = File.realpath(file, cwd)
        git_dir?(landing) ? nil : Mask.new(path: landing.freeze, reason: verdict.reason)
      rescue SystemCallError, ArgumentError, EncodingError
        nil
      end

      # git lists a file under a directory named `~` as `~/name`, which every
      # expander reads as home; a listed name is under the cwd however it begins.
      def literal(file, cwd) = file.start_with?(TILDE) ? File.join(cwd, file) : file

      # {#judge}, for a name a listing produced. The classifier joins a
      # relative name to its own cwd, so where that is the call's cwd the
      # name as written already is its cwd spelling.
      def listed_judge(path, cwd, within, listed, same_cwd)
        written = [@sensitivity.classify(path, within:)]
        written.concat(from_cwd(path, cwd, within)) unless same_cwd && !path.start_with?(File::SEPARATOR)
        denied = written.find(&:denied?)
        return denied if denied

        strictest([*written, *listed_landed(path, cwd, within, listed)])
      end

      def listed_landed(path, cwd, within, listed)
        named = File.expand_path(path, cwd)
        spellings = listed.spellings(named)
        return landed(path, cwd, within) if spellings.nil?

        spellings.reject { _1 == named }.map { @sensitivity.classify(_1, within:) }
      rescue ArgumentError, EncodingError
        [MALFORMED]
      end

      def git_dir?(landing) = landing.split(File::SEPARATOR).include?(".git")

      # The classifier resolves a relative path against its own cwd, not the
      # call's, and a landing under a directory nobody may enter cannot be
      # resolved at all. So the call's spelling is also judged lexically.
      def from_cwd(path, cwd, within)
        return [] if path.start_with?(File::SEPARATOR, TILDE)

        [@sensitivity.classify(File.expand_path(path, cwd), within:)]
      rescue ArgumentError, EncodingError
        []
      end

      # Resolved as {WorkerEnv#resolve} resolves it, so the landing judged is the
      # file the tool then opens. A spelling equal to the name already judged is
      # skipped: every listing row is absolute, and most land on themselves.
      def landed(path, cwd, within, memo = {})
        named = File.expand_path(path, cwd)
        judged = path.start_with?(File::SEPARATOR) ? named : nil
        Landing.of(named, cwd:, **@landing_anchors, facts: @file_facts, memo:).reject { _1 == judged }
               .map { @sensitivity.classify(_1, within:) }
      rescue Landing::Dangling
        [MALFORMED, *eventually(named, cwd, within, memo)]
      rescue SystemCallError, ArgumentError, EncodingError
        [MALFORMED]
      end

      # The project's own Ruby is anchored on the root, so a checkout's copy, which a later launch there
      # evaluates, would read as ordinary by its own spelling; it is judged with the checkout as the root.
      # A `.lain` below the root is not one the root governs, so a base inside the root adds nothing.
      def checkout_ruby(path, cwd, within)
        home = @landing_anchors[:home]
        return [] unless outside_checkout?(within) && ruby_named?(path, home)

        named = Landing.lexical(File.expand_path(path.sub(Sensitivity::TILDE_SEGMENT) { home }, cwd))
        anchors = Sensitivity::Anchors.new(home:, root: within)
        project_ruby?(named, anchors) ? [Sensitivity::PROJECT_RUBY.verdict] : []
      rescue ArgumentError, EncodingError
        []
      end

      def project_ruby?(named, anchors)
        !Sensitivity::PROJECT_CONFIG.matches?(named, anchors) && Sensitivity::PROJECT_RUBY.matches?(named, anchors)
      end

      def outside_checkout?(within) = !root.nil? && !Landing.under?(within, root)

      # The suffix is read first because a listing judges every row it keeps here.
      def ruby_named?(path, home) = File.basename(path).end_with?(RUBY) && (!home.nil? || !path.start_with?(TILDE))

      def eventually(named, cwd, within, memo)
        landings = Landing.eventual(named, cwd:, **@landing_anchors, facts: @file_facts, memo:)
        landings.map { @sensitivity.classify(_1, within:) }
      rescue Landing::Dangling, SystemCallError, ArgumentError, EncodingError
        []
      end

      def strictest(verdicts) = verdicts.inject(:|)

      def tainted?(path, cwd)
        return false if @taint.empty?

        named = File.expand_path(path, cwd)
        @taint.include?(named) || @taint.include?(File.realpath(named))
      rescue SystemCallError, ArgumentError, EncodingError
        false
      end

      # Mirrors {Sensitivity#text}, and for a reason narrower than symmetry:
      # {Tool::Input} COERCES rather than refuses, so the value this class
      # declines to judge and the value the tool then acts on are different
      # objects. `to_path` is the one coercion that turns a non-String into a
      # path somebody can open -- an Array becomes its own `inspect`, which
      # names no file -- so a Pathname declined here was read anyway, with no
      # approval asked. {Sensitivity#classify} always took both.
      def self.path(value)
        return value if value.is_a?(String)

        converted = value.respond_to?(:to_path) ? value.to_path : nil
        converted.is_a?(String) ? converted : nil
      end

      # Both spellings, because a parsed provider payload arrives with String
      # keys while an in-process caller writes Symbols, and reading only one of
      # them fails OPEN on the other. {Tool::Input.build} refuses an input
      # carrying both, so there is no ambiguity to resolve here.
      #
      # The Hash check is not defensive habit. {Effect::ToolCall} does not
      # constrain `input`, and this runs on the SYNCHRONOUS dispatch path BEFORE
      # {Tool::Input} validation, so an Array reaches `Array#[]("path")` -- a
      # TypeError out of {Middleware::Gate#call}, where nothing raised
      # before this class existed. The repair a raise on a security path invites
      # is a `rescue` answering false, and that is this boundary failing OPEN. A
      # shape carrying no readable field is declined instead. It also stops
      # `String#[]` from answering: on a raw JSON payload that is a SUBSTRING
      # SEARCH, so a fragment of the wire bytes would be read as a path.
      def self.at(input, field)
        return nil unless input.is_a?(Hash)

        input[field] || input[field.to_sym]
      end
      private_class_method :path, :at
    end
  end
end
