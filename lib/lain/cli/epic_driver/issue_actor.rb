# frozen_string_literal: true

require "async"

module Lain
  module CLI
    module EpicDriver
      # One issue, launched as an actor running the `implement-issue` skill in a
      # checkout of its own.
      #
      # The ORDER is the whole of it. A plan that is not approved stops the
      # issue before anything is leased. Then the epic's supervisor cuts the
      # checkout at `epic/<slug>`'s tip, the checkout is switched onto the
      # issue's own lain-owned branch, and the failing tests are generated and
      # committed there -- so by the actor's first turn, the plan it is handed
      # already has its red step in the history behind it.
      #
      # Nothing the actor or its children commit reaches `epic/<slug>`: the
      # children lease from the issue's branch and hand back into the actor's
      # checkout, and retirement anchors that branch's tip for the issue's
      # implementation gate to stand in front of.
      class IssueActor
        ROLE = "issue_orchestrator"

        SKILL = :"implement-issue"

        TEST_ROLE = Lain::Gherkin::TestGeneration::ROLE

        # What one launch left standing: the actor, the id its anchor will take,
        # the branch its work is on, and the red step that precedes it.
        Launch = Data.define(:actor, :worker_id, :branch, :tests)

        # The issue's branch as the lease found it: `from` is the epic's tip the
        # checkout was cut at, and `stood_at` where the branch stood before the
        # red step, which differs only for a branch an earlier run left.
        Cut = Data.define(:branch, :from, :stood_at) do
          def reused? = stood_at != from
        end

        # One question put to the human through the chat's asker, read as the single word they spoke: how a
        # reply is spoken rather than what it says, so a closing full stop or exclamation mark is dropped.
        # A `?` makes it a question back. A human who never answers leaves the empty word.
        class Reply
          SPOKEN = /[.!]+\z/

          # @param asker [#ask, #withdraw] the chat's own, whose promise resolves with what the human wrote
          # @param journal [#record] where an asked question is retired, which must be one the chat's inbox
          #   readers fold
          # @param timeout [Numeric] seconds an unanswered question waits before it reads as no word
          def initialize(asker:, journal:, timeout:)
            @asker = asker
            @journal = journal
            @timeout = timeout
          end

          # PRECONDITION: runs under an Async reactor, where the chat's answering surfaces are sibling fibers.
          #
          # @param question [String]
          # @return [String] the reply, stripped and downcased
          def word(question) = answered(@asker.ask(question))

          private

          def answered(asked)
            reply(heard(asked)).strip.downcase.sub(SPOKEN, "")
          ensure
            settled(asked)
          end

          def heard(asked)
            Async::Task.current.with_timeout(@timeout) { asked.await }
          rescue Async::TimeoutError
            ""
          end

          def reply(resolved) = resolved.respond_to?(:words) ? resolved.words.to_s : resolved.to_s

          # For {Lain::Epic::Gate#withdrawn}'s and {Lain::Epic::Gate#retired}'s
          # reasons: an asker admits one outstanding question, and an inbox
          # lists a question until something in the record retires it.
          def settled(asked)
            @asker.withdraw(asked)
            return unless asked.respond_to?(:digest)

            @journal.record(Lain::Telemetry::QuestionsConsumed.new(turn: nil, digests: [asked.digest]))
          end
        end

        # A role child that ended at one of its ceilings with nothing for the issue's gate to judge. The run parks the
        # issue on it rather than ending it, since a relaunch is the one thing that can lift a ceiling.
        class Ceiling < Lain::Error
          attr_reader :role, :kind

          # @param role [Symbol] the role whose child stopped
          # @param kind [Symbol, nil] which ceiling, as {Lain::Budget::Exceeded#kind} names it
          # @param detail [String] the ceiling's own message; only its first line is kept
          def initialize(role:, kind:, detail:)
            @role = role
            @kind = kind
            super("its #{role} ended at its #{limit} ceiling (#{detail.to_s.lines.first.to_s.strip}), so no " \
                  "implementation was submitted")
          end

          def limit = (kind || :budget).to_s
        end

        # The question an issue parked on a {Ceiling} waits on: relaunch the role, or stop. Only the word
        # `relaunch` relaunches, so a refusal, a silence and every other reply leave the issue stopped.
        class Relaunch
          WORD = "relaunch"

          # @param asker [#ask, #withdraw] the chat's own; an unattended session's refuses at once
          # @param journal [#record] where the asked question is retired
          # @param timeout [Numeric] seconds an unanswered question waits before it stops the issue
          def initialize(asker:, journal:, timeout: Lain::Epic::Gate::DEFAULT_TIMEOUT)
            @reply = Reply.new(asker:, journal:, timeout:)
          end

          # PRECONDITION: runs under an Async reactor.
          #
          # @param issue_id [String]
          # @param ceiling [Ceiling]
          # @return [Boolean] whether the human said to relaunch the role
          def call(issue_id, ceiling) = @reply.word(question(issue_id, ceiling)) == WORD

          private

          def question(issue_id, ceiling)
            "Issue #{issue_id}: its #{ceiling.role} ended at its #{ceiling.limit} ceiling. Reply #{WORD} to run " \
              "the #{ceiling.role} again on #{issue_id}, told where the last run got to, or stop to leave the " \
              "issue as it stands. Any other reply stops it."
          end
        end

        # The issue branches an earlier run of this epic left standing, settled
        # ONCE, before a re-run leases anything. Kept, each is reused where it
        # stands and the red step carries its commit forward; deleted, each tip
        # is anchored first and every issue is cut fresh from the epic's tip.
        #
        # KEEPING IS THE DEFAULT, because a delete is the one answer a second
        # answer cannot take back: a chat resumed mid-epic is never asked, a
        # session with nobody to ask keeps, and only `delete` deletes -- in any
        # case, with trailing punctuation, the way a gate reads its reply.
        # Only a branch lain's marker licenses is offered at all, and not one
        # already an ancestor of the epic's branch: it has landed.
        #
        # ALL OR NOTHING, AS FAR AS GIT ALLOWS. Every branch is judged before
        # any is deleted, so a held or unowned one refuses the lot. A branch a
        # sibling moves after that still refuses its own delete, and the
        # refusal then names each branch already gone and where its tip went.
        class Earlier
          DELETE = "delete"

          UNFINISHED = " (a delete lain left unfinished)"

          # One branch deleted on the human's word, and the anchor its old tip
          # now stands on -- the one place a human can recover it from.
          Discarded = Data.define(:branch, :anchor) do
            def initialize(branch:, anchor:) = super(branch: -branch.to_s, anchor: -anchor.to_s)

            def to_s = "deleted #{branch}, its old tip kept at #{anchor}"
          end

          # A session nobody can ask. Its reply is no word at all, so it keeps.
          module Unasked
            def self.ask(_question) = Lain::Promise.new.tap { |promise| promise.resolve("") }

            def self.withdraw(_promise) = nil
          end

          # @param slug [String] the epic
          # @param repo_root [String] the repository the issue branches live in
          # @param asker [#ask, #withdraw] the chat's own, whose promise resolves
          #   with what the human wrote
          # @param journal [#record] where an asked question is retired, which
          #   must be one the chat's inbox readers fold
          # @param timeout [Numeric] seconds an unanswered question waits before
          #   it keeps
          # @param shell_out_factory [#call] builds the git subprocess runner
          def initialize(slug:, repo_root:, asker:, journal:, timeout: Lain::Epic::Gate::DEFAULT_TIMEOUT,
                         shell_out_factory: Lain::Shell::Out.public_method(:new))
            @slug = slug
            @repo_root = repo_root
            @reply = Reply.new(asker:, journal:, timeout:)
            @shell_out_factory = shell_out_factory
          end

          # PRECONDITION: runs under an Async reactor, where the chat's answering
          # surfaces are sibling fibers.
          #
          # @param resumed [Boolean] whether the chat carrying the run was resumed
          # @return [Array<Discarded>] each deleted branch and the anchor its tip
          #   stands on; empty when the branches were kept
          # @raise [Isolation::WorkingBranch::Refused] when a branch to delete is
          #   held by a checkout, or git refuses its anchor or its delete
          def call(resumed:)
            standing = resumed ? [] : branches
            return [] if standing.empty? || !delete?(standing)

            registry = Lain::Isolation::Worktree::Registry.new(repo_root: @repo_root,
                                                               shell_out_factory: @shell_out_factory)
            judged(standing, registry).each_with_object([]) do |(branch, tip), gone|
              gone << discarded(branch, tip, registry, gone)
            end
          end

          private

          def branches
            git = Lain::Isolation::WalkedCheckout.of(@repo_root, shell_out_factory: @shell_out_factory)
            epic = Lain::Isolation::WorkingBranch.epic_name(@slug)
            Lain::Isolation::WorkingBranch.owned_under(IssueActor.branch_prefix(@slug),
                                                       repo_root: @repo_root, shell_out_factory: @shell_out_factory)
                                          .reject { |branch| git.ancestor?(branch.tip, epic) }
          end

          # @return [Array<Array(Isolation::WorkingBranch, String)>] each branch
          #   and the tip it is deleted at
          def judged(standing, registry)
            holders = Lain::Isolation::WorkingBranch.holders(registry)
            standing.map { |branch| [branch, branch.discardable!(holders)] }
          end

          def discarded(branch, tip, registry, gone)
            Discarded.new(branch: branch.name, anchor: branch.discard(at: tip, registry:))
          rescue Lain::Isolation::WorkingBranch::Refused, Lain::Isolation::Checkout::Failed => e
            raise if gone.empty?

            raise Lain::Isolation::WorkingBranch::Refused, "#{gone.join("; ")}; then #{e.message}"
          end

          def delete?(standing) = @reply.word(question(standing)) == DELETE

          def question(standing)
            listed = standing.map { |branch| "#{branch.name} at #{branch.tip}#{UNFINISHED if branch.unfinished?}" }
                             .join(", ")
            "An earlier run of epic #{@slug.inspect} left #{listed}. Reply keep to reuse each where it stands, " \
              "carrying its failing tests forward; delete removes all #{standing.size} of these earlier branches, " \
              "saving each tip under #{Lain::Isolation::Worktree::Handback::Naming::REF_NAMESPACE}/ and cutting " \
              "every issue fresh from the tip of #{Lain::Isolation::WorkingBranch.epic_name(@slug)}. Any other " \
              "reply keeps them."
          end
        end

        # Where the actor's children work: each leasing a checkout cut from the
        # ISSUE's branch, and handing its work back into the actor's own
        # checkout. Nothing here reaches the chat's tree or the epic's branch,
        # which the issue's implementation gate stands in front of.
        class Lanes
          # @param root [String] where the children's checkouts live
          # @param role_spawn [Skill::RoleSpawn] spawns the resolver a conflicted
          #   handback needs, inside the actor's own checkout, which is where
          #   the conflict is
          # @param journal [#<<] where the handback records land
          # @param strategy [Isolation::MergeStrategy] how a handback merges
          # @param shell_out_factory [#call] builds the git subprocess runner
          # @param blocking [#call] answers the reader of the packages that block a landing, which the chat's sandbox
          #   units are
          def initialize(root:, role_spawn:, journal: Lain::Channel::Null.instance,
                         strategy: Lain::Isolation::MergeStrategy::DEFAULT,
                         shell_out_factory: Lain::Shell::Out.public_method(:new),
                         blocking: -> { Lain::Sandbox::Units::NONE })
            @blocking = blocking
            @root = root
            @role_spawn = role_spawn
            @journal = journal
            @strategy = strategy
            @shell_out_factory = shell_out_factory
          end

          # @param worker_env [WorkerEnv] the actor's lease
          # @param branch [String] the issue's branch, which its children are
          #   cut from and hand back onto
          # @return [Hash{Symbol=>Object}] the `isolation:` and `handoff:` the
          #   issue's own epic Subagent is built over
          def over(worker_env, branch)
            checkout = worker_env.cwd
            base = working_branch(checkout, branch)
            { isolation: Lain::Isolation::Worktree.new(root: @root, repo_root: checkout, base:,
                                                       shell_out_factory: @shell_out_factory),
              handoff: Lain::Isolation::WorkerHandoff.over(repo_root: checkout, base:, journal: @journal,
                                                           strategy: @strategy, blocking: @blocking,
                                                           resolver: @role_spawn.within(worker_env)) }
          end

          private

          def working_branch(checkout, branch)
            Lain::Isolation::WorkingBranch.new(branch, repo_root: checkout,
                                                       git: Lain::Isolation::WalkedCheckout.of(
                                                         checkout, shell_out_factory: @shell_out_factory
                                                       ))
          end
        end

        # A backend that moves no earlier checkout aside.
        module NothingAside
          def self.hold_earlier_work(*, **) = []
          def self.earlier_draft(*) = nil
        end

        # A human's deny or hold on an issue's implementation gate. `ruled_on` is the commit it ruled on
        # when `anchored`, else the gate's own address, which no earlier attempt's anchor matched.
        Ruling = Data.define(:word, :stage, :ruled_on, :anchored, :reason) do
          def ruled_on_label = anchored ? "`#{ruled_on}`" : "gate address `#{ruled_on}`"
        end

        # The most of any one text a brief quotes: a note or a reply has no bound upstream, and a brief is a prompt.
        MAX_QUOTE = 2_000

        # A launch with no sign-off record to read.
        module Unruled
          def self.call(_issue_id, **) = nil
        end

        # The human's last ruling on each issue's implementation gate, read through the `Epic::Signoff`
        # fold the gate itself reads. Folded afresh for every brief, so a ruling made from the CLI while
        # the run goes on reaches an issue launched after it. Only a human's decision is quoted: Ctrl-C,
        # a silent window, the unattended asker and the adjudicator journal verdicts too.
        class LastRuling
          STAGE = "implementation"

          # The phases a human ruling can leave; a parked draft or an approval asks nothing of the next attempt.
          RULED = %i[denied held].freeze

          # @param slug [String] the epic
          # @param journals [#call] answers the project's sign-off records, as lines or parsed records
          def initialize(slug:, journals:)
            @slug = slug
            @journals = journals
          end

          # @param issue_id [String]
          # @param shas [Array<String>] the commits earlier attempts anchored
          # @return [Ruling, nil] the newest human hold or deny while the gate stands denied or held
          def call(issue_id, shas:)
            signoff = Lain::Epic::Signoff.from_journal(@journals.call)
            partition = Lain::Epic::SignoffQueue::Partition.new(epic_slug: @slug, stage: STAGE, issue_id:)
            return unless RULED.include?(signoff.view(partition, current: nil).phase)

            decided = signoff.newest_decision(partition) { human?(_1) }
            ruling(issue_id, decided, shas) unless decided.nil? || decided.verdict.approved?
          end

          private

          def human?(decision) = Lain::Epic::SignoffDesk.human?(decision.answered_by)

          def ruling(issue_id, decided, shas)
            sha = shas.find { |each| address(issue_id, each) == decided.digest }
            Ruling.new(word: decided.verdict.held? ? "held" : "denied", stage: STAGE, ruled_on: sha || decided.digest,
                       anchored: !sha.nil?, reason: decided.verdict.note.to_s)
          end

          def address(issue_id, sha) = Lain::Epic::Submission.implementation_address(slug: @slug, issue_id:, sha:)
        end

        # What an earlier attempt's agent left when it stopped, read back from its records: why it stopped,
        # the todos it had not closed, the last text it wrote, and the questions it asked with the answers
        # it was given. Every text is the agent's own or a tool's, masked, and never a person's ruling.
        Attempt = Data.define(:role, :stop, :todos, :last_text, :answered) do
          def last_paragraph = last_text.strip.split(/\n[ \t]*\n/).last.to_s
        end

        # One `ask_human` call of an earlier attempt and the tool result it was handed.
        Exchange = Data.define(:question, :answer)

        # An open todo of an earlier attempt, as its last `todo_write` left it.
        Todo = Data.define(:content, :status) do
          def listed
            "- [#{Lain::Quotation.line(status, limit: MAX_LINE)}] #{Lain::Quotation.line(content, limit: MAX_LINE)}"
          end
        end

        # The earlier attempts an issue's lanes record, by the role each spawn named.
        Attempts = Data.define(:by_role) do
          def of(role) = by_role[role.to_s]
        end

        # The most of an earlier attempt's commits and open todos a brief lists, the most of any one listed
        # line it keeps, and the most of the whole section: each is text no writer bounded, in a prompt.
        MAX_COMMITS = 20
        MAX_TODOS = 20
        MAX_LINE = 200
        MAX_SECTION = 6_000

        # One commit an earlier attempt left on the issue's kept branch. Its subject and stat are read from
        # git, which the next attempt reads too, so nothing here is held back from it.
        Commit = Data.define(:sha, :subject, :stat) do
          def listed
            line = "`#{sha}` #{subject}#{" (#{stat})" unless stat.empty?}"
            "- #{Lain::Quotation.line(line, limit: MAX_LINE)}"
          end
        end

        # A launch with no session record to read.
        module Unattempted
          def self.call(_lanes) = Attempts.new(by_role: {})
        end

        # Each role's newest spawn in an issue's lanes, read from the chat's session records: the `message`
        # spawn that names the lane, the `run_interrupted` or terminal-mark `message` that ended it, and the
        # `child_turn` records its chain is walked through from the head that ending names. A spawn nothing
        # ended, as a killed process leaves it, is walked from the root turn its `task` digest names to the
        # newest turn below it. The child's words stay in its own `child_turn` records; they are read here,
        # never moved. A record of the wrong shape is skipped or read as text, never raised on: this only
        # briefs, and a launch must not die of a damaged line.
        #
        # Masked as a second reader is, with nobody to release anything to: a secret a release put in the
        # transcript reached only the agent that asked for it, and the next attempt is not that agent.
        class EarlierAttempts
          MESSAGE = Lain::Telemetry::Message.allocate.journal_type
          INTERRUPTED = Lain::Telemetry::RunInterrupted.allocate.journal_type
          CHILD_TURN = Lain::SessionRecord::CHILD_TURN_TYPE
          TYPES = [MESSAGE, INTERRUPTED, CHILD_TURN].freeze

          NO_STOP = "run has no recorded stop, so its process may have ended under it"

          # @param journals [#call] answers the project's session records of {TYPES}, oldest first
          # @param secrets [#to_a] values masked wherever they appear
          def initialize(journals:, secrets: Lain::Sensitivity::Secrets::Source::DEFAULT)
            @journals = journals
            @secrets = secrets
          end

          # @param lanes [Array<String>] every lane an attempt at the issue ran in
          # @return [Attempts]
          def call(lanes)
            records = @journals.call.to_a.grep(Hash)
            spawns = records.select { spawn_in?(_1, lanes) }.to_h { [body(_1)["role"].to_s, _1] }
            Attempts.new(by_role: spawns.to_h { |role, spawn| [role, attempt(role, spawn, records)] })
          end

          private

          def spawn_in?(record, lanes)
            record["type"] == MESSAGE && record["kind"] == "spawn" && lanes.include?(body(record)["lane"])
          end

          def body(record) = record["payload"].is_a?(Hash) ? record["payload"] : {}

          # Spawns are content-addressed, so a relaunch on the same task shares its digest with the attempts
          # before it: only what was recorded after this spawn record is this attempt's.
          def attempt(role, spawn, records)
            later = records.drop(records.index { _1.equal?(spawn) } + 1)
            ending, head = where_it_stopped(spawn, later)
            chain = chain(head, turns_in(records))
            masked(Attempt.new(role:, stop: stop(ending), todos: todos(chain), last_text: last_text(chain, ending),
                               answered: answered(chain.reverse)))
          end

          # Neither a pause nor a settled turn is an ending. A pause is the stop only while nothing shows the run
          # came back: no later settled note, and no newer turn. A settled note's head stands in for the walk
          # when a relaunch on an identical task left the task root recorded before this spawn.
          def where_it_stopped(spawn, later)
            digest = spawn["digest"]
            ending = later.select { ended?(_1, digest) }.last
            return [ending, head(ending, digest)] unless ending.nil?

            walked = newest_below_task(spawn, later)
            last_interim = later.reverse_each.find { paused?(_1, digest) || settled?(_1, digest) }
            return [nil, walked || head(last_interim, digest)] unless last_interim && paused?(last_interim, digest)
            return [nil, walked] if after?(walked, last_interim, later)

            [last_interim, walked || last_interim["head"]]
          end

          def after?(turn, record, later)
            !turn.nil? && later.index { _1["digest"] == turn }.to_i > later.index { _1.equal?(record) }
          end

          def paused?(record, digest) = record["type"] == INTERRUPTED && record["spawn"] == digest && record["paused"]

          def ended?(record, digest)
            return record["spawn"] == digest && !record["paused"] if record["type"] == INTERRUPTED

            note?(record, digest) && Lain::StatusFeed::SpawnLifecycle.from_body(body(record)).terminal?
          end

          def settled?(record, digest)
            note?(record, digest) && body(record)["lifecycle"] == Lain::StatusFeed::SpawnLifecycle::SETTLED
          end

          def note?(record, digest)
            record["type"] == MESSAGE && record["kind"] == "message" && parents(record).include?(digest)
          end

          def parents(record) = record["causal_parents"].is_a?(Array) ? record["causal_parents"] : []

          # A record's causal parents are in digest order, so the head is whichever is not the spawn.
          def head(ending, spawn)
            return if ending.nil?
            return ending["head"] if ending["type"] == INTERRUPTED

            (parents(ending) - [spawn]).first
          end

          def child_turn?(record) = record["type"] == CHILD_TURN && record["payload"].is_a?(Hash)

          def turns_in(records) = records.select { child_turn?(_1) }.to_h { [_1["digest"], _1] }

          # Turns are recorded in commit order, so a parent always precedes the turns below it.
          def newest_below_task(spawn, later)
            after = later.select { child_turn?(_1) }
            root = after.find { Lain::Canonical.digest(text_of(_1)) == body(spawn)["task"] }
            return if root.nil?

            below = descendants(root["digest"], after)
            after.reverse_each.find { below.include?(_1["digest"]) }["digest"]
          end

          def descendants(root, turns)
            turns.inject(Set[root]) { |set, turn| set.include?(turn["render_parent"]) ? set << turn["digest"] : set }
          end

          def chain(head, turns)
            Enumerator.produce(head) { turns.dig(_1, "render_parent") }.take_while { turns.key?(_1) }.map { turns[_1] }
          end

          def stop(ending)
            return NO_STOP if ending.nil?
            return interrupted(ending) if ending["type"] == INTERRUPTED

            said = body(ending)
            return "run ended (#{said["lifecycle"]}) and returned an answer" if said.key?("result")

            words = legible(said["text"] || [said["error"], said["message"]].compact.join(": "))
            "run ended (#{said["lifecycle"]})#{": #{words.to_s.lines.first.to_s.strip}" unless words.to_s.strip.empty?}"
          end

          def interrupted(ending)
            waiting = ", waiting out a usage limit#{" until #{legible(ending["reset_at"])}" if ending["reset_at"]}" if
              ending["paused"]
            detail = ": #{legible(ending["detail"])}" if ending["detail"]
            "run stopped (#{legible(ending["reason"])})#{waiting}#{detail}"
          end

          def todos(chain)
            listed = chain.lazy.flat_map { uses(_1, "todo_write") }.first
            Array(input(listed)["todos"]).grep(Hash).reject { _1["status"] == "completed" }
                                         .map { todo(_1) }
          end

          def todo(listed) = Todo.new(content: legible(listed["content"]), status: legible(listed["status"]))

          def last_text(chain, ending)
            written = chain.lazy.select { _1.dig("payload", "role") == "assistant" }.map { text_of(_1) }
                           .find { !_1.strip.empty? }
            written || legible(body(ending.to_h)["result"] || body(ending.to_h)["partial"])
          end

          def answered(turns)
            asked = turns.flat_map { uses(_1, "ask_human") }.to_h { [_1["id"], question(input(_1))] }
            turns.flat_map { blocks(_1) }
                 .select { _1["type"] == "tool_result" && asked.key?(_1["tool_use_id"]) && !_1["is_error"] }
                 .map { Exchange.new(question: asked[_1["tool_use_id"]], answer: words(_1["content"])) }
          end

          def input(use) = use.to_h["input"].is_a?(Hash) ? use["input"] : {}

          def question(input)
            legible(input["question"] || Array(input["questions"]).grep(Hash).filter_map { _1["body"] }.join("\n\n"))
          end

          def blocks(turn) = Array(turn.dig("payload", "content")).grep(Hash)

          def uses(turn, name) = blocks(turn).select { _1["type"] == "tool_use" && _1["name"] == name }

          def text_of(turn) = legible(blocks(turn).select { _1["type"] == "text" }.map { _1["text"].to_s }.join("\n\n"))

          def words(content)
            legible(content.is_a?(Array) ? content.grep(Hash).map { _1["text"].to_s }.join("\n\n") : content)
          end

          # The one door every text read off a record goes through: a byte no UTF-8 reader accepts must not
          # kill a launch, and a brief is only text.
          def legible(value) = Utf8.legible(value.to_s)

          # One transcript, so a region masked in one text is masked wherever else it stands.
          def masked(attempt)
            stop, last_text, *rest = Lain::Sensitivity::TextMask.transcript(texts_of(attempt), secrets: @secrets)
            todos = attempt.todos.map { |todo| todo.with(content: rest.shift, status: rest.shift) }
            attempt.with(stop:, last_text:, todos:,
                         answered: rest.each_slice(2).map { |question, answer| Exchange.new(question:, answer:) })
          end

          def texts_of(attempt)
            [attempt.stop, attempt.last_text, *attempt.todos.flat_map { [_1.content, _1.status] },
             *attempt.answered.flat_map { [_1.question, _1.answer] }]
          end
        end

        # What the actor is seeded with: the skill that runs a plan, then this
        # issue's own contract -- the issue as it was approved, the failing
        # tests it must turn green, where an earlier attempt's work was kept,
        # and where its work has to end up.
        Brief = Data.define(:renderer, :slug, :view, :cut, :tests, :earlier, :ruling, :previous, :commits) do
          def to_s
            [renderer.render(SKILL), carrying, *ruled, *stopped, *earlier_work, viewed, tests.briefed(self), settling]
              .join("\n\n")
          end

          def working_branch = Lain::Isolation::WorkingBranch.epic_name(slug)

          def branch = cut.branch.name

          def failing
            <<~SECTION.strip
              ## The failing tests

              #{committed}

              - `#{tests.record.target}`

              Make them pass. Never weaken or delete one -- if a test is wrong, say so in your answer
              instead of editing it away.
            SECTION
          end

          def unscripted
            <<~SECTION.strip
              ## No generated tests

              This issue's level is manual, so no failing tests were generated for it. Satisfy every
              scenario in the issue above by the work itself: a human checks them at the implementation gate,
              against your diff and whatever the issue says to run.
            SECTION
          end

          private

          def carrying
            <<~SECTION.strip
              ## The issue you are carrying

              Issue `#{view.issue.id}` of epic `#{slug}`: #{view.issue.title}. #{standing}#{spike}
            SECTION
          end

          def spike
            return "" unless view.kind == Lain::Epic::SpikeSplit::KIND

            " It is a spike: only its allowed paths land, and your whole branch is kept at " \
              "`#{Lain::Epic::SpikeSplit.branch(slug, view.issue.id)}`."
          end

          def standing
            return "Your checkout stands on `#{branch}`, cut from the tip of `#{working_branch}`." unless cut.reused?

            "Your checkout stands on `#{branch}`, reused as an earlier run left it at `#{cut.stood_at}` rather " \
              "than cut from the tip of `#{working_branch}`."
          end

          # Quoted, up to a bound, because the reason is the human's instruction to this attempt.
          def ruled
            return [] if ruling.nil?

            [<<~SECTION.strip]
              ## The human's last gate ruling

              A human #{ruling.word} this issue's #{ruling.stage} gate on #{ruling.ruled_on_label}#{ruling_reason}

              This attempt answers that ruling: do what it asks, and say in your last answer how you did.
            SECTION
          end

          def ruling_reason
            reason = ruling.reason.strip
            return ", and gave no reason." if reason.empty?

            ", saying:\n\n#{Lain::Quotation.block(reason, limit: MAX_QUOTE)}"
          end

          # Read back for the next attempt to carry on from, and labelled as the agent's, since nobody reviewed it.
          # The lists go last: they are what the cap may cut, and the last paragraph and guidance are not.
          def stopped
            return [] if previous.nil? && commits.empty?

            section = ["## Where the earlier attempt stopped", *attempt_left,
                       "Read your branch before you plan: carry on from where it stopped rather than starting over, " \
                       "and check what it claims before you rely on it.", *kept_commits, *open_todos].join("\n\n")
            [Lain::Quotation.capped(section, limit: MAX_SECTION)]
          end

          def kept_commits
            return [] if commits.empty?

            listed = commits.last(MAX_COMMITS).map(&:listed)
            older = commits.size - MAX_COMMITS
            ["Your branch carries #{commits.size} commits over the tip of `#{working_branch}`, made by an " \
             "earlier attempt:", listed.join("\n"), *("#{older} older ones are not listed." if older.positive?)]
          end

          def attempt_left
            return [] if previous.nil?

            role = previous.role
            ["The earlier #{role}'s #{Lain::Quotation.line(previous.stop, limit: MAX_LINE)}.", last_words(role)]
          end

          def open_todos
            todos = previous&.todos.to_a
            return [] if todos.empty?

            listed = todos.first(MAX_TODOS).map(&:listed)
            ["Its todos still open:", listed.join("\n"),
             *("#{todos.size - MAX_TODOS} more are not listed." if todos.size > MAX_TODOS)]
          end

          def last_words(role)
            paragraph = previous.last_paragraph.strip
            return "The last text it wrote could not be found in the record." if paragraph.empty?

            "The last paragraph the earlier #{role} wrote, in its own words:\n\n" \
              "#{Lain::Quotation.block(paragraph, limit: MAX_QUOTE)}"
          end

          def earlier_work
            return [] if earlier.empty?

            listed = earlier.map { "- `#{_1}`" }.join("\n")
            [<<~SECTION.strip]
              ## Earlier work, read-only

              An earlier attempt at this issue left uncommitted changes, kept in its worktree at:

              #{listed}

              It is lent to you and your children read-only: read it for what was tried, and never write
              there. What you keep from it, carry into your own checkout and commit on `#{branch}`.
            SECTION
          end

          # Embedded rather than pointed at, because these are the bytes the
          # approval was checked against; the file may have moved on since.
          # Fenced, so the view's own headings do not read as the brief's, in
          # 1 more backtick than any run inside it, so no content closes it early.
          def viewed
            markdown = view.to_markdown.strip
            fence = "`" * [4, markdown.scan(/`+/).map(&:size).max.to_i + 1].max
            <<~SECTION.strip
              ## The issue

              This is the issue as it was approved, and it is this run's contract: what it must do,
              every scenario it must satisfy, and its links.

              #{fence}markdown
              #{markdown}
              #{fence}
            SECTION
          end

          def committed
            return "Generated from those criteria and committed on your branch before your first turn:" unless
              tests.carried

            "Generated from those criteria by an earlier run, committed on your branch at `#{tests.sha}`, and " \
              "still failing:"
          end

          def settling
            <<~SECTION.strip
              ## Before you settle

              Commit your work on `#{branch}`, rebase it onto `#{working_branch}`, resolve any conflict
              yourself, and leave the tree clean. Your last answer says what landed and what did not:
              it is reviewed, and the harness merges the work, never you.
            SECTION
          end
        end

        # @param slug [String] the epic
        # @param issue_id [String] the issue
        # @return [String] the branch one issue's work stands on
        def self.branch_name(slug, issue_id) = "#{branch_prefix(slug)}/#{issue_id}"

        # @param slug [String] the epic
        # @return [String] the prefix every one of the epic's issue branches takes
        def self.branch_prefix(slug) = "#{Lain::Isolation::WorkingBranch::ISSUE}/#{slug}"

        # @param slug [String] the epic
        # @param supervisor [Supervisor] the epic's own, whose checkouts are cut
        #   from `epic/<slug>`
        # @param subagent [#call] `epic_subagent(isolation:, handoff:, lane:, issue_id:, epic_slug:)`
        # @param tests [IssueTests] the red step, run in the held checkout
        # @param renderer [Skill::Renderer] renders the plan-running skill
        # @param home [Epic::Home] where the issue is read
        # @param plan [#call] `issue_id ->` the approved issue_plan's digest,
        #   raising when the issue as it stands is not approved
        # @param repo_root [String] the repository the worker anchors live in
        # @param lanes [Lanes] builds the issue's own isolation and handoff
        # @param shell_out_factory [#call] builds the git subprocess runner
        # @param user_home [String] what a `~` in the issue's References names
        # @param aside [#hold_earlier_work] the supervisor's backend, naming the
        #   earlier attempt's checkout it holds for a lease to read
        # @param ruling [#call] `call(issue_id, shas:) -> Ruling or nil`, the human's last gate ruling
        # @param attempts [#call] `call(lanes) -> Attempts`, what earlier attempts in those lanes left
        # @param journal [#<<] where a notice that an earlier draft could not be carried lands
        def initialize(slug:, supervisor:, subagent:, tests:, renderer:, home:, plan:, repo_root:, lanes:,
                       shell_out_factory: Lain::Shell::Out.public_method(:new), user_home: Dir.home,
                       aside: NothingAside, ruling: Unruled, attempts: Unattempted,
                       journal: Lain::Channel::Null.instance)
          @slug = slug
          @supervisor = supervisor
          @subagent = subagent
          @tests = tests
          @renderer = renderer
          @home = home
          @plan = plan
          @repo_root = repo_root
          @lanes = lanes
          @shell_out_factory = shell_out_factory
          @user_home = user_home
          @aside = aside
          @ruling = ruling
          @attempts = attempts
          @journal = journal
        end

        # @param issue_id [String] the issue to launch
        # @param subject [String] the source file its tests are for, relative to
        #   the checkout, as its issue declares ({Lain::Epic::PlanSubject})
        # @param level [String, nil] the layout level to generate them at
        # @param acceptance [Lain::Epic::Acceptance::Tested, Lain::Epic::Acceptance::Manual, nil] how the
        #   issue is judged, as {Lain::Epic::PlanSubject} parsed it
        # @param attempt [Integer] which attempt this is. It names the worker AND
        #   its children's lane, so a retry anchors apart from the attempt
        #   before it.
        # @return [Launch]
        # @raise [EpicSubmit::PlanNotApproved] unless the issue as it renders
        #   now is the one its issue_plan approval holds
        # @raise [Error] for an issue that declares no acceptance criteria, so
        #   there are no failing tests to write
        # @raise [Error] when this attempt's anchor is already written, so the
        #   attempt already stands and a second run would overwrite its work
        # @raise [Error] when the issue's branch cannot be checked out in the
        #   issue's lease
        # @raise [Isolation::WorkingBranch::Refused] when its branch is
        #   unholdable, nested against, or one lain did not create
        def call(issue_id, subject:, acceptance:, level: nil, attempt: 1)
          view = approved!(Lain::Epic::IssueView.read(@home, issue_id))
          lane = lane_for(view.issue.id, attempt)
          unanchored!(lane)
          adopted(view, lane, subject:, level:, acceptance:,
                              earlier: (attempt - 1).downto(1).map { lane_for(view.issue.id, _1) })
        end

        private

        # Everything inside the lease, in the order that makes the actor's first
        # turn a turn taken against a red suite: the branch, the tests on it,
        # then the launch. The actor's worker id and its children's lane are ONE
        # string, so a second attempt's children cannot compare-and-swap the
        # first attempt's anchors away. What the actor and its children are lent
        # is read off the view {#approved!} checked, so a path added since is not,
        # beside the newest earlier attempt's uncommitted work. That is held
        # first, so a reap during the red step cannot take it, and the lease's
        # release locks it as retained again whichever way the actor ends.
        def adopted(view, lane, subject:, level:, acceptance:, earlier:)
          criteria = criteria_of(view)
          red = nil
          held = nil
          attempts = @attempts.call([lane, *earlier])
          id = view.issue.id
          actor = @supervisor.adopt(role: ROLE, worker_id: lane) do |worker_env|
            kept = @aside.hold_earlier_work(worker_env.cwd, earlier:)
            held = cut(worker_env, id)
            red = red_step(acceptance, criteria, worker_env, held, subject:, level:, lane:, name: id,
                                                                   **earlier_test_work(attempts, worker_env))
            launched(worker_env, held, lane, id,
                     lent: [*view.lends(home: @user_home), *kept],
                     prompt: brief(view, held, red, kept, earlier, previous: attempts.of(ROLE)))
          end
          Launch.new(actor:, worker_id: lane, branch: held.branch.name, tests: red)
        end

        # The issue's own lain-owned branch, established at the tip the lease
        # was cut from and checked out. {Isolation::WorkingBranch} owns every
        # rule about it: the legal name, the clash with a branch nested against
        # it, the marker that licenses a later reaping, the refusal to claim
        # a branch lain did not create, and the move of one that has landed.
        # Held over the repository rather than the lease, so the checkouts the
        # move reads, and the lock they are keyed by, are the repository's.
        def cut(worker_env, issue_id)
          git = checkout(worker_env.cwd)
          from = git.head.stdout.strip
          branch = Lain::Isolation::WorkingBranch.owned(self.class.branch_name(@slug, issue_id),
                                                        repo_root: @repo_root, from:, forward: true,
                                                        shell_out_factory: @shell_out_factory)
          Cut.new(branch: switched!(git, branch), from:, stood_at: branch.tip)
        end

        def switched!(git, branch)
          shell = git.run("switch", "-q", branch.name)
          return branch.tap(&:still_owned!) if Shell::Out.ok?(shell)

          raise Error, "#{branch.name} could not be checked out in the issue's lease: #{said(shell)}"
        end

        def lane_for(issue_id, attempt) = "issue.#{@slug}.#{issue_id}.#{attempt}"

        def checkout(dir) = Lain::Isolation::WalkedCheckout.of(dir, shell_out_factory: @shell_out_factory)

        # git's stderr arrives as ASCII-8BIT, so a refusal interpolating it raw
        # dies of Encoding::CompatibilityError rather than naming itself.
        def said(shell) = Utf8.legible(shell.stderr).strip

        # The view rendered once is the one checked, briefed and tested, so an
        # edit after the check cannot reach the implementer.
        def approved!(view)
          id = view.issue.id
          approved = @plan.call(id)
          return view if Lain::Epic::Submission.issue_plan(view:, slug: @slug, issue_id: id).digest == approved

          raise EpicSubmit::PlanNotApproved,
                "issue #{id.inspect} changed while its issue_plan approval #{approved} was checked, so the " \
                "issue as it now reads is not approved: #{Lain::Epic::Remedy.submit("issue_plan", @slug, issue: id)}"
        end

        def criteria_of(view)
          return view.criteria if view.criteria.any?

          raise Error, "issue #{view.issue.id} declares no acceptance criteria, so there are no failing tests " \
                       "to write before its plan runs"
        end

        # An attempt whose anchor still stands would be refused at retirement,
        # where the work is already done and the refusal costs the whole run.
        # Refusing here costs nothing.
        def unanchored!(lane)
          ref = Lain::Isolation::Worktree::Handback::Naming.new(lane).ref
          held = checkout(@repo_root).target(ref)
          return if held.nil?

          raise Error, "#{lane} already ran: #{ref} still anchors its work at #{held}, and a " \
                       "retirement under that id would be refused rather than move it -- launch the " \
                       "next attempt instead"
        end

        def launched(worker_env, held, lane, issue_id, lent:, prompt:)
          spawner(worker_env, held.branch, lane, issue_id).lend_reads(lent).launch_actor(prompt, worker_env:)
        end

        def spawner(worker_env, branch, lane, issue_id)
          @subagent.call(**@lanes.over(worker_env, branch.name), lane:, issue_id:, epic_slug: @slug)
        end

        def red_step(acceptance, criteria, worker_env, held, **)
          acceptance.red_step(@tests).call(criteria, worker_env, since: held.from, **)
        end

        def unreadable_tree
          Lain::Telemetry::CapabilityDegraded.new(capability: :earlier_draft, requirer: self.class.name,
                                                  provider: "a platform without /proc/self/fd")
        end

        # What the red step is told of the test_engineer that stopped: its record, and a way to ask for the file it
        # left uncommitted at the target. The reader runs only when the red step generates tests afresh, so that is
        # when a platform that cannot look is noted: once, in the journal, and nowhere else the human would see it.
        def earlier_test_work(attempts, worker_env)
          { previous: attempts.of(TEST_ROLE), draft: draft_reader(worker_env) }
        end

        def draft_reader(worker_env)
          noted = false
          lambda do |target|
            found = @aside.earlier_draft(worker_env.cwd, target)
            if found.equal?(Lain::Isolation::Worktree::Draft::UNAVAILABLE) && !noted
              noted = true
              @journal << unreadable_tree
            end
            found
          end
        end

        def brief(view, cut, red, kept, earlier, previous:)
          ruling = @ruling.call(view.issue.id, shas: anchored(earlier))
          Brief.new(renderer: @renderer, slug: @slug, view:, cut:, tests: red, earlier: kept, ruling:, previous:,
                    commits: commits_over(cut)).to_s
        end

        def commits_over(cut)
          return [] unless cut.reused? # a fresh cut has no commits of its own, so spare the subprocess

          # The user's own config may show every signature, and only NUL is a byte no subject can hold.
          log = Utf8.legible(checkout(@repo_root).out("log", "--no-show-signature", "--reverse",
                                                      "--format=%x00%h%x00%s", "--shortstat",
                                                      "#{cut.from}..#{cut.stood_at}"))
          log.split("\x00").drop(1).each_slice(2).map do |sha, rest|
            subject, stat = rest.to_s.split("\n", 2)
            Commit.new(sha:, subject: subject.to_s, stat: stat.to_s.strip)
          end
        end

        def anchored(lanes)
          git = checkout(@repo_root)
          refs = lanes.flat_map { [Lain::Isolation::Worktree::Handback::Naming.new(_1).ref, Lain::Epic::SpikeSplit.anchor(_1)] }
          refs.filter_map { git.target(_1) }
        end
      end
    end
  end
end
