# frozen_string_literal: true

require "async"

# An actor that settled, as the loop sees one: it is only ever asked for
# identity, because the loop retires it through the supervisor.
class RunSpecActor
  def initialize(id) = @id = id
  attr_reader :id
end

# The registry row a retirement is taken on, and the report it answers. The
# report's `sha` is what the loop judges by -- never its kind.
class RunSpecSupervisor
  Row = Data.define(:actor, :cause) do
    def initialize(actor:, cause: nil) = super

    def exceeded = nil
  end

  # `live` is shared with the actors fake: an actor is live from its launch
  # until the retirement that ends it, so counting it in one object and
  # discounting it in the other is what makes the width bound observable.
  def initialize(reports, live, raising: [], log: [], causes: {})
    @reports = reports
    @causes = causes
    @live = live
    @raising = raising
    @log = log
    @rows = []
    @retired = []
  end

  attr_reader :retired

  def adopt(row) = @rows << row.with(cause: @causes[row.actor.id])

  def find(&block) = @rows.find(&block)

  # Nothing launching: every row is an issue the loop carries and stops by hand.
  def live = []

  def retire(row)
    @retired << row.actor.id
    # Shared with the grading seam's own log, so "graded BEFORE retired" is an
    # ordering fact rather than two counts that happen to agree.
    @log << [:retired, row.actor.id]
    @live[:now] -= 1
    raise Lain::Error, "the supervisor refused to retire #{row.actor.id}" if @raising.include?(row.actor.id)

    @reports.fetch(row.actor.id)
  end
end

# Launches an actor per issue, recording how many were live at each launch so
# the width bound is observable rather than inferred.
class RunSpecActors
  Launch = Data.define(:actor, :worker_id, :branch, :tests)

  def initialize(supervisor, live, refusals: {}, actor: RunSpecActor)
    @supervisor = supervisor
    @live = live
    @refusals = refusals
    @actor = actor
    @launched = []
    @concurrency = []
  end

  attr_reader :launched, :concurrency

  def call(issue_id, subject:, level: nil, acceptance: nil, attempt: 1) # rubocop:disable Lint/UnusedMethodArgument
    raise @refusals.fetch(issue_id) if @refusals.key?(issue_id)

    @launched << [issue_id, attempt]
    @live[:now] += 1
    @concurrency << @live[:now]
    actor = @actor.new(issue_id)
    @supervisor.adopt(RunSpecSupervisor::Row.new(actor:))
    Launch.new(actor:, worker_id: "issue.demo.#{issue_id}.#{attempt}", branch: "lain/issue/demo/#{issue_id}",
               tests: Lain::CLI::EpicDriver::IssueTests::Red.new(record: nil, run: nil, sha: "red-#{issue_id}"))
  end
end

# The issue's implementation gate. It answers the gate's view after the
# decision it journals, folded by the real Signoff, which is all the loop asks of it.
class RunSpecGate
  VERDICTS = { parked: Lain::Epic::GateDecision::Deferred, held: Lain::Approval::Verdict::Hold,
               denied: Lain::Approval::Verdict::Deny }.freeze

  def initialize(parked: [], held: [], denied: [], raising: [], delay: nil)
    @answers = { parked:, held:, denied: }
    @raising = raising
    @delay = delay
    @asked = []
  end

  attr_reader :asked

  def call(issue_id, sha:, **)
    @asked << [issue_id, sha]
    sleep(@delay) unless @delay.nil?
    raise Lain::Error, "#{issue_id}'s gate could not be asked" if @raising.include?(issue_id)

    answered(issue_id, sha)
  end

  def reread(shas_by_issue) = shas_by_issue.to_h { |issue_id, sha| [issue_id, answered(issue_id, sha)] }

  def answered(issue_id, sha)
    answer = @answers.find { |_, ids| ids.include?(issue_id) }&.first
    self.class.view(issue_id, sha, VERDICTS.fetch(answer, Lain::Approval::Verdict::Approve).new)
  end

  def address(issue_id, sha) = self.class.address(issue_id, sha)

  def self.reread(shas_by_issue) = shas_by_issue.to_h { |issue_id, sha| [issue_id, view(issue_id, sha)] }

  def self.address(issue_id, sha) = Lain::Epic::Submission.implementation(slug: "demo", issue_id:, digest: sha).digest

  def self.view(issue_id, sha, verdict = Lain::Approval::Verdict::Approve.new)
    decision = Lain::Epic::GateDecision.new(artifact_digest: address(issue_id, sha), epic_slug: "demo",
                                            stage: "implementation", verdict:, answered_by: "human",
                                            policy: "hands_off", latency: 0.0, issue_id:)
    partition = Lain::Epic::SignoffQueue::Partition.new(epic_slug: "demo", stage: "implementation", issue_id:)
    Lain::Epic::Signoff.unit.step(decision).view(partition, current: address(issue_id, sha))
  end
end

# The landing queue, as the loop drives it. `done` is the queue's own answer
# about whether the work actually reached the branch, and the loop must honour
# it rather than assuming a call that returned is a landing.
class RunSpecLanding
  Landed = Data.define(:issue_id, :sha, :report, :done)

  def initialize(statuses, done: true, raising: [], kind: :merged, detail: "")
    @statuses = statuses
    @done = done
    @raising = raising
    @kind = kind
    @detail = detail
    @landed = []
  end

  attr_reader :landed

  def call(issue_id, sha:, ref:)
    raise Lain::Error, "the landing queue refused #{issue_id}" if @raising.include?(issue_id)

    @landed << [issue_id, sha]
    @statuses[issue_id] = "done" if @done
    report = Lain::Isolation::WorkerHandoff::Report.new(kind: @kind, ref:, sha:, detail: @detail)
    [Landed.new(issue_id:, sha:, report:, done: @done)]
  end
end

# A landing that refuses, with the refusal the real queue would raise.
class RunSpecRefusingLanding
  def initialize(error) = @error = error

  def call(issue_id, sha:, ref:) = raise(@error) # rubocop:disable Lint/UnusedMethodArgument
end

# An actor still mid-turn: it settles only once something stops it.
class RunSpecWorkingActor
  def initialize(id)
    @id = id
    @stopped = false
  end

  attr_reader :id

  def stop = @stopped = true

  def stopped? = @stopped
end

# A supervisor whose retirement awaits the actor's turn, as the real one does,
# and anchors it as it stood once a stop ends that turn. `retiring` says a
# retirement is waiting, which is when a human's stop arrives mid-turn.
class RunSpecMidTurnSupervisor < RunSpecSupervisor
  def retire(row)
    @retiring = true
    awaited(row.actor)
    super
  end

  def retiring? = @retiring == true

  private

  def awaited(actor)
    500.times do
      return if actor.stopped?

      sleep 0.01
    end
    raise "#{actor.id} was never stopped"
  end
end

# The epic's loop, over doubled collaborators: fold the epic, launch an issue
# actor per runnable issue up to a width, retire each as it settles, put the
# commit retirement anchored through that issue's implementation gate, and land
# it through the queue -- which is the only thing that merges.
#
# Every collaborator here is a fake and no git runs: what these examples are
# about is the ORDER and the REFUSALS, which is the whole of this object. The
# end-to-end run over a real repository is the seam spec beside it.
RSpec.describe Lain::CLI::EpicDriver::Run do
  # A real Progress over a real Graph, rebuilt per fold from the statuses the
  # fakes mutate: doubling the fold would let the loop's dependency rule pass
  # against an answer no epic could give.
  def progress_over(issues, statuses)
    lambda do
      graph = Lain::Epic::Graph.new(issues: issues.map { |issue| issue.with_status(statuses.fetch(issue.id)) })
      Lain::Epic::Progress.new(graph:, stage: Lain::Epic::Stage.new("implementation"), epic_slug: "demo", parked: [])
    end
  end

  def issue(id, blocks: [])
    Lain::Epic::Issue.new(id:, title: "the #{id} issue", blocks:,
                          criteria: "```gherkin\nScenario: s\n  Given g\n  When w\n  Then t\n```\n")
  end

  def anchored(sha) = Lain::Isolation::WorkerHandoff::Report.new(kind: :declined, ref: "refs/lain/worker/#{sha}", sha:)

  def plans = ->(_id) { Lain::CLI::EpicDriver::PlanSubject.new(subject: "app/models/order.rb") }

  # The REAL implementation gate over a real asker, which is what makes the
  # outstanding-set rule observable from up here.
  def gate_over(asker, timeout: 30)
    gate = Lain::Epic::Gate.new(journal: Lain::Journal.new(io: StringIO.new), timeout:)
    lambda do |issue_id, sha:, tests: nil|
      gate.call(Lain::Epic::Submission.implementation(slug: "demo", issue_id:, digest: sha, tests:),
                asker:, stage: "implementation", epic_slug: "demo", issue_id:)
    end
  end

  # A plan reader that refuses the issues named, the way reading a plan does.
  def plans_refusing(refusals)
    lambda do |id|
      raise refusals.fetch(id) if refusals.key?(id)

      plans.call(id)
    end
  end

  # The loop, assembled over the fakes an example set up.
  def reasking(gate) = ->(shas) { shas.to_h { |issue_id, sha| [issue_id, gate.call(issue_id, sha:)] } }

  def run_over(issues:, statuses:, reports:, landing: nil, gate: RunSpecGate.new, refusals: {}, retiring: [],
               width: 2, budget: nil, attempts: nil, grading: nil, log: [], red_only: nil, subjects: plans,
               qa_gate: nil, tip_tests: nil, interrupt: nil, causes: {}, reread: nil, split: nil)
    live = { now: 0 }
    supervisor = RunSpecSupervisor.new(reports, live, raising: retiring, log:, causes:)
    actors = RunSpecActors.new(supervisor, live, refusals:)
    settled = landing || RunSpecLanding.new(statuses)
    reread ||= gate.respond_to?(:reread) ? gate.method(:reread) : reasking(gate)
    run = described_class.new(slug: "demo", progress: progress_over(issues, statuses), plans: subjects, actors:,
                              supervisor:, gate:, reread:,
                              landing: settled, width:, budget:,
                              red_only: red_only || described_class::Identical,
                              **(attempts ? { attempts: } : {}), **(grading ? { grading: } : {}),
                              **(qa_gate ? { qa_gate: } : {}), **(tip_tests ? { tip_tests: } : {}),
                              **(interrupt ? { interrupt: } : {}), **(split ? { split: } : {}))
    [run, actors, settled, supervisor]
  end

  describe "dependency order" do
    # a blocks b, and BOTH plans are approved, so both issues are in flight from
    # the start. b is not runnable until a's commit has landed and the fold
    # reports it done. The loop refolds after each landing, which is the whole
    # mechanism: nothing else makes b start.
    it "lands a before b's actor launches, and both end done" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      issues = [issue("a", blocks: ["b"]), issue("b")]
      run, actors, landing = run_over(issues:, statuses:,
                                      reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") })

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(landing.landed).to eq([%w[a sha-a], %w[b sha-b]])
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(statuses.values).to all(eq("done"))
    end

    it "never launches an issue whose blocker is abandoned" do
      statuses = { "a" => "abandoned", "b" => "in_flight" }
      run, actors = run_over(issues: [issue("a", blocks: ["b"]), issue("b")], statuses:, reports: {})

      run.call

      expect(actors.launched).to be_empty
    end
  end

  describe "width" do
    it "bounds how many actors are live at once" do
      statuses = %w[a b c].to_h { |id| [id, "in_flight"] }
      reports = %w[a b c].to_h { |id| [id, anchored("sha-#{id}")] }
      run, actors = run_over(issues: %w[a b c].map { |id| issue(id) }, statuses:, reports:, width: 2)

      run.call

      expect(actors.concurrency.max).to eq(2)
      expect(actors.launched.map(&:first)).to contain_exactly("a", "b", "c")
    end

    # THE THREE ANSWERS, in the one order that makes sense: what a human typed
    # wins, then what the project configured, and only when neither spoke does
    # where the models run decide.
    describe ".width_for" do
      it "carries fewer issues against a local endpoint than against a hosted one" do
        local = described_class.width_for(endpoint: "http://localhost:11434")
        hosted = described_class.width_for(endpoint: "https://api.anthropic.com")

        expect(local).to be < hosted
      end

      it "takes a typed width over a configured one" do
        expect(described_class.width_for(typed: 3, configured: 1)).to eq(3)
      end

      it "takes a typed width over what a local endpoint would derive" do
        expect(described_class.width_for(typed: 3, endpoint: "http://localhost:11434")).to eq(3)
      end

      it "takes a configured width over what a local endpoint would derive" do
        expect(described_class.width_for(configured: 4, endpoint: "http://localhost:11434")).to eq(4)
      end

      # An endpoint NOBODY NAMED reads as hosted. The locality predicate answers
      # otherwise -- an empty base is a filesystem path to it, which is right for
      # a unix socket -- and a false local here would serialise a hosted run at
      # one issue for a reason no reader could find.
      it "derives the hosted width when nobody said where the models run" do
        expect(described_class.width_for).to eq(described_class::WIDTH)
      end

      %w[http://127.0.0.1:11434 http://[::1]:11434 http://LocalHost:11434/ unix:///var/run/ollama.sock]
        .each do |endpoint|
        it "derives the local width for #{endpoint}" do
          expect(described_class.width_for(endpoint:)).to eq(described_class::LOCAL_WIDTH)
        end
      end

      it "derives the hosted width for a hostname that merely looks nearby" do
        expect(described_class.width_for(endpoint: "http://myollama:11434")).to eq(described_class::WIDTH)
      end

      # THE SINGLE DECISION POINT HAS TO REFUSE. Both other answers to "is that
      # a width" already do -- {Config::Epics.width!} and
      # {Provider::Admission.declared_width} -- and a zero arriving here is the
      # failure `width!`'s own comment describes: {Bounds} guards nothing and
      # `room?` compares the live count against it, so the loop launches nothing
      # and reports nothing wrong.
      where(:bad) { [[0], [-1], ["2"], [2.5], [true], [[]], [Float::INFINITY]] }
      with_them do
        it "refuses it as a configured width" do
          expect { described_class.width_for(configured: bad) }
            .to raise_error(Lain::Config::Refusal, /is not a whole number of issues above zero/)
        end

        it "refuses it as a typed width" do
          expect { described_class.width_for(typed: bad) }
            .to raise_error(Lain::Config::Refusal, /is not a whole number of issues above zero/)
        end
      end

      # The refusal is the config's own, so a width is one rule with one
      # wording wherever it arrives from.
      it "refuses through the check the config table uses, not one of its own" do
        expect { described_class.width_for(typed: 0) }
          .to raise_error(Lain::Config::Refusal, /`epics` width 0 /)
      end
    end
  end

  # ONE WRITER FOR pending -> in_flight, and it is the plan approval
  # ({Epic::InFlight}), never this loop. A pending issue is one whose plan has
  # not been approved yet, and the landing would refuse it anyway, so it is
  # reported for the human to plan rather than launched.
  describe "an issue that is still pending" do
    it "is reported as waiting on its plan, and no actor launches for it" do
      statuses = { "a" => "in_flight", "c" => "pending" }
      run, actors, landing = run_over(issues: [issue("a"), issue("c")], statuses:,
                                      reports: { "a" => anchored("sha-a") })

      result = run.call

      expect(actors.launched.map(&:first)).to eq(["a"])
      expect(landing.landed).to eq([%w[a sha-a]])
      expect(result.reported.map(&:issue_id)).to eq(["c"])
      expect(result.reported.first.reason).to include("issue_plan")
    end
  end

  describe "an issue whose plan is not approved" do
    it "is reported as waiting on its plan, and no actor launches for it" do
      statuses = { "a" => "in_flight", "c" => "in_flight" }
      refusal = Lain::CLI::EpicSubmit::PlanNotApproved.new(%(issue "c"'s issue_plan carries no approval))
      run, actors = run_over(issues: [issue("a"), issue("c")], statuses:,
                             reports: { "a" => anchored("sha-a") }, refusals: { "c" => refusal })

      result = run.call

      expect(actors.launched.map(&:first)).to eq(["a"])
      expect(result.reported.map(&:issue_id)).to eq(["c"])
      expect(result.reported.first.reason).to include("issue_plan")
    end
  end

  # A refused launch takes no room, so the fill offers the next startable issue
  # in its place: a run whose every launch in one fill refused would otherwise
  # have nothing live to settle, and stop with approved issues never mentioned.
  describe "a refused launch" do
    def no_subject = Lain::Error.new("the plan for a declares no test subject")

    it "reports the refused issue and launches the next one" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      run, actors, landing = run_over(issues: [issue("a"), issue("b")], statuses:,
                                      reports: { "b" => anchored("sha-b") }, width: 1,
                                      subjects: plans_refusing("a" => no_subject))

      result = run.call

      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("declares no test subject")
      expect(actors.launched.map(&:first)).to eq(["b"])
      expect(landing.landed).to eq([%w[b sha-b]])
    end

    # Three issues survive the refusals at width 2, so a fill that stopped
    # counting room would have all three live at once.
    it "keeps refilling past several refusals without ever exceeding the width" do
      ids = %w[a b c d e f]
      statuses = ids.to_h { |id| [id, "in_flight"] }
      reports = ids.to_h { |id| [id, anchored("sha-#{id}")] }
      refusals = %w[a b d].to_h { |id| [id, Lain::Error.new("the plan for #{id} declares no test subject")] }
      run, actors = run_over(issues: ids.map { |id| issue(id) }, statuses:, reports:, width: 2,
                             subjects: plans_refusing(refusals))

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[c e f])
      expect(actors.concurrency.max).to eq(2)
      expect(result.reported.map(&:issue_id)).to contain_exactly("a", "b", "d")
      expect(result.landed.map(&:issue_id)).to contain_exactly("c", "e", "f")
    end

    # The refill offers only what the fold calls startable: approving the plan
    # is the one writer of pending -> in_flight, never this loop.
    it "never starts a pending issue in a refused one's place" do
      statuses = { "a" => "in_flight", "c" => "pending" }
      run, actors = run_over(issues: [issue("a"), issue("c")], statuses:, reports: {}, width: 1,
                             subjects: plans_refusing("a" => no_subject))

      result = run.call

      expect(actors.launched).to be_empty
      expect(result.reported.map(&:issue_id)).to contain_exactly("a", "c")
    end
  end

  # A journal the loop cannot read is nobody's issue in particular: every
  # plan read would meet the same damage, so it ends the run rather than being
  # reported once per issue.
  describe "a sign-off journal that cannot be read" do
    [Lain::Journal::SessionJournals::Unreadable.new("the session journal x.ndjson is damaged at line 1"),
     Lain::Epic::SignoffQueue::UnreadableRecord.new("the gate_decision record cannot be read")].each do |torn|
      it "refuses the whole run over #{torn.class.name.split("::").last}, and launches nothing" do
        statuses = { "a" => "in_flight", "b" => "in_flight" }
        run, actors = run_over(issues: [issue("a"), issue("b")], statuses:, reports: {}, width: 1,
                               subjects: plans_refusing("a" => torn))

        expect { run.call }.to raise_error(torn.class, torn.message)
        expect(actors.launched).to be_empty
      end
    end

    # A Result that already carries a landing survives whatever comes after it:
    # the work is on the branch, so the reply has to say so, and the damage
    # ends the run in words instead.
    def torn_record = Lain::Epic::SignoffQueue::UnreadableRecord.new("the gate_decision record cannot be read")

    it "declares both damaged-journal refusals by one marker" do
      expect([Lain::Journal::SessionJournals::Unreadable, Lain::Epic::SignoffQueue::UnreadableRecord])
        .to all(be < Lain::JournalUnreadable)
    end

    # The same damage is the run's wherever it is met: the plan read, the gate
    # and the landing each fold the same journals.
    def reading_b_torn(gate: RunSpecGate.new, landing: nil)
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      run_over(issues: [issue("a", blocks: ["b"]), issue("b")], statuses:, width: 1, gate:,
               reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") },
               landing: landing&.call(RunSpecLanding.new(statuses)))
    end

    def gate_torn_for(id)
      ->(issue_id, sha:, **) { issue_id == id ? raise(torn_record) : RunSpecGate.view(issue_id, sha) }
    end

    it "ends the run in words, keeping what already landed, when a later gate meets it" do
      run, _actors, landing = reading_b_torn(gate: gate_torn_for("b"))

      result = run.call

      expect(landing.landed).to eq([%w[a sha-a]])
      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.stopped).to include("the gate_decision record cannot be read")
    end

    it "ends the run in words, keeping what already landed, when a later landing meets it" do
      torn = lambda do |real|
        lambda do |issue_id, sha:, ref:|
          issue_id == "b" ? raise(torn_record) : real.call(issue_id, sha:, ref:)
        end
      end
      run, = reading_b_torn(landing: torn)

      result = run.call

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.reported.first.reason).not_to include("--resume")
      expect(result.stopped).to include("the gate_decision record cannot be read")
    end

    # The landing reads the session journals before it merges, so a damaged
    # one met there is a refusal: nothing was merged, and there is nothing to resume.
    it "reports an unreadable session journal met at a later landing as refused, never as a resume" do
      torn = Lain::Journal::SessionJournals::Unreadable.new("the session journal x.ndjson is damaged at line 1")
      tearing = lambda do |real|
        lambda do |issue_id, sha:, ref:|
          issue_id == "b" ? raise(torn) : real.call(issue_id, sha:, ref:)
        end
      end
      run, = reading_b_torn(landing: tearing)

      result = run.call

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.reported.first.reason).to include("damaged at line 1")
      expect(result.reported.first.reason).not_to include("--resume")
      expect(result.stopped).to include("damaged at line 1")
    end

    it "still refuses the whole run when a gate meets it before anything landed" do
      run, = reading_b_torn(gate: gate_torn_for("a"))

      expect { run.call }.to raise_error(Lain::Epic::SignoffQueue::UnreadableRecord)
    end

    it "ends the run in words, keeping what already landed, when a later plan read meets it" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      run, actors, landing = run_over(issues: [issue("a", blocks: ["b"]), issue("b")], statuses:,
                                      reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") }, width: 1,
                                      subjects: plans_refusing("b" => torn_record))

      result = run.call

      expect(landing.landed).to eq([%w[a sha-a]])
      expect(actors.launched.map(&:first)).to eq(["a"])
      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.stopped).to include("the gate_decision record cannot be read")
      expect(result.to_s).to include("landed a at sha-a", "the gate_decision record cannot be read")
    end

    # At width 2 a sibling is still working when the refill meets the damage:
    # it is reported as left where it stood, never silently dropped.
    it "strands a sibling still live, reports it, and keeps the landing" do
      statuses = { "a" => "in_flight", "b" => "in_flight", "c" => "in_flight" }
      run, actors, landing, supervisor = run_over(issues: [issue("a"), issue("b"), issue("c")], statuses:,
                                                  reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") },
                                                  width: 2, subjects: plans_refusing("c" => torn_record))

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(landing.landed).to eq([%w[a sha-a]])
      expect(supervisor.retired).to eq(["a"])
      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.reported.map { |entry| [entry.issue_id, entry.reason] }).to eq([["b", described_class::UNSETTLED]])
      expect(result.stopped).to start_with("the run stopped because a session journal could not be read")
      expect(result).to be_deeply_frozen
    end

    it "ends the run in words, keeping what already landed, when a later fold meets it" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      folds = progress_over([issue("a"), issue("b")], statuses)
      torn = Lain::Journal::SessionJournals::Unreadable.new("the session journal x.ndjson is damaged at line 9")
      live = { now: 0 }
      supervisor = RunSpecSupervisor.new({ "a" => anchored("sha-a") }, live)
      run = described_class.new(slug: "demo", progress: lambda {
        statuses.value?("done") ? raise(torn) : folds.call
      }, plans:,
                                actors: RunSpecActors.new(supervisor, live), supervisor:, gate: RunSpecGate.new,
                                landing: RunSpecLanding.new(statuses), width: 1, red_only: described_class::Identical,
                                reread: RunSpecGate.method(:reread))

      result = run.call

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.stopped).to include("damaged at line 9")
    end
  end

  describe "the gate" do
    it "refuses to be built without a way to reread its gates" do
      expect do
        described_class.new(slug: "demo", progress: -> {}, plans:, actors: nil, supervisor: nil, gate: nil,
                            landing: nil, red_only: described_class::Identical, width: 1)
      end.to raise_error(ArgumentError, /reread/)
    end

    def unopened = Lain::CLI::EpicDriver::RunSummary::Unopened

    it "lands nothing for an issue whose implementation gate parked" do
      statuses = { "a" => "in_flight" }
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") },
                                       gate: RunSpecGate.new(parked: ["a"]))

      result = run.call

      expect(landing.landed).to be_empty
      expect(result.landed).to be_empty
      expect(result.reported.first.reason).to include("implementation gate")
      expect(statuses.fetch("a")).to eq("in_flight")
    end

    it "says a denied gate was denied, and does not send the human to the queue" do
      statuses = { "a" => "in_flight" }
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") },
                                       gate: RunSpecGate.new(denied: ["a"]))

      reason = run.call.reported.first.reason

      expect(reason).to eq(format(unopened::GATE_DENIED, sha: "sha-a"))
      expect(landing.landed).to be_empty
    end

    it "says a held gate was held, with how to answer it" do
      statuses = { "a" => "in_flight" }
      gate = RunSpecGate.new(held: ["a"])
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") }, gate:)

      reason = run.call.reported.first.reason

      address = gate.address("a", "sha-a")
      expect(reason).to eq(format(unopened::GATE_HELD, sha: "sha-a", digest: address))
      expect(reason).to include("lain epic approve #{address}")
      expect(landing.landed).to be_empty
    end

    it "reports denied from the driver's gate, read off the journaled decision" do
      statuses = { "a" => "in_flight" }
      records = []
      submit = Object.new
      submit.define_singleton_method(:submit) do |_stage, slug, issue:, digest:, **|
        address = Lain::Epic::Submission.implementation(slug:, issue_id: issue, digest:).digest
        records << Lain::Epic::GateDecision.new(artifact_digest: address, epic_slug: slug, stage: "implementation",
                                                verdict: Lain::Approval::Verdict::Deny.new(note: "wrong table"),
                                                answered_by: "human", policy: "hands_off", latency: 0.0,
                                                issue_id: issue).to_journal
      end
      gate = Lain::CLI::EpicDriver::Factory::Gate.new(submit:, slug: "demo", journals: -> { records })
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") }, gate:)

      reason = run.call.reported.first.reason

      expect(reason).to eq("#{format(unopened::GATE_DENIED, sha: "sha-a")}: wrong table")
      expect(landing.landed).to be_empty
    end

    it "keeps what landed when the end of run reread meets an unreadable journal" do
      torn = Class.new(Lain::Error) { include Lain::JournalUnreadable }.new("torn line 3")
      run, = run_over(issues: [issue("a"), issue("b")], statuses: { "a" => "in_flight", "b" => "in_flight" },
                      reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") }, width: 1,
                      gate: RunSpecGate.new(held: %w[b]), reread: ->(_shas) { raise torn })

      result = run.call

      expect(result.landed.map(&:issue_id)).to eq(%w[a])
      expect(result.reported.first.reason).to include("held")
    end

    it "keeps a held gate's reason when the end of run reread raises" do
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") },
                      width: 1, gate: RunSpecGate.new(held: %w[a]), reread: ->(_shas) { raise Lain::Error, "boom" })

      expect(run.call.reported.first.reason).to include("held")
    end

    it "folds the journal once for every gate it rereads" do
      folds = 0
      submit = Object.new
      submit.define_singleton_method(:submit) { |*, **| nil }
      gate = Lain::CLI::EpicDriver::Factory::Gate.new(submit:, slug: "demo", journals: -> { (folds += 1) && [] })

      gate.reread({ "a" => "sha-a", "b" => "sha-b" })

      expect(folds).to eq(1)
    end

    it "reports a gate denied from the CLI after it was held as denied, with the reason's first line" do
      records = []
      denial = "wrong table\nsecond line"
      decision = lambda do |issue, verdict|
        address = Lain::Epic::Submission.implementation(slug: "demo", issue_id: issue, digest: "sha-#{issue}").digest
        Lain::Epic::GateDecision.new(artifact_digest: address, epic_slug: "demo", stage: "implementation",
                                     verdict:, answered_by: "human", policy: "hands_off", latency: 0.0,
                                     issue_id: issue).to_journal
      end
      submit = Object.new
      submit.define_singleton_method(:submit) do |_stage, _slug, issue:, **|
        verdict = issue == "a" ? Lain::Approval::Verdict::Hold.new : Lain::Approval::Verdict::Deny.new(note: denial)
        records << decision.call("a", verdict)
      end
      gate = Lain::CLI::EpicDriver::Factory::Gate.new(submit:, slug: "demo", journals: -> { records })
      run, = run_over(issues: [issue("a"), issue("b")], statuses: { "a" => "in_flight", "b" => "in_flight" },
                      reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") }, width: 1, gate:,
                      reread: gate.method(:reread))

      reason = run.call.reported.find { |entry| entry.issue_id == "a" }.reason

      expect(reason).to eq("#{format(unopened::GATE_DENIED, sha: "sha-a")}: wrong table")
    end

    def silent_gate(records)
      submit = Object.new
      submit.define_singleton_method(:submit) { |*, **| nil }
      Lain::CLI::EpicDriver::Factory::Gate.new(submit:, slug: "demo", journals: -> { records })
    end

    it "says a gate nobody decided has no decision, and how to submit it again" do
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") }, gate: silent_gate([]))

      reason = run.call.reported.first.reason

      expect(reason).to include("no decision on sha-a", "lain epic submit implementation demo --issue a --digest sha-a")
      expect(reason).not_to include("open")
      expect(landing.landed).to be_empty
    end

    it "does not call a commit nobody decided denied, when an older commit was denied" do
      older = Lain::Epic::GateDecision.new(artifact_digest: RunSpecGate.address("a", "sha-0"), epic_slug: "demo",
                                           stage: "implementation", verdict: Lain::Approval::Verdict::Deny.new,
                                           answered_by: "human", policy: "hands_off", latency: 0.0, issue_id: "a")
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                      reports: { "a" => anchored("sha-a") }, gate: silent_gate([older.to_journal]))

      reason = run.call.reported.first.reason

      expect(reason).to include("no decision on sha-a")
      expect(reason).not_to include("denied")
    end

    it "says a gate approved at an older commit was approved at other bytes, as epic status does" do
      older = Lain::Epic::GateDecision.new(artifact_digest: RunSpecGate.address("a", "sha-0"), epic_slug: "demo",
                                           stage: "implementation", verdict: Lain::Approval::Verdict::Approve.new,
                                           answered_by: "human", policy: "hands_off", latency: 0.0, issue_id: "a")
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") }, gate: silent_gate([older.to_journal]))

      reason = run.call.reported.first.reason

      expect(reason).to include("was approved at other bytes and must be submitted again", "sha-a")
      expect(reason).not_to include("edited")
      expect(landing.landed).to be_empty
    end
  end

  # A caller building the loop directly must choose how "committed no work"
  # is judged: SHA equality is blind to a rebase, so it is never implied.
  it "requires a red-step judge, rather than defaulting to comparing SHAs" do
    expect do
      described_class.new(slug: "demo", progress: -> {}, plans:, actors: nil, supervisor: nil, gate: nil, landing: nil)
    end
      .to raise_error(ArgumentError, /red_only/)
  end

  describe "an actor that failed its turn" do
    let(:cause) { "stopped by the provider's usage limit; resets at 2026-01-01T00:00:00Z" }

    def stopped_run(gate: RunSpecGate.new, landing: nil)
      stopped = Lain::Isolation::WorkerHandoff::Report.new(kind: :declined, ref: "refs/lain/worker/sha-a", sha: "sha-a")
      run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => stopped }, gate:, landing:,
               causes: { "a" => cause })
    end

    it "names the cause instead of saying it settled having committed nothing" do
      failed = Lain::Isolation::WorkerHandoff::Report.new(kind: :nothing_to_do, ref: nil, sha: nil)
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => failed },
                      causes: { "a" => cause })

      reason = run.call.reported.first.reason

      expect(reason).to eq("its actor failed before committing anything, so there was no implementation to submit " \
                           "(its actor failed: #{cause})")
    end

    it "carries the cause on the landed entry and reports nothing" do
      gate = RunSpecGate.new
      run, = stopped_run(gate:)

      result = run.call

      expect(gate.asked).not_to be_empty
      expect(result.landed.map(&:note)).to eq([cause])
      expect(result.reported).to be_empty
    end

    it "reads as landed with its cause, and counts the issue as landed alone in the footer" do
      run, = stopped_run

      expect(run.call.to_s.lines.map(&:chomp)).to eq(["landed a at sha-a (its actor failed: #{cause})",
                                                      "1 landed, 0 left for you"])
    end

    it "carries the cause on the one reported entry of a denied gate" do
      run, = stopped_run(gate: RunSpecGate.new(denied: ["a"]))

      result = run.call

      expect(result.reported.map(&:reason)).to match([a_string_including(cause)])
      expect(result.landed).to be_empty
    end

    it "carries the cause on the one reported entry of a parked gate" do
      run, = stopped_run(gate: RunSpecGate.new(parked: ["a"]))

      expect(run.call.reported.map(&:reason)).to match([a_string_including(cause)])
    end

    it "adds nothing to an actor that settled" do
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") })

      result = run.call

      expect(result.reported).to be_empty
      expect(result.landed.map(&:note)).to eq([""])
    end
  end

  describe "a settled actor that committed nothing" do
    it "is reported and its issue stops, with nothing submitted and nothing landed" do
      statuses = { "a" => "in_flight" }
      empty = Lain::Isolation::WorkerHandoff::Report.new(kind: :nothing_to_do, ref: nil, sha: nil)
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => empty })

      result = run.call

      expect(landing.landed).to be_empty
      expect(result.reported.first.issue_id).to eq("a")
      expect(result.reported.first.reason).to include("committed nothing")
    end

    # Retirement anchors whatever the branch holds, and an actor that made no
    # commit of its own leaves the red step's commit there. Gating that would
    # ask a human to approve an implementation made of failing tests.
    it "reports an issue whose only commit is its red step's as having committed no work, and opens no gate" do
      statuses = { "a" => "in_flight" }
      gate = RunSpecGate.new
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("red-a") }, gate:)

      result = run.call

      expect(gate.asked).to be_empty
      expect(landing.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("committed no work", "red-a")
      expect(statuses.fetch("a")).to eq("in_flight")
    end

    # Whether a retired tip carries anything past the red commit is a question
    # about content, which the loop asks and does not answer itself.
    it "asks its red-step judge about the tip it retired, and opens no gate when the judge finds only red" do
      statuses = { "a" => "in_flight" }
      gate = RunSpecGate.new
      asked = []
      red_only = lambda do |red, tip|
        asked << [red, tip]
        tip == "rebased-red-a"
      end
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("rebased-red-a") },
                                       gate:, red_only:)

      result = run.call

      expect(asked).to eq([%w[red-a rebased-red-a]])
      expect(gate.asked).to be_empty
      expect(landing.landed).to be_empty
      expect(result.reported.first.reason).to include("committed no work")
    end

    it "reports a retirement the standing anchor refused, and stops that issue" do
      statuses = { "a" => "in_flight" }
      refused = Lain::Isolation::WorkerHandoff::Report.new(kind: :failed, ref: nil, sha: nil,
                                                           detail: "already anchors work")
      run, _actors, landing = run_over(issues: [issue("a")], statuses:, reports: { "a" => refused })

      result = run.call

      expect(landing.landed).to be_empty
      expect(result.reported.first.issue_id).to eq("a")
    end
  end

  # ONE ISSUE'S REFUSAL STOPS THAT ISSUE, NEVER THE RUN. Everything after the
  # launch -- the retirement, the gate, the landing -- can refuse, and the
  # Result has to survive every one of them carrying whatever already landed.
  describe "a refusal on the settle side" do
    it "keeps the run going and keeps what already landed when the landing queue refuses" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "a" => anchored("sha-a"), "b" => anchored("sha-b") }
      landing = RunSpecLanding.new(statuses, raising: ["a"])
      run, actors = run_over(issues: [issue("a"), issue("b")], statuses:, reports:, landing:, width: 1)

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(result.landed.map(&:issue_id)).to eq(["b"])
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.stopped).to be_nil
    end

    it "keeps the run going when the retirement itself refuses" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "b" => anchored("sha-b") }
      run, _actors, landing = run_over(issues: [issue("a"), issue("b")], statuses:, reports:, retiring: ["a"],
                                       width: 1)

      result = run.call

      expect(landing.landed).to eq([%w[b sha-b]])
      expect(result.reported.map(&:issue_id)).to eq(["a"])
    end

    it "keeps the run going when the gate itself refuses" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "a" => anchored("sha-a"), "b" => anchored("sha-b") }
      run, _actors, landing = run_over(issues: [issue("a"), issue("b")], statuses:, reports:, width: 1,
                                       gate: RunSpecGate.new(raising: ["a"]))

      result = run.call

      expect(landing.landed).to eq([%w[b sha-b]])
      expect(result.reported.map(&:issue_id)).to eq(["a"])
    end

    # A crash between the retirement and the landing leaves the work anchored
    # and off the branch, and a rerun cannot finish it -- the anchor stands, so
    # the issue's own retry is refused. The reply has to name the way out.
    it "names `lain epic land --resume` when the work was anchored but never landed" do
      statuses = { "a" => "in_flight" }
      landing = RunSpecLanding.new(statuses, raising: ["a"])
      run, = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") }, landing:)

      result = run.call

      expect(result.reported.first.reason).to include("lain epic land a demo --resume")
    end
  end

  # HONOUR THE QUEUE'S ANSWER. A conflicted landing did not put the work on the
  # branch, so it is not a landing: it must not be counted, must not spend the
  # budget, and must say what actually happened.
  describe "a landing that did not move the work" do
    it "is not counted as landed, and says the conflict stands" do
      statuses = { "a" => "in_flight" }
      landing = RunSpecLanding.new(statuses, done: false, kind: :conflicted,
                                             detail: "the conflict stands; the work waits on its ref")
      run, = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") }, landing:)

      result = run.call

      expect(result.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.to_s).not_to include("landed a")
      expect(statuses.fetch("a")).to eq("in_flight")
    end

    it "does not spend the budget on it" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "a" => anchored("sha-a"), "b" => anchored("sha-b") }
      landing = RunSpecLanding.new(statuses, done: false, kind: :conflicted)
      run, actors = run_over(issues: [issue("a"), issue("b")], statuses:, reports:, landing:, width: 1, budget: 1)

      run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
    end
  end

  describe "the whole-run budget" do
    it "stops the loop cleanly once it is spent, naming the budget" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "a" => anchored("sha-a"), "b" => anchored("sha-b") }
      run, _actors, landing = run_over(issues: [issue("a"), issue("b")], statuses:, reports:, width: 1, budget: 1)

      result = run.call

      expect(landing.landed.size).to eq(1)
      expect(result.stopped).to include("budget")
      expect(result.to_s).to include("budget")
    end
  end

  # A gate or QA pass that already answered keeps its answer, whatever the
  # stop does after: the answer may already be journaled.
  describe described_class::Asking do
    it "keeps an answer that finished before the interrupt was looked at" do
      asking = described_class.new(gate: RunSpecGate.new, interrupt: -> { true })

      expect(Sync { asking.watching { :answered } }).to eq(:answered)
    end

    it "answers stopped for watched work its stop ended" do
      asking = described_class.new(gate: RunSpecGate.new, interrupt: -> { false })

      answer = Sync do |task|
        task.async do
          sleep 0.02
          asking.stop
        end
        asking.watching do
          sleep 5
          :late
        end
      end

      expect(answer).to eq(described_class::STOPPED)
    end
  end

  describe "the interrupt" do
    it "stops between issues when the interrupt says the run is over" do
      statuses = { "a" => "in_flight", "b" => "in_flight" }
      reports = { "a" => anchored("sha-a"), "b" => anchored("sha-b") }
      live = { now: 0 }
      supervisor = RunSpecSupervisor.new(reports, live)
      actors = RunSpecActors.new(supervisor, live)
      landing = RunSpecLanding.new(statuses)
      interrupted = false
      run = described_class.new(slug: "demo", progress: progress_over([issue("a"), issue("b")], statuses),
                                plans:, actors:, supervisor:, gate: RunSpecGate.new, landing:, width: 1,
                                red_only: described_class::Identical, reread: RunSpecGate.method(:reread),
                                interrupt: -> { interrupted })

      allow(landing).to receive(:call).and_wrap_original do |original, *args, **options|
        interrupted = true
        original.call(*args, **options)
      end
      result = run.call

      expect(landing.landed.size).to eq(1)
      expect(result.stopped).to include("interrupt")
    end

    # A Ctrl-C at 3am must not wait out a 300-second gate: the interrupt is
    # checked WHILE the gate waits, not only between issues.
    it "stops during a gate wait rather than waiting it out" do
      statuses = { "a" => "in_flight" }
      live = { now: 0 }
      supervisor = RunSpecSupervisor.new({ "a" => anchored("sha-a") }, live)
      actors = RunSpecActors.new(supervisor, live)
      landing = RunSpecLanding.new(statuses)
      interrupted = false

      elapsed = Sync do |task|
        run = described_class.new(slug: "demo", progress: progress_over([issue("a")], statuses), plans:, actors:,
                                  supervisor:, gate: RunSpecGate.new(delay: 30), landing:, width: 1,
                                  red_only: described_class::Identical, reread: RunSpecGate.method(:reread),
                                  interrupt: -> { interrupted })
        task.async do
          sleep 0.2
          interrupted = true
        end
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @result = run.call
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      expect(elapsed).to be < 10
      expect(landing.landed).to be_empty
      expect(@result.stopped).to include("interrupt")
    end

    # AN INTERRUPTED WAIT STILL WITHDRAWS. Stopping the gate's fiber unwinds it
    # at its await, so a withdrawal that ran only after the answer would never
    # run at all -- and the asker admits ONE outstanding set, so the NEXT run's
    # first gate would be refused as outstanding for the life of that asker.
    # Production is shielded only because the one wired interrupt closes the
    # Repl; the seam is injected, so a bench driving several arms over one asker
    # is exactly where this bites.
    it "leaves the asker free for the next run's first gate" do
      asker = Lain::Tools::AskHuman.new(parent: -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) })
      statuses = { "a" => "in_flight" }
      interrupted = false

      Sync do |task|
        live = { now: 0 }
        supervisor = RunSpecSupervisor.new({ "a" => anchored("sha-a") }, live)
        run = described_class.new(slug: "demo", progress: progress_over([issue("a")], statuses), plans:,
                                  actors: RunSpecActors.new(supervisor, live), supervisor:,
                                  gate: gate_over(asker), landing: RunSpecLanding.new(statuses), width: 1,
                                  red_only: described_class::Identical, reread: RunSpecGate.method(:reread),
                                  interrupt: -> { interrupted })
        task.async do
          sleep 0.2
          interrupted = true
        end
        run.call
      end

      expect(asker).not_to be_pending
      expect { Sync { asker.ask("the next run's first gate?") } }.not_to raise_error
    end
  end

  # The terminal going away is a HUP no ask hears, which the chat's conductor reads as closed.
  describe "a hangup while the run drives" do
    let(:statuses) { { "a" => "in_flight", "b" => "in_flight", "c" => "in_flight" } }
    let(:live) { { now: 0 } }
    let(:chronicle) do
      Class.new do
        def catch_up(_timeline) = self
        def interrupted(**) = self
        def close(**) = self
      end.new
    end
    let(:tty) do
      Class.new do
        def render_warning(_text) = self
        def render_countdown(**) = self
        def stop_countdown = self
        def prompt_drawn? = false
      end.new
    end
    let(:conductor) { Lain::CLI::Conductor.open(tty:, chronicle:, rail: Lain::Frontend::Intake.new) }

    def hangup_run(supervisor, actors, landing, ids: %w[a b c])
      described_class.new(slug: "demo", progress: progress_over(ids.map { issue(_1) }, statuses), plans:, actors:,
                          supervisor:, gate: RunSpecGate.new, landing:, width: 1,
                          red_only: described_class::Identical, reread: RunSpecGate.method(:reread),
                          interrupt: -> { conductor.closed? })
    end

    it "launches nothing after the hangup and says the run was interrupted" do
      reports = %w[a b c].to_h { |id| [id, anchored("sha-#{id}")] }
      supervisor = RunSpecSupervisor.new(reports, live)
      actors = RunSpecActors.new(supervisor, live)
      landing = RunSpecLanding.new(statuses)
      launched_at_hangup = nil
      allow(landing).to receive(:call).and_wrap_original do |original, *args, **options|
        Process.kill("HUP", Process.pid)
        sleep 0.05
        launched_at_hangup = actors.launched.size
        original.call(*args, **options)
      end

      result = conductor.guard { Sync { hangup_run(supervisor, actors, landing).call } }

      expect([launched_at_hangup, actors.launched.size,
              result.stopped]).to match([1, 1, a_string_including("interrupt")])
    end

    it "stops an actor mid-turn at once, so no further model call is made" do
      supervisor = RunSpecMidTurnSupervisor.new({ "a" => anchored("sha-a") }, live)
      actors = RunSpecActors.new(supervisor, live, actor: RunSpecWorkingActor)
      run = hangup_run(supervisor, actors, RunSpecLanding.new(statuses), ids: %w[a])
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      result = conductor.guard do
        Sync do |task|
          task.async do
            sleep 0.01 until supervisor.retiring?
            Process.kill("HUP", Process.pid)
          end
          task.with_timeout(5) { run.call }
        end
      end

      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      expect([supervisor.find { true }.actor.stopped?, actors.launched.size, result.stopped, elapsed < 3])
        .to match([true, 1, a_string_including("interrupt"), true])
    end
  end

  # A human's /stop reaches the issues the run carries, not only the gap
  # between them: each actor is stopped where it stands, its checkout anchored
  # and released by its retirement, and nothing it did is put before a gate.
  describe "a stop by the human" do
    def mid_turn_run(ids, reports:, width: 1, gate: RunSpecGate.new, retiring: RunSpecMidTurnSupervisor,
                     subjects: plans, landing: nil, on_fold: -> {}, keeping: described_class::Unkept)
      statuses = ids.to_h { |id| [id, "in_flight"] }
      live = { now: 0 }
      supervisor = retiring.new(reports, live)
      actors = RunSpecActors.new(supervisor, live, actor: RunSpecWorkingActor)
      landing ||= RunSpecLanding.new(statuses)
      folds = progress_over(ids.map { |id| issue(id) }, statuses)
      progress = -> { on_fold.call.then { folds.call } }
      run = described_class.new(slug: "demo", progress:, plans: subjects, actors:, supervisor:, gate:, landing:,
                                width:, red_only: described_class::Identical, keeping:,
                                reread: RunSpecGate.method(:reread))
      [run, actors, landing, supervisor]
    end

    # The stop lands once a retirement is waiting on an actor's turn, which is
    # what "mid-turn" is from the loop's side.
    def stopped_when(run, ready)
      named = nil
      result = Sync do |task|
        task.async do
          500.times { sleep 0.01 unless ready.call }
          named = run.stop
        end
        run.call
      end
      [result, named]
    end

    def reason_for(result, id) = result.reported.find { |entry| entry.issue_id == id }&.reason.to_s

    def actor_of(supervisor, id) = supervisor.find { |row| row.actor.id == id }.actor

    it "stops the issue's actor mid-turn and reports it unsettled, stopped by the human, where it anchored" do
      run, _actors, landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") })

      result, named = stopped_when(run, -> { supervisor.retiring? })

      expect(named).to eq(described_class::Halt.new(halted: true, issues: ["a"]))
      expect(actor_of(supervisor, "a")).to be_stopped
      expect(reason_for(result, "a")).to include("stopped by the human").and include("sha-a")
      expect(result.stopped).to include("stopped by the human")
      expect(landing.landed).to be_empty
    end

    # The next run's attempt is the first whose anchor is absent, so it cuts
    # afresh: the human has to be told where the stopped work is kept.
    it "names the ref the stopped work is kept on" do
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") })

      result, = stopped_when(run, -> { supervisor.retiring? })

      expect(reason_for(result, "a")).to include("refs/lain/worker/sha-a")
    end

    it "says the next run continues from the branch tip, names the kept tree, not the conversation" do
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") },
                                                               keeping: ->(_row) { ["/work/wt-abc123"] })

      result, = stopped_when(run, -> { supervisor.retiring? })
      reason = reason_for(result, "a")

      expect(reason).to include("continues from the tip of lain/issue/demo/a")
      expect(reason).to include("/work/wt-abc123").and include("read-only")
      expect(reason).to include("conversation does not carry")
      expect(reason).not_to include("fresh attempt")
    end

    it "names no tree when the stopped checkout kept none" do
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") })

      result, = stopped_when(run, -> { supervisor.retiring? })

      expect(reason_for(result, "a")).to include("continues from the tip of lain/issue/demo/a")
        .and include("conversation does not carry")
      expect(reason_for(result, "a")).not_to include("uncommitted")
    end

    it "says the human stopped the run when the stop lands in a launch that is then refused" do
      run = nil
      subjects = lambda do |id|
        run.stop
        raise Lain::Error, "the plan for #{id} is not approved" if id == "a"

        plans.call(id)
      end
      run, actors = mid_turn_run(%w[a b], reports: {}, subjects:)

      result = run.call

      expect(result.stopped).to include("stopped by the human")
      expect(actors.launched).to be_empty
    end

    it "says the human stopped the run when the stop lands while nothing is carried" do
      run = nil
      stopped = false
      on_fold = lambda do
        run.stop unless stopped
        stopped = true
      end
      run, actors = mid_turn_run(%w[a], reports: {}, on_fold:)

      result = run.call

      expect(result.stopped).to include("stopped by the human")
      expect(actors.launched).to be_empty
    end

    it "answers a halt naming no issue when the stop lands while nothing is carried" do
      run = nil
      named = nil
      on_fold = -> { named ||= run.stop }
      run, = mid_turn_run(%w[a], reports: {}, on_fold:)

      run.call

      expect(named).to eq(described_class::Halt.new(halted: true, issues: []))
    end

    # A landing already under way is past what a stop can end, so the stop
    # must not claim it.
    it "names no issue whose landing has begun, and that issue lands" do
      run = nil
      named = nil
      statuses = { "a" => "in_flight" }
      queue = RunSpecLanding.new(statuses)
      landing = lambda do |issue_id, sha:, ref:|
        named = run.stop
        queue.call(issue_id, sha:, ref:)
      end
      run, = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") }, retiring: RunSpecSupervisor, landing:)

      result = run.call

      expect(named).to eq(described_class::Halt.new(halted: true, issues: []))
      expect(result.landed.map(&:issue_id)).to eq(["a"])
    end

    # The gate journals its decision as it answers, so the run cannot say
    # the issue went ungated.
    it "says a gate asked before the stop was abandoned, rather than that none opened" do
      run = nil
      gate = lambda do |_issue_id, **|
        run.stop
        true
      end
      run, = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") }, gate:, retiring: RunSpecSupervisor)

      result = run.call

      expect(reason_for(result, "a")).to include("abandoned").and include("sha-a")
      expect(reason_for(result, "a")).not_to include("ungated")
      expect(result.landed).to be_empty
    end

    it "says an abandoned gate's branch carries forward, with its kept tree, and the conversation does not" do
      run = nil
      gate = lambda do |_issue_id, **|
        run.stop
        true
      end
      run, = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") }, gate:, retiring: RunSpecSupervisor,
                                 keeping: ->(_row) { ["/work/wt-abc123"] })

      reason = reason_for(run.call, "a")

      expect(reason).to include("continues from the tip of lain/issue/demo/a").and include("/work/wt-abc123")
      expect(reason).to include("conversation does not carry")
      expect(reason).not_to include("fresh attempt")
    end

    # Stopped before its first commit, an actor anchors only the red step's:
    # that is the human's stop, not an actor that found nothing to do.
    it "reports an actor stopped before it committed as stopped by the human, not as idle" do
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("red-a") })

      result, = stopped_when(run, -> { supervisor.retiring? })

      expect(reason_for(result, "a")).to include("stopped by the human")
    end

    it "opens no implementation gate for a stopped issue" do
      gate = RunSpecGate.new
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") }, gate:)

      stopped_when(run, -> { supervisor.retiring? })

      expect(gate.asked).to be_empty
    end

    it "ends a gate wait already under way, and reports that issue as stopped by the human" do
      gate = RunSpecGate.new(delay: 30)
      reports = { "a" => anchored("sha-a") }
      run, _actors, landing = mid_turn_run(%w[a], reports:, gate:, retiring: RunSpecSupervisor)

      result, named = stopped_when(run, -> { gate.asked.any? })

      expect(named).to eq(described_class::Halt.new(halted: true, issues: ["a"]))
      expect(reason_for(result, "a")).to include("stopped by the human")
      expect(landing.landed).to be_empty
    end

    # Retirement is what anchors a checkout and releases its lease, so every
    # issue the stop reached is retired -- where an interrupt between issues
    # strands its live ones unretired.
    it "retires every issue it stopped, so each lease is released, and launches nothing further" do
      reports = %w[a b c].to_h { |id| [id, anchored("sha-#{id}")] }
      run, actors, _landing, supervisor = mid_turn_run(%w[a b c], reports:, width: 2)

      result, named = stopped_when(run, -> { supervisor.retiring? })

      expect(named.issues).to contain_exactly("a", "b")
      expect(supervisor.retired).to contain_exactly("a", "b")
      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(%w[a b].map { |id| reason_for(result, id) }).to all(include("stopped by the human"))
    end

    it "ends the gate's own wait rather than letting it answer" do
      answered = []
      gate = lambda do |issue_id, **|
        sleep 30
        answered << issue_id
      end
      run, = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") }, gate:, retiring: RunSpecSupervisor)
      waiting = false
      allow(gate).to receive(:call).and_wrap_original do |original, *args, **options|
        waiting = true
        original.call(*args, **options)
      end

      stopped_when(run, -> { waiting })

      expect(answered).to be_empty
    end

    it "reports an issue stopped while its tip's suite ran as stopped by the human" do
      testing = false
      statuses = { "a" => "in_flight" }
      live = { now: 0 }
      supervisor = RunSpecSupervisor.new({ "a" => anchored("sha-a") }, live)
      tip_tests = lambda do |_issue_id, _sha|
        testing = true
        sleep 30
      end
      run = described_class.new(slug: "demo", progress: progress_over([issue("a")], statuses), plans:,
                                actors: RunSpecActors.new(supervisor, live, actor: RunSpecWorkingActor), supervisor:,
                                gate: RunSpecGate.new, landing: RunSpecLanding.new(statuses), width: 1,
                                red_only: described_class::Identical, reread: RunSpecGate.method(:reread), tip_tests:)

      result, = stopped_when(run, -> { testing })

      expect(reason_for(result, "a")).to include("stopped by the human")
    end

    # The launch block holds the whole red step, so a stop that waited for it
    # to return would let the test engineer run on in a leased checkout.
    describe "while an issue launches" do
      let(:acquire_delay) { 0 }
      let(:read_delay) { 0 }

      # Every acquire and release by worker id, over the real lease; an acquire
      # can take a while, as `git worktree add` does.
      let(:isolation) do
        Class.new do
          attr_reader :released, :acquiring

          def initialize(delay)
            @delay = delay
            @released = []
            @acquiring = false
          end

          def acquire(worker_id)
            @acquiring = true
            sleep @delay
            Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.default, on_release: -> { @released << worker_id })
          end
        end.new(acquire_delay)
      end

      # Reads the issue for a while, as the launch's git reads do, then
      # launches through the real supervisor, whose block is a test engineer
      # taking a turn every tick until something ends it.
      def launching_actors(supervisor, stopped)
        lambda do |issue_id, attempt: 1, **|
          stopped[:reading] = true
          sleep read_delay
          stopped[:launched] << issue_id
          supervisor.adopt(role: Lain::CLI::EpicDriver::IssueActor::ROLE,
                           worker_id: "issue.demo.#{issue_id}.#{attempt}") { red_step(issue_id, stopped) }
        end
      end

      def red_step(issue_id, stopped)
        loop do
          stopped[:turns] << issue_id
          sleep 0.01
        end
      end

      def launching_run(supervisor, stopped, ids, plans: self.plans)
        statuses = ids.to_h { |id| [id, "in_flight"] }
        described_class.new(slug: "demo", progress: progress_over(ids.map { |id| issue(id) }, statuses), plans:,
                            actors: launching_actors(supervisor, stopped), supervisor:,
                            gate: RunSpecGate.new, landing: RunSpecLanding.new(statuses), width: 1,
                            red_only: described_class::Identical, reread: RunSpecGate.method(:reread))
      end

      def stopped_while_launching(ready, ids: %w[a])
        stopped = { turns: [], launched: [], supervisor: Lain::Supervisor.new(isolation:) }
        stopped[:result] = Sync do |task|
          stopped[:supervisor].run(task)
          run = launching_run(stopped[:supervisor], stopped, ids)
          task.async { stop_once(run, stopped, ready) }
          run.call.tap { sleep 0.05 }
        ensure
          stopped[:supervisor].stop
        end
        stopped
      end

      def stop_once(run, stopped, ready)
        500.times { sleep 0.005 unless ready.call(stopped) }
        stopped[:named] = run.stop
        stopped[:taken] = stopped[:turns].size
      end

      def turning = ->(stopped) { stopped[:turns].any? }

      it "ends the test engineer at the stop, and releases the issue's lease" do
        stopped = stopped_while_launching(turning)

        expect(stopped[:turns].size).to eq(stopped[:taken])
        expect(isolation.released).to eq(["issue.demo.a.1"])
        expect(stopped[:supervisor].to_a).to be_empty
      end

      it "names the issue as stopped while it launched, and launches no other" do
        stopped = stopped_while_launching(turning, ids: %w[a b])

        expect(stopped[:named]).to eq(described_class::Halt.new(halted: true, issues: [], launching: "a"))
        expect(stopped[:launched]).to eq(["a"])
        expect(reason_for(stopped[:result], "a")).to eq(described_class::LAUNCH_STOPPED)
      end

      context "when the lease takes a while to acquire" do
        let(:acquire_delay) { 0.2 }

        it "runs no red step after a stop that lands during the acquire, and releases the lease" do
          stopped = stopped_while_launching(->(_) { isolation.acquiring })

          expect(stopped[:turns]).to be_empty
          expect(isolation.released).to eq(["issue.demo.a.1"])
          expect(reason_for(stopped[:result], "a")).to eq(described_class::LAUNCH_STOPPED)
        end
      end

      context "when the issue takes a while to read before its lease is asked for" do
        let(:read_delay) { 0.2 }

        # The stop is woken as the plan is read, so it queues ahead of the run
        # and lands at the read's first wait, before the run has the launch's
        # task back: the order a loaded box gave a polling stop.
        def stopped_during_the_read
          stopped = { turns: [], launched: [], supervisor: Lain::Supervisor.new(isolation:) }
          read = Thread::Queue.new
          reading = lambda do |id|
            read << id
            plans.call(id)
          end
          stopped[:result] = Sync do |task|
            stopped[:supervisor].run(task)
            run = launching_run(stopped[:supervisor], stopped, %w[a], plans: reading)
            task.async { stop_at_the_read(run, stopped, read) }
            run.call
          ensure
            stopped[:supervisor].stop
          end
          stopped
        end

        def stop_at_the_read(run, stopped, read)
          read.pop
          stopped[:reading_at_stop] = stopped[:reading]
          stopped[:named] = run.stop
        end

        it "asks for no lease after a stop that lands during the read" do
          stopped = stopped_during_the_read

          expect(stopped[:reading_at_stop]).to be(true)
          expect(stopped[:named]).to eq(described_class::Halt.new(halted: true, issues: [], launching: "a"))
          expect(stopped[:launched]).to be_empty
          expect(isolation.acquiring).to be(false)
          expect(reason_for(stopped[:result], "a")).to eq(described_class::LAUNCH_STOPPED)
        end
      end
    end

    it "launches nothing for an issue whose plan was being read when the stop landed" do
      run = nil
      named = nil
      subjects = lambda do |id|
        named = run.stop
        plans.call(id)
      end
      run, actors = mid_turn_run(%w[a], reports: {}, subjects:)

      result = run.call

      expect(named).to eq(described_class::Halt.new(halted: true, issues: [], launching: "a"))
      expect(actors.launched).to be_empty
      expect(reason_for(result, "a")).to eq(described_class::LAUNCH_STOPPED)
    end

    it "names nothing on a second stop while the first is still being settled" do
      run, _actors, _landing, supervisor = mid_turn_run(%w[a], reports: { "a" => anchored("sha-a") })
      second = nil

      Sync do |task|
        task.async do
          500.times { sleep 0.01 unless supervisor.retiring? }
          run.stop
          second = run.stop
        end
        run.call
      end

      expect(second).to eq(described_class::Halt.none)
    end

    it "names nothing when no run is in flight" do
      expect(described_class::Idle.stop).to eq(described_class::Halt.none)
    end
  end

  # THE ATTEMPT COMES FROM THE REPOSITORY, so a retry after a failed attempt
  # launches under the next id instead of being refused by the anchor the first
  # one left standing.
  describe "the attempt" do
    it "launches under the attempt its reader answers" do
      statuses = { "a" => "in_flight" }
      run, actors = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") },
                             attempts: ->(_id) { 3 })

      run.call

      expect(actors.launched).to eq([["a", 3]])
    end
  end

  # DO NOT SEND A HUMAN TO A COMMAND THAT WILL REFUSE. `--resume` finishes a
  # merge that happened and was journaled; for a refusal raised BEFORE anything
  # merged there is nothing to resume, and `lain epic land --resume` would
  # answer that there is no landing to resume. So the resume sentence is said only when the work is
  # anchored and unmerged, and a refusal reports itself instead -- its own
  # message already names what would clear it.
  describe "a landing refused before anything merged" do
    def refused_by(error)
      statuses = { "a" => "in_flight" }
      run, = run_over(issues: [issue("a")], statuses:, reports: { "a" => anchored("sha-a") },
                      landing: RunSpecRefusingLanding.new(error))
      run.call.reported.first.reason
    end

    it "reports misplaced tests without offering a resume that would refuse" do
      reason = refused_by(Lain::Forge::LocalLanding::MisplacedTests.new("it belongs at spec/unit/models/order_spec.rb"))

      expect(reason).to include("spec/unit/models/order_spec.rb")
      expect(reason).not_to include("--resume")
    end

    it "reports an unapproved commit without offering a resume that would refuse" do
      reason = refused_by(Lain::Epic::Gate::NotApproved.new("issue a's implementation gate has not approved"))

      expect(reason).to include("implementation gate")
      expect(reason).not_to include("--resume")
    end

    it "reports a commit already on the branch without offering a resume that would refuse" do
      reason = refused_by(Lain::Forge::LocalLanding::AlreadyOnBranch.new("already on epic/demo"))

      expect(reason).to include("already on epic/demo")
      expect(reason).not_to include("--resume")
    end

    # The run reads the declaration on the refusal's class, so a refusal class
    # added later needs no second edit here to be told apart from a stranding.
    it "reports any refusal whose class declares it was raised before acting, without offering a resume" do
      declared = Class.new(Lain::Error) { include Lain::RefusedBeforeActing }

      reason = refused_by(declared.new("a refusal no list here has heard of"))

      expect(reason).to include("a refusal no list here has heard of")
      expect(reason).not_to include("--resume")
    end

    def errors_declared_under(namespace)
      namespace.constants.map { |name| namespace.const_get(name) }
               .select { |constant| constant.is_a?(Class) && constant < StandardError }
    end

    # Everything the landing and its queue declare they raise is raised before
    # either merges, so a class declared there without the marker would send a
    # human to `--resume` over a refusal.
    it "finds every error class the landing and its queue declare marked as raised before acting" do
      declared = [Lain::Forge::LocalLanding, Lain::Isolation::LandingQueue].flat_map { |ns| errors_declared_under(ns) }

      expect(declared).not_to be_empty
      expect(declared.reject { |error| error < Lain::RefusedBeforeActing }).to be_empty
    end

    it "finds the refusals the landing borrows for its gate, plan and journal checks marked the same way" do
      borrowed = [Lain::Epic::Gate::NotApproved, Lain::CLI::EpicSubmit::PlanNotApproved,
                  Lain::Epic::SignoffQueue::UnreadableRecord, Lain::Journal::SessionJournals::Unreadable]

      expect(borrowed.reject { |error| error < Lain::RefusedBeforeActing }).to be_empty
    end

    # The genuine stranding: the merge was under way and something broke, so the
    # work IS anchored and unmerged and `--resume` is exactly the way out.
    it "still names the resume when the failure came after the merge began" do
      reason = refused_by(RuntimeError.new("power cut mid-merge"))

      expect(reason).to include("lain epic land a demo --resume")
    end
  end

  # A QA checkpoint is an issue in the blocking graph: blocked by the cluster it
  # checks, blocking the cluster after it. So these examples need no new concept
  # from the loop beyond "a ready checkpoint is RUN, never launched" -- the
  # holding and the releasing are the fold's.
  describe "a QA checkpoint between two clusters" do
    let(:qa_log) { [] }
    let(:cluster) do
      [issue("a", blocks: ["qa-gate-1"]), issue("b", blocks: ["qa-gate-1"]), issue("qa-gate-1", blocks: ["c"]),
       issue("c")]
    end
    let(:statuses) { { "a" => "in_flight", "b" => "in_flight", "qa-gate-1" => "pending", "c" => "in_flight" } }
    let(:reports) { %w[a b c].to_h { |id| [id, anchored("sha-#{id}")] } }

    # A QA gate that answers from a script, and passes by moving the checkpoint
    # to done the way the real one's scribe does -- which is what the next fold
    # reads.
    def qa_gate(statuses, passes: true, raising: false, moving: true)
      lambda do |checkpoint, graph|
        qa_log << [checkpoint.id, graph.statuses.select { |_id, status| status == "done" }.keys.sort]
        raise Lain::Error, "the qa child refused" if raising

        statuses[checkpoint.id] = "done" if passes && moving
        Lain::CLI::EpicDriver::QaGate::Verdict.new(issue_id: checkpoint.id, passed: passes,
                                                   line: passes ? "passed QA" : "QA held it")
      end
    end

    # A ladder that makes a model call every tick until something ends it.
    def endless_ladder(calls)
      lambda do |checkpoint, _graph|
        loop do
          calls << checkpoint.id
          sleep 0.01
        end
      end
    end

    def stopped_mid_audit(run, calls)
      stopped = {}
      stopped[:result] = Sync do |task|
        task.async do
          500.times { sleep 0.01 if calls.empty? }
          stopped[:named] = run.stop
          stopped[:taken] = calls.size
        end
        run.call.tap { sleep 0.05 }
      end
      stopped
    end

    def reason_of(result, id) = result.reported.find { |entry| entry.issue_id == id }&.reason

    it "ends a QA audit at the stop: the ladder makes no further model call" do
      calls = []
      landed = statuses.merge("a" => "done", "b" => "done")
      run, actors = run_over(issues: cluster, statuses: landed, reports:, qa_gate: endless_ladder(calls))

      stopped = stopped_mid_audit(run, calls)

      expect(calls.size).to eq(stopped[:taken])
      expect(stopped[:named]).to eq(described_class::Halt.new(halted: true, issues: []))
      expect(actors.launched).to be_empty
      expect(stopped[:result].audited).to be_empty
      expect(reason_of(stopped[:result], "qa-gate-1")).to eq(described_class::QA_STOPPED)
      expect(stopped[:result].stopped).to include("stopped by the human")
    end

    # The run's own poll looks up while a filing is still being written, and a
    # second stop would cut the write the first one waits for.
    it "lets a QA filing a stop lands in finish, and reports the fixes it filed" do
      findings = %w[major blocker].map do |severity|
        Lain::QA::Finding.new(severity:, criterion: "a/s", summary: "off by one", evidence: "printed 2",
                              reproduction: "bin/total", tier: "t2")
      end
      report = Lain::QA::Report.new(subject: "qa-gate-1", findings:, tiers_run: ["t2"], unsettled: [])
      started = []
      filed = []
      filing = lambda do |fix|
        started << fix.id
        sleep 0.15
        filed << fix.id
      end
      qa_gate = Lain::CLI::EpicDriver::QaGate.new(check: ->(*) { report }, scribe: Object.new, filing:)
      landed = statuses.merge("a" => "done", "b" => "done")
      run, = run_over(issues: cluster, statuses: landed, reports:, qa_gate:)

      result = Sync do |task|
        task.async do
          sleep 0.001 until started.any?
          run.stop
        end
        run.call
      end

      expect(filed).to eq(started).and eq(%w[qa-fix-1-1 qa-fix-1-2])
      expect(reason_of(result, "qa-gate-1")).to include("qa-fix-1-1, qa-fix-1-2")
    end

    it "audits no second ready checkpoint once a stop has ended the first" do
      calls = []
      two = [issue("a", blocks: ["qa-gate-1"]), issue("qa-gate-1"), issue("b", blocks: ["qa-gate-2"]),
             issue("qa-gate-2")]
      ready = { "a" => "done", "qa-gate-1" => "pending", "b" => "done", "qa-gate-2" => "pending" }
      run, = run_over(issues: two, statuses: ready, reports:, qa_gate: endless_ladder(calls))

      result = stopped_mid_audit(run, calls)[:result]

      expect(calls.uniq.size).to eq(1)
      expect(result.reported.map(&:issue_id)).to eq([calls.first])
    end

    it "runs QA once the whole cluster has landed, and only then starts the cluster it held" do
      run, actors, landing = run_over(issues: cluster, statuses:, reports:, qa_gate: qa_gate(statuses))

      result = run.call

      expect(qa_log).to eq([["qa-gate-1", %w[a b]]])
      expect(landing.landed.map(&:first)).to eq(%w[a b c])
      expect(actors.launched.map(&:first)).to eq(%w[a b c])
      expect(result.audited.map(&:issue_id)).to eq(["qa-gate-1"])
      expect(result.to_s).to include("qa-gate-1: passed QA")
      # A run that spent a model releasing a checkpoint may not read "0 landed".
      expect(result.to_s).to include("1 QA checkpoint released")
    end

    # THE ANTI-LIVELOCK GUARD IS KEYED OFF THE CHECKPOINT. `qa_gate:` is a public
    # keyword, so a gate answering a pass under somebody else's id must not leave
    # this checkpoint untouched and ready for the greedy refold to ask forever.
    it "records a pass against the checkpoint it asked about, whatever id the gate answers under" do
      stranger = lambda do |checkpoint, _graph|
        qa_log << checkpoint.id
        Lain::CLI::EpicDriver::QaGate::Verdict.new(issue_id: "somebody-else", passed: true, line: "passed QA")
      end

      result = run_over(issues: cluster, statuses:, reports:, qa_gate: stranger).first.call

      expect(qa_log).to eq(["qa-gate-1"])
      expect(result.audited.map(&:issue_id)).to eq(["qa-gate-1"])
    end

    # A settled checkpoint is not QA's again: re-running one would put model spend
    # on every finished checkpoint of every later run, and an abandoned one is a
    # human's decision this loop may not overturn.
    it "never runs a checkpoint that is already done or abandoned" do
      %w[done abandoned].each do |settled|
        qa_log.clear
        moved = statuses.merge("qa-gate-1" => settled, "a" => "done", "b" => "done")

        run_over(issues: cluster, statuses: moved, reports:, qa_gate: qa_gate(moved)).first.call

        expect(qa_log).to be_empty
      end
    end

    # The re-check is the next FOLD's, never a retry this loop remembers: a held
    # checkpoint is offered to QA again as soon as a run re-reads the graph, which
    # is what makes landing the fixes the way past it.
    it "runs a held checkpoint again on the next run" do
      run, = run_over(issues: cluster, statuses:, reports:, qa_gate: qa_gate(statuses, passes: false))

      run.call
      run.call

      expect(qa_log.map(&:first)).to eq(%w[qa-gate-1 qa-gate-1])
    end

    it "holds the next cluster when QA holds, and reports the checkpoint with QA's own line" do
      run, actors = run_over(issues: cluster, statuses:, reports:, qa_gate: qa_gate(statuses, passes: false))

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(result.reported.map { |entry| [entry.issue_id, entry.reason] }).to eq([["qa-gate-1", "QA held it"]])
    end

    # Nothing a checkpoint blocks may start on a QA that never ran.
    it "holds when QA raises, naming why, and leaves the landed cluster landed" do
      run, actors = run_over(issues: cluster, statuses:, reports:, qa_gate: qa_gate(statuses, raising: true))

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(result.reported.first.reason).to include("QA could not run", "the qa child refused")
    end

    # THE REFOLD IS GREEDY, so a pass whose write the next fold cannot see would
    # be found ready again and again. A checkpoint is audited once per run, which
    # is what keeps that from being an epic that never stops folding.
    it "runs a ready checkpoint once even when its pass did not move the graph" do
      run, = run_over(issues: cluster, statuses:, reports:, qa_gate: qa_gate(statuses, moving: false))

      result = run.call

      expect(qa_log.size).to eq(1)
      expect(result.audited.map(&:issue_id)).to eq(["qa-gate-1"])
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
    end

    # In an epic QA is not optional, so a run wired with none holds rather than
    # waving a checkpoint through -- and never mistakes it for an issue waiting
    # on its plan.
    it "holds a checkpoint when no QA is wired, and never reports it as unplanned" do
      run, actors = run_over(issues: cluster, statuses:, reports:)

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b])
      expect(result.reported.map(&:reason)).to eq(["no QA is wired to this run, so the checkpoint holds everything " \
                                                   "it blocks"])
    end

    # A checkpoint is QA's, whatever status it carries: launched as an ordinary
    # issue it would spawn an implementer against a node with no plan.
    it "runs a checkpoint a human had moved into flight rather than launching it" do
      moved = statuses.merge("qa-gate-1" => "in_flight")
      run, actors = run_over(issues: cluster, statuses: moved, reports:, qa_gate: qa_gate(moved))

      result = run.call

      expect(actors.launched.map(&:first)).to eq(%w[a b c])
      expect(qa_log).to eq([["qa-gate-1", %w[a b]]])
      expect(result.audited.map(&:issue_id)).to eq(["qa-gate-1"])
    end
  end

  # The hook a bench binds its grader to. Retirement anchors, stops the actor
  # and RELEASES its lease -- which removes the checkout -- so anything that
  # judges an issue by running its tests has exactly one moment to do it: after
  # the actor has settled, before it is retired.
  describe "grading, between an actor settling and its retirement" do
    def grading_into(log) = ->(issue_id, _row) { log << [:graded, issue_id] }

    it "grades an issue before that issue is retired" do
      log = []
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                      reports: { "a" => anchored("sha-a") }, grading: grading_into(log), log:)

      run.call

      expect(log).to eq([[:graded, "a"], [:retired, "a"]])
    end

    # The row is what carries the lease, so the seam can reach the checkout the
    # actor worked in rather than being handed a path somebody guessed.
    it "hands the seam the issue id and the registry row the lease rides on" do
      seen = []
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                      reports: { "a" => anchored("sha-a") },
                      grading: ->(issue_id, row) { seen << [issue_id, row] })

      run.call

      expect(seen.map(&:first)).to eq(["a"])
      expect(seen.first.last).to respond_to(:actor)
    end

    it "grades every issue the run carries, each before its own retirement" do
      log = []
      run, = run_over(issues: [issue("a"), issue("b")],
                      statuses: { "a" => "in_flight", "b" => "in_flight" },
                      reports: { "a" => anchored("sha-a"), "b" => anchored("sha-b") },
                      grading: grading_into(log), log:)

      run.call

      expect(log).to eq([[:graded, "a"], [:retired, "a"], [:graded, "b"], [:retired, "b"]])
    end

    # Nobody is benching an ordinary `/implement-epic` run, so the default
    # grades nothing and the loop behaves exactly as it did before the seam.
    it "grades nothing, and lands as usual, when no seam is given" do
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                      reports: { "a" => anchored("sha-a") })

      expect(run.call.landed.map(&:issue_id)).to eq(["a"])
    end

    # One issue's grader blowing up must not take the run down with it: the
    # rest of the loop is somebody else's landing.
    it "stops only that issue when the grader itself raises" do
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                      reports: { "a" => anchored("sha-a") },
                      grading: ->(*) { raise Lain::Error, "the grader could not run the suite" })

      result = run.call

      expect(result.landed).to be_empty
      expect(result.reported.map(&:reason).join).to include("the grader could not run the suite")
    end
  end

  # Retirement rebases the branch and anchors the sha the gate then names, so
  # the tip's suite runs on that sha: after retirement, before the gate.
  describe "testing the tip, between its retirement and its gate" do
    def tested_into(log) = ->(issue_id, sha) { (log << [:tested, issue_id, sha]) && nil }

    def gated_into(log)
      lambda do |issue_id, sha:, tests: nil|
        log << [:gated, issue_id, sha, tests]
        RunSpecGate.view(issue_id, sha)
      end
    end

    it "grades, retires, tests the anchored sha, then asks the gate, in that order" do
      log = []
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") },
                      grading: ->(issue_id, _row) { log << [:graded, issue_id] }, log:,
                      tip_tests: tested_into(log), gate: gated_into(log))

      run.call

      expect(log).to eq([[:graded, "a"], [:retired, "a"], [:tested, "a", "sha-a"], [:gated, "a", "sha-a", nil]])
    end

    it "hands the gate the run the tip's tests journaled" do
      log = []
      ran = Lain::Telemetry::TestsRan.new(issue_id: "a", sha: "sha-a", ran: true, passed: 3, errors: 1)
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") },
                      tip_tests: ->(_issue_id, _sha) { ran }, gate: gated_into(log))

      run.call

      expect(log).to eq([[:gated, "a", "sha-a", ran]])
    end

    # A manual issue, or a project with no suite to run, gets a run that
    # says why it did not run; the human at the gate decides, not the loop.
    it "still asks the gate, and lands, when the tip's suite did not run" do
      log = []
      unrun = Lain::Telemetry::TestsRan.unrun(issue_id: "a", sha: "sha-a",
                                              why: Lain::CLI::EpicDriver::DeclaredHarness::UNDECLARED)
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") },
                                       tip_tests: ->(_issue_id, _sha) { unrun }, gate: gated_into(log))

      run.call

      expect([log, landing.landed]).to eq([[[:gated, "a", "sha-a", unrun]], [%w[a sha-a]]])
    end

    # A spike's anchored tip is split before anything judges it, so the tests, the gate and the landing all
    # see the commit that lands.
    it "tests, gates and lands the commit the split answers, never the anchored one" do
      log = []
      lanes = []
      split = lambda do |_issue_id, report, lane:|
        lanes << lane
        report.with(sha: "split-#{report.sha}", ref: "refs/lain/worker/split")
      end
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") }, split:,
                                       tip_tests: tested_into(log), gate: gated_into(log))

      result = run.call

      expect(log).to eq([[:tested, "a", "split-sha-a"], [:gated, "a", "split-sha-a", nil]])
      expect([landing.landed, result.landed.map(&:sha)]).to eq([[%w[a split-sha-a]], ["split-sha-a"]])
      expect(lanes).to eq(["issue.demo.a.1"])
    end

    it "names the split commit in the reason a denied split did not land" do
      split = ->(_issue_id, report, **) { report.with(sha: "split-#{report.sha}", ref: "refs/lain/worker/split") }
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") },
                      split:, gate: RunSpecGate.new(denied: ["a"]))

      result = run.call

      expect(result.reported.map(&:reason).join).to include("split-sha-a")
    end

    it "reports a split that refuses, and neither tests, gates nor lands the issue" do
      log = []
      split = ->(_issue_id, _report, **) { raise Lain::Epic::SpikeSplit::Refused, "issue a has no ## Allowed paths" }
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") }, split:,
                                       tip_tests: tested_into(log), gate: gated_into(log))

      result = run.call

      expect([log, landing.landed]).to eq([[], []])
      expect(result.reported.map(&:reason).join).to include("issue a has no ## Allowed paths")
    end

    it "tests nothing when the actor committed nothing" do
      log = []
      empty = Lain::Isolation::WorkerHandoff::Report.new(kind: :nothing_to_do, ref: nil, sha: nil)
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => empty },
                      tip_tests: tested_into(log))

      run.call

      expect(log).to be_empty
    end

    it "tests nothing when the tip carries only the red step, since no gate opens" do
      log = []
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("red-a") },
                      tip_tests: tested_into(log))

      run.call

      expect(log).to be_empty
    end

    it "reports a tip whose suite the interrupt stopped as stopped mid-suite, and lands nothing" do
      stopped = false
      slow = lambda do |_issue_id, _sha|
        stopped = true
        sleep 5
      end
      run, _actors, landing = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" },
                                       reports: { "a" => anchored("sha-a") }, gate: ->(_id, sha:, **) { sha },
                                       tip_tests: slow, interrupt: -> { stopped })

      result = Sync { run.call }

      expect(landing.landed).to be_empty
      expect(result.reported.map(&:reason)).to eq([described_class::TESTS_STOPPED])
      expect(described_class::TESTS_STOPPED).not_to include("actor")
    end

    it "lands as usual when no tip tests are given" do
      run, = run_over(issues: [issue("a")], statuses: { "a" => "in_flight" }, reports: { "a" => anchored("sha-a") })

      expect(run.call.landed.map(&:issue_id)).to eq(["a"])
    end
  end

  describe "the reply" do
    it "lists what landed and what is still waiting" do
      statuses = { "a" => "in_flight", "c" => "in_flight" }
      refusal = Lain::CLI::EpicSubmit::PlanNotApproved.new(%(issue "c"'s issue_plan carries no approval))
      run, = run_over(issues: [issue("a"), issue("c")], statuses:, reports: { "a" => anchored("sha-a") },
                      refusals: { "c" => refusal })

      rendered = run.call.to_s

      expect(rendered).to include("a", "sha-a", "c")
    end

    # Every value object here is deeply frozen, like every other one in lain.
    it "answers a Result nothing can mutate" do
      statuses = { "a" => "in_flight", "c" => "in_flight" }
      refusal = Lain::CLI::EpicSubmit::PlanNotApproved.new(%(issue "c"'s issue_plan carries no approval))
      run, = run_over(issues: [issue("a"), issue("c")], statuses:, reports: { "a" => anchored("sha-a") },
                      refusals: { "c" => refusal })

      expect(run.call).to be_deeply_frozen
    end
  end
end
