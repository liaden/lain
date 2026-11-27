# frozen_string_literal: true

# StatusFeed is one small state struct -- cache warmth, fleet, inbox count --
# published to `.lain/state.json` for the tmux status-right / TTY prompt /
# nvim lualine renderers ROADMAP describes (planning/interface-integration.md
# § "One state feed, three renderers"). It rides {Lain::CLI::JournalTee} as
# just another `#<<` sink (see spec/lain/cli/journal_tee_spec.rb for the
# fan-out mechanics); this spec covers what it derives and how it publishes.
RSpec.describe Lain::StatusFeed do
  def turn_usage(digest: "blake3:turn", cache_read: 0, cache_creation: 0, input: 10, output: 5)
    Lain::Telemetry::TurnUsage.new(
      digest:, model: "claude-x", stop_reason: :end_turn,
      usage: { "input_tokens" => input, "output_tokens" => output,
               "cache_read_input_tokens" => cache_read, "cache_creation_input_tokens" => cache_creation }
    )
  end

  # Answers `#usage` and names a model, but never says why a turn stopped --
  # because it is not a turn. It rides the same tee on the default-on
  # compaction route (Oracle::Recorded::Journaling).
  def oracle_answer(input: 9_000, output: 300)
    Lain::Telemetry::OracleAnswer.new(
      oracle_digest: "blake3:oracle", question: "summarise", answer: { "text" => "..." },
      model: "claude-x", usage: { "input_tokens" => input, "output_tokens" => output },
      wall_clock: 1.5
    )
  end

  def spawn_event(id)
    Lain::Ext::Event.new(kind: :spawn, payload_digest: "blake3:spawn-#{id}", from: "parent", to: nil)
  end

  # A one-shot's completion, shaped as Tools::Subagent::Lineage#message writes
  # one: the result, the child's final head and the terminal mark, citing the
  # :spawn among its causal parents.
  def spawn_completion(spawn)
    Lain::Ext::Event.new(kind: :message, body: { "result" => "the answer", "final" => "blake3:final",
                                                 "lifecycle" => Lain::StatusFeed::SpawnLifecycle::STOPPED },
                         causal_parents: [spawn.digest, "blake3:final"], from: "child", to: "parent")
  end

  # An actor's reply, shaped as Tools::Subagent::Actor#reply writes one: no
  # result key, only the mark, citing the address -- which IS the spawn digest.
  def actor_reply(spawn, lifecycle:)
    Lain::Ext::Event.new(kind: :message, body: { "text" => "from the child", "lifecycle" => lifecycle },
                         causal_parents: [spawn.digest, "blake3:head"], from: "child", to: "parent")
  end

  def message_event(id, to: "human", from: "orchestrator")
    Lain::Ext::Event.new(kind: :message, payload_digest: "blake3:msg-#{id}", from:, to:)
  end

  def turn_event(causal_parents:)
    base = Lain::Ext::Event.new(role: "assistant", content: [{ "type" => "text", "text" => "ok" }])
    Lain::Ext::Event.new(kind: :turn, body: base.body, causal_parents:)
  end

  # The two records Approval::Parked::Queue writes around one gated call: the park
  # (an approval's Telemetry::AwaitingHuman) and the decision (the Pending itself,
  # whose #to_journal is the "approval_decision" record).
  def approval_park(tool: "bash", tool_use_id: "tu_1")
    Lain::Telemetry::AwaitingHuman.new(kind: "approval", ref: tool_use_id, summary: tool, requester: "agent", tool:,
                                       tool_use_id:)
  end

  def approval_decision(tool: "bash", tool_use_id: "tu_1", verdict: Lain::Approval::Verdict::Approve.new)
    effect = Lain::Effect::ToolCall.new(tool_use_id:, name: tool, input: {})
    pending = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 })
    pending.decide(verdict, surface: "tty")
    pending
  end

  # A RunClock whose clock does not move, so an example pinning the
  # publish-only-when-changed guard (or comparing #state against the file it
  # just wrote) never races a real monotonic second boundary through the
  # published durations.
  def frozen_run_clock(at: 1000.0) = Lain::RunClock.new(clock: -> { at })

  # The Source's own refusal record: a derivation the Messages API would have
  # rejected, carrying the consecutive streak that says whether this was one
  # awkward turn or a session that has stopped compacting.
  def derivation_refused(consecutive:)
    Lain::Compaction::Source::DerivationRefused.new(strategy: "spans", violations: "unanswered tool_use",
                                                    consecutive:)
  end

  # What a SUCCESSFUL derivation journals, on the same leg -- the record that
  # clears the streak.
  def context_derived
    Lain::Telemetry::ContextDerived.new(source_head: "blake3:src", derived_head: "blake3:drv",
                                        strategy: "spans", spans: [%w[blake3:a blake3:b]], cut: :offered,
                                        moved: 0, keep_last: 2)
  end

  def compaction_record
    Lain::Telemetry::Compaction.new(trigger: "token_threshold", cache_state: :cold, bytes_before: 100,
                                    bytes_after: 10, cost_saved: nil, cost_spent: nil, model: nil,
                                    collapse_strategy: "eager")
  end

  def cut_record(kind)
    Lain::Telemetry::CompactionCut.new(digest: "blake3:a", head: "blake3:h", strategy: "spans", kind:, parent: nil,
                                       supersedes: [],
                                       collapses: [{ "span" => %w[blake3:a blake3:b], "content" => [] }],
                                       plan_step_completions: 0)
  end

  around do |example|
    Dir.mktmpdir("status-feed-spec") do |dir|
      @dir = dir
      example.run
    end
  end

  def text(body) = [{ "type" => "text", "text" => body }]

  def path = File.join(@dir, "state.json")

  def published = JSON.parse(File.read(path))

  describe "cache_deadline" do
    it "is nil before any cache activity is observed" do
      feed = described_class.new(path:)

      feed << turn_usage(cache_read: 0, cache_creation: 0)

      expect(published["cache_deadline"]).to be_nil
    end

    it "pushes the absolute TTL deadline, not a countdown, when usage shows a cache read" do
      now = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now })

      feed << turn_usage(cache_read: 128)

      expect(published["cache_deadline"]).to eq((now + described_class::DEFAULT_CACHE_PROFILE[:ttl]).iso8601)
    end

    it "also slides on a cache WRITE (cache_creation_input_tokens), not only a read" do
      now = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now })

      feed << turn_usage(cache_creation: 4096)

      expect(published["cache_deadline"]).to eq((now + described_class::DEFAULT_CACHE_PROFILE[:ttl]).iso8601)
    end

    it "slides forward on a later warm turn rather than staying pinned to the first one" do
      t1 = Time.utc(2026, 7, 17, 12, 0, 0)
      t2 = t1 + 60
      now = t1
      feed = described_class.new(path:, clock: -> { now })
      feed << turn_usage(cache_read: 10)

      now = t2
      feed << turn_usage(cache_read: 10)

      expect(published["cache_deadline"]).to eq((t2 + described_class::DEFAULT_CACHE_PROFILE[:ttl]).iso8601)
    end

    it "publishes no deadline when the profile has no positive ttl, even for a usage with cache reads" do
      now = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now }, cache_profile: Lain::CacheProfile::NO_CACHING)

      feed << turn_usage(cache_read: 6998)

      expect(published["cache_deadline"]).to be_nil
    end

    it "resolves a callable profile on the first cache activity only, and once" do
      resolved = 0
      profile = lambda {
        resolved += 1
        { ttl: 60 }
      }
      now = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now }, cache_profile: profile)

      feed << turn_usage(cache_read: 0)
      expect(resolved).to eq(0)

      2.times { feed << turn_usage(cache_read: 10) }

      expect([resolved, published["cache_deadline"]]).to eq([1, (now + 60).iso8601])
    end

    # The scheduler must read a provider's actual cache mechanics, not
    # a fixed guess -- Anthropic's TTL differs from a future OpenAI-compatible
    # arm's, so pinning the ttl at 60 (not the 300s default) is what proves
    # the injected profile is actually consulted rather than the constant.
    it "derives the deadline from an injected cache_profile's ttl, not the hardcoded default" do
      now = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now }, cache_profile: { ttl: 60 })

      feed << turn_usage(cache_read: 10)

      expect(published["cache_deadline"]).to eq((now + 60).iso8601)
    end

    it "leaves the deadline exactly where it was on a cache-cold turn -- sliding, not decaying" do
      warm_at = Time.utc(2026, 7, 17, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { warm_at })
      feed << turn_usage(cache_read: 10)
      warm_deadline = published["cache_deadline"]

      feed << turn_usage(cache_read: 0, cache_creation: 0) # a later cold turn

      expect(published["cache_deadline"]).to eq(warm_deadline)
    end
  end

  # The ROUTING and what the feed publishes from it -- not the set itself. The
  # standing set, and the digest keying that makes a replay idempotent, belong
  # to {Lain::StatusFeed::Fleet} and are pinned in
  # spec/lain/status_feed/fleet_spec.rb. Every example here goes through the
  # feed's public surface on purpose: that is what makes them a check on the
  # delegation as well as on the derivation.
  describe "fleet" do
    it "reflects exactly the :spawn events observed, appended in order" do
      feed = described_class.new(path:)
      first = spawn_event("a")
      second = spawn_event("b")

      feed << first
      feed << second

      expect(published["fleet"]).to eq([first.digest, second.digest])
    end

    describe "the fullest child" do
      def child(feed, id, occupancy)
        launch = spawn_event(id)
        feed << launch
        feed << Lain::Telemetry::ChildProgress.new(spawn: launch.digest, turns: 3, occupancy:, ceiling: 25)
      end

      it "shows beside fleet while ctx stays the main chat's" do
        feed = described_class.new(path:)
        feed << turn_usage(input: 1_000)
        child(feed, "dev", 0.41)
        child(feed, "reviewer", 0.63)

        hud = Lain::StatusFeed::Reading.new(feed.state).hud(now: Time.now)

        expect(hud).to match(/agents 2 · ctx ~?\d+% max 63% · inbox 0/)
        expect(hud).not_to include("ctx 63%")
      end

      it "says nothing when no child reported a fill" do
        feed = described_class.new(path:)
        feed << spawn_event("a")

        expect(Lain::StatusFeed::Reading.new(feed.state).hud(now: Time.now)).to include("agents 1 · inbox 0")
      end

      it "stops counting a child once it has ended" do
        feed = described_class.new(path:)
        launch = spawn_event("a")
        feed << launch
        feed << Lain::Telemetry::ChildProgress.new(spawn: launch.digest, turns: 1, occupancy: 0.9)
        feed << spawn_completion(launch)

        expect(Lain::StatusFeed::Reading.new(feed.state).hud(now: Time.now)).not_to include("max ")
      end
    end

    it "grows on neither an ordinary :message nor a :turn -- only a :spawn names a fleet member" do
      feed = described_class.new(path:)

      feed << message_event("q")
      feed << turn_event(causal_parents: [])

      expect(published["fleet"]).to eq([])
    end

    it "never reaches into an in-process registry: an untouched StatusFeed with no events published starts empty" do
      feed = described_class.new(path:)

      feed << turn_usage # any event that is not itself a spawn

      expect(published["fleet"]).to eq([])
    end

    # A review probe redelivered the identical :spawn
    # event twice (a plausible journal replay / resume-after-crash salvage)
    # and asked whether the fleet grows a phantom duplicate for one real
    # spawn. It must not -- fleet is keyed by digest, so a redelivery is a
    # no-op update, not a second entry. Two SEPARATELY CONSTRUCTED events with
    # the same content address the same real spawn, which is the point of
    # content addressing: dedup is by digest, never by Ruby object identity.
    it "dedups a redelivered :spawn by digest -- a journal replay never grows a phantom fleet entry" do
      feed = described_class.new(path:)

      feed << spawn_event("a")
      feed << spawn_event("a") # a fresh Event object, same content address

      expect(published["fleet"]).to eq([spawn_event("a").digest])
    end

    # The delegation on the OTHER side: until a spawn's completion could be
    # recognised, `fleet` was the one published field that was a set of
    # identities with an add path and no remove path.
    it "retires a spawn on the completion that names it, so a finished child leaves the roster" do
      feed = described_class.new(path:)
      launch = spawn_event("a")
      feed << launch

      feed << spawn_completion(launch)

      expect(published["fleet"]).to eq([])
    end

    it "keeps a spawn whose completion carries no mark, and still publishes the next record" do
      feed = described_class.new(path:)
      launch = spawn_event("a")
      feed << launch
      unmarked = Lain::Ext::Event.new(kind: :message, body: { "result" => "the answer", "final" => "blake3:final" },
                                      causal_parents: [launch.digest, "blake3:final"], from: "child", to: "parent")

      feed << unmarked
      expect(published["fleet"]).to eq([launch.digest])

      feed << message_event("next", to: "human")
      expect(published["inbox_count"]).to eq(1)
    end

    it "keeps an actor that has only settled a turn -- settled rides every reply, not just the last" do
      feed = described_class.new(path:)
      launch = spawn_event("a")
      feed << launch

      feed << actor_reply(launch, lifecycle: Lain::StatusFeed::SpawnLifecycle::SETTLED)

      expect(published["fleet"]).to eq([launch.digest])
    end

    it "retires an actor on its farewell, which names the spawn digest it took as its address" do
      feed = described_class.new(path:)
      launch = spawn_event("a")
      feed << launch

      feed << actor_reply(launch, lifecycle: Lain::StatusFeed::SpawnLifecycle::STOPPED)

      expect(published["fleet"]).to eq([])
    end
  end

  describe "inbox_count" do
    it "counts :message events addressed to the human inbox that no committed turn has consumed" do
      feed = described_class.new(path:)
      question = message_event("q1", to: "human")

      feed << question

      expect(published["inbox_count"]).to eq(1)
    end

    it "leaves a note the human typed to the running agent out of the count" do
      feed = described_class.new(path:)
      notes = Lain::Context::Mailbox::Live.new(recipient: Lain::EventLog::ChainWriter.method(:correlation_of),
                                               observer: feed.method(:<<))
      timeline = CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => "go" }])
      notes.post(from: Lain::Tools::AskHuman::HUMAN, text: "prefer Syncthing")

      written = notes.capture(timeline).folded

      expect([written.size, published["inbox_count"]]).to eq([1, 0])
    end

    it "ignores messages addressed elsewhere" do
      feed = described_class.new(path:)

      feed << message_event("w1", to: "worker")

      expect(published["inbox_count"]).to eq(0)
    end

    it "drops a message from the count once a committed turn names it a causal parent (Projection#pending's rule)" do
      feed = described_class.new(path:)
      question = message_event("q1", to: "human")
      feed << question

      feed << turn_event(causal_parents: [question.digest])

      expect(published["inbox_count"]).to eq(0)
    end

    # The shipped example above used a synthetic :turn
    # built straight from the question's digest. The REAL Tools::AskHuman#reply
    # shape is an A :message (from: "human", causal_parents: [Q.digest]) --
    # and EventLog::Projection#pending's own doc is explicit that a :message's
    # causal_parents is lineage, never consumption: "Consumption counts :turn
    # edges ONLY". So the human answering does NOT retire their own question;
    # only a LATER :turn (an assistant commit whose folded mailbox names Q) does.
    #
    # Retiring on this A instead was investigated once and REFUSED, and the
    # refusal still stands: {Frontend::Neovim::InboxView}'s parity spec pins
    # this class and the nvim inbox view to agreeing at every step on exactly
    # this rule, and retiring on a reply would break it. The live over-count
    # that made the question worth asking was a different defect with a
    # different fix -- the committed turn reaches this sink as a
    # {Lain::Telemetry::TurnUsage}, not as a :turn Event -- and it is fixed, in
    # the "retiring off the record the tee actually carries" group below.
    it "an AskHuman-shaped reply does not retire the question by itself; only a later :turn's causal_parents does" do
      feed = described_class.new(path:)
      asker = "orchestrator"
      question = Lain::Ext::Event.new(kind: :message, payload_digest: "blake3:q", from: asker, to: "human")
      feed << question
      expect(published["inbox_count"]).to eq(1)

      # Exactly Tools::AskHuman#reply's shape: the answer is FROM "human", TO
      # the asker, citing Q's digest as its causal parent -- and it is a
      # :message, not a :turn.
      answer = Lain::Ext::Event.new(kind: :message, payload_digest: "blake3:a", from: "human", to: asker,
                                    causal_parents: [question.digest])
      feed << answer
      expect(published["inbox_count"]).to eq(1) # still pending: the human already answered, but nothing consumed it

      feed << turn_event(causal_parents: [question.digest]) # the assistant commit that actually folds Q in
      expect(published["inbox_count"]).to eq(0)
    end

    # Measured live 2026-08-25: the HUD said 2 while `lain://inbox` drew
    # one. The :turn Event every example above hands this feed NEVER REACHES IT
    # in a live chat -- SessionRecord::Scribe#catch_up appends committed turns
    # to the session journal, not to the tee -- so the count only ever climbed.
    # What the tee does carry for a commit is the Telemetry::TurnUsage naming
    # the head, and these examples drive that record, which is the one a live
    # chat actually delivers.
    describe "retiring off the record the tee actually carries" do
      let(:store) { CoreGraph.store }

      def stored_question(question: "which db?", from: "orchestrator")
        parent = CoreGraph.timeline(store:).commit(role: :user, content: text("seed #{question}"))
        Lain::EventLog::ChainWriter.new.put(parent, kind: :message, from:, to: "human",
                                                    causal_parents: [], body: { "question" => question })
      end

      # The delivery commit's shape: a committed chain whose head turn cites
      # the questions it folded in.
      def commit_citing(*digests)
        CoreGraph.timeline(store:)
                 .commit(role: :user, content: text("hi"))
                 .commit(role: :assistant, content: text("asking"), causal_parents: digests)
                 .head_digest
      end

      it "retires an answered question off the committed turn's usage record, not off a :turn Event" do
        feed = described_class.new(path:, store:)
        question = stored_question
        feed << question
        expect(published["inbox_count"]).to eq(1)

        feed << turn_usage(digest: commit_citing(question.digest))

        expect(published["inbox_count"]).to eq(0)
      end

      it "retires nothing for a commit that cited no question" do
        feed = described_class.new(path:, store:)
        feed << stored_question

        feed << turn_usage(digest: commit_citing)

        expect(published["inbox_count"]).to eq(1)
      end

      # ChatLaunch builds this feed before Wiring exists, so the run's Store is
      # bound later; until it is, a head names nothing this feed can resolve.
      it "counts a question that arrived before any Store was bound rather than raising on the commit" do
        feed = described_class.new(path:)
        question = stored_question
        feed << question
        head = commit_citing(question.digest)

        expect { feed << turn_usage(digest: head) }.not_to raise_error

        expect(published["inbox_count"]).to eq(1)
      end

      it "retires once the run's Store is bound -- the live chat's order, ChatLaunch builds and Wiring binds" do
        feed = described_class.new(path:)
        question = stored_question
        feed << question
        head = commit_citing(question.digest)

        feed.bind_store(store)
        feed << turn_usage(digest: head)

        expect(published["inbox_count"]).to eq(0)
      end

      # The chain walk is the only thing here that can fail, and it must fail
      # as a miss: this sink rides the JournalTee, which re-raises into the
      # agent loop, so a head the store cannot resolve may not cost the turn.
      it "treats a head the bound Store does not hold as a miss, never a raise" do
        feed = described_class.new(path:, store: CoreGraph.store)
        question = stored_question
        feed << question

        expect { feed << turn_usage(digest: commit_citing(question.digest)) }.not_to raise_error

        expect(published["inbox_count"]).to eq(1)
      end

      # Both carriers write the same standing `@consumed` set, so a replayed
      # log that delivers BOTH retires once and never goes negative.
      it "is idempotent across both carriers -- the usage record and a replayed :turn Event" do
        feed = described_class.new(path:, store:)
        question = stored_question
        feed << question

        feed << turn_usage(digest: commit_citing(question.digest))
        feed << turn_event(causal_parents: [question.digest])

        expect(published["inbox_count"]).to eq(0)
      end

      # The two derivations that ride this same record are the CONTRACTED ones
      # -- `run_tokens` is the published form of Accounting#usage -- so a walk
      # that cannot resolve the head must cost neither them nor the turn. The
      # head here names a stored BODY rather than a turn (ChainWriter puts one
      # per message), which the walk answers with a NoMethodError; the
      # accounting is derived AHEAD of the walk for that reason, and the walk
      # answers a miss rather than raising.
      it "still pays the turn's tokens when the head's chain cannot be walked at all" do
        feed = described_class.new(path:, store:)
        question = stored_question
        feed << question

        expect { feed << turn_usage(digest: question.payload_digest, input: 10, output: 5) }.not_to raise_error

        expect(published["run_tokens"]).to eq(15)
        expect(published["inbox_count"]).to eq(1)
      end

      # slide_cache_deadline and occupancy already rode this record; retirement
      # joined them and may not have disturbed either.
      it "leaves the cache deadline and the occupancy the same record already derived untouched" do
        now = Time.utc(2026, 8, 25, 12, 0, 0)
        feed = described_class.new(path:, store:, clock: -> { now })
        question = stored_question
        feed << question

        feed << turn_usage(digest: commit_citing(question.digest), cache_read: 128, input: 1_000)

        expect(published["cache_deadline"]).to eq((now + described_class::DEFAULT_CACHE_PROFILE[:ttl]).iso8601)
        expect(published["occupancy"]).to eq(1_128.fdiv(Lain::ContextWindow::CONSERVATIVE_FALLBACK))
      end
    end

    # A RELAYED question -- one a subagent asked, re-addressed to the human
    # under its parent's correlation -- is retired by the CHILD's own answering
    # turn, and that turn never reaches this tee: SessionRecord::Scribe keeps a
    # spawned chain's turns in the session file, because routing one costs the
    # child's whole transcript. So the count climbed forever, measured live: a
    # question the human had answered stayed listed for the rest of the session.
    #
    # What the Scribe promotes instead is the one fact this sink needs and a
    # turn record is not -- the digests that turn consumed -- as a
    # Telemetry::QuestionsConsumed. It is admitted BY CLASS, like every other
    # closed-vocabulary record here: a record that merely ANSWERED the right
    # methods would retire on one inbox surface and not the other, which is
    # exactly what the nvim view's parity spec exists to forbid.
    describe "retiring a relayed subagent question" do
      let(:store) { CoreGraph.store }

      def stored_question(question: "which db?", from: "orchestrator")
        parent = CoreGraph.timeline(store:).commit(role: :user, content: text("seed #{question}"))
        Lain::EventLog::ChainWriter.new.put(parent, kind: :message, from:, to: "human",
                                                    causal_parents: [], body: { "question" => question })
      end

      def commit_citing(*digests)
        CoreGraph.timeline(store:)
                 .commit(role: :user, content: text("hi"))
                 .commit(role: :assistant, content: text("asking"), causal_parents: digests)
                 .head_digest
      end

      # Built through the record's own `from_event`, over a real `:turn` Event,
      # so this drives the promotion the Scribe performs rather than a hand-made
      # value that could drift from it.
      def consumption(*digests) = Lain::Telemetry::QuestionsConsumed.from_event(turn_event(causal_parents: digests))

      it "drops a relayed question from the count once the child's turn publishes its consumption edges" do
        feed = described_class.new(path:)
        question = message_event("q1", to: "human")
        feed << question
        expect(published["inbox_count"]).to eq(1)

        feed << consumption(question.digest)

        expect(published["inbox_count"]).to eq(0)
      end

      # The run's own question has no relay hop and retires off its own
      # committed turn's usage record. Both carriers write the one standing
      # consumed set, so driving both through ONE feed is what shows the new arm
      # settles the relayed question WITHOUT disturbing the parent's.
      it "leaves the run's own question retiring off its committed turn, in the same feed" do
        feed = described_class.new(path:, store:)
        relayed = message_event("q1", to: "human")
        own = stored_question
        feed << relayed
        feed << own
        expect(published["inbox_count"]).to eq(2)

        feed << consumption(relayed.digest)
        expect(published["inbox_count"]).to eq(1)

        feed << turn_usage(digest: commit_citing(own.digest))
        expect(published["inbox_count"]).to eq(0)
      end

      it "keeps a relayed question counted when a child turn consumed something else" do
        feed = described_class.new(path:)
        question = message_event("q1", to: "human")
        feed << question

        feed << consumption(message_event("q2", to: "human").digest)

        expect(published["inbox_count"]).to eq(1)
      end
    end
  end

  # Scenario: the waiting count falls when each wait closes
  describe "waiting" do
    def gate_wait(digest) = Lain::Telemetry::AwaitingHuman.new(kind: "gate", ref: digest, summary: "Approve?")

    def question_wait(digest) = Lain::Telemetry::AwaitingHuman.new(kind: "question", ref: digest, summary: "Which?")

    def gate_decision(digest, verdict: Lain::Approval::Verdict::Approve.new)
      Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "alpha", stage: "research", verdict:,
                                   answered_by: "human", policy: "interactive", latency: 1.0)
    end

    it "counts an open approval, gate and question, and falls by one as each is answered" do
      feed = described_class.new(path:)
      feed << approval_park(tool_use_id: "tu_1") << gate_wait("blake3:plan") << question_wait("blake3:q")
      counts = [published["waiting"]]

      [approval_decision(tool_use_id: "tu_1"), gate_decision("blake3:plan"),
       Lain::Telemetry::QuestionsConsumed.new(turn: nil, digests: ["blake3:q"])].each do |closing|
        feed << closing
        counts << published["waiting"]
      end

      expect(counts).to eq([3, 2, 1, 0])
    end

    it "publishes an open approval and an open gate as 1 pending approval and 2 waiting" do
      feed = described_class.new(path:)

      feed << approval_park(tool_use_id: "tu_1") << gate_wait("blake3:plan")

      expect([published["approvals_pending"], published["waiting"]]).to eq([1, 2])
    end

    it "counts a wave's waits as the one question they share" do
      feed = described_class.new(path:)
      %w[b c d].each do |id|
        feed << Lain::Telemetry::AwaitingHuman.new(kind: "gate", ref: "blake3:#{id}", summary: "Approve the wave?",
                                                   question_key: "blake3:wave", issue_id: id)
      end
      feed << approval_park(tool_use_id: "tu_1")
      counts = [published["waiting"]]

      %w[b c d].each do |id|
        feed << gate_decision("blake3:#{id}")
        counts << published["waiting"]
      end

      expect(counts).to eq([2, 2, 2, 1])
    end

    # A hold pauses the work until the human speaks again, so the gate still waits on them.
    it "keeps a held gate waiting, where a denial closes it" do
      feed = described_class.new(path:)
      feed << gate_wait("blake3:held") << gate_wait("blake3:denied")

      feed << gate_decision("blake3:held", verdict: Lain::Approval::Verdict::Hold.new(note: "after lunch"))
      feed << gate_decision("blake3:denied", verdict: Lain::Approval::Verdict::Deny.new)

      expect(published["waiting"]).to eq(1)
    end

    it "closes each wait whose closing record arrives read back from a file" do
      feed = described_class.new(path:)
      feed << approval_park(tool_use_id: "tu_1") << gate_wait("blake3:plan") << question_wait("blake3:q")

      [approval_decision(tool_use_id: "tu_1").to_journal, gate_decision("blake3:plan").to_journal,
       Lain::Telemetry::QuestionsConsumed.new(turn: nil, digests: ["blake3:q"]).to_journal].each do |line|
        feed << Lain::Telemetry.read(JSON.parse(JSON.generate(line)), strict: false)
      end

      expect([published["waiting"], published["approvals_pending"]]).to eq([0, 0])
    end

    it "is not moved by a decision on a gate nobody waited on" do
      feed = described_class.new(path:)
      feed << gate_wait("blake3:plan")

      feed << gate_decision("blake3:other")

      expect(published["waiting"]).to eq(1)
    end

    # A deferred park is journaled after the decision that parked its gate, so
    # nothing later in this run would ever close it.
    it "does not count a gate parked for the morning review" do
      feed = described_class.new(path:)

      feed << Lain::Telemetry::AwaitingHuman.new(kind: "gate", ref: "blake3:plan", summary: "Approve?", deferred: true)

      expect(published["waiting"]).to eq(0)
    end
  end

  # The one state a human is actually asked to ACT on. The park record and
  # the decision record are written by Approval::Parked::Queue around the same gated
  # call and both ride the tee this sink sits in -- but the decision carries
  # NO tool_use_id, so the pair is counted, never keyed.
  describe "egress flags" do
    def flag(turn: 2, shapes: ["jwt"])
      Lain::Telemetry::EgressRefused::Flagged.new(host: "api.example.com", regions: 1, values: 0, turn:,
                                                  part: "the messages", shapes:)
    end

    it "publishes how many flags the chat has not looked at yet" do
      feed = described_class.new(path:)

      feed << flag
      feed << flag(turn: 3)

      expect(published["egress_flagged"]).to eq(2)
    end

    it "publishes none before any flag, and it stays in the HUD only while there are some" do
      feed = described_class.new(path:)
      feed << turn_usage

      expect([published["egress_flagged"], published["hud"]]).to match([0, a_string_matching(/\A(?!.*flagged)/)])
      feed << flag
      expect(published["hud"]).to include("flagged 1")
    end

    it "hands the flags over once and resets the count, so the HUD drops it" do
      feed = described_class.new(path:)
      feed << flag(turn: 2)
      feed << flag(turn: 5)

      taken = feed.take_egress_flags

      expect([taken.map(&:turn), feed.take_egress_flags, published["egress_flagged"]]).to eq([[2, 5], [], 0])
      expect(published["hud"]).not_to include("flagged")
    end
  end

  describe "approvals_pending" do
    it "reports one pending approval once a tool call parks awaiting a verdict" do
      feed = described_class.new(path:)

      feed << approval_park(tool_use_id: "tu_1")

      expect(published["approvals_pending"]).to eq(1)
    end

    describe "asking tmux to repaint" do
      let(:asked) { [] }
      let(:tmux) { instance_double(Lain::CLI::Up::Tmux).tap { |t| allow(t).to receive(:run) { |*argv, **| asked << argv } } }
      let(:feed) do
        described_class.new(path:, repaint: Lain::CLI::HudRepaint.new(tmux:))
      end

      it "sends exactly 1 refresh-client -S for a parked approval, and none for a publish that keeps the count" do
        feed << approval_park(tool_use_id: "tu_1")
        feed << turn_usage(cache_read: 1)
        feed << turn_usage(cache_read: 2)

        expect(asked).to eq([%w[refresh-client -S]])
      end

      it "sends another the moment the approval is decided" do
        feed << approval_park(tool_use_id: "tu_1")
        feed << approval_decision(tool_use_id: "tu_1")

        expect(asked.size).to eq(2)
      end

      it "sends nothing when no approval ever parked" do
        feed << turn_usage(cache_read: 1)

        expect(asked).to be_empty
      end
    end

    it "reports no pending approvals once the parked call is decided" do
      feed = described_class.new(path:)
      feed << approval_park(tool_use_id: "tu_1")

      feed << approval_decision(tool_use_id: "tu_1")

      expect(published["approvals_pending"]).to eq(0)
    end

    it "counts each concurrently parked call, since two gated fibers park independently" do
      feed = described_class.new(path:)

      feed << approval_park(tool_use_id: "tu_1")
      feed << approval_park(tool_use_id: "tu_2")

      expect(published["approvals_pending"]).to eq(2)
    end

    # The queue's `degrade` path writes a journal_error INSTEAD of the park
    # when the announcement write raises, and a cancelled requester can orphan
    # a park outright -- so a decision with no counted park is reachable, and
    # a negative count would be a nonsense reading on a status bar.
    it "floors at zero when a decision arrives with no counted park" do
      feed = described_class.new(path:)

      feed << approval_decision(tool_use_id: "tu_never_announced")

      expect(published["approvals_pending"]).to eq(0)
    end

    # Approval::Parked::Queue#degrade's stand-in record, verbatim. The park or the
    # decision HAPPENED; only its evidence failed to serialize, and the record
    # names which class it stood in for. Counting it is what keeps a lost
    # DECISION from leaving the published count high for the life of the run --
    # the one half of the broken pair that never heals on its own.
    def degraded(entry_class)
      { "type" => "journal_error", "error" => "IOError: closed stream", "entry_class" => entry_class.name }
    end

    it "counts a park whose announcement could not be journaled" do
      feed = described_class.new(path:)

      feed << degraded(Lain::Telemetry::AwaitingHuman)

      expect(published["approvals_pending"]).to eq(1)
    end

    it "clears a park whose decision could not be journaled, which would otherwise never heal" do
      feed = described_class.new(path:)
      feed << approval_park

      feed << degraded(Lain::Approval::Parked::Queue::Pending)

      expect(published["approvals_pending"]).to eq(0)
    end

    it "ignores a journal_error raised over anything else" do
      feed = described_class.new(path:)
      feed << approval_park

      feed << degraded(Lain::Telemetry::TurnUsage)

      expect(published["approvals_pending"]).to eq(1)
    end

    # Async::Stop descends from Exception, NOT StandardError, so a stop
    # delivered inside the announcement write escapes record_evidence outright:
    # neither record is written and nothing is orphaned. Pinned because the
    # class doc makes that claim, and it is the reason the degrade path -- not
    # cancellation -- is the one that actually breaks the pair.
    it "is the degrade path, not cancellation, that can break the pair" do
      expect(Async::Stop.ancestors).not_to include(StandardError)
    end
  end

  # The run's own measures, published as PLAIN DURATIONS beside the one
  # absolute deadline (cache_deadline) -- a renderer ticks the deadline
  # locally, but elapsed/idle/since_compaction are monotonic readings, never
  # wall-clock instants.
  describe "the run's own measures" do
    it "reports the elapsed and idle seconds, and no compaction age when nothing has compacted" do
      now = 0.0
      run_clock = Lain::RunClock.new(clock: -> { now })
      feed = described_class.new(path:, run_clock:)
      now = 60.0
      run_clock.record_input

      now = 90.0
      feed << spawn_event("a")

      expect(published.values_at("elapsed", "idle", "since_compaction")).to eq([90, 30, nil])
    end

    # RunClock's own `#<<` moves only on a Telemetry::Compaction, and this sink
    # is where the fan-out reaches it: the feed publishes the clock's readings,
    # so the feed is what feeds it.
    it "reports the compaction age once a compaction record reaches the feed" do
      now = 0.0
      run_clock = Lain::RunClock.new(clock: -> { now })
      feed = described_class.new(path:, run_clock:)

      feed << compaction_record
      now = 45.0
      feed << spawn_event("a")

      expect(published["since_compaction"]).to eq(45)
    end

    # The compaction's AGE is a measure, and the publish guard compares only
    # #observed -- so without the compaction COUNT in there, the record would
    # move nothing compared, earn no write, and the file would go on saying
    # "never compacted".
    it "publishes the compaction on the record itself, not on the next unrelated event" do
      feed = described_class.new(path:)
      feed << spawn_event("a")

      feed << compaction_record

      expect(published["compactions"]).to eq(1)
      expect(published["since_compaction"]).to eq(0)
    end

    it "counts a second compaction, so a repeat is a change and not a no-op" do
      feed = described_class.new(path:)

      feed << compaction_record
      feed << compaction_record

      expect(published["compactions"]).to eq(2)
    end

    it "counts a handoff cut and resets the compaction age" do
      now = 0.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))

      feed << cut_record("handoff")
      now = 5.0
      feed << spawn_event("a")

      expect(published.values_at("compactions", "since_compaction")).to eq([1, 5])
    end

    it "counts an advance once, by its Compaction record and not its cut" do
      feed = described_class.new(path:)

      feed << compaction_record
      feed << cut_record("advance")

      expect(published["compactions"]).to eq(1)
    end
  end

  # `Compaction::Source::Derived` counts consecutive derivation refusals and
  # journals the streak, and until recently nothing in `lib/` read it. Both
  # ends of the streak ride ONE channel -- the journal the
  # Backend hands the Source is the tee this feed sits in -- so a refusal
  # raises the streak here and the `context_derived` of a successful
  # derivation clears it.
  describe "a spawned child's payments" do
    def payment(input, spawn: nil)
      Lain::Telemetry::TurnUsage.new(digest: "blake3:t", model: "child", stop_reason: :end_turn,
                                     usage: Lain::Usage.new(input_tokens: input, cache_read_input_tokens: 9).to_h,
                                     spawn:)
    end

    it "add to the run's spend and move neither the window reading nor the cache deadline" do
      feed = described_class.new(path:)
      payments = described_class::ChildPayments.new(feed)

      payments << payment(40, spawn: "blake3:spawn") << payment(500)

      expect(published.values_at("run_tokens", "occupancy", "cache_deadline")).to eq([49, nil, nil])
    end
  end

  # The judge's round trip is journaled as a payment, but its prompt is not the chat's context.
  describe "the judge's payment" do
    it "adds to the run's spend once and moves neither the window reading nor the cache deadline" do
      feed = described_class.new(path:)
      judged = Lain::Telemetry::TurnUsage.new(digest: "blake3:request", model: "claude-opus-4-8",
                                              stop_reason: :end_turn, requester: :auto_approver,
                                              usage: Lain::Usage.new(input_tokens: 500_000,
                                                                     cache_read_input_tokens: 9).to_h)

      feed << judged
      described_class::ChildPayments.new(feed) << judged

      expect(published.values_at("run_tokens", "occupancy", "cache_deadline")).to eq([nil, nil, nil])
    end
  end

  # A judge's or summarizer's answer is paid in dollars toward --max-cost and
  # never in the chat's tokens, so the HUD counts it the same way.
  describe "a tier's payment" do
    let(:shared) { Lain::Budget::Shared.new }

    def answered(input) = text_response("ok", model: "claude-opus-5-5", usage: Lain::Usage.new(input_tokens: input))

    def tier_paid(response, requester:)
      shared.pay(Lain::Budget::Spent.of(response, prices: Lain::PriceBook.default, clock: -> { Time.now.utc }))
      Lain::Telemetry::TurnUsage.new(digest: "blake3:request-#{requester}", model: response.model,
                                     stop_reason: :end_turn, usage: response.usage.to_h, requester:)
    end

    it "adds its dollars once, beside its oracle answer, and none of its tokens" do
      feed = described_class.new(path:)
      paid = tier_paid(answered(10_000), requester: :summarizer)

      feed << paid << oracle_answer
      described_class::ChildPayments.new(feed) << paid

      expect(published.values_at("run_dollars", "run_tokens", "occupancy")).to eq(["0.04", nil, nil])
    end

    it "shows the same dollars the ceiling holds the chat to" do
      feed = described_class.new(path:)
      accounting = Lain::Agent::Accounting.new(journal: feed, spend: shared)
      payments = described_class::ChildPayments.new(feed)

      accounting.observe(answered(20_000), digest: "blake3:turn")
      payments << tier_paid(answered(10_000), requester: :auto_approver)
      payments << tier_paid(answered(5_000), requester: :summarizer)

      expect(published["run_dollars"]).to eq(accounting.spent.dollars.amount.to_s("F"))
      expect(published["run_dollars"]).to eq("0.14")
    end
  end

  describe "the derivation refusal streak" do
    it "starts at zero, because nothing has refused yet" do
      feed = described_class.new(path:)

      feed << spawn_event("a")

      expect(published["derivation_refusal_streak"]).to eq(0)
    end

    # The streak the RECORD carries, never a count kept here: the Source owns
    # the reset and the increment, and a second tally in this sink could only
    # ever come to disagree with it.
    it "reports the streak the refusal record carries" do
      feed = described_class.new(path:)

      feed << derivation_refused(consecutive: 3)

      expect(published["derivation_refusal_streak"]).to eq(3)
    end

    # The compactions/since_compaction argument, one field over: the streak is
    # derived from an EVENT, so it belongs in the change token. Without it a
    # refusal would move nothing compared, earn no write, and the file would go
    # on saying compaction was healthy.
    it "publishes on the refusal itself, not on the next unrelated event" do
      feed = described_class.new(path:)
      feed << spawn_event("a")

      feed << derivation_refused(consecutive: 1)

      expect(published["derivation_refusal_streak"]).to eq(1)
    end

    # The other end of the same channel. A successful derivation journals a
    # `context_derived` to the journal that carried the refusals, which is what
    # lets the reading clear without this sink guessing at a timeout.
    it "clears the streak when a derivation succeeds" do
      feed = described_class.new(path:)
      feed << derivation_refused(consecutive: 2)

      feed << context_derived

      expect(published["derivation_refusal_streak"]).to eq(0)
    end
  end

  # How full the live model's window the last turn left it, derived
  # from the SAME TurnUsage record the cache deadline slides on -- the record
  # names both the tokens and the model, so no live Agent is consulted.
  describe "occupancy" do
    def sized_turn_usage(input_tokens:, model: "claude-opus-4-8")
      Lain::Telemetry::TurnUsage.new(
        digest: "blake3:turn", model:, stop_reason: :end_turn,
        usage: { "input_tokens" => input_tokens, "output_tokens" => 5,
                 "cache_read_input_tokens" => 0, "cache_creation_input_tokens" => 0 }
      )
    end

    # What a truncated stream journals: a well-formed record naming a real
    # model, every billed field zero.
    def zero_turn_usage
      Lain::Telemetry::TurnUsage.new(
        digest: "blake3:zero", model: "claude-opus-4-8", stop_reason: :end_turn,
        usage: { "input_tokens" => 0, "output_tokens" => 0,
                 "cache_read_input_tokens" => 0, "cache_creation_input_tokens" => 0 }
      )
    end

    it "reports 0.5 for a turn filling half the model's context window" do
      feed = described_class.new(path:)

      feed << sized_turn_usage(input_tokens: 500_000)

      expect(published["occupancy"]).to eq(0.5)
    end

    # A provider that refused a prompt for not fitting its context measured it
    # exactly, and the run's own Agent takes that count as its reading -- so
    # this surface takes it too, or the prompt line and the HUD tell a human two
    # different stories about the one context that just overflowed.
    context "when a prompt was refused for not fitting the context" do
      def pressure(prompt_tokens:, model: "claude-opus-4-8", spawn: nil)
        Lain::Telemetry::WindowPressure.new(kind: :over_window, source: "ollama", model:,
                                            request_digest: "blake3:refused", prompt_tokens:, window_tokens: 8192,
                                            stands_on: nil, spawn:)
      end

      it "publishes the refused prompt's exact count as the occupancy" do
        feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: { "qwen3" => 8192 }))
        feed << sized_turn_usage(input_tokens: 4096, model: "qwen3:4b")

        feed << pressure(prompt_tokens: 12_011, model: "qwen3:4b")

        expect(published["occupancy"]).to eq(12_011.fdiv(8192))
        expect(published["unmeasured_turns"]).to eq(0)
      end

      it "adds nothing to what the run spent, since nothing was generated" do
        feed = described_class.new(path:)
        feed << sized_turn_usage(input_tokens: 500_000)

        feed << pressure(prompt_tokens: 900_000)

        expect(published["run_tokens"]).to eq(500_005)
      end

      # A child's refusal counts ITS prompt against ITS window on a chain this
      # run never rendered, so folding it would retag the parent's reading with
      # a turn the parent's chain does not hold -- and leave the HUD reporting a
      # context the human cannot act on.
      it "leaves the parent's reading where it stood when the refusal was a child's" do
        feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: { "qwen3" => 8192 }))
        feed << sized_turn_usage(input_tokens: 4096, model: "qwen3:4b")

        feed << pressure(prompt_tokens: 12_011, model: "qwen3:4b", spawn: "diff_critic")

        expect(published["occupancy"]).to eq(4096.fdiv(8192))
        expect(published["unmeasured_turns"]).to eq(0)
      end
    end

    # A reading is about the chain it was taken on, and the Agent reads one as
    # absent once that chain is gone. This sink follows the same rule off the
    # records that move the head, so the prompt line and the HUD agree after a
    # rewind. The chains here are real, because the question is ancestry.
    context "when the chain moves under the reading" do
      let(:store) { Lain::Dag::Factory.store }
      let(:line) do
        %w[user assistant user
           assistant].each_with_index.inject(Lain::Dag::Factory.timeline(store:)) do |grown, (role, index)|
          grown.commit(role:, content: [{ "type" => "text", "text" => "turn #{index}" }])
        end
      end
      let(:book) { Lain::ContextWindow.new(windows: { "qwen3" => 8192 }) }

      def digest(index) = line.to_a[index].digest

      def answered(index, input_tokens: 4096)
        Lain::Telemetry::TurnUsage.new(
          digest: digest(index), model: "qwen3:4b", stop_reason: :end_turn,
          usage: { "input_tokens" => input_tokens, "output_tokens" => 5,
                   "cache_read_input_tokens" => 0, "cache_creation_input_tokens" => 0 }
        )
      end

      def refused(stands_on: digest(3), prompt_tokens: 9_000)
        Lain::Telemetry::WindowPressure.new(kind: :over_window, source: "ollama", model: "qwen3:4b",
                                            request_digest: "blake3:refused", prompt_tokens:, window_tokens: 8192,
                                            stands_on:)
      end

      def rewound(to:) = Lain::SessionRecord.rewound(from: line.head_digest, to:)

      def feed = @feed ||= described_class.new(path:, context_window: book, store:)

      it "spells the rewind record the way the session record writes it" do
        expect(described_class::REWOUND).to eq(Lain::SessionRecord::REWOUND_TYPE)
      end

      it "publishes absence, never zero, once a rewind drops the turn the reading was taken at" do
        feed << answered(3)

        feed << rewound(to: digest(1))

        expect(published["occupancy"]).to be_nil
        expect(published["window_guessed"]).to be_nil
      end

      it "keeps a reading whose turn the rewind left on the chain" do
        feed << answered(1)

        feed << rewound(to: digest(2))

        expect(published["occupancy"]).to eq(0.5)
      end

      it "keeps a refused count through the withdrawal that follows it, which moves no record" do
        feed << answered(3)

        feed << refused

        expect(published["occupancy"]).to eq(9_000.fdiv(8192))
      end

      # The record names the turn the count stands on, so nothing is inferred
      # from the head this sink last heard of: a refusal on a prompt a resend
      # rewound onto stands beneath that prompt, not on it.
      it "tags a refused count with the turn its record names, not the head it last heard" do
        feed << answered(3)
        feed << rewound(to: digest(2))
        feed << refused(stands_on: digest(1))

        feed << rewound(to: digest(1))

        expect(published["occupancy"]).to eq(9_000.fdiv(8192))
      end

      it "stands a refused count taken beneath a root prompt on every chain, the empty one included" do
        feed << refused(stands_on: nil)

        feed << rewound(to: nil)

        expect(published["occupancy"]).to eq(9_000.fdiv(8192))
      end

      it "starts the unmeasured streak again when a rewind drops the reading" do
        feed << answered(3)
        feed << Lain::Telemetry::TurnUsage.new(digest: digest(3), model: "qwen3:4b", stop_reason: :end_turn,
                                               usage: nil)
        expect(published["unmeasured_turns"]).to eq(1)

        feed << rewound(to: digest(1))

        expect(published["unmeasured_turns"]).to eq(0)
      end

      it "drops a refused count once a rewind takes the turn below the refused prompt" do
        feed << answered(3)
        feed << refused

        feed << rewound(to: digest(1))

        expect(published["occupancy"]).to be_nil
      end

      it "keeps a refused count through a fold that cuts the next prompt from the turn it stood on" do
        feed << answered(3)
        feed << refused

        feed << Lain::SessionRecord.retreat(from: "blake3:stranded", to: digest(3), landing: "blake3:folded")

        expect(published["occupancy"]).to eq(9_000.fdiv(8192))
      end

      it "does not bring a dropped reading back when a stopped ask re-reads the book" do
        feed << answered(3)
        feed << rewound(to: digest(1))

        feed << Lain::Telemetry::RunInterrupted.new(head: digest(1), reason: :stopped)

        expect(published["occupancy"]).to be_nil
      end

      it "takes the next reading as usual after a dropped one" do
        feed << answered(3)
        feed << rewound(to: digest(1))

        feed << answered(3, input_tokens: 2048)

        expect(published["occupancy"]).to eq(0.25)
      end
    end

    # The Agent and this sink read a refused count off one tag: the Agent names
    # it as it calls the model, and the refusal record the model phase writes
    # carries it here. Driven through a real Agent and a real RequestBudget, so
    # the record is the one production writes; the rewinds reach the feed as
    # the session record's own `rewound` records.
    context "when the Agent and the feed read one refused count" do
      let(:store_book) { Lain::ContextWindow.new(windows: { "qwen3" => 8192 }) }
      let(:refusal_class) { Class.new(Lain::Error) { include Lain::WindowExceeded } }
      let(:feed) { described_class.new(path:, context_window: store_book) }

      def refusal = refusal_class.new("too long", prompt_tokens: 12_011, window_tokens: 8192, source: "spec")

      def answer(stop_reason: :end_turn)
        text_response("yo", stop_reason:, usage: Lain::Usage.new(input_tokens: 4096, output_tokens: 1),
                            model: "qwen3:4b")
      end

      def scripted(*outcomes)
        Class.new do
          define_method(:initialize) { |list| @list = list }
          define_method(:complete) do |_request|
            outcome = @list.shift || raise("script exhausted")
            outcome.is_a?(Exception) ? raise(outcome) : outcome
          end
        end.new(outcomes)
      end

      def agent_over(*outcomes)
        budget = Lain::Middleware::RequestBudget.new(journal: feed)
        agent = Lain::Agent.new(provider: scripted(*outcomes), toolset: CoreGraph.toolset([EchoTool.new]),
                                context: CoreGraph.context(model: "qwen3:4b"), journal: feed,
                                model_middleware: Lain::Middleware::Stack.new([budget]))
        feed.bind_store(agent.timeline.store)
        agent
      end

      def rewind(agent)
        from = agent.timeline.head_digest
        agent.rewind(1)
        feed << Lain::SessionRecord.rewound(from:, to: agent.timeline.head_digest)
      end

      def agreed(agent) = [agent.occupancy(context_window: store_book), feed.state["occupancy"]]

      # What an nvim resend does: rewind onto the prompt, then run it again.
      # A refusal there is not withdrawn, and `/rewind 1` lands beneath it.
      it "agrees after a resend's refusal and a rewind onto the prompt's parent" do
        agent = agent_over(answer, answer, refusal)
        agent.ask("one")
        agent.ask("two")
        rewind(agent)
        expect { agent.run }.to raise_error(Lain::WindowExceeded)

        rewind(agent)

        expect(agreed(agent)).to eq([12_011.fdiv(8192)] * 2)
      end

      it "agrees after a root refusal, a stranded prompt and a rewind to the empty chain" do
        agent = agent_over(refusal, Lain::Error.new("provider down"))
        expect { agent.ask("huge") }.to raise_error(Lain::WindowExceeded)
        expect { agent.ask("small") }.to raise_error(Lain::Error, "provider down")

        rewind(agent)

        expect(agent.timeline).to be_empty
        expect(agreed(agent)).to eq([12_011.fdiv(8192)] * 2)
      end

      it "agrees after a refusal on a paused turn's re-dispatch and a rewind past that turn" do
        agent = agent_over(answer(stop_reason: :pause_turn), refusal)
        expect { agent.ask("hi") }.to raise_error(Lain::WindowExceeded)
        expect(agent.timeline.to_a.map(&:role)).to eq(%w[user assistant])

        rewind(agent)

        expect(agreed(agent)).to eq([nil, nil])
      end
    end

    # The HUD's `~` is decided by what vouched for the denominator, and only
    # this sink holds the book when it takes the reading.
    context "when saying whether the window was a guess" do
      it "publishes a reading against a guessed window as guessed" do
        feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: {}, fallback: 8192))

        feed << sized_turn_usage(input_tokens: 4096, model: "qwen3:4b")

        expect(published["window_guessed"]).to be(true)
        expect(Lain::StatusFeed::Reading.new(published).hud(now: Time.now)).to include("ctx ~50%")
      end

      it "publishes a reading against a vouched window as not guessed" do
        feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: { "qwen3" => 8192 }))

        feed << sized_turn_usage(input_tokens: 4096, model: "qwen3:4b")

        expect(published["window_guessed"]).to be(false)
      end

      it "keeps the last reading's answer through a turn it could not measure" do
        feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: {}, fallback: 8192))
        feed << sized_turn_usage(input_tokens: 4096, model: "qwen3:4b")

        feed << sized_turn_usage(input_tokens: 0, model: "qwen3:4b")

        expect(published["window_guessed"]).to be(true)
      end
    end

    it "counts every token billed on the way in, cached or not -- Usage#total_input_tokens" do
      feed = described_class.new(path:)

      feed << Lain::Telemetry::TurnUsage.new(
        digest: "blake3:turn", model: "claude-opus-4-8", stop_reason: :end_turn,
        usage: { "input_tokens" => 100_000, "output_tokens" => 5,
                 "cache_read_input_tokens" => 300_000, "cache_creation_input_tokens" => 100_000 }
      )

      expect(published["occupancy"]).to eq(0.5)
    end

    it "is nil before any turn -- absence, not an empty context" do
      feed = described_class.new(path:)

      feed << spawn_event("a")

      expect(published["occupancy"]).to be_nil
    end

    it "resolves the denominator through an injected ContextWindow book, not a hardcoded table" do
      feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: { "tiny" => 1000 }))

      feed << sized_turn_usage(input_tokens: 250, model: "tiny-local")

      expect(published["occupancy"]).to eq(0.25)
    end

    # A status line must never cost a turn: this sink rides the same JournalTee
    # the durable record does, and JournalTee re-raises a sink's failure.
    # ContextWindow is deliberately LOUD about a blank model, so absence is the
    # only reading left here.
    it "reports absence, never a raise, when the record names no model at all" do
      feed = described_class.new(path:)

      expect { feed << sized_turn_usage(input_tokens: 10, model: nil) }.not_to raise_error
      expect(published["occupancy"]).to be_nil
    end

    # The rescue above is NOT what guards an unknown model: ContextWindow.default
    # answers one with its 8,192-token conservative fallback rather than raising,
    # which is every Ollama id. So a ratio above 1.0 is a
    # NORMAL published value, and the renderer is what clamps it (see up_spec).
    it "publishes a ratio above 1.0 for a model measured against the conservative fallback" do
      feed = described_class.new(path:)

      feed << sized_turn_usage(input_tokens: 20_000, model: "qwen3:4b")

      expect(published["occupancy"]).to eq(20_000.fdiv(Lain::ContextWindow::CONSERVATIVE_FALLBACK))
      expect(published["occupancy"]).to be > 1.0
    end

    # TurnUsage's guard checks digest and stop_reason but not usage, and
    # Canonical.normalize(nil) is nil -- so the record below is constructible,
    # and indexing it inside a JournalTee sink would unwind into the agent loop
    # and cost the turn. (Pre-dates this field: slide_cache_deadline indexed it
    # too. Found by a review probe.)
    it "derives nothing, and raises nothing, from a record whose usage is nil" do
      feed = described_class.new(path:)
      feed << sized_turn_usage(input_tokens: 500_000)

      blank = Lain::Telemetry::TurnUsage.new(digest: "blake3:t2", model: "claude-opus-4-8",
                                             stop_reason: :end_turn, usage: nil)

      expect { feed << blank }.not_to raise_error
      expect(published["occupancy"]).to eq(0.5)
    end

    # An unmeasurable turn never overwrites a measured one -- StatusFeed
    # #record_occupancy holds the argument. These pin the four ways a turn comes
    # out unmeasurable and the one thing they all do about it.
    it "leaves the last real occupancy standing when a turn bills nothing at all" do
      feed = described_class.new(path:)
      feed << sized_turn_usage(input_tokens: 500_000)

      feed << zero_turn_usage

      expect(published["occupancy"]).to eq(0.5)
    end

    # The gate is over the fields the NUMERATOR is over. A four-field total
    # would admit this record and divide a real window by zero; Ollama's decoder
    # reads `prompt_eval_count` straight off the body, so a reply carrying no
    # such key is exactly this shape.
    it "leaves it standing for a turn that billed output against no input at all" do
      feed = described_class.new(path:)
      feed << sized_turn_usage(input_tokens: 500_000)

      feed << Lain::Telemetry::TurnUsage.new(digest: "blake3:out-only", model: "claude-opus-4-8",
                                             stop_reason: :end_turn, usage: { "output_tokens" => 250 })

      expect(published["occupancy"]).to eq(0.5)
    end

    # The rescue below used to ASSIGN its nil, so a turn with real tokens and an
    # unresolvable model erased a good reading -- the same defect one field over.
    it "leaves it standing when the book cannot resolve the turn's model" do
      feed = described_class.new(path:, context_window: Lain::ContextWindow.new(windows: { "tiny" => 1000 }))
      feed << sized_turn_usage(input_tokens: 250, model: "tiny-local")

      feed << sized_turn_usage(input_tokens: 250, model: nil)

      expect(published["occupancy"]).to eq(0.25)
    end

    # The half a `return if unmeasurable` would break: only the RATIO is
    # suppressed. run_tokens is contracted to equal Agent::Accounting's total,
    # which counts the record either way.
    it "still accrues the unmeasurable turn's tokens rather than dropping the record" do
      feed = described_class.new(path:)
      feed << sized_turn_usage(input_tokens: 500_000)

      feed << zero_turn_usage

      expect(published["run_tokens"]).to eq(500_005)
    end

    # With no reading behind it there is nothing to keep, and absence is what
    # publishes -- never a floor of 0.0.
    it "publishes absence, never a zero, when the first turn observed bills nothing" do
      feed = described_class.new(path:)

      feed << zero_turn_usage

      expect(published["occupancy"]).to be_nil
    end

    # JournaledUsage reads with `to_i`, which makes "malformed" asymmetric on
    # purpose: unparseable garbage reads 0 and so SUPPRESSES (the examples
    # above), while a plausible count in the wrong JSON type still MEASURES. A
    # provider spelling a number as a string or a float is a wire quirk, not a
    # claim about how full the window is, so it is taken as authoritative.
    # Neither direction was pinned before; this is which one it is.
    it "measures a token count that arrived as a numeric string" do
      feed = described_class.new(path:)

      feed << Lain::Telemetry::TurnUsage.new(digest: "blake3:str", model: "claude-opus-4-8",
                                             stop_reason: :end_turn, usage: { "input_tokens" => "250000" })

      expect(published["occupancy"]).to eq(0.25)
    end

    it "measures a token count that arrived as a JSON float, truncating it" do
      feed = described_class.new(path:)

      feed << Lain::Telemetry::TurnUsage.new(digest: "blake3:float", model: "claude-opus-4-8",
                                             stop_reason: :end_turn, usage: { "input_tokens" => 250_000.0 })

      expect(published["occupancy"]).to eq(0.25)
    end

    # The half-fix guard. Two surfaces read this number -- `.lain/state.json`
    # (this sink) and the `ctx` segment of the REPL prompt line
    # ({Frontend::PromptComposer::RunState}, which asks the live {Agent}) -- and
    # they divide by whatever book each was handed. Wiring one and not the other
    # is WORSE than leaving both wrong, because a human then has two numbers
    # that disagree and no way to tell which is the lie. One book, both readers.
    it "publishes the same occupancy the REPL prompt line renders, off one shared book" do
      book = Lain::ContextWindow.new(windows: { "qwen3-coder:30b" => 32_768 },
                                     fallback: Lain::ContextWindow::CONSERVATIVE_FALLBACK)
      agent = CoreGraph.agent(
        provider: CoreGraph.provider(
          Lain::Response.new(content: [{ "type" => "text", "text" => "hi" }], stop_reason: :end_turn,
                             usage: Lain::Usage.new(input_tokens: 7_079, output_tokens: 1))
        ),
        toolset: CoreGraph.toolset([]),
        context: CoreGraph.context(model: "qwen3-coder:30b", max_tokens: 64),
        context_window: book
      )
      agent.ask("hi")
      feed = described_class.new(path:, context_window: book)

      feed << sized_turn_usage(input_tokens: 7_079, model: "qwen3-coder:30b")
      prompt = Lain::Frontend::PromptComposer::RunState.new(agent:, clock: Lain::RunClock.new, status_feed: feed)

      expect(published["occupancy"]).to eq(7_079.fdiv(32_768))
      expect(prompt.to_h["occupancy"]).to eq("#{Lain::StatusFeed::Reading.percent(published["occupancy"])}%")
    end

    # The same guard where the two readers do NOT hold the same model string,
    # which is the case the example above structurally cannot see. Agent
    # #occupancy divides using `context.model` -- the operator's `--model qwen3`
    # -- while this sink divides using `event.model`, whatever the provider
    # ECHOED on the turn. Ollama prints an untagged request back tagged, so one
    # book is asked about `qwen3` by the prompt and `qwen3:latest` by the feed.
    #
    # A window GRANTED through `Ollama#runs?`'s `:latest` branch and then
    # refused to the `:latest` name splits the two surfaces by exactly one tag,
    # in the untagged-model case the served book was written for.
    it "agrees when the turn echoes the tagged name the run was started untagged with" do
      book = Lain::CLI::Backend::WindowBook::Served.new(model: "qwen3", window_tokens: 32_768)
      agent = CoreGraph.agent(
        provider: CoreGraph.provider(
          Lain::Response.new(content: [{ "type" => "text", "text" => "hi" }], stop_reason: :end_turn,
                             usage: Lain::Usage.new(input_tokens: 7_079, output_tokens: 1))
        ),
        toolset: CoreGraph.toolset([]),
        context: CoreGraph.context(model: "qwen3", max_tokens: 64),
        context_window: book
      )
      agent.ask("hi")
      feed = described_class.new(path:, context_window: book)

      feed << sized_turn_usage(input_tokens: 7_079, model: "qwen3:latest")
      prompt = Lain::Frontend::PromptComposer::RunState.new(agent:, clock: Lain::RunClock.new, status_feed: feed)

      expect(published["occupancy"]).to eq(7_079.fdiv(32_768))
      expect(prompt.to_h["occupancy"]).to eq("#{Lain::StatusFeed::Reading.percent(published["occupancy"])}%")
    end

    # A defect that PRE-DATES the run_tokens field and was live on main: an
    # oracle answer answers `#usage` and names a model, so `occupancy_of` ran
    # on it and republished the ORACLE's prompt measured against the CHAT's
    # window -- a status bar reporting a context that no turn ever filled.
    # Reproduced at 0.005 -> 0.045 on one oracle answer before the fix. The
    # `#stop_reason` half of the duck is what shuts it out.
    it "is not moved by an oracle answer, whose prompt is not this context" do
      feed = described_class.new(path:)
      feed << turn_usage(input: 1_000, output: 20)
      after_turn = published["occupancy"]

      feed << oracle_answer(input: 9_000, output: 300)

      expect(published["occupancy"]).to eq(after_turn)
    end

    # The pin that INPUT_TOKEN_FIELDS restates Usage#total_input_tokens exactly
    # moved with the constant, to
    # spec/lain/status_feed/journaled_usage_spec.rb.
  end

  # What this session has spent, summed off the same per-payment records
  # the Journal keeps. Every example here is about the number being a RUNNING
  # TOTAL over events -- which is what puts it in #observed rather than the
  # measures, and what the seam spec pins against Agent::Accounting.
  # Suppressing an unmeasurable reading is silent by construction: `occupancy`
  # simply stops moving while `run_tokens` keeps climbing, which reads on a
  # status bar as a STUCK context rather than a stale reading. This field is
  # what tells the two apart, on derivation_refusal_streak's argument -- a
  # streak, so it answers "how stale" and a measured turn clears it.
  describe "unmeasured_turns" do
    def measurable = turn_usage(input: 10)

    def unmeasurable
      Lain::Telemetry::TurnUsage.new(digest: "blake3:unmeasurable", model: "claude-x",
                                     stop_reason: :end_turn, usage: { "output_tokens" => 7 })
    end

    # The record the sink refuses to derive anything at all from -- see the
    # occupancy group's own pin for why that guard exists.
    def nil_usage
      Lain::Telemetry::TurnUsage.new(digest: "blake3:nilusage", model: "claude-x",
                                     stop_reason: :end_turn, usage: nil)
    end

    it "is zero while every turn can be measured" do
      feed = described_class.new(path:)

      feed << measurable

      expect(published["unmeasured_turns"]).to eq(0)
    end

    it "counts the turns in a row whose window could not be measured" do
      feed = described_class.new(path:)

      2.times { feed << unmeasurable }

      expect(published["unmeasured_turns"]).to eq(2)
    end

    it "clears on the next turn that can be measured" do
      feed = described_class.new(path:)
      feed << unmeasurable

      feed << measurable

      expect(published["unmeasured_turns"]).to eq(0)
    end

    # The fourth unmeasurable cause, and the one that used to bypass the single
    # writer: a record whose `usage` is nil returns before any derivation runs,
    # because `nil["input_tokens"]` inside a JournalTee sink once cost a turn. A
    # truncated stream that fabricates NO usage block and one that fabricates
    # all-zero counts are the same failure in two hats, so the streak has to see
    # both -- a run of them reading 0 would say "fresh" during exactly the
    # stretch this field exists to make visible.
    it "counts a record whose usage block is missing entirely, and keeps the reading" do
      feed = described_class.new(path:)
      feed << measurable
      standing = published["occupancy"]

      3.times { feed << nil_usage }

      expect(published["unmeasured_turns"]).to eq(3)
      expect(published["occupancy"]).to eq(standing)
    end

    it "goes on counting when a nil-usage record follows another unmeasurable one" do
      feed = described_class.new(path:)
      feed << measurable
      feed << unmeasurable

      feed << nil_usage

      expect(published["unmeasured_turns"]).to eq(2)
    end

    # Derived from an EVENT, so it belongs in the change token -- otherwise the
    # first suppressed turn after a quiet stretch moves no compared field and
    # the write carrying it is skipped.
    it "is part of the observed state a publish is compared on" do
      feed = described_class.new(path:)

      expect(feed.observed).to have_key("unmeasured_turns")
    end
  end

  describe "run_tokens" do
    # `#usage` alone is not the duck, and this is the whole reason the feed
    # asks for `#stop_reason` too -- Compaction::Source#turn_usage? has drawn
    # the same distinction since 2026-07-25, for a sibling failure on the same
    # record. Oracle spend is real and is deliberately somebody else's field:
    # this one's contract is equality with Accounting#usage, which does not
    # carry it. spec/lain/seams/usage_parity_spec.rb measures the divergence.
    it "does not count an oracle answer, which answers #usage but is not a turn" do
      feed = described_class.new(path:)

      feed << turn_usage(input: 100, output: 20)
      feed << oracle_answer(input: 9_000, output: 300)

      expect(published["run_tokens"]).to eq(120)
    end

    # The record set this field sums is a CLOSED vocabulary of one, so it is
    # matched by class -- this file's own convention (Telemetry::Compaction,
    # ContextDerived, ModeSwitch and DerivationRefused are all matched that
    # way, each with a comment saying a duck would be a guess). The oracle
    # example above is what a guess costs. `#usage` + `#stop_reason` would
    # re-arm exactly that defect for the next Telemetry record that happens to
    # carry both fields, silently and with this file's specs still green, so
    # the stand-in below stands in for that future record.
    it "counts only a real TurnUsage, not merely something shaped like one" do
      feed = described_class.new(path:)
      lookalike = Struct.new(:usage, :stop_reason, :model)
                        .new({ "input_tokens" => 9_000, "output_tokens" => 300 }, :end_turn, "claude-x")

      feed << turn_usage(input: 100, output: 20)
      feed << lookalike

      expect(published["run_tokens"]).to eq(120)
    end

    it "is nil before any usage is observed, rather than a zero that reads as a real spend" do
      feed = described_class.new(path:)

      feed << spawn_event("a")

      expect(published["run_tokens"]).to be_nil
    end

    it "publishes the sum of two observed TurnUsage records" do
      feed = described_class.new(path:)

      feed << turn_usage(input: 100, output: 20, cache_read: 3, cache_creation: 1)
      feed << turn_usage(input: 200, output: 40, cache_read: 5, cache_creation: 2)

      expect(published["run_tokens"]).to eq(371)
    end

    # The record is a PAYMENT, not content: Telemetry::TurnUsage's own doc says
    # a regenerated turn lands twice under one digest and both were paid for.
    # Deduplicating here would undercount exactly what Accounting counts.
    it "counts a regenerated turn's second payment, since digests are not unique across records" do
      feed = described_class.new(path:)

      2.times { feed << turn_usage(digest: "blake3:same", input: 100, output: 20) }

      expect(published["run_tokens"]).to eq(240)
    end

    it "ignores a record whose usage is absent rather than raising" do
      feed = described_class.new(path:)
      feed << turn_usage(input: 100, output: 20)

      feed << Lain::Telemetry::TurnUsage.new(digest: "blake3:b", model: "claude-x",
                                             stop_reason: :end_turn, usage: nil)

      expect(published["run_tokens"]).to eq(120)
    end

    # The card's third scenario, and the reason the field is in #observed: a
    # value that lives in #measures republishes once a second forever, which
    # costs a write+rename per second and destroys the struct as a change token.
    it "does not move #observed, or earn a republish, when only the clock has ticked" do
      now = 1000.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))
      feed << turn_usage(input: 100, output: 20)
      feed << spawn_event("a")
      before = feed.observed
      written_at = File.mtime(path)

      now = 1060.0
      feed << spawn_event("a")

      expect(feed.observed).to eq(before)
      expect(feed.observed["run_tokens"]).to eq(120)
      expect(File.mtime(path)).to eq(written_at)
    end

    # The pin that TOKEN_FIELDS restates Usage#total_tokens exactly lives with
    # the constant, in spec/lain/status_feed/journaled_usage_spec.rb; what this
    # block covers is the ACCRUAL -- that the feed sums those readings over
    # records, publishes the running total, and does so in #observed.
  end

  # The mode, published for the tmux HUD. The axes and layers ship as DATA (a
  # bench, an nvim view, a journal reader), and `mode_lighter` is the
  # already-composed rendering, so none of the three renderers reading
  # `.lain/state.json` needs its own copy of the lighter tables.
  describe "the mode" do
    def mode_switch(to_approval: :ask, from_approval: :ask, to_scope: :checkout, to_layers: [], surface: "tty")
      Lain::Telemetry::ModeSwitch.new(from_scope: :checkout, to_scope:, from_approval:, to_approval:,
                                      from_layers: [], to_layers:, surface:)
    end

    # This sink is built in ChatLaunch#open_chronicle, BEFORE Wiring exists,
    # and Mode::Switch journals nothing at construction -- so until the first
    # /mode, the honest answer is "not told", never a guessed default.
    it "is absent until a mode_switch record names a mode" do
      feed = described_class.new(path:)

      feed << turn_usage

      expect(published.values_at("scope", "approval", "layers", "mode_lighter")).to eq([nil, nil, nil, nil])
    end

    # The layer half ships as DATA beside the rendered lighter, so a bench arm
    # asking "was notify on?" answers with a set membership rather than a
    # substring match against "BELL".
    it "publishes the active layers as names, not only as a substring of the lighter" do
      feed = described_class.new(path:)

      feed << mode_switch(to_layers: %i[goal notify])

      expect(published["layers"]).to eq(%w[goal notify])
    end

    it "publishes the approval the record switched TO, not the one it left" do
      feed = described_class.new(path:)

      feed << mode_switch(from_approval: :ask, to_approval: :bypass)

      expect(published.values_at("scope", "approval")).to eq(%w[checkout bypass])
    end

    # The layer list is built through a real LayerSet, exactly as Mode::Switch
    # builds it: the record's own doc promises precedence order, so composing
    # the lighter must READ that order rather than re-canonicalize it -- a
    # second copy of a rule LayerSet already owns.
    it "composes the lighter from the axes and every active layer, in the record's precedence order" do
      feed = described_class.new(path:)
      mode = Lain::Mode.new(approval: :bypass, layers: %i[goal notify])

      feed << mode_switch(to_approval: mode.approval.name, to_layers: mode.layers.names)

      expect(published["mode_lighter"]).to eq("BYPASS GOAL BELL")
    end

    # checkout and auto declare EMPTY lighters -- the launch mode is silent,
    # and that rule lives in the axes' tables, not in three renderers' filters.
    it "composes an empty lighter for the starting mode, which declares itself silent" do
      feed = described_class.new(path:)

      feed << mode_switch(to_approval: :auto, from_approval: :bypass)

      expect(published.values_at("approval", "mode_lighter")).to eq(["auto", ""])
    end

    it "republishes when the approval moves" do
      feed = described_class.new(path:)
      feed << mode_switch(to_layers: %i[vi])
      allow(File).to receive(:binwrite).and_call_original

      feed << mode_switch(to_approval: :bypass, to_layers: %i[vi])

      expect(File).to have_received(:binwrite).twice
    end

    # `/mode +notify` moves neither axis. A guard comparing the axes ALONE
    # would suppress the publish and leave the HUD silent while the layer
    # had been turned on.
    it "republishes a layer flip that never moved an axis" do
      feed = described_class.new(path:)
      feed << mode_switch(to_layers: %i[vi])
      allow(File).to receive(:binwrite).and_call_original

      feed << mode_switch(to_layers: %i[notify vi])

      expect(File).to have_received(:binwrite).twice
      expect(published["mode_lighter"]).to eq("ASK BELL VI")
    end

    it "skips the write when an unrelated record arrives and the mode did not move" do
      feed = described_class.new(path:)
      feed << mode_switch(to_approval: :bypass)
      feed << spawn_event("a")
      allow(File).to receive(:binwrite).and_call_original

      feed << spawn_event("a") # redelivery: nothing this feed derives moved

      expect(File).not_to have_received(:binwrite)
    end

    it "skips the write on a redelivered mode_switch, which moves no derived field" do
      feed = described_class.new(path:)
      feed << mode_switch(to_approval: :bypass)
      allow(File).to receive(:binwrite).and_call_original

      feed << mode_switch(to_approval: :bypass)

      expect(File).not_to have_received(:binwrite)
    end

    # Scope.for/Approval.for/Layer.for raise ArgumentError on an undeclared
    # name, and this sink rides the JournalTee, which re-raises -- so a record
    # written by a newer lain (or replayed from an older one) would cost the
    # agent its turn over a status line. It degrades to naming the thing
    # instead, which is loud where silence would be the bug.
    it "never raises on an approval name this build does not declare, and still names it" do
      feed = described_class.new(path:)

      expect { feed << mode_switch(to_approval: :turbo) }.not_to raise_error
      expect(published.values_at("approval", "mode_lighter")).to eq(%w[turbo turbo])
    end

    it "never raises on a layer name this build does not declare, and still names it" do
      feed = described_class.new(path:)

      expect { feed << mode_switch(to_approval: :bypass, to_layers: %i[telepathy]) }.not_to raise_error
      expect(published["mode_lighter"]).to eq("BYPASS telepathy")
    end
  end

  # The examples above hand this sink its records directly, which is the unit
  # question: what does it derive? This one asks the wiring question the ACs
  # are actually written about -- does a real parked approval REACH it? -- by
  # standing up the production path (Chronicle -> wrap_tee -> Switchboard ->
  # Approval::Parked::Queue) and parking a real gated call on it. That path runs
  # through four objects this class never names, and a break in any of them
  # would leave every example above green and the HUD blank.
  describe "riding the run's real fan-out" do
    it "reports the park while a gated call waits, and clears it on the verdict" do
      feed = described_class.new(path:)
      queue = queue_over_a_real_chronicle(feed)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })

      Sync do |task|
        gated = task.async { queue.call(effect, nil) }
        task.sleep(0.05)
        expect(published["approvals_pending"]).to eq(1)

        queue.each.first.approve(surface: "tty")
        gated.wait
      end

      expect(published["approvals_pending"]).to eq(0)
    end

    it "publishes the occupancy and compaction age of records sent down the chronicle's telemetry leg" do
      feed = described_class.new(path:)
      telemetry = chronicle_teed_to(feed).instrumentation.journal

      telemetry << Lain::Telemetry::TurnUsage.new(
        digest: "blake3:t", model: "claude-opus-4-8", stop_reason: :end_turn,
        usage: { "input_tokens" => 500_000, "output_tokens" => 1,
                 "cache_read_input_tokens" => 0, "cache_creation_input_tokens" => 0 }
      )
      telemetry << Lain::Telemetry::Compaction.new(trigger: "token_threshold", cache_state: :cold,
                                                   collapse_strategy: "eager", bytes_before: 10, bytes_after: 1,
                                                   cost_saved: nil, cost_spent: nil)

      expect(published["occupancy"]).to eq(0.5)
      expect(published["since_compaction"]).to eq(0)
    end

    # ARRIVAL, not derivation. `Backend#compaction_source` hands the
    # Source the very journal `CompactionMount#destination` reads off this
    # chronicle's instrumentation, and that is the tee this feed rides -- so a
    # refusal written by `Compaction::Source::Derived` lands here. Driven down
    # that leg rather than into `feed <<` for the same reason the mode example
    # below drives a real Mode::Switch: the derivation is proven in
    # spec/lain/compaction/source_spec.rb, and what is unproven is the channel.
    it "publishes a refusal streak sent down the leg the compaction Source is given" do
      feed = described_class.new(path:)
      telemetry = chronicle_teed_to(feed).instrumentation.journal

      telemetry << derivation_refused(consecutive: 2)

      expect(published["derivation_refusal_streak"]).to eq(2)
    end

    # The same wiring question for the mode. Every other mode example hands
    # a Telemetry::ModeSwitch straight to `feed <<`, which proves the
    # derivation and proves nothing about ARRIVAL -- and arrival is exactly
    # what a known gap one field over got wrong. So this drives a real
    # Mode::Switch over the chronicle's own record journal, the leg
    # Approval::Parked::PolicySwitch and Context::ModelSwitch already use.
    it "publishes a flip made by a real Mode::Switch over the chronicle's record journal" do
      feed = described_class.new(path:)
      switch = Lain::Mode::Switch.new(Lain::Mode.new, journal: chronicle_teed_to(feed).record_journal)

      switch.switch(Lain::Mode.new(approval: :bypass, layers: %i[notify]), surface: "tty")

      expect(published.values_at("approval", "layers", "mode_lighter"))
        .to eq(["bypass", %w[notify], "BYPASS BELL"])
    end

    # Ask is lit and its launch moves nothing, so a launch that journaled only
    # a move would leave the HUD silent, as if the session were in auto.
    it "publishes ASK for a board launched under --approval ask" do
      feed = described_class.new(path:)
      Lain::CLI::Switchboard.for(human: Lain::CLI::Human.new(kind: :terminal),
                                 chronicle: chronicle_teed_to(feed), options: { approval: "ask" },
                                 judge: Lain::CLI::Switchboard::DEFERRING,
                                 model: "claude-opus-4-8", toolset: Lain::Toolset.new,
                                 test_layout: Lain::Middleware::GuardTestLayout::Run.undeclared).journal_launch

      expect(published.values_at("approval", "mode_lighter")).to eq(%w[ask ASK])
    end

    # Exactly ChatLaunch#open_chronicle's order: the chronicle opens, the feed
    # joins its tee, and only then does anything that journals get built.
    def chronicle_teed_to(feed)
      record = File.join(@dir, "session.ndjson")
      chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: File.open(record, "ab")),
                                           journal_path: record)
      chronicle.wrap_tee(feed)
      chronicle.wrap_memory(Lain::Memory::Recorder.new)
      chronicle
    end

    def queue_over_a_real_chronicle(feed)
      # An empty base set says what this example is not about: it wants the
      # board's queue, and nothing on this path reads a tool.
      Lain::CLI::Switchboard.for(human: Lain::CLI::Human.new(kind: :terminal),
                                 chronicle: chronicle_teed_to(feed), options: {},
                                 judge: Lain::CLI::Switchboard::DEFERRING,
                                 model: "claude-opus-4-8", toolset: Lain::Toolset.new,
                                 test_layout: Lain::Middleware::GuardTestLayout::Run.undeclared).approvals
    end
  end

  # One NON-GOAL and one pinned fold, both held here so a later change cannot
  # move either without a spec saying so.
  #
  # The NON-GOAL is the live inbox over-count: the :turn that would retire a
  # question never reaches this sink -- see the class doc.
  #
  # The fleet reading beside it was once listed as an undercount too, and is
  # not one. Two BYTE-IDENTICAL :spawn events are one member, because the fleet
  # keys on content address and identical bytes name one spawn; the fixtures
  # below construct that pair directly and never route through
  # Tools::Subagent::Lineage, so what this pins is the FOLD, not what the actor
  # path feeds it. The actor path stopped feeding it identical bytes when a
  # per-adoption ordinal entered an actor spawn's body -- two live twins are
  # two members now, pinned at unit grain in spec/lain/status_feed/fleet_spec.rb
  # and end to end in spec/lain/supervisor_reactor_spec.rb.
  #
  # Not an absolute, and the caveat belongs beside the claim rather than only in
  # Tools::Subagent::Lineage's doc, which is where it is argued: that ordinal is
  # scoped to the WRITER, so a SECOND writer over one head starts its count
  # again and re-collides. No production actor path reaches that today -- a
  # cockpit memoizes one Subagent -- but a resumed run or any second writer
  # would put identical bytes back on this sink, and the fold below is what it
  # would meet.
  describe "the known defect and the fold beside it, unchanged by the wider state" do
    it "reports inbox_count and fleet exactly as it did before the new fields" do
      feed = described_class.new(path:)

      feed << message_event("q1", to: "human")
      feed << spawn_event("same")
      feed << spawn_event("same")

      expect(published["inbox_count"]).to eq(1)
      expect(published["fleet"]).to eq([spawn_event("same").digest])
    end

    it "still renders cache, fleet and inbox through /status, which names only the keys it knows" do
      feed = described_class.new(path:)
      feed << message_event("q1", to: "human")
      feed << spawn_event("a")
      feed << approval_park

      env = Struct.new(:status).new(feed)

      # `.text` because /status answers with a Renderable now, not a String. The
      # words are what this example is about -- that a reader naming only three
      # keys is untouched by the five this card added.
      expect(Lain::CLI::Command::Status.new.call(nil, env).text).to eq(
        "status:\n  cache ○ cold (no cache activity yet)\n  fleet 1\n  inbox 1"
      )
    end
  end

  describe "state (public reader)" do
    it "answers the SAME derivation #<< publishes, without touching the file -- Command::Env's live seam" do
      feed = described_class.new(path:, run_clock: frozen_run_clock)

      feed << spawn_event("a")
      feed << message_event("q1", to: "human")

      expect(feed.state).to eq(published)
    end

    # #state reads a running clock, so it is a snapshot, not a change token --
    # a renderer redrawing on `state != @last` would redraw once a second
    # forever. #observed is the token, and it is what the publish guard
    # compares: the same failure Occupancy::None documents one layer down,
    # made with a clock instead of an absence.
    it "moves on its own between two calls with no event between them" do
      now = 0.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))
      feed << spawn_event("a")
      before = feed.state

      now = 1.0

      expect(feed.state).not_to eq(before)
    end

    it "answers an UNCHANGED #observed across that same second, so a renderer has something to compare" do
      now = 0.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))
      feed << spawn_event("a")
      before = feed.observed

      now = 1.0

      expect(feed.observed).to eq(before)
      expect(feed.state).to include(before)
    end

    it "names every published key across the two halves, so #state stays the whole struct" do
      feed = described_class.new(path:)

      feed << turn_usage(cache_read: 1)

      expect(feed.state.keys).to match_array(published.keys)
    end
  end

  describe "agents" do
    let(:tracker) { Lain::AgentStates::Tracker.new(clock: Lain::RunClock.new) }
    let(:feed) { described_class.new(path:, agent_states: tracker) }
    let(:child) { "blake3:#{"c" * 64}" }

    def tee(record)
      tracker << record
      feed << record
    end

    it "publishes every agent's state, a blocked child with what it is asked" do
      tee(Lain::Telemetry::Message.new(digest: child, kind: :spawn, from: "main", to: "reviewer",
                                       payload: { "role" => "reviewer" }, causal_parents: [], correlation: nil))
      tee(Lain::Telemetry::AwaitingHuman.new(kind: "approval", ref: "call_c1", summary: "rm -rf build",
                                             requester: "reviewer", tool: "bash", tool_use_id: "call_c1",
                                             spawn: child))

      expect(published["agents"]).to eq(
        "rollup" => "blocked",
        "rows" => [{ "id" => "main", "state" => "idle", "what" => nil },
                   { "id" => child, "state" => "blocked", "what" => "rm -rf build" }]
      )
    end

    it "publishes again when only an agent's state moved" do
      tee(Lain::Telemetry::RequestSent.new(digest: "blake3:#{"e" * 64}", payload: {}, stream: true, extra: {},
                                           prefix_digests: nil, prefix_chain_version: nil, requester: nil))

      expect(published["agents"]["rollup"]).to eq("working")
    end

    it "shows an unseen finished agent in the published HUD" do
      tee(Lain::Telemetry::AskSettled.new(head: "blake3:#{"f" * 64}", stop_reason: "end_turn", turns: 1,
                                          seconds: 1.0))

      expect(published["hud"]).to end_with(" done 1 ")
    end
  end

  describe "publishing" do
    it "writes valid, complete JSON with every published field on every event" do
      feed = described_class.new(path:)

      feed << turn_usage(cache_read: 1)

      expect(published.keys).to contain_exactly("cache_deadline", "fleet", "fleet_tree", "inbox_count",
                                                "approvals_pending", "waiting", "egress_flagged",
                                                "occupancy", "window_guessed", "unmeasured_turns", "compactions",
                                                "derivation_refusal_streak",
                                                "run_tokens", "run_dollars", "in_flight", "scope", "approval", "layers",
                                                "mode_lighter", "agents",
                                                "elapsed", "idle", "since_compaction", "hud")
    end

    # The HUD is published PRE-RENDERED, which is what lets the shipped tmux
    # script print a field instead of carrying a copy of the derivation -- and
    # what let the jq dependency go. {Reading} composes it; this class only has
    # to stamp it, because this class is the only object that holds every value
    # the line names.
    it "publishes the HUD line already rendered, so a reader needs no filter program" do
      now = Time.utc(2026, 9, 13, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now })

      feed << turn_usage(cache_read: 1)
      feed << spawn_event("a")
      feed << message_event("q1", to: "human")

      # `claude-x` is in no book, so its window is the fallback guess and says so.
      expect(published["hud"]).to eq("\u{1F525} agents 1 · ctx ~0% · inbox 1 · tokens 16 ")
    end

    it "writes hud.txt beside state.json holding exactly the published hud field" do
      now = Time.utc(2026, 9, 13, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now })

      feed << turn_usage(cache_read: 1)

      expect(File.read(File.join(@dir, "hud.txt"))).to eq(published["hud"])
    end

    it "keeps tmux format characters out of hud.txt while the tool name still reaches the line" do
      store = CoreGraph.store
      feed = described_class.new(path:, clock: -> { Time.utc(2026, 9, 13, 12, 0, 0) })
      feed.bind_store(store)
      content = [{ "type" => "tool_use", "id" => "tu_1", "name" => "#[fg=red]##", "input" => {} }]
      digest = CoreGraph.timeline(store:).commit(role: :assistant, content:).head_digest
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      feed << Lain::Telemetry::TurnUsage.new(digest:, model: "claude-x", stop_reason: :tool_use,
                                             usage: { "input_tokens" => 1, "output_tokens" => 1 })

      hud = File.read(File.join(@dir, "hud.txt"))
      expect(hud).not_to include("#")
      expect(hud).to include("fg=red")
      expect(hud).to eq(published["hud"])
    end

    it "renders the cold marker into the published line once the deadline has passed" do
      now = Time.utc(2026, 9, 13, 12, 0, 0)
      feed = described_class.new(path:, clock: -> { now })
      feed << turn_usage(cache_read: 1)

      now += 10_000
      feed << spawn_event("a")

      expect(published["hud"]).to start_with("\u2744")
    end

    # A rendering is not an event. It reads the wall clock, so it belongs with
    # the measures -- stamped at write time, never compared -- and putting it in
    # the change token would make a marker flip earn a write on a run where
    # nothing a reader cares about moved.
    it "keeps the rendered line out of the change token" do
      feed = described_class.new(path:)

      feed << spawn_event("a")

      expect(feed.observed).not_to have_key("hud")
      expect(feed.state).to have_key("hud")
    end

    it "creates the destination directory (the project's .lain/) on demand" do
      nested = File.join(@dir, ".lain", "state.json")
      feed = described_class.new(path: nested)

      feed << turn_usage

      expect(File.read(nested)).not_to be_empty
    end

    # This feed, `lain up`'s HUD and the TTY prompt all default to the same
    # file and now ASK one locator for it. The locator is stubbed to answer a
    # path it would never derive on its own, so the example fails if the default
    # is composed here instead of delegated -- a literal cannot honour an answer
    # it never asked for. The chdir only keeps a regressed default inside the
    # tmpdir instead of writing into the real repo.
    it "asks the ONE project locator for its default path rather than composing one" do
      elsewhere = File.join(@dir, "the-locator-said-here", "state.json")
      allow(Lain::ProjectDir).to receive(:new).and_return(instance_double(Lain::ProjectDir, state_path: elsewhere))

      Dir.chdir(@dir) { described_class.new << turn_usage }

      expect(File.read(elsewhere)).not_to be_empty
    end

    it "replaces the file atomically: a write that fails mid-flight never corrupts the last good state" do
      # Two distinct clock ticks, not two calls to the real Time.now: derived
      # state must actually differ between the two pushes (a stale
      # cache_deadline within the same wall-clock second would otherwise
      # leave state unchanged and the second push would skip publishing
      # entirely -- see "publish only when changed" -- masking the very
      # failure this example exists to force).
      t1 = Time.utc(2026, 7, 17, 12, 0, 0)
      t2 = t1 + 1
      now = t1
      feed = described_class.new(path:, clock: -> { now })
      feed << turn_usage(cache_read: 1)
      good_bytes = File.read(path)

      now = t2
      allow(File).to receive(:binwrite).and_raise(Errno::ENOSPC)
      # The refusal is NAMED because the destination moved from the
      # project's own `.lain/`, which the user is by definition working in, to
      # a state home that can be read-only or occupied, so a bare errno now
      # reaches a human as a crash about a path they never typed. The kernel's
      # answer survives as `#cause`.
      expect { feed << turn_usage(cache_read: 2) }
        .to raise_error(Lain::StatusFeed::Publication::Unpublishable) { |e| expect(e.cause).to be_a(Errno::ENOSPC) }

      expect(File.read(path)).to eq(good_bytes)
    end

    it "leaves no leftover tmp file behind after a successful publish" do
      feed = described_class.new(path:)

      feed << turn_usage

      expect(Dir.children(@dir)).to contain_exactly("state.json", "hud.txt")
    end

    # Publishing unconditionally was part of the O(n^2)
    # shape -- a duplicate delivery or an unrecognized event still paid a
    # write+rename. Derived state is now compared before writing.
    it "skips the write+rename entirely when the derived state did not change" do
      feed = described_class.new(path:)
      feed << spawn_event("a")
      allow(File).to receive(:binwrite).and_call_original

      feed << spawn_event("a") # redelivery: fleet dedups, so nothing actually changed

      expect(File).not_to have_received(:binwrite)
    end

    # The guard compares #observed alone. A clock is not a change: comparing it
    # would earn a write+rename every second an event happened to land in, on a
    # run where nothing a reader cares about moved at all.
    it "still skips the write when only the clock moved between two identical events" do
      now = 0.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))
      feed << spawn_event("a")
      allow(File).to receive(:binwrite).and_call_original

      now = 90.0
      feed << spawn_event("a")

      expect(File).not_to have_received(:binwrite)
    end

    # ... but a publish the observed state DID earn carries measures read at
    # that instant, not the stale ones from the last write.
    it "stamps the durations at write time, so a publish is never a replay of an older clock" do
      now = 0.0
      feed = described_class.new(path:, run_clock: Lain::RunClock.new(clock: -> { now }))
      feed << spawn_event("a")

      now = 90.0
      feed << spawn_event("b")

      expect(published["elapsed"]).to eq(90)
    end

    it "returns self, so it chains the same way a Journal or Channel does" do
      feed = described_class.new(path:)

      expect(feed << turn_usage).to be(feed)
    end
  end

  # The O(n) EventLog::Projection fold that used to run on
  # EVERY `<<` made a session's total cost O(n^2) -- a reviewer measured 1k
  # events at 0.245s and 8k events at 8.554s. Pinned here as a cost-SHAPE
  # invariant rather than a wall-clock budget (flaky on shared/loaded CI
  # hardware): no full-log fold construct ever runs, and per-event memory
  # tracks only OUTSTANDING state (currently-pending / currently-spawned),
  # never the total count of events ever pushed.
  describe "incremental derivation (no O(n) refold per event)" do
    it "never constructs an EventLog::Projection -- the whole point of the incremental rewrite" do
      feed = described_class.new(path:)
      allow(Lain::EventLog::Projection).to receive(:new).and_call_original

      300.times do |i|
        question = message_event("bulk-#{i}", to: "human")
        feed << question
        feed << turn_event(causal_parents: [question.digest])
      end

      expect(Lain::EventLog::Projection).not_to have_received(:new)
    end

    it "keeps fleet/inbox_count bounded by OUTSTANDING state, not the total volume of events ever pushed" do
      feed = described_class.new(path:)

      1000.times { feed << spawn_event("same-subagent") } # one real spawn, redelivered 1000x
      1000.times do |i|
        question = message_event("retired-#{i}", to: "human")
        feed << question
        feed << turn_event(causal_parents: [question.digest]) # immediately retired
      end
      feed << message_event("outstanding", to: "human") # the one still-pending question

      expect(published["fleet"]).to eq([spawn_event("same-subagent").digest])
      expect(published["inbox_count"]).to eq(1)
    end
  end

  # A review side effect, not itself a fix: the reviewer's torn-read probe
  # confirmed the atomic-rename mechanism holds under a tight concurrent
  # write/read loop (it did not find a defect, unlike the other probes), kept
  # here as a permanent regression guard since it is cheap insurance on the
  # exact claim the "publishing" examples above make sequentially.
  it "a concurrent reader never observes partial/torn JSON across many rapid publishes" do
    feed = described_class.new(path:)
    feed << spawn_event("seed")

    stop = false
    reader_errors = []
    reader = Thread.new do
      until stop
        bytes = File.read(path)
        begin
          JSON.parse(bytes) unless bytes.empty?
        rescue JSON::ParserError => e
          reader_errors << e.message
        end
      end
    end

    500.times { |i| feed << spawn_event("spawn-#{i}") }
    stop = true
    reader.join

    expect(reader_errors).to eq([])
  end

  describe "work in flight" do
    let(:at) { Time.utc(2026, 10, 8, 12, 0, 0) }
    let(:feed) { described_class.new(path:, clock: -> { at }).tap { |built| built.bind_store(store) } }

    let(:store) { CoreGraph.store }

    # The record the tee carries when a model round stops asking for tools.
    def tool_usage(*names)
      content = names.map { |name| { "type" => "tool_use", "id" => "tu_#{name}", "name" => name, "input" => {} } }
      digest = CoreGraph.timeline(store:).commit(role: :assistant, content:).head_digest
      Lain::Telemetry::TurnUsage.new(digest:, model: "claude-x", stop_reason: :tool_use,
                                     usage: { "input_tokens" => 1, "output_tokens" => 1 })
    end

    def published = JSON.parse(File.read(path))
    def hud(now:) = Lain::StatusFeed::Reading.new(feed.state).hud(now:)

    it "carries a model segment with the seconds elapsed once the agent awaits the model" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)

      expect(hud(now: at + 12)).to include(" model 12s")
    end

    it "names the tool once the agent awaits tools for a grep call" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)
      feed << tool_usage("grep")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect(hud(now: at)).to include(" tool grep").and(satisfy { |line| !line.include?("model ") })
    end

    it "names the tools when the turn lands after the transition" do
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed << tool_usage("grep", "read_file")

      expect(hud(now: at)).to include(" tool grep,read_file")
    end

    it "names the tools of a tool_use turn read from the bound store" do
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed << tool_usage("read_file", "grep")

      expect(published["in_flight"]).to include("kind" => "tool", "tools" => %w[read_file grep])
    end

    it "names no tools and raises nothing when the bound store cannot read the head" do
      broken = instance_double(Lain::Ext::Store)
      allow(broken).to receive_messages(key?: true)
      allow(broken).to receive(:fetch).and_raise(Lain::Ext::Store::MissingObject, "gone")
      feed.bind_store(broken)
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect { feed << tool_usage("grep") }.not_to raise_error
      expect(published["in_flight"]).to include("kind" => "tool", "tools" => [])
    end

    it "names no tools when no store is bound" do
      unbound = described_class.new(path:, clock: -> { at })
      unbound.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect { unbound << tool_usage("grep") }.not_to raise_error
    end

    it "keeps the names a tool_use turn gave through the transition that follows it" do
      feed << tool_usage("grep")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect(published["in_flight"]).to include("tools" => ["grep"])
    end

    it "ignores the content of a turn whose usage did not stop on tool_use" do
      digest = tool_usage("grep").digest
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed << turn_usage(digest:)

      expect(published["in_flight"]).to include("tools" => [])
    end

    it "carries neither segment once the agent is awaiting the user again" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)
      feed.on_transition(from: :awaiting_model, to: :done, event: :end_turn)

      expect(hud(now: at + 5)).not_to match(/model |tool /)
    end

    it "forgets the tool names when the agent returns to the model" do
      feed << tool_usage("grep")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed.on_transition(from: :awaiting_tools, to: :awaiting_model, event: :tools_done)

      expect(hud(now: at)).not_to include("tool ")
    end

    it "publishes the bare model word to the file, since a stamped string cannot count seconds" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)

      expect(published["hud"]).to include(" model ").and(satisfy { |line| !line.match?(/model \d/) })
    end

    it "forgets the tool names after a later model round ends in a tool_use stop with no blocks" do
      feed << tool_usage("grep")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed.on_transition(from: :awaiting_tools, to: :awaiting_model, event: :dispatch)
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect(hud(now: at)).not_to include("tool ")
    end

    it "lists a tool asked for twice once" do
      feed << tool_usage("grep", "grep", "read_file")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect(hud(now: at)).to include(" tool grep,read_file ")
    end

    it "does not republish for a transition that changes nothing in flight" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)
      File.delete(path)
      feed.on_transition(from: :awaiting_model, to: :awaiting_model, event: :pause_turn)

      expect(File.exist?(path)).to be(false)
    end

    it "clears a model call in flight when the run is interrupted" do
      feed.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)

      feed << Lain::Telemetry::RunInterrupted.new(head: nil, reason: :stopped)

      expect(published["in_flight"]).to be_nil
    end

    it "clears the slot of a parked tool call when the run is interrupted" do
      feed << tool_usage("ask_human")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      feed << Lain::Telemetry::RunInterrupted.new(head: nil, reason: :transport)

      expect(published["in_flight"]).to be_nil
    end

    it "shows no tools for the next run's tool slot after an interrupt, until its own turn names them" do
      feed << tool_usage("grep")
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)
      feed << Lain::Telemetry::RunInterrupted.new(head: nil, reason: :stopped)
      feed.on_transition(from: :awaiting_model, to: :awaiting_tools, event: :tool_use)

      expect(published["in_flight"]).to include("kind" => "tool", "tools" => [])
    end

    it "is its own transition listener, so the chat's Instrumentation can carry it" do
      instrumentation = Lain::Agent::Instrumentation.new(transition_listener: feed.transition_listener)
      instrumentation.transition_listener.on_transition(from: :awaiting_user, to: :awaiting_model, event: :dispatch)

      expect(published["in_flight"]).to include("kind" => "model")
    end
  end
end
