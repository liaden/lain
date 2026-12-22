# frozen_string_literal: true

RSpec.describe Lain::Journal::Projection::Waits do
  wait = described_class::Wait
  main = described_class::MAIN
  child = "blake3:#{"c" * 64}"

  # A closed file is read back leniently, as a reader of one steps it.
  fixture = File.join(__dir__, "../../../fixtures/waits/closing_records.ndjson")
  read = -> { File.readlines(fixture).map { |line| Lain::Telemetry.read(JSON.parse(line), strict: false) } }

  approval_park = lambda do |tool_use_id, spawn: nil|
    subject = { "type" => "call", "tool_use_id" => tool_use_id, "tool" => "bash", "requester" => "agent" }
    Lain::Telemetry::Park.new(park_id: "park-#{tool_use_id}", kind: "approval", summary: "bash", subject:, spawn:)
  end
  decision = lambda do |tool_use_id|
    Lain::Telemetry::Answer.new(park_id: "park-#{tool_use_id}", verdict: "approve", surface: "line_editor",
                                answered_by: "human", latency: 0.0, scope: "project")
  end
  gate_wait = lambda do |ref, deferred: false|
    Lain::Telemetry::Park.gate(ref:, summary: "Approve the plan?", deferred:)
  end
  gate_decision = lambda do |ref, verdict|
    Lain::Epic::GateDecision.new(artifact_digest: ref, epic_slug: "alpha", stage: "research", verdict:,
                                 answered_by: "human", policy: "interactive", latency: 1.0)
  end
  degraded = lambda do |entry_class|
    { "type" => "journal_error", "error" => "IOError: closed stream", "entry_class" => entry_class.name }
  end

  describe "every committed session" do
    sessions = Dir[File.join(__dir__, "../../../fixtures/sessions/*/*.ndjson")]

    # One example over the scan, so the suite's example count does not move with the fixture tree.
    it "folds through the waits, the ledger and the loader, none raising" do
      folded = sessions.map do |path|
        lines = File.readlines(path)
        ledger = Lain::Tripwire::Ledger.new(journal: [])
        waits = described_class.over(lines.map { |line| Lain::Telemetry.read(JSON.parse(line), strict: false) })
        lines.each { ledger << JSON.parse(_1) }
        [waits.open, Lain::Bench::Session.load(lines).class]
      end

      expect(folded).to eq(Array.new(5) { [[], Lain::Bench::Session::Recording] })
    end
  end

  describe "the laws" do
    include_examples "an incremental fold", projection: described_class, population: -> { [read.call] }
  end

  describe "closing records read back from a file" do
    it "reads a gate decision and a consumed question as Untyped, and an answer as itself" do
      closers = read.call.grep_v(Lain::Telemetry::Park)

      expect(closers.map(&:class).uniq).to contain_exactly(Lain::Telemetry::Answer, Lain::Telemetry::Untyped)
    end

    it "closes every wait the file opened" do
      records = read.call
      opened = records.grep(Lain::Telemetry::Park)

      expect([described_class.over(opened).open.size, described_class.over(records).open])
        .to eq([3, []])
    end

    it "leaves a held gate open when its decision is read back from a file" do
      held = gate_decision.call("blake3:held", Lain::Approval::Verdict::Hold.new(note: "after lunch"))
      untyped = Lain::Telemetry.read(JSON.parse(JSON.generate(held.to_journal)), strict: false)

      expect(described_class.over([gate_wait.call("blake3:held"), untyped]).open.map(&:ref)).to eq(["blake3:held"])
    end

    it "counts a degraded park read back from a file" do
      untyped = Lain::Telemetry::Untyped.new(fields: degraded.call(Lain::Telemetry::Park))

      expect(described_class.over([untyped]).approvals_pending).to eq(1)
    end
  end

  describe "#open" do
    it "carries a gate's epic, stage and issue" do
      gate = Lain::Telemetry::Park.gate(ref: "blake3:g", summary: "Approve?", epic_slug: "m0-spike",
                                        stage: "implementation", issue_id: "i1")

      expect(described_class.over([gate]).open)
        .to eq([wait.new(ref: "blake3:g", kind: "gate", agent: main, summary: "Approve?", epic_slug: "m0-spike",
                         stage: "implementation", issue_id: "i1")])
    end

    it "names each wait's ref, kind, agent and summary" do
      question = Lain::Telemetry::Park.question(ref: "blake3:q", summary: "Which?", spawn: child)

      expect(described_class.over([approval_park.call("tu_1"), question]).open)
        .to eq([wait.new(ref: "tu_1", kind: "approval", agent: main, summary: "bash", requester: "agent", tool: "bash"),
                wait.new(ref: "blake3:q", kind: "question", agent: child, summary: "Which?")])
    end

    it "closes a live gate wait on its deferred decision, live and read back, and counts nothing waiting" do
      parked = gate_decision.call("blake3:plan", Lain::Epic::GateDecision::Deferred.new)
      untyped = Lain::Telemetry.read(JSON.parse(JSON.generate(parked.to_journal)), strict: false)

      outcomes = [parked, untyped].map { described_class.over([gate_wait.call("blake3:plan"), _1]) }

      expect(outcomes.map { [_1.open, _1.waiting] }).to eq([[[], 0], [[], 0]])
    end

    it "keeps a held gate open and opens a deferred gate" do
      waits = described_class.over([gate_wait.call("blake3:held"),
                                    gate_decision.call("blake3:held", Lain::Approval::Verdict::Hold.new(note: "later")),
                                    gate_wait.call("blake3:deferred", deferred: true)])

      expect(waits.open.map(&:ref)).to eq(%w[blake3:held blake3:deferred])
    end

    it "lists a wave's waits as the one question they share" do
      wave = %w[b c].map do |id|
        Lain::Telemetry::Park.gate(ref: "blake3:#{id}", summary: "Approve the wave?", question_key: "blake3:wave")
      end

      expect(described_class.over(wave).open)
        .to eq([wait.new(ref: "blake3:wave", kind: "gate", agent: main, summary: "Approve the wave?")])
    end

    it "lists an approval that carries the prompt it showed exactly as one that does not" do
      park = Lain::Telemetry::Park.new(park_id: "park-tu_1", kind: "approval", summary: "bash",
                                       prompt: "approve bash? [y/N] ", subject: approval_park.call("tu_1").subject)

      expect(described_class.over([park]).open.map { [_1.ref, _1.summary] }).to eq([%w[tu_1 bash]])
    end

    it "lists an approval by its tool_use_id, never by a question key it carries" do
      park = Lain::Telemetry::Park.new(park_id: "park-tu_1", kind: "approval", summary: "bash",
                                       question_key: "blake3:wave", subject: approval_park.call("tu_1").subject)

      expect(described_class.over([park]).open.map(&:ref)).to eq(["tu_1"])
    end

    it "replaces a deferred gate with a live ask for the same artifact, naming the new agent and summary" do
      live = Lain::Telemetry::Park.gate(ref: "blake3:plan", summary: "Approve the rework?", spawn: child)
      waits = described_class.over([gate_wait.call("blake3:plan", deferred: true), live])

      expect([waits.open, waits.waiting])
        .to eq([[wait.new(ref: "blake3:plan", kind: "gate", agent: child, summary: "Approve the rework?")], 1])
    end

    it "keeps a wave's count when a deferred park lands on it, so the last live decision still closes it" do
      wave = %w[b c].map do |id|
        Lain::Telemetry::Park.gate(ref: "blake3:#{id}", summary: "Approve the wave?", question_key: "blake3:wave",
                                   deferred: id == "c")
      end
      waits = described_class.over([*wave, gate_decision.call("blake3:b", Lain::Approval::Verdict::Approve.new)])

      expect([waits.open, waits.waiting]).to eq([[], 0])
    end

    it "closes a live wave on its decisions though a deferred gate holds one of its refs" do
      in_wave = lambda do |ref|
        Lain::Telemetry::Park.gate(ref:, summary: "Approve the wave?", question_key: "blake3:wave")
      end
      approve = Lain::Approval::Verdict::Approve.new
      waits = described_class.over([gate_wait.call("blake3:x", deferred: true), in_wave.call("blake3:x"),
                                    in_wave.call("blake3:y"), gate_decision.call("blake3:x", approve),
                                    gate_decision.call("blake3:y", approve)])

      expect([waits.open, waits.waiting]).to eq([[], 0])
    end

    it "puts a live ask that replaces a deferred one after the asks opened since" do
      in_wave = lambda do |ref|
        Lain::Telemetry::Park.gate(ref:, summary: "Approve the wave?", question_key: "blake3:wave")
      end
      waits = described_class.over([gate_wait.call("blake3:x", deferred: true), in_wave.call("blake3:x"),
                                    in_wave.call("blake3:y"), gate_wait.call("blake3:x"),
                                    gate_decision.call("blake3:x", Lain::Approval::Verdict::Approve.new)])

      expect(waits.waiting).to eq(2)
    end

    it "releases the approval its decision names" do
      waits = described_class.over([approval_park.call("tu_1"), approval_park.call("tu_2"), decision.call("tu_2")])

      expect(waits.open.map(&:ref)).to eq(["tu_1"])
    end
  end

  describe "an approval closed by the park it names" do
    parked_read = lambda do |command|
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => command })
      Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 })
                                            .bind(park: "park-#{command}")
    end
    approve = lambda do |pending|
      pending.decide(Lain::Approval::Verdict::Approve.new, surface: "line_editor")
      Lain::Telemetry::Answer.of(pending)
    end

    it "leaves the park that was not decided open, whichever order they were decided in" do
      path_gate = parked_read.call("cat a")
      release = parked_read.call("cat b")
      waits = described_class.over([Lain::Telemetry::Park.approval(path_gate),
                                    Lain::Telemetry::Park.approval(release), approve.call(release)])

      expect([waits.approvals_pending, waits.open.map(&:summary)])
        .to eq([1, [Lain::Telemetry::Park.approval(path_gate).summary]])
    end

    it "closes a park whose records were read back from a file by the park they name" do
      path_gate = parked_read.call("cat a")
      release = parked_read.call("cat b")
      parks = [path_gate, release].map { Lain::Telemetry::Park.approval(_1) }
      closing = Lain::Telemetry.read(JSON.parse(JSON.generate(approve.call(release).to_journal)), strict: false)

      expect(described_class.over([*parks, closing]).open.map(&:summary)).to eq([parks.first.summary])
    end

    it "reads 0 the moment a human answers, before the requester fiber resumes" do
      records = []
      journal = Struct.new(:records) { def record(entry) = records << entry }.new(records)
      queue = Lain::Approval::Parked::Queue.new(journal:)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "make" })

      Sync do |task|
        run = task.async { queue.call(effect, nil) }
        queue.dequeue.approve(surface: "line_editor")

        expect(described_class.over(records).approvals_pending).to eq(0)
        run.wait
      end
    end

    it "keeps a resumed queue's parks apart from the ones its file already holds" do
      records = []
      journal = Struct.new(:records) { def record(entry) = records << entry }.new(records)
      effect = lambda do |id|
        Lain::Effect::ToolCall.new(tool_use_id: id, name: "bash", input: { "command" => "make #{id}" })
      end
      queues = Array.new(2) { Lain::Approval::Parked::Queue.new(journal:) }

      Sync do |task|
        earlier = task.async { queues.first.call(effect.call("tu_1"), nil) }
        resumed = task.async { queues.last.call(effect.call("tu_2"), nil) }
        queues.last.dequeue.approve(surface: "line_editor")
        resumed.wait

        expect(described_class.over(records).open.map(&:ref)).to eq(["tu_1"])
        earlier.stop
      end
    end

    it "mints random ids from several threads at once, one source shared" do
      ids = Lain::Approval::Parked::Queue::RANDOM_PARKS
      queues = Array.new(2) do
        Lain::Approval::Parked::Queue.new(journal: Struct.new(:records) { def record(_) = nil }.new([]),
                                          park_ids: ids)
      end
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "make" })

      parks = queues.map do |queue|
        Thread.new do
          Sync do |task|
            run = task.async { queue.call(effect, nil) }
            queue.dequeue.tap { _1.approve(surface: "line_editor") }.park.tap { run.wait }
          end
        end
      end.map(&:value)

      expect(parks.uniq.size).to eq(2)
    end

    it "counts parks from 1 on the counter, which the fixtures take, and never repeats one across threads" do
      ids = Lain::Approval::Parked::Queue.counted_parks

      minted = Array.new(8) { Thread.new { Array.new(50) { ids.call } } }.flat_map(&:value)

      expect([minted.uniq.size, minted.min_by { _1.delete_prefix("park-").to_i }]).to eq([400, "park-1"])
    end

    it "journals each decision once" do
      records = []
      journal = Struct.new(:records) { def record(entry) = records << entry }.new(records)
      queue = Lain::Approval::Parked::Queue.new(journal:)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "make" })

      Sync do |task|
        task.async { queue.call(effect, nil) }.tap { queue.dequeue.approve(surface: "line_editor") }.wait
      end

      expect(records.grep(Lain::Telemetry::Answer).size).to eq(1)
    end
  end

  describe "#open_for" do
    it "answers only the agent's own waits" do
      waits = described_class.over([approval_park.call("tu_1"), approval_park.call("tu_2", spawn: child)])

      expect([waits.open_for(child).map(&:ref), waits.open_for(main).map(&:ref)]).to eq([["tu_2"], ["tu_1"]])
    end
  end

  describe "the counts the status feed publishes" do
    it "leaves a deferred gate out of the waiting count" do
      waits = described_class.over([gate_wait.call("blake3:plan", deferred: true)])

      expect([waits.waiting, waits.approvals_pending]).to eq([0, 0])
    end

    it "releases a degraded park before the oldest approval for a decision naming none it holds" do
      degraded_park = Lain::Telemetry::Untyped.new(fields: degraded.call(Lain::Telemetry::Park))
      waits = described_class.over([approval_park.call("tu_1"), degraded_park, decision.call("tu_other")])

      expect([waits.approvals_pending, waits.open.map(&:ref)]).to eq([1, ["tu_1"]])
    end

    it "releases one approval for a decision naming none it holds, and never goes below zero" do
      waits = described_class.over([approval_park.call("tu_1"), decision.call("tu_other"), decision.call("tu_x")])

      expect([waits.approvals_pending, waits.open]).to eq([0, []])
    end
  end
end
