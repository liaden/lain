# frozen_string_literal: true

module Lain
  module CLI
    module Command
      # Assembles everything a typed `you>` line can hit before the model --
      # extracted from {Wiring} because "what a line dispatches through" is its
      # own responsibility (the Metrics trip said so: extract, do not loosen):
      #
      # * the frozen, nil-free {Env} every command reads, built ONCE from the
      #   collaborators Wiring wired -- a mis-wire is a loud ArgumentError here,
      #   never a fail-open Null, and the queue-shaped {Env::NoApprovals} keeps
      #   the one reader an unattended run leaves empty nil-free;
      # * the shipped command {Registry}, bound over that Env ({#commands});
      # * the skill middleware ({#middleware}) over the SAME catalog snapshot
      #   the registry's /help lists, so listing and dispatch cannot drift.
      #
      # `library:` is the run's ONE {Skill::Library}, so this surface,
      # {Tools::RunSkill} and {Backend#context}'s system prompt are readers of
      # one `.lain/` read rather than separate reads of the same tree.
      class Surface
        # Stands in for a Project where only the root is known: session listing reads nothing else.
        Rooted = Data.define(:root)

        # `chronicle:`, `status_feed:`, `model_switch:`, `mode_switch:`, `role_spawn:`,
        # `library:`, `ledger:`, `sensitivity:` and `snapshots:` are required, not defaulted:
        # each is always wired in the live path, so a defaulted Null would only
        # mask a mis-wire. The mode switch is the sharpest case -- it is the slot
        # that reaches the gate, since {CLI::Switchboard#apply} DERIVES the gate
        # policy from the flip, so a defaulted one would fail OPEN and `/mode
        # plan` would report success against a slot no gate and no toolset ever
        # reads. A defaulted library would silently be a SECOND read of the same
        # tree, and a defaulted {Lain::Sensitivity::Ledger} lets a forgotten
        # injection become a SECOND ledger whose releases nobody ever sees, so
        # `/survey` would mask regions this run has already released -- and the
        # path boundary is that same argument one boundary over (docs/devs/architecture.md,
        # "The secret boundary"). A defaulted snapshot slot would answer
        # "nothing to undo" for a session that has changed files. And `window:`
        # is the run's window book, which `/critique` over a held round sizes
        # its chunks against: a defaulted book is a guessed window, and a chunk
        # sized to a guess is a request past the window the model is served.
        #
        # `cwd:` is the OTHER half of {Lain::Project}: root is the authority
        # boundary, cwd is where a relative path resolves, and a monorepo chat
        # stands in a subtree while its root sits at the repository top.
        # {Survey} names every file of a survey from it, because the attached
        # editor resolves a row against the directory it was started in and
        # `lain up` gives both panes one `-c`. `root:` stays on its own
        # business: {Meta} reads the project's `.lain/` config from it.
        # `gh_account:` is the process's one {Forge::Gh::Account}, built by
        # {Wiring}, so `/review-submit` and `/share` share 1 token ask.
        # `paths:` is the chat's own, which the budget table's trust is read under.
        # `secrets:` is the chat's secret source, which `/share` masks its page with.
        def initialize(agent:, replies:, supervisor:, role_spawn:, chronicle:, status_feed:,
                       model_switch:, mode_switch:, library:, ledger:, sensitivity:, snapshots:, window:,
                       gh_account:, paths:, approvals: nil, root: Dir.pwd, cwd: Dir.pwd,
                       approval_prompt: nil, goal_driver: GoalDriver::Null,
                       secrets: Sensitivity::Secrets::Source::DEFAULT,
                       epic: nil, middleware: Lain::Config::Middleware.empty, rail: Held::NoRail,
                       herdr: Wiring::HerdrBinding::Null.new, profile: RunProfile.from_options({}))
          @role_spawn = role_spawn
          @epic = epic
          @configured = middleware
          @window = window
          @goal_driver = goal_driver
          seat(root:, cwd:, herdr:, gh_account:, paths:)
          @rail = rail
          @library = library
          @ledger = ledger
          @sensitivity = sensitivity
          @secrets = secrets
          # The inline drain shares Frontend::ApprovalPolicy's prompt loop;
          # Wiring hands in one whose reader routes through the conductor.
          @approval_prompt = approval_prompt || Frontend::ApprovalPolicy.new
          # Commands write the mode through the goal driver's guard, because the
          # `goal` layer is that driver's to raise ({GoalDriver::Guard}).
          @env = assemble_env(agent:, replies:, supervisor:, approvals:, chronicle:, status_feed:,
                              model_switch:, mode_switch: goal_driver.guarding(mode_switch), snapshots:,
                              epic_driver: epic_driver(epic, chronicle), herdr:, profile:)
        end

        attr_reader :env, :goal_driver

        def seat(root:, cwd:, herdr:, gh_account:, paths:)
          @root = root
          @paths = paths
          @cwd = cwd
          @notes = herdr.notes
          @gh_account = gh_account
        end
        private :seat

        # The run's ONE open changeset review: `/review` puts the round it opened
        # in, `/review-submit` takes it out and posts it. Memoized because two
        # outboxes would mean a review open in one command and absent from the
        # other. Public so a wiring spec can assert that the registered
        # `/review-submit` reads THIS one rather than an outbox of its own.
        def outbox = @outbox ||= Lain::Review::Submit::Outbox.new

        # The command surface the Repl consults ahead of SkillDispatch
        # (precedence is command-first by design): the registry curried over the
        # one Env, so the Repl dispatches with text alone. Memoized because two
        # calls answering different registries would split /help's listing from
        # the dispatchable set.
        def commands = @commands ||= registry.bind(@env)

        # The repl phase for every line no command claims, over the SAME library
        # /help lists. No `root:`: the snapshot is handed over, so the builder
        # has nothing left to read from disk. The outbox is {#outbox}, the one
        # `/review` holds its round in, so `/critique` finds that round.
        def middleware
          @middleware ||= ReplMiddleware.build(role_spawn: @role_spawn, library: @library, outbox:, window: @window,
                                               checkouts: critique_checkouts, journal: @env.chronicle.record_journal,
                                               extras: @configured.members(:repl), allowance:)
        end

        private

        # An epic skill's room grows with the epic it drives, so the count is
        # read when the line starts. A chat in no epic has no issues to count,
        # and an epic file that cannot be read yet is an epic with none.
        def allowance
          Budget::Allowance.new(table: Lain::Config.budget(root: @root, paths: @paths), issues: -> { mounted_issues })
        end

        def mounted_issues
          mount = @epic&.mount
          mount&.mounted? ? mount.home.read_epic.count : 0
        rescue Lain::Error, SystemCallError
          0
        end

        # Where a critique's children read: checkouts of this project, in the
        # container every other lain checkout of it lives in, so `lain worktrees
        # gc` reaps one a killed process left behind.
        def critique_checkouts
          Lain::Review::Critique::Checkouts.new(repo_root: @root,
                                                root: Isolation::Backend.worktree_root(@root, paths: @paths))
        end

        # What `/implement-epic` drives, resolved HERE rather than in {Wiring}
        # for the reason {ForkPoint} and {TmuxSurface} are built here:
        # assembling the collaborators a typed line reaches is this object's
        # whole job, and Wiring has no room left to hold another one.
        #
        # The mount inside the seams is the SEAT's -- never a second
        # {EpicMount.for}, which would put a second {Epic::Review} over one
        # journal and leave the regeneration guard guarding nothing. A chat in
        # no epic, and every spec that lends no seams, gets the refusing Null,
        # so the command is registered and answers everywhere.
        def epic_driver(epic, chronicle)
          return EpicDriver::Factory::Unmounted if epic.nil?

          epic.driver(root: @root, library: @library, chronicle:)
        end

        def place = Rooted.new(@root)

        # The one Env assembly -- extracted so initialize stays the plain seeding
        # it reads as (the Metrics trip said so: extract, do not loosen). Only
        # `approvals` falls back, to the genuine {Env::NoApprovals} Null when the
        # session wired no queue.
        def assemble_env(agent:, replies:, supervisor:, approvals:, chronicle:, status_feed:,
                         model_switch:, mode_switch:, snapshots:, epic_driver:, herdr:, profile:)
          Env.new(
            status: status_feed, sessions: Lain::CLI::Sessions.new(project: place),
            approvals: approvals || Env::NoApprovals, supervisor:,
            replies:, fork_point: ForkPoint.new(dir: @paths.filing_dir(root: place.root)),
            tmux_surface: herdr.window_surface, agent:, chronicle:,
            model_switch:, mode_switch:, role_spawn: @role_spawn, snapshots:, epic_driver:,
            reporter: herdr.reporter, child_argv: ChildArgv.for(root: @root, cwd: @cwd, chronicle:, profile:,
                                                                mode: -> { mode_switch.current })
          )
        end

        # The shipped set, assembled once. /help holds the LIVE registry, so a
        # command a later card registers here appears in its listing with no
        # edit of its own.
        def registry
          @registry ||= Registry.new(builtins).tap do |registry|
            registry.register(Help.new(registry:, catalog: @library.catalog))
            registry.register(Approve.new(prompt: @approval_prompt))
            registry.register(Deny.new(prompt: @approval_prompt))
            registry.register(Model.new)
            registry.register(Held.new(rail: @rail))
          end
        end

        # The shipped commands #registry has nothing to build for. What separates
        # this list from #registry is that #registry builds arguments (a live
        # registry, a catalog, a prompt) and this does not; the split is what
        # keeps #registry's ABC honest as the set grows.
        #
        # This list sits near Metrics/AbcSize's limit of 17 on its own, so a new
        # command joins a NAMED group (#history_commands, #review_commands) or
        # founds one, one splat here, rather than growing this line.
        def builtins
          [Quit.new, Stop.new, *history_commands, Btw.new, Status.new, Sessions.new, Inbox.new, Ruby.new, Mode.new,
           Goal.new(driver: @goal_driver), Meta.new(root: @root), Introspect.new(outbox:), *review_commands,
           *epic_commands, *plan_commands, *secret_commands, *share_commands, *cockpit_commands]
        end

        # What a plan's execution offers once it has landed. Its own group for
        # #builtins' reason, and `/qa` shadows the `qa` skill of the same name
        # deliberately: the skill is the brief every rung is asked with, and the
        # command is what drives the ladder over it.
        def plan_commands = [QA.new(root: @root, renderer: @library.renderer)]

        # The commands about the secret boundary: `/release` lifts a decline or a lapse the ledger
        # holds, and `/egress` lists the flags a model request carried. Its own group for #builtins' reason.
        def secret_commands
          [Release.new(cwd: @cwd, ledger: @ledger, sensitivity: @sensitivity), Egress.new, Grants.new(grants:)]
        end

        # The file is the project's, so this object and the one the chat's unit asks read the same grants.
        def grants = Lain::Sandbox::Grants.for(root: @root, paths: @paths)

        # `/clear` restarts the chat pane of a `lain up` cockpit, and refuses by name anywhere else. Its own
        # group for #builtins' reason.
        def cockpit_commands = [Clear.new]

        # `/share` publishes the session record, which only a chat with a file has. Its own group for
        # #builtins' reason; the export is opened per call because promotion renames the file.
        def share_commands
          exports = ->(file) { Export.new(selector: file, paths: @paths, project: place, secrets: @secrets) }
          [Share.new(exports:, journal: @env.chronicle.record_journal, account: @gh_account)]
        end

        # The commands of the epic this chat is seated in. Its own group rather
        # than another entry above, for the reason #builtins gives: that list
        # sits at Metrics/AbcSize's limit, so a new command founds a group.
        def epic_commands = [ImplementEpic.new]

        # The commands that move this session through its own history: its
        # conversation (`/rewind`), the files its turns wrote (`/undo`), a
        # sibling opened at its head (`/fork`), and the turns compaction must
        # keep (`/pin`, `/unpin`, `/keep`).
        def history_commands
          [Rewind.new, Undo.new, Fork.new, Pin.new, Unpin.new, Keep.new, Label.new,
           Park.new(root: @root, notes: @notes), ResumeSession.new(dir: @paths.filing_dir(root: @root))]
        end

        # The critique `/review --critique` runs, asked of the dispatch the chat
        # types `/critique` into. Read when asked, because {#middleware} is built
        # on first use and a command registered at construction must not force it.
        def critique(args)
          middleware.to_a.find { |member| member.is_a?(Lain::Middleware::SkillDispatch) }.critique(args)
        end

        # The commands of one review: `/review` and `/survey` each open a round
        # into {#outbox} -- the run's ONE, which is what lets each refuse over
        # the other's open surface -- and `/review-submit` takes it out and posts
        # it. Their own line because they share {#outbox} AS A ROUND, where
        # `/introspect` is only a READER and could never disagree with them.
        def review_commands
          [Review.new(root: @root, outbox:, ledger: @ledger, gh_account: @gh_account, paths: @paths,
                      critique: method(:critique), secrets: @secrets),
           ReviewSubmit.new(root: @root, outbox:, account: @gh_account),
           Survey.new(cwd: @cwd, outbox:, ledger: @ledger, sensitivity: @sensitivity, paths: @paths, secrets: @secrets)]
        end
      end
    end
  end
end
