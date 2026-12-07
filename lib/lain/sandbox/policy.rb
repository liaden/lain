# frozen_string_literal: true

require "delegate"

module Lain
  module Sandbox
    # The approval rung of a session whose bash runs in the sandbox, after triage and the rules' denies and ahead of
    # everything that approves. A bash call that stays inside is approved here. One that needs a grant it does not
    # hold is left to the rungs below, except that a grant asked for every time, and any call this rung cannot
    # decide, goes to the human at every approval level.
    #
    # What it judges is the command's words, so a path that leaves the checkout through a link in it is inside: the box
    # holds what such a path opens.
    #
    # A call's grants are read from the store alone, never from the CallContext: that was minted when the round
    # began, and a revoke since then has to bite.
    class Policy
      NAME = "sandbox"
      BASH = "bash"
      INSIDE = "the sandbox holds everything this call names"
      OTHER_TOOL = "this rung judges only bash"
      # On a row, how long an answer holds comes first: the subject is the model's words, and must not be able to push
      # it out of a cut row or write another after it.
      NEEDS = "%<lasts>s: leaving the sandbox needs the grant %<subject>s"
      NEEDED = "it needs the grant %s"
      CHANGED = "the call changed while its answer was awaited, so the answer is not about it and it stands " \
                "unanswered: now %s"
      HUMAN = "human"
      MARKED = "%<why>s; this lineage holds the marks %<marks>s, so only a human answers"
      ONCE = "for this call only"
      KEPT = "for this project"
      SHOWN = 120
      SHOWN_ERROR = 300
      HELD = 32
      UNDECIDED = "the sandbox cannot tell what this call needs: %<why>s"
      NO_COMMAND = "it carries no command"
      UNPARSED = "its command does not parse"
      ELSEWHERE = "it does not run in the checkout"
      UNROOTED = "its checkout is not an absolute path"
      UNKNOWN = "its decision was %s"
      NO_ROUTE = "the sandbox has no route for a leave at the approval level %s"
      NOT_NAMED = "a leave's subject must be a String, got %s"
      # Who answers a first contact at each approval level, for a host the human named. `ask` is the human's alone so
      # that no judge request is sent; `bypass` grants for the call and never writes a grant, since a bypass chat has
      # said it wants no questions but must not leave a standing hole behind it.
      FIRST_CONTACT = { auto: :judge, ask: :human, bypass: :grant_for_call }.freeze
      TOO_MANY = "it needs more than #{HELD} grants".freeze
      NAMES_SECRET = "it names the secret path %<path>s and %<ways>s"
      ROLE_TOLD = "%<why>s; the role %<role>s runs unattended, so nothing is parked for it and retrying will be " \
                  "refused again"

      # What `inspect` leaves raw and a terminal acts on or draws as a space.
      UNSEEN = /\p{Cf}|[\u2028\u2029]|(?! )\p{Zs}/
      TAIL = /\\+\z/
      UNATTENDED_ROLES = Role::Catalog.all.select(&:unattended).to_set { _1.name.to_s }.freeze
      private_constant :UNSEEN, :TAIL, :UNATTENDED_ROLES

      # @param text [String] the model's, or an error's that may repeat it
      # @param most [Integer] the characters of it shown
      # @return [String] as 1 quoted line, cut after it is escaped so nothing in it can outgrow the bound
      def self.shown(text, most: SHOWN)
        line = Utf8.escaped(Utf8.legible(text).inspect[1..-2], also: UNSEEN)
        return "\"#{line}\"" if line.length <= most

        "\"#{line[0, most].sub(TAIL, "")}\" (cut at #{most} of #{line.length} characters)"
      end

      # What a call was decided to be, and who answers it: `:inside` nobody, `:judge` the rungs below, `:human` only
      # a person.
      # `kept` is whether a plain yes to it holds for the project.
      Decided = Data.define(:route, :leave, :why, :kept) do
        def self.inside = new(route: :inside, leave: nil, why: INSIDE, kept: false)
        def self.undecided(why) = new(route: :human, leave: nil, why: format(UNDECIDED, why:), kept: false)
        def self.guarded(why) = new(route: :human, leave: nil, why:, kept: false)

        def self.leaving(leave, keepable:, judged: true)
          session = leave.scope == :session
          kept = session && keepable
          new(route: session && judged ? :judge : :human, leave:, kept:,
              why: format(NEEDS, lasts: kept ? KEPT : ONCE, subject: Policy.shown(leave.subject)))
        end

        def inside? = route == :inside
        def judge? = route == :judge
        def human? = route == :human

        # What a refusal says of it, where how long a yes would have held is beside the point.
        def refusal = leave ? format(NEEDED, Policy.shown(leave.subject)) : why

        def ruling
          return Approval::Escalation::Ruling.allow(rung: NAME, because: why) if inside?

          Approval::Escalation::Ruling.abstain(rung: NAME, because: why, note: (why if leave))
        end
      end
      # A call as it was when an answer was asked for, which is all the answer is about.
      Shown = Data.define(:call, :decided) do
        def still?(now) = call == now.call && (now.decided.inside? || now.decided == decided)
      end
      private_constant :Decided, :Shown

      # A context barring automatic approval, so a park is a person's alone.
      class HumansOnly < SimpleDelegator
        # @return [String] what a refusal of the call says
        attr_reader :refusal

        # @param context [Object, nil]
        # @param refusal [String]
        def initialize(context, refusal:)
          super(context)
          @refusal = refusal
        end

        # @return [Boolean]
        def automatic_approval_barred? = true
      end

      # Who a call is sent to in a session with nobody to ask: refused, naming what it needs.
      module Unasked
        TOLD = "%s; this session has no human to ask, so retrying will be refused again"

        # @param _effect [Effect::ToolCall]
        # @param context [HumansOnly]
        # @return [Approval::Escalation::Ruling]
        def self.call(_effect, context)
          why = context.refusal
          Approval::Escalation::Ruling.deny(rung: NAME, because: why, final: true, told: format(TOLD, why))
        end
      end

      # Who a call of an unattended role is sent to: refused, naming what it needs.
      class UnattendedRole
        # @param role [String]
        def initialize(role)
          @role = role
          freeze
        end

        # @param _effect [Effect::ToolCall]
        # @param context [HumansOnly]
        # @return [Approval::Escalation::Ruling]
        def call(_effect, context)
          why = context.refusal
          Approval::Escalation::Ruling.deny(rung: NAME, because: why, final: true,
                                            told: format(ROLE_TOLD, why:, role: @role))
        end
      end
      private_constant :UnattendedRole

      # The context of a bash call this rung left. A human's earlier yes is never replayed, since the grant it gave may
      # have been revoked; the judge's is not replayed where 1 was.
      class Left < SimpleDelegator
        # @param context [Object, nil]
        # @param revoked [Boolean] whether a leave the call needs was granted and then revoked
        def initialize(context, revoked:)
          super(context)
          @revoked = revoked
        end

        # @return [Boolean]
        def replay_barred? = true

        # @return [Boolean]
        def memo_barred? = @revoked
      end
      private_constant :Left

      # A rung below this one, which is handed each bash call as {Policy#below} answers, and whose automatic allow
      # holds only for the call it was asked about: a judge takes seconds, and the session can move meanwhile.
      class Unreplayed
        # @param rung [#call, #name]
        # @param policy [Policy]
        def initialize(rung, policy:)
          @rung = rung
          @policy = policy
          freeze
        end

        # @return [String] the rung's own
        def name = @rung.name

        # @param cell [Sensitivity::Bounds::Cell] one agent's bounds
        # @return [Unreplayed] over the rung as that agent asks through it
        def holding(cell) = self.class.new(@rung.holding(cell), policy: @policy)

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil]
        # @return [Approval::Escalation::Ruling, Approval::Ladder::Outcome] the rung's
        def call(effect, context)
          return @rung.call(effect, context) unless @policy.bash?(effect)

          shown = @policy.shown(effect, context)
          ruling = @rung.call(effect, @policy.below(effect, context))
          automatic?(ruling) ? @policy.unchanged(ruling, shown, effect, context) : ruling
        end

        private

        # An outcome carries a fault, over which the ladder lets no automatic allow stand.
        def automatic?(ruling) = ruling.is_a?(Approval::Escalation::Ruling) && ruling.allow? && !ruling.human?
      end

      # What a call that stays inside is still asked about when it names a secret path: the box masks what a plain
      # read prints, but a write, a redirect, a host or a network program can carry the bytes past that mask. Whether
      # a path is a secret is the path policy's to say, so no second classifier is built here.
      #
      # What it does not see, by design of a list a reader can check: a bare IPv6 host, a dotless `host:port`, a writer
      # {Shell::Named#written} misses such as `openssl enc -out` or `split`, a glob or brace that spells the secret
      # only once expanded (`cp .e* o`, `cp {.env,a.txt} o`) and a whole directory (`tar cz . | curl -T - ...`).
      class Secrets
        WRITES = "writes a file"
        HOST = "names a host"
        NETWORK = "runs a network program"
        OPAQUE = "cannot be read word by word"
        NETWORK_PROGRAMS = %w[curl wget nc ncat socat ssh scp sftp rsync http https ftp].freeze
        SPLIT = /[\s'"`;|&<>()=]+/
        URL = %r{\A[a-z][a-z0-9+.-]*://[^/\s?#]+}i
        # `host:path` needs a dot in the host, so `a:b` and `/srv/a:b` stay words; `file.txt:3` is read as a host.
        SCP = /\A(?:[\w.-]+@[\w.-]+|[\w-]+(?:\.[\w-]+)+):[^\s:]/
        private_constant :SPLIT, :URL, :SCP, :NETWORK_PROGRAMS

        # @param sensitivity [#judge, #home] the session's path policy
        def initialize(sensitivity)
          @sensitivity = sensitivity
          freeze
        end

        # @param command [String]
        # @param parsed [Shell::Parse::Result] the command as parsed
        # @param root [String] absolute; where the command is read from
        # @return [String, nil] why a call that names a secret path is asked about, nil when it names none or only
        #   reads it
        def call(command, parsed, root:)
          home = @sensitivity.home
          named = Shell::Named.from(parsed, cwd: root, home:)
          words = command.split(SPLIT).reject(&:empty?)
          secret = secret_in(named, words, root:, home:)
          return unless secret

          ways = ways_out(parsed, named, words, root:, home:)
          format(NAMES_SECRET, path: Policy.shown(secret), ways: ways.join(" and ")) if ways.any?
        end

        private

        # A wrapped command has no paths in the parse, so its words are judged as written too, and each with a
        # leading `@` taken off; the paths the parse does place carry a `cd` the words alone would lose.
        def secret_in(named, words, root:, home:)
          spelled = words.flat_map { [_1, _1.delete_prefix("@")] }.uniq.map { File.expand_path(tilded(_1, home), root) }
          [*named.paths.map(&:resolved), *spelled].find { @sensitivity.judge(_1, cwd: root).secret? }
        end

        def tilded(word, home) = home ? word.sub(%r{\A~(?=/|\z)}) { home } : word

        def ways_out(parsed, named, words, root:, home:)
          ways = []
          ways << WRITES if named.written.any?
          ways << HOST if words.any? { URL.match?(_1) || SCP.match?(_1) }
          ways << NETWORK if network?([*words, *stage_heads(parsed, root:, home:)])
          ways << OPAQUE if named.opaque?
          ways
        end

        def network?(programs) = programs.any? { NETWORK_PROGRAMS.include?(File.basename(_1)) }

        # What each stage runs once its quotes are removed, which a word split on the quotes cannot give.
        def stage_heads(parsed, root:, home:)
          (Shell::Named.stages(parsed, cwd: root, home:) || []).filter_map { |argv, _| argv.first }
        end
      end
      private_constant :Secrets

      # @param decision [#for] {Decision}
      # @param grants [Grants, Grants::None] the chat unit's
      # @param asking [#call] where a call only a human may answer goes; refused with nobody to ask
      # @param sensitivity [#judge] the session's path policy, which says what a secret path is
      # @param human [CLI::Human] who answers the session: only a person at its terminal has a leave judged, the
      #   phone is asked about the named grant, and with nobody a leave is refused
      # @param journal [#<<] where a refused leave is recorded
      def initialize(decision:, grants:, asking: Unasked, sensitivity: Sensitivity::Policy::Null.instance,
                     human: CLI::Human.new(kind: :terminal), journal: Channel::Null.instance)
        @decision = decision
        @grants = grants
        @asking = asking
        @human = human
        @journal = journal
        @secrets = Secrets.new(sensitivity)
        freeze
      end

      # @return [String]
      def name = NAME

      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as the ladder threads it through, which is not the CallContext
      # @return [Approval::Escalation::Ruling]
      def call(effect, context)
        current = CallContext.current
        return rule(effect, current, context) unless bash?(effect)

        decided = decide(effect, current, context)
        return decided.ruling unless decided.human?

        noted = Approval::Escalation::Noted.new(context, Approval::Parked::Queue::Reason.own(decided.why))
        barred = HumansOnly.new(noted, refusal: decided.refusal)
        return @asking.call(effect, barred) unless nobody_answers?(current)

        record(decided.leave.kind, bare(decided.leave), current) if decided.leave
        refusal(current).call(effect, barred)
      end

      # @param effect [Effect::ToolCall]
      # @param call [CallContext]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Approval::Escalation::Ruling] an allow for a call that stays inside, else an abstention
      def rule(effect, call, context)
        return Approval::Escalation::Ruling.abstain(rung: NAME, because: OTHER_TOOL) unless bash?(effect)

        decide(effect, call, context).ruling
      end

      # @param effect [Effect::ToolCall]
      # @param call [CallContext]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Boolean] whether the rungs below are to be asked about a leave
      def judged_leave?(effect, call, context) = bash?(effect) && decide(effect, call, context).judge?

      # @param effect [Effect::ToolCall]
      # @return [Boolean] whether this rung judges the call
      def bash?(effect) = effect.name == BASH

      # Who answers a host a sandboxed command connects to without a grant. A host that first appeared in a tool result,
      # or an IP literal, is a person's at every level, since neither the judge nor a bypass has the task's word for it.
      #
      # @param subject [String] the leave, such as `host:huggingface.co`
      # @param foreign [Boolean] whether the host is one the human never named
      # @param level [Symbol] the approval level in force: `:auto`, `:ask` or `:bypass`
      # @param call [CallContext] the call that reached the host, whose role may run unattended
      # @return [Symbol] `:judge`, `:human`, `:grant_for_call`, or `:refuse` where nobody can answer, which the caller
      #   records with {#refuse}
      # @raise [ArgumentError] for a subject that is no String, or a level with no route
      def route_leave(subject, foreign:, level:, call:)
        raise ArgumentError, format(NOT_NAMED, subject.class) unless subject.is_a?(String)

        route = foreign || human_only?(call) ? :human : first_contact(level)
        return :refuse if unattended_role?(call) || (route == :human && @human.ladder_refuses?)

        route
      end

      # @param call [CallContext]
      # @return [Boolean] whether a leave of this call can be put to nobody: no human is attached, or its role runs
      #   unattended
      def nobody_answers?(call) = @human.ladder_refuses? || unattended_role?(call)

      # Writes down a leave that was refused because nobody could answer it.
      #
      # @param subject [String] the leave, such as `host:huggingface.co`
      # @param call [CallContext]
      # @return [void]
      def refuse(subject, call:)
        kind, name = subject.split(":", 2)
        record(kind, name, call)
      end

      # Whatever breaks here sends the call to the human: a fault would have the ladder refuse it, or let a rung
      # below answer for a call nobody decided.
      #
      # @param effect [Effect::ToolCall]
      # @param call [CallContext]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Object] what the call needs, and who answers it
      def decide(effect, call, context)
        why = undecidable(effect, call, context)
        why ? Decided.undecided(why) : settled(effect, call, at_root: directory(effect, context) == landed(call.root))
      rescue StandardError, SystemStackError => e
        Decided.undecided(Policy.shown("#{e.class}: #{e.message}", most: SHOWN_ERROR))
      end

      # Where the call runs, resolved as {Tools::Bash} does and then through its links.
      #
      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as {#call} is handed it
      # @return [String]
      # @raise [SystemCallError] when it is not on disk
      def directory(effect, context)
        landed(Session.worker_env_of(context).resolve(Shell::Named.field_of(effect.input, "cwd")))
      end

      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Object, nil] the context a rung below is handed, marked where the call is bash
      def below(effect, context)
        return context unless bash?(effect)

        Left.new(context, revoked: revoked?(effect, CallContext.current))
      end

      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Object] the call as it is now, which {#unchanged} holds an answer to
      def shown(effect, context)
        Shown.new(call: bound(effect, context), decided: decide(effect, CallContext.current, context))
      end

      # @param ruling [Approval::Escalation::Ruling] an allow
      # @param shown [Object] as {#shown} answered when the allow was asked for
      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as {#call} is handed it
      # @return [Approval::Escalation::Ruling] the allow, or a denial where the call is no longer the one shown; not a
      #   final one, since the call may be asked about again
      def unchanged(ruling, shown, effect, context)
        now = shown(effect, context)
        return ruling if shown.still?(now)

        told = format(CHANGED, now.decided.refusal)
        Approval::Escalation::Ruling.deny(rung: NAME, because: told, said: told)
      end

      # Keeps the grant of a leave a human answered.
      #
      # @param leave [Leave]
      # @param call [CallContext]
      # @return [void]
      def grant(leave, call)
        @grants.grant(kind: leave.kind, subject: bare(leave), requester: call.origin.requester, by: HUMAN)
      end

      private

      # Only a person at the terminal has a first contact judged: the phone is asked about the grant itself.
      def first_contact(level)
        route = FIRST_CONTACT.fetch(level) { raise ArgumentError, format(NO_ROUTE, level.inspect) }
        route == :judge && !@human.answers_at_terminal? ? :human : route
      end

      def unattended_role?(call) = UNATTENDED_ROLES.include?(call.origin.requester.role)

      def refusal(call) = unattended_role?(call) ? UnattendedRole.new(call.origin.requester.role) : Unasked

      def judging?(call) = @human.answers_at_terminal? && !unattended_role?(call)

      # Keyed as the tripwire's marks key a refused ask: the kind, and the subject without it.
      def record(kind, subject, call)
        @journal << Telemetry::LeaveRequested.new(tool_use_id: call.tool_use_id, kind:, subject:, refused: true)
      end

      def undecidable(effect, call, context)
        command = Shell::Named.field_of(effect.input, "command")
        return NO_COMMAND unless command.is_a?(String)
        return UNROOTED unless call.root.start_with?(File::SEPARATOR)
        return UNPARSED if Shell::Parse.new.call(command).broken?

        # Raises for an input no answer could be bound to.
        Canonical.digest(effect.input)
        ELSEWHERE unless Landing.under?(directory(effect, context), landed(call.root))
      end

      def landed(path) = File.realpath(path)

      # The call itself where it has no digest, or no directory: a person is asked all the same.
      def bound(effect, context)
        parts = [effect.input, Session.cwd_of(context)]
        Canonical.digest([*parts, directory(effect, context)])
      rescue StandardError
        parts
      end

      # Each leave is asked about, since the judge's yes was to the whole call. What cannot be told counts as revoked.
      def revoked?(effect, call, held = [])
        decision = @decision.for(effect, call.with(grants: held))
        return false if decision.is_a?(Decision::Inside)
        return true if held.include?(decision.subject) || held.size >= HELD

        revoked_for?(decision, call.origin.requester) || revoked?(effect, call, [*held, decision.subject])
      rescue StandardError, SystemStackError
        true
      end

      # The chat's own grant covered every child, so its revoke ends a child's memo too.
      def revoked_for?(decision, requester)
        [requester, Requester.main].any? { @grants.revoked?(decision.kind, bare(decision), _1) }
      end

      # Asked of the store's own entry, so what a row promises is what the store would take.
      def holdable?(leave, call)
        Grants::Entry.new(id: "x", kind: leave.kind, subject: bare(leave), requester: call.origin.requester, at: "x",
                          by: HUMAN)
        true
      rescue ArgumentError
        false
      end

      # A held grant only uncovers the next leave, so the decision is asked again with it. The decision places the
      # call at the root whatever its directory, so a leave of 1 run elsewhere is not named well enough to keep.
      def settled(effect, call, at_root:, held: [])
        decision = @decision.for(effect, call.with(grants: held))
        case decision
        when Decision::Inside then unplaced(effect, call)
        when Leave then left(decision, effect, call, at_root:, held:)
        else Decided.undecided(format(UNKNOWN, Policy.shown(decision.inspect)))
        end
      end

      def left(leave, effect, call, at_root:, held:)
        if held.include?(leave.subject) || !held?(leave, call)
          return leaving(leave, call, keepable: at_root && holdable?(leave, call))
        end
        return Decided.undecided(TOO_MANY) if held.size >= HELD

        settled(effect, call, at_root:, held: [*held, leave.subject])
      end

      def leaving(leave, call, keepable:)
        human = Tripwire::Response.at_least?(call.marks, :human_only)
        decided = Decided.leaving(leave, keepable:, judged: judging?(call) && !human)
        return decided unless human

        decided.with(why: format(MARKED, why: decided.why, marks: Tripwire::Response.named(call.marks, call.marked)))
      end

      def human_only?(call) = Tripwire::Response.at_least?(call.marks, :human_only)

      def held?(leave, call)
        leave.scope == :session && @grants.granted?(leave.kind, bare(leave), requester: call.origin.requester)
      end

      # The decision reads no danger in a command 1 word of which it cannot place, so its words are read as written.
      def unplaced(effect, call)
        command = Shell::Named.field_of(effect.input, "command")
        parsed = Shell::Parse.new.call(command)
        found = Danger.of(parsed.stages)
        return inside_or_guarded(command, parsed, call) unless found.named?

        Decided.leaving(Leave.new(kind: :danger, subject: "danger:#{found.name}", scope: :once), keepable: false)
      end

      def inside_or_guarded(command, parsed, call)
        why = @secrets.call(command, parsed, root: call.root)
        why ? Decided.guarded(why) : Decided.inside
      end

      def bare(leave) = leave.subject.delete_prefix("#{leave.kind}:")

      # The asking rung of a sandboxed session. A human's answer is to what they were shown: it holds for that input,
      # that directory and that grant, checked again once it lands, and a plain yes keeps the grant.
      class Answers
        NAME = Approval::Escalation::Surfaces::NAME
        UNKEPT = "%<reason>s -- the grant was not kept: %<why>s"

        # The queue, holding the pending an ask settled, which says whether the yes was for this call alone.
        class Witness < SimpleDelegator
          # @return [Approval::Parked::Queue::Pending]
          attr_reader :pending

          # @return [Approval::Parked::Queue::Pending]
          def adjudicate(...) = @pending = super
        end
        private_constant :Witness

        # @return [Approval::Parked::Queue] the session's one queue
        attr_reader :queue

        # @param queue [Approval::Parked::Queue]
        # @param policy [Policy]
        def initialize(queue, policy:)
          @queue = queue
          @policy = policy
          freeze
        end

        # @return [String]
        def name = NAME

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil] as the ladder threads it through
        # @return [Approval::Escalation::Ruling]
        def call(effect, context)
          return Approval::Escalation::Surfaces.new(queue).call(effect, context) unless @policy.bash?(effect)

          shown = @policy.shown(effect, context)
          witness = Witness.new(queue)
          ruling = Approval::Escalation::Surfaces.new(witness).call(effect, context)
          return ruling unless ruling.allow?

          held = @policy.unchanged(ruling, shown, effect, context)
          held.allow? && plain?(witness.pending) ? kept(held, shown.decided) : held
        end

        private

        def plain?(pending) = pending.human? && !(pending.once? || pending.network? || pending.unmasked?)

        # The human's yes is to this call whether or not the store can hold it for the next.
        def kept(ruling, decided)
          @policy.grant(decided.leave, CallContext.current) if decided.kept
          ruling
        rescue StandardError => e
          ruling.with(reason: format(UNKEPT, reason: ruling.reason, why: Policy.shown(e.message, most: SHOWN_ERROR)))
        end
      end
    end
  end
end
