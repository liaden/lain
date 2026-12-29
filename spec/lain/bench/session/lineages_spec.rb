# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

# The one reader of a session's subagent lineages, over the shape a chat
# actually records: a `:spawn` naming the parent head it spawned from, a
# completion `message` naming that spawn and the child's final turn, and the
# child's turns as `child_turn` records. Every file here is written by a real
# {Lain::SessionRecord::Scribe} observing a real spawn.
RSpec.describe Lain::Bench::Session::Lineages do
  def text(body) = [{ "type" => "text", "text" => body }]

  def two_spawns
    RecordedSpawnSession.new(
      parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "investigate the login bug" }]),
                         tool_response(["tu_2", "subagent", { "prompt" => "audit the payment path" }]),
                         text_response("parent done")],
      child_responses: [text_response("the token TTL was zero"), text_response("the retry was unbounded")]
    ).run
  end

  def lineages_of(session) = described_class.of(Lain::Bench::Session.load(session.lines))

  def texts(turns) = turns.map { |turn| turn.content.first["text"] }

  describe "a spawn's role" do
    def answers(lineages) = lineages.map { |lineage| texts(lineage.child_turns).last }

    let(:lines) { role_session_lines(%w[auto_approver ruled], %w[researcher found], %w[gate_adjudicator judged]) }

    # A session file whose parent spawned one subagent per [role, answer], each announced as that role, recorded by a
    # real {Lain::SessionRecord::Scribe}.
    def role_session_lines(*roles)
      io = StringIO.new
      agent = scribe = nil
      observer = ->(event) { scribe.call(event) }
      parent = -> { agent.timeline }
      toolset = Lain::Toolset.new(roles.map { |role, answer| role_spawner(role, answer, parent:, observer:) })
      journal = Lain::Journal.new(io:)
      scribe = CoreGraph.scribe(journal:, context: RecordedSpawnSession::CONTEXT, toolset:)
      agent = role_parent_agent(roles, toolset:, journal:, scribe:, parent:)
      agent.ask("go")
      scribe.catch_up(agent.timeline)
      scribe.close(reason: :exit)
      io.string.each_line.to_a
    end

    def role_parent_agent(roles, toolset:, journal:, scribe:, parent:)
      script = roles.each_with_index.map do |(role, _), i|
        tool_response(["tu_#{i}", role, { "prompt" => "task #{i}" }])
      end
      Lain::Agent.new(
        provider: Lain::Provider::Mock.new(responses: [*script, text_response("done")]),
        context: RecordedSpawnSession::CONTEXT, toolset:, timeline: CoreGraph.timeline,
        instrumentation: Lain::Agent::Instrumentation.new(
          journal:, turn_middleware: Lain::Middleware::Stack.new([Lain::Middleware::JournalTurns.new(scribe:,
                                                                                                     timeline: parent)])
        )
      )
    end

    def role_spawner(role, answer, parent:, observer:)
      provider = Lain::Provider::Mock.new(responses: [text_response(answer)])
      Lain::Tools::Subagent.new(
        seam: Lain::Tools::Subagent::Seam.new(
          tool_middleware: ToolRegistry::UNGUARDED, provider:, parent:, observer:,
          context_factory: -> { RecordedSpawnSession::CHILD_CONTEXT }, holder: Lain::Tools::Subagent::Holder.at(2)
        ),
        toolset: Lain::Toolset.new([EchoTool.new]), name: role, announces_as: Lain::Requester.new(name: role, role:),
        policy: Lain::Tool::SpawnPolicy.new(prefix: :fresh, posture: :schema, only: [])
      )
    end

    def written(lines)
      in_tmpdir do |dir|
        path = File.join(dir, "s.ndjson")
        File.write(path, lines.join)
        yield path
      end
    end

    it "reads a worker's lineage and not the machinery roles', by default from a file" do
      expect(written(lines) { |path| answers(described_class.read(path)) }).to eq(["found"])
    end

    it "reads every lineage when told to skip no role" do
      expect(written(lines) { |path| answers(described_class.read(path, skip_roles: [])) })
        .to eq(%w[ruled found judged])
    end

    it "reads every completed lineage of an old file whose spawns carry no role" do
      expect(written(two_spawns.lines) { |path| described_class.read(path).count }).to eq(2)
    end
  end

  describe "reading each completion's spawn" do
    it "fetches it from the store once per completion" do
      recording = Lain::Bench::Session.load(two_spawns.lines)
      fetched = []
      allow(recording.timeline.store).to receive(:fetch).and_wrap_original do |original, digest|
        original.call(digest).tap { |event| fetched << event.digest if event.kind == :spawn }
      end

      described_class.of(recording).to_a

      expect(fetched.tally.values).to eq([1, 1])
    end
  end

  describe "a completion with a result and no lifecycle mark" do
    def unmarked(event)
      return event unless event.body.key?("result")

      Lain::Ext::Event.new(kind: event.kind, body: event.body.except("lifecycle"), from: event.from, to: event.to,
                           causal_parents: event.causal_parents, correlation: event.correlation)
    end

    it "yields no lineage and raises nothing" do
      recording = Lain::Bench::Session.load(two_spawns.lines)
      lineages = described_class.new(messages: recording.messages.map { |event| unmarked(event) },
                                     store: recording.timeline.store)

      expect(lineages.to_a).to eq([])
    end

    def unmarked_line(line)
      record = JSON.parse(line)
      record["payload"].delete("lifecycle") if record["type"] == "message" && record["payload"].key?("result")
      "#{JSON.generate(record)}\n"
    end

    it "rebuilds nothing from a file whose completions are all unmarked" do
      lines = two_spawns.lines.map { |line| unmarked_line(line) }
      expect(Lain::Bench::Session::Loader).not_to receive(:new)

      in_tmpdir do |dir|
        path = File.join(dir, "s.ndjson")
        File.write(path, lines.join)

        expect(described_class.read(path).to_a).to eq([])
      end
    end
  end

  # The messages are folded into lineages, so a completion's spawn is one of them and never a Store guess.
  describe "a completion whose spawn is not among the messages" do
    it "refuses it by name" do
      recording = Lain::Bench::Session.load(two_spawns.lines)
      lineages = described_class.new(messages: recording.messages.reject { |event| event.kind == :spawn },
                                     store: recording.timeline.store)

      expect { lineages.to_a }.to raise_error(Lain::Bench::Session::Corrupt, /cites no :spawn/)
    end
  end

  describe "a chat that spawned two one-shot subagents" do
    let(:session) { two_spawns }
    let(:lineages) { lineages_of(session).to_a }

    it "yields one lineage per completed spawn, in the order the completions were recorded" do
      expect(lineages.size).to eq(2)
      expect(lineages.map { |lineage| texts(lineage.child_turns) })
        .to eq([["investigate the login bug", "the token TTL was zero"],
                ["audit the payment path", "the retry was unbounded"]])
    end

    it "pairs each completion with the :spawn it cites and the child's final turn" do
      lineages.each do |lineage|
        expect(lineage.spawn.kind).to eq(:spawn)
        expect(lineage.completion.causal_parents).to include(lineage.spawn.digest)
        expect(lineage.child_turns.last.digest).to eq(lineage.completion.body.fetch("final"))
      end
    end

    it "names the parent turn each child was spawned from, a turn on the parent's own chain" do
      parent_chain = session.agent.timeline.ancestor_digests

      expect(lineages.map(&:spawned_from)).to all(satisfy { |digest| parent_chain.include?(digest) })
      expect(lineages.map(&:spawned_from).uniq.size).to eq(2)
    end

    it "walks a fresh child to its own root" do
      expect(lineages.map { |lineage| lineage.child_turns.first.parent }).to all(be_nil)
    end

    it "is Enumerable, so a caller folds it without materializing an Array it may not want" do
      expect(lineages_of(session).map(&:spawned_from)).to eq(lineages.map(&:spawned_from))
    end
  end

  describe "an inherit-prefix child" do
    let(:session) do
      RecordedSpawnSession.new(prefix: :inherit,
                               parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "go" }]),
                                                  text_response("parent done")],
                               child_responses: [text_response("child done")]).run
    end

    it "stops the child's turns at the parent head its spawn names" do
      lineage = lineages_of(session).first

      expect(lineage.child_turns.first.parent).to eq(lineage.spawned_from)
      expect(lineage.child_turns.map(&:digest) & session.agent.timeline.ancestor_digests).to be_empty
      # The first child turn answers the inherited call that spawned it; the
      # child's own work follows.
      expect(texts(lineage.child_turns).compact).to eq(["go", "child done"])
    end
  end

  # Twins from one head take addresses of their own, so each completion is its own lineage.
  it "reads identical twins from one head as two lineages" do
    same = { "prompt" => "same" }
    session = RecordedSpawnSession.new(
      parent_responses: [tool_response(["tu_1", "subagent", same], ["tu_2", "subagent", same]),
                         text_response("parent done")],
      child_responses: [text_response("same answer"), text_response("same answer")]
    ).run

    expect(lineages_of(session).map { |lineage| lineage.spawn.digest }.uniq.size).to eq(2)
  end

  # A child that failed leaves a completion so the fleet can retire it, but it
  # answered nothing: consolidation and improvement read finished work, and a
  # failed child's transcript is not that.
  describe "a child that failed" do
    def echo_forever = tool_response(["e1", "echo", { "text" => "again" }])

    it "yields the lineage that finished and not the one that hit its ceiling" do
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "investigate the login bug" }]),
                           tool_response(["tu_2", "subagent", { "prompt" => "loop on the payment path" }]),
                           text_response("parent done")],
        child_responses: [text_response("the token TTL was zero"), echo_forever]
      ).run

      expect(session.records.count { |record| record.dig("payload", "lifecycle") == "failed" }).to eq(1)
      expect(lineages_of(session).map { |lineage| texts(lineage.child_turns) })
        .to eq([["investigate the login bug", "the token TTL was zero"]])
    end

    # The stopped child answered nothing, so its resume is the lineage that finished, and it
    # reads as one child: spawned from the stopped child's parent turn, with the turns of both.
    it "reads a resumed child as the continuation of the one its ceiling stopped" do
      # One past the ceiling: the grace turn must still be calling tools for the child to stop.
      rounds = Array.new(Lain::Budget::DEFAULT_ITERATIONS + 1) { |i| tool_response(["e#{i}", "echo", { "text" => "r#{i}" }]) }
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "survey the licenses" }]),
                           tool_response(["tu_2", "subagent", { "resume" => "subagent", "iterations" => 2 }]),
                           text_response("parent done")],
        child_responses: [*rounds, text_response("the licenses, firmed up")]
      ).run
      stopped, resumed = session.records.select { |record| record["type"] == "message" && record["kind"] == "spawn" }

      lineages = lineages_of(session).to_a
      expect(lineages.size).to eq(1)
      lineage = lineages.first
      expect(lineage.spawn.digest).to eq(resumed.fetch("digest"))
      expect(lineage.spawn.body).to include("resumed_from" => stopped.fetch("digest"))
      expect(lineage.spawned_from).to eq(stopped.dig("payload", "spawned_from"))
      expect(texts(lineage.child_turns).compact.values_at(0, -1))
        .to eq(["survey the licenses", "the licenses, firmed up"])
    end

    # A resume can stop at its own ceiling and be resumed in turn, and the child is still one child.
    it "reads a child resumed twice as one, from its first spawn's parent turn" do
      rounds = Array.new(Lain::Budget::DEFAULT_ITERATIONS + 3) do |i|
        tool_response(["e#{i}", "echo", { "text" => "r#{i}" }])
      end
      resume = { "resume" => "subagent", "iterations" => 2 }
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "survey the licenses" }]),
                           tool_response(["tu_2", "subagent", resume]), tool_response(["tu_3", "subagent", resume]),
                           text_response("parent done")],
        child_responses: [*rounds, text_response("the licenses, firmed up")]
      ).run
      first, = session.records.select { |record| record["type"] == "message" && record["kind"] == "spawn" }

      lineages = lineages_of(session).to_a
      expect(lineages.size).to eq(1)
      lineage = lineages.first
      expect(lineage.spawned_from).to eq(first.dig("payload", "spawned_from"))
      expect(texts(lineage.child_turns).compact.values_at(0, -1))
        .to eq(["survey the licenses", "the licenses, firmed up"])
    end

    # A grandchild the stopped run spawned hangs off a turn the continued child's lineage holds.
    it "keeps a grandchild the stopped child spawned under the child its resume continues" do
      rounds = Array.new(Lain::Budget::DEFAULT_ITERATIONS - 1) do |i|
        tool_response(["e#{i}", "echo", { "text" => "r#{i}" }])
      end
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "survey the licenses" }]),
                           tool_response(["tu_2", "subagent", { "resume" => "subagent", "iterations" => 2 }]),
                           text_response("parent done")],
        child_responses: [tool_response(["tu_g", "subagent", { "prompt" => "read the NOTICE file" }]), *rounds,
                          text_response("the licenses, firmed up")],
        grandchild_responses: [text_response("NOTICE read")]
      ).run

      grandchild, child = lineages_of(session).to_a
      expect(texts(grandchild.child_turns)).to eq(["read the NOTICE file", "NOTICE read"])
      expect(child.child_turns.map(&:digest)).to include(grandchild.spawned_from)
    end

    # A failed one-shot never writes a later mark, so this stopped one is built by hand, journaled
    # as the scribe journals a message.
    def stopped_after_failing(session)
      failed = session.records.find { |record| record.dig("payload", "lifecycle") == "failed" }
      body = failed["payload"].except("error").merge("lifecycle" => "stopped")
      event = Lain::Ext::Event.new(kind: :message, body:,
                                   from: failed["from"], to: failed["to"], causal_parents: failed["causal_parents"],
                                   correlation: failed["correlation"])
      io = StringIO.new
      Lain::Journal.new(io:) << Lain::Telemetry::Message.from_event(event)
      [failed, event, [*session.lines, io.string]]
    end

    it "refuses a spawn that moves after it failed, naming the file, the spawn and the record" do
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "investigate the login bug" }]),
                           tool_response(["tu_2", "subagent", { "prompt" => "loop on the payment path" }]),
                           text_response("parent done")],
        child_responses: [text_response("the token TTL was zero"), echo_forever]
      ).run
      failed, stopped, lines = stopped_after_failing(session)
      spawns = session.records.select { |record| record["kind"] == "spawn" }.map { |record| record["digest"] }
      spawn = (failed["causal_parents"] & spawns).sole

      in_tmpdir do |dir|
        path = File.join(dir, "illegal.ndjson")
        File.write(path, lines.join)

        expect { described_class.read(path) }
          .to raise_error(Lain::TransitionTable::IllegalMove,
                          "#{path}: #{spawn}: no move :stopped from :failed (at #{stopped.digest})")
      end
    end

    it "reads a file whose only completion failed, yielding nothing and refusing nothing" do
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "go" }]), text_response("parent done")],
        child_responses: []
      ).run

      expect(session.records.count { |record| record.dig("payload", "lifecycle") == "failed" }).to eq(1)
      expect { Lain::Bench::Session.load(session.lines) }.not_to raise_error
      in_tmpdir do |dir|
        expect(described_class.read(session.write(File.join(dir, "failed.ndjson"))).to_a).to eq([])
      end
    end
  end

  it "yields nothing for a session that spawned nothing" do
    session = RecordedSpawnSession.new(parent_responses: [text_response("no spawn")], child_responses: []).run

    expect(lineages_of(session).to_a).to eq([])
  end

  describe ".read" do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    it "reads a session file's lineages" do
      path = two_spawns.write(File.join(@dir, "s1.ndjson"))

      expect(described_class.read(path).count).to eq(2)
    end

    # A live or SIGKILLed session has no closer yet; the lineages it already
    # completed are as recorded as a closed session's.
    it "reads the completed lineages of a session still open" do
      lines = two_spawns.lines.reject { |line| JSON.parse(line)["type"] == "session_closed" }
      path = File.join(@dir, "open.ndjson")
      File.write(path, lines.join)

      expect(described_class.read(path).count).to eq(2)
    end

    it "refuses a torn child_turn line by name, never reading the session as holding fewer lineages" do
      lines = two_spawns.lines
      torn = lines.index { |line| JSON.parse(line)["type"] == Lain::SessionRecord::CHILD_TURN_TYPE }
      lines[torn] = "#{lines[torn][0, lines[torn].size / 2]}\n"
      path = File.join(@dir, "torn.ndjson")
      File.write(path, lines.join)

      expect { described_class.read(path) }
        .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(path)}: line \d+ is torn/)
    end

    # A chat's file is read while it is still being written, or after it was
    # killed mid-spawn. Every agent writes a tool round's turn before its tools
    # run, so a spawn in flight already cites a turn the file holds, and the
    # open file is read by the same rules as a closed one.
    describe "a session still being written" do
      def spawn(id, prompt) = tool_response([id, "subagent", { "prompt" => prompt }])

      def snapshot = tool_response(["tu_snap", "snapshot", {}])

      def snapshot_at(session)
        File.join(@dir, "live.ndjson").tap { |path| File.write(path, session.snapshots.first) }
      end

      def child_texts(path) = described_class.read(path).map { |lineage| texts(lineage.child_turns).compact }

      it "reads the lineage it completed while a later child is still running" do
        session = RecordedSpawnSession.new(
          parent_responses: [spawn("tu_a", "first child"), spawn("tu_b", "second child"), text_response("done")],
          child_responses: [text_response("first done"), snapshot, text_response("second done")]
        ).run

        expect(child_texts(snapshot_at(session))).to eq([["first child", "first done"]])
      end

      # Damage no live writer produces, refused by name in an open file.
      describe "damage in an open file" do
        let(:live) do
          RecordedSpawnSession.new(
            parent_responses: [spawn("tu_a", "first child"), spawn("tu_b", "second child"), text_response("done")],
            child_responses: [text_response("first done"), snapshot, text_response("second done")]
          ).run.snapshots.first.each_line.map { |line| JSON.parse(line) }
        end

        def in_flight(records) = records.reverse.find { |record| record["kind"] == "spawn" }

        def completion(records) = records.find { |record| record.dig("payload", "final") }

        def written(records)
          File.join(@dir, "damaged.ndjson").tap do |path|
            File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join)
          end
        end

        it "reads the undamaged snapshot these shapes are cut from" do
          expect(described_class.read(written(live)).count).to eq(1)
        end

        it "refuses a nil among a record's causal parents" do
          completion(live)["causal_parents"] += [nil]

          expect { described_class.read(written(live)) }.to raise_error(Lain::Bench::Session::Corrupt, /causal_parents/)
        end

        it "refuses a message citing a digest no record carries" do
          completion(live)["causal_parents"] = [completion(live)["causal_parents"].first, "blake3:#{"d" * 64}"]

          expect { described_class.read(written(live)) }.to raise_error(Lain::Bench::Session::Corrupt, /never landed/)
        end

        it "refuses a completion whose final turn never landed" do
          final = completion(live).dig("payload", "final")
          live.reject! { |record| record["digest"] == final }

          expect { described_class.read(written(live)) }.to raise_error(Lain::Bench::Session::Corrupt, /never landed/)
        end

        it "refuses a completion whose final names a turn other than the one it cites" do
          fake = "blake3:#{"f" * 64}"
          completion(live)["payload"]["final"] = fake
          completion(live)["causal_parents"] = [completion(live)["causal_parents"].first, fake].sort

          expect { described_class.read(written(live)) }.to raise_error(Lain::Bench::Session::Corrupt, /never landed/)
        end

        # The turn is priced as it commits, so its usage record still names it:
        # a usage record is no stand-in for the turn a spawn cites.
        it "refuses an in-flight spawn whose parent turn is missing, though its usage names it" do
          head = in_flight(live).dig("payload", "spawned_from")
          live.reject! { |record| record["type"] == "turn" && record["digest"] == head }

          expect { described_class.read(written(live)) }.to raise_error(Lain::Bench::Session::Corrupt, /never landed/)
        end

        it "refuses a torn line with whole records after it, naming the line" do
          path = written(live)
          lines = File.readlines(path)
          torn = lines.index { |line| JSON.parse(line)["type"] == Lain::SessionRecord::CHILD_TURN_TYPE }
          lines[torn] = "#{lines[torn][0, 40]}\n"
          File.write(path, lines.join)

          expect { described_class.read(path) }
            .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(path)}: line #{torn + 1} is torn/)
        end

        it "reads past a torn last line, which a killed writer leaves" do
          path = written(live)
          File.write(path, "#{File.read(path)}{\"type\":\"child_tu")

          expect(described_class.read(path).count).to eq(1)
        end
      end

      it "reads a grandchild that finished while its own parent child is still running" do
        session = RecordedSpawnSession.new(
          parent_responses: [spawn("tu_c", "child task"), text_response("done")],
          child_responses: [spawn("tu_g", "grandchild task"), snapshot, text_response("child done")],
          grandchild_responses: [text_response("grandchild done")]
        ).run

        expect(child_texts(snapshot_at(session))).to eq([["grandchild task", "grandchild done"]])
      end
    end

    # A resumed file's Store is rebuilt across its chain, but its lineages are
    # the completions IT records: every other reader of a session file is
    # scoped to that file, and reading the chain's would count a prior file's
    # lineage once per file that continues it.
    describe "a resumed session" do
      let(:prior) { two_spawns.tap { |session| session.write(File.join(@dir, "prior.ndjson")) } }

      def resumed(parent_responses, child_responses)
        RecordedSpawnSession.new(resuming: [prior, "prior.ndjson"], parent_responses:, child_responses:).run("again")
      end

      it "reads the lineages the resumed file itself recorded, its Store landed through the prior file" do
        session = resumed([tool_response(["tu_r", "subagent", { "prompt" => "resumed child" }]), text_response("ok")],
                          [text_response("resumed done")])
        path = session.write(File.join(@dir, "resumed.ndjson"))

        expect(described_class.read(path).map { |lineage| texts(lineage.child_turns) })
          .to eq([["resumed child", "resumed done"]])
      end

      it "reads none from a resumed file that spawned nothing itself" do
        path = resumed([text_response("nothing to spawn")], []).write(File.join(@dir, "resumed.ndjson"))

        expect(described_class.read(path).count).to eq(0)
        expect(described_class.read(File.join(@dir, "prior.ndjson")).count).to eq(2)
      end
    end
  end

  # The graders read a journal SLICE, often with no header at all, so this door
  # rebuilds a Store only when the slice records a completed spawn to read.
  describe ".recorded_in" do
    it "reads the lineages a spawning session's records carry" do
      expect(described_class.recorded_in(two_spawns.records).count).to eq(2)
    end

    it "reads a header-less slice with no completion as holding none, without rebuilding it" do
      slice = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store).commit(role: :user, content: text("hi")).to_a
                                .map { |turn| Lain::SessionRecord.turn(turn) }
      allow(Lain::Bench::Session::Loader).to receive(:new).and_call_original

      expect(described_class.recorded_in(slice).to_a).to eq([])
      expect(Lain::Bench::Session::Loader).not_to have_received(:new)
    end

    it "refuses a completion whose child turns are missing from the slice" do
      records = two_spawns.records.reject { |record| record["type"] == Lain::SessionRecord::CHILD_TURN_TYPE }

      expect { described_class.recorded_in(records).to_a }.to raise_error(Lain::Bench::Session::Corrupt)
    end
  end
end
