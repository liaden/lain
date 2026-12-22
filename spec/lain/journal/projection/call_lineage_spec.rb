# frozen_string_literal: true

RSpec.describe Lain::Journal::Projection::CallLineage do
  let(:main) { described_class::MAIN }
  let(:unplaced) { described_class::UNPLACED }
  let(:every) { described_class::EVERY }
  let(:sessions) do
    {
      "a call placed by its start" => [started("t1", "sp-a"), masked("t1"), output("t1", "https://a.example")],
      "a call no start placed, then a spawn from main" =>
        [masked("t1"), output("t1", "https://a.example"), spawned("sp-a", "head-main")],
      "a call started with a label and no spawn" =>
        [started("t1", "", who: "worker"), masked("t1"), output("t1", "https://a.example"),
         spawned("sp-a", "head-main")],
      "2 children sharing a label, each with its own call" =>
        [spawned("sp-a", "h0"), spawned("sp-b", "h0"), started("t1", "sp-a"), started("t2", "sp-b"), masked("t1"),
         output("t2", "https://b.example")],
      "the same call id started by 2 children" =>
        [spawned("sp-a", "h0"), spawned("sp-b", "h0"), started("t1", "sp-a"), started("t1", "sp-b"), masked("t1"),
         output("t1", "https://a.example")],
      "a resume" =>
        [started("t1", "sp-a"), spawned("sp-a", "h0"), child_result("t1", "https://p.example"), masked("t1"),
         output("tm", "https://m.example"), spawned("sp-c", "h0", resumed: "sp-a")],
      "a spawn from a turn whose call no start placed" =>
        [child_turn("h1", "tx"), masked("tx"), output("tx", "https://a.example"), spawned("sp-b", "h1")],
      "a spawn from a turn its one child started" =>
        [started("tp", "sp-a"), child_turn("h1", "tp"), spawned("sp-a", "h0"), masked("tp"), spawned("sp-b", "h1")],
      "a spawn from a turn beside a call no start placed" =>
        [started("tp", "sp-a"), spawned("sp-a", "h0"), child_turn("h1", "tp", "tq"),
         child_result("tp", "https://p.example"), output("tm", "https://m.example"), masked("tp"),
         spawned("sp-b", "h1")],
      "a spawn from a head no record shows" =>
        [output("tm", "https://m.example"), masked("tm"), spawned("sp-b", "h-unknown")],
      "a spawn from a turn whose every call no start has placed yet, beside a child that saw a host" =>
        [spawned("sp-a", "h0"), started("tp", "sp-a"), child_result("tp", "https://p.example"),
         child_turn("h1", "tx"), spawned("sp-b", "h1")],
      "a spawn from a turn whose call is started after the spawn" =>
        [spawned("sp-a", "h0"), started("tp", "sp-a"), child_result("tp", "https://p.example"), masked("tp"),
         output("tm", "https://m.example"), child_turn("h1", "tq"), spawned("sp-b", "h1"), started("tq", "sp-a")],
      "a refusal whose park sits in the other half" =>
        [spawned("sp-a", "h0"), park("p1", "c1", spawn: "sp-a"), answer("p1", "deny"),
         refused("x.example", "c1")]
    }
  end

  def started(id, spawn = "", who: spawn.empty? ? "" : "worker")
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "bash", summary: "x", phase: "start", outcome: nil,
                                    seconds: nil, who:, spawn:)
  end

  def finished(id, spawn = "")
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "bash", summary: "x", phase: "end", outcome: "ok",
                                    seconds: 1.0, who: "worker", spawn:)
  end

  def spawned(digest, from, resumed: nil)
    Lain::Telemetry::Message.new(digest:, kind: :spawn, from: "root", to: nil, causal_parents: [from],
                                 correlation: "root",
                                 payload: { "spawned_from" => from, "resumed_from" => resumed,
                                            "only" => ["bash"] }.compact)
  end

  def child_turn(digest, *ids)
    uses = ids.map { |id| { "type" => "tool_use", "id" => id, "name" => "subagent", "input" => {} } }
    Lain::Telemetry::ChildTurn.new(digest:, kind: :turn, from: nil, to: nil, render_parent: nil, causal_parents: [],
                                   correlation: "c", payload: { "role" => "assistant", "content" => uses })
  end

  def child_result(id, text)
    block = { "type" => "tool_result", "tool_use_id" => id, "content" => text }
    Lain::Telemetry::ChildTurn.new(digest: "r-#{id}", kind: :turn, from: nil, to: nil, render_parent: nil,
                                   causal_parents: [], correlation: "c",
                                   payload: { "role" => "user", "content" => [block] })
  end

  def masked(id) = Lain::Telemetry::SourceMasked.new(tool_use_id: id, kind: :file, key: ".env", regions: 1)

  def output(id, bytes) = Lain::Telemetry::ToolOutput.new(tool_use_id: id, stream: :stdout, bytes:)

  def park(id, call_id, spawn: nil)
    subject = { "type" => "grant", "tool_use_id" => "tu", "tool" => "bash", "requester" => "main",
                "grant" => "host:x.example", "call_id" => call_id }
    Lain::Telemetry::Park.new(park_id: id, kind: "approval", subject:, summary: "asks", spawn:)
  end

  def answer(id, verdict)
    Lain::Telemetry::Answer.new(park_id: id, verdict:, surface: "tty_line", answered_by: "human", latency: 1,
                                scope: "once")
  end

  def refused(host, call) = Lain::Telemetry::ProxyRefused.new(host:, klass: :ungranted, call:)

  def fold(*records) = described_class.over(records)

  # What Marks and SeenHosts answered for each session before the placing moved here, but for the mixed turn, whose
  # SeenHosts answer widened to what its header promises. A Marks answer maps a lineage to the marks it holds; a
  # SeenHosts answer maps a host to the lineages it is foreign to.
  # The lineages asked are main, sp-a, sp-b, sp-c (spawned by no record) and unplaced.
  answers = {
    "a call placed by its start" =>
      [{ "sp-a" => [:touched_secret] }, { "a" => %w[main sp-a sp-b sp-c unplaced] }],
    "a call no start placed, then a spawn from main" =>
      [{ "main" => [:touched_secret], "sp-a" => [:touched_secret] }, { "a" => %w[main sp-a sp-b sp-c] }],
    "a call started with a label and no spawn" =>
      [{ "main" => [:touched_secret], "sp-a" => [:touched_secret], "sp-b" => [:touched_secret],
         "sp-c" => [:touched_secret], "unplaced" => [:touched_secret] },
       { "a" => %w[main sp-a sp-b sp-c unplaced] }],
    "2 children sharing a label, each with its own call" =>
      [{ "sp-a" => [:touched_secret] }, { "b" => %w[main sp-a sp-b sp-c unplaced] }],
    "the same call id started by 2 children" =>
      [{ "sp-a" => [:touched_secret], "sp-b" => [:touched_secret] }, { "a" => %w[main sp-a sp-b sp-c unplaced] }],
    "a resume" =>
      [{ "sp-a" => [:touched_secret] }, { "p" => %w[sp-a sp-b sp-c], "m" => %w[main sp-b sp-c] }],
    "a spawn from a turn whose call no start placed" =>
      [{ "main" => [:touched_secret], "sp-b" => [:touched_secret] }, { "a" => %w[main sp-a sp-b sp-c] }],
    "a spawn from a turn its one child started" =>
      [{ "sp-a" => [:touched_secret], "sp-b" => [:touched_secret] }, {}],
    "a spawn from a turn beside a call no start placed" =>
      [{ "sp-a" => [:touched_secret], "sp-b" => [:touched_secret] },
       { "p" => %w[sp-a sp-b sp-c], "m" => %w[main sp-b sp-c] }],
    "a spawn from a head no record shows" =>
      [{ "main" => [:touched_secret], "sp-b" => [:touched_secret] }, { "m" => %w[main sp-a sp-b sp-c] }],
    "a spawn from a turn whose every call no start has placed yet, beside a child that saw a host" =>
      [{}, { "p" => %w[sp-a sp-b sp-c] }],
    "a spawn from a turn whose call is started after the spawn" =>
      [{ "sp-a" => [:touched_secret], "sp-b" => [:touched_secret] },
       { "p" => %w[sp-a sp-b sp-c], "m" => %w[main sp-b sp-c] }],
    "a refusal whose park sits in the other half" =>
      [{ "sp-a" => [:leave_refused] }, {}]
  }.freeze

  lineages = %w[main sp-a sp-b sp-c unplaced].freeze
  probed = %w[a b p m].freeze

  describe "the placement table" do
    answers.each do |name, (marks, hosts)|
      describe name do
        let(:session) { sessions.fetch(name) }

        it "is placed by Marks as it was" do
          held = Lain::Tripwire::Marks.over(session)

          expect(lineages.to_h { [_1, held.for(_1).keys] }.reject { |_, keys| keys.empty? }).to eq(marks)
        end

        it "is placed by SeenHosts as it was" do
          seen = Lain::Sandbox::SeenHosts.over(session)
          foreign = probed.to_h do |host|
            [host, lineages.select { seen.foreign?("#{host}.example", lineage: _1) }]
          end

          expect(foreign.reject { |_, found| found.empty? }).to eq(hosts)
        end

        it "is read by both projections from one fold" do
          whole = fold(*session)
          seen = Lain::Sandbox::SeenHosts.over(session).state.fetch(:calls)
          ids = session.filter_map { _1.tool_use_id if _1.respond_to?(:tool_use_id) }
          heads = session.filter_map { _1.digest if _1.respond_to?(:digest) } + %w[h0 h1 head-main h-unknown]

          expect([Lain::Tripwire::Marks.over(session).calls, ids.map { seen.starters(_1) },
                  heads.map { seen.spawn_parent(_1) }])
            .to eq([whole, ids.map { whole.starters(_1) }, heads.map { whole.spawn_parent(_1) }])
        end

        it "folds the same in 2 halves as whole, at every record boundary" do
          whole = fold(*session)
          halves = (0..session.size).map { |cut| fold(*session.first(cut)).combine(fold(*session.drop(cut))) }

          expect(halves).to all(eq(whole))
        end

        it "holds the same marks in 2 halves as whole, at every record boundary" do
          whole = Lain::Tripwire::Marks.over(session).value
          halves = (0..session.size).map do |cut|
            Lain::Tripwire::Marks.over(session.first(cut)).combine(Lain::Tripwire::Marks.over(session.drop(cut))).value
          end

          expect(halves).to all(eq(whole))
        end
      end
    end
  end

  describe "an unplaced call" do
    it "shows its output to a child as SeenHosts counts it, and holds its mark as Marks does" do
      session = [masked("t1"), output("t1", "https://a.example"), spawned("sp-a", "head-main")]

      expect([Lain::Sandbox::SeenHosts.over(session).foreign?("a.example", lineage: "sp-a"),
              Lain::Tripwire::Marks.over(session).for("sp-a").keys]).to eq([true, [:touched_secret]])
    end
  end

  describe "#lineages_of" do
    it "names the spawn that started the call" do
      expect(fold(started("t1", "sp-a")).lineages_of("t1")).to eq(["sp-a"])
    end

    it "names each spawn that started the call, in the order they did" do
      expect(fold(started("t1", "sp-a"), started("t1", "sp-b")).lineages_of("t1")).to eq(%w[sp-a sp-b])
    end

    it "names unplaced for a start that carries a label and no spawn" do
      expect(fold(started("t1", "", who: "worker")).lineages_of("t1")).to eq([unplaced])
    end

    it "names main for a call no start placed" do
      expect(fold(started("t1", "sp-a")).lineages_of("t2")).to eq([main])
    end

    it "names unplaced for a record that names no call" do
      expect(fold.lineages_of("")).to eq([unplaced])
    end

    it "reads a start that is not main's alone" do
      expect([fold(started("t1")).lineages_of("t1"), fold(finished("t1", "sp-a")).lineages_of("t1")])
        .to eq([[main], [main]])
    end

    it "ignores a start naming a call a second time" do
      expect(fold(started("t1", "sp-a"), started("t1", "sp-a")).starters("t1")).to eq(["sp-a"])
    end
  end

  describe "#placed" do
    it "names the spawn a park's call ran in" do
      expect(fold(park("p1", "c1", spawn: "sp-a")).placed("c1")).to eq(["sp-a"])
    end

    it "names main for a park with no spawn" do
      expect(fold(park("p1", "c1")).placed("c1")).to eq([main])
    end

    it "keeps every spawn a call was parked from, whatever the order" do
      parks = [park("p1", "c1", spawn: "sp-a"), park("p2", "c1", spawn: "sp-b"), park("p3", "c1", spawn: "sp-a")]

      expect(fold(*parks).placed("c1")).to eq(%w[sp-a sp-b])
    end

    it "joins the spawns 2 halves parked a call from" do
      halves = [fold(park("p1", "c1", spawn: "sp-a")), fold(park("p2", "c1", spawn: "sp-b"))]

      expect(halves.inject(:combine).placed("c1")).to eq(%w[sp-a sp-b])
    end

    it "ignores a park that is not an approval, though it carries a call id" do
      subject = { "type" => "question", "ref" => "r1", "call_id" => "c1" }
      other = Lain::Telemetry::Park.new(park_id: "p1", kind: "question", subject:, summary: "asks", spawn: "sp-a")

      expect(fold(other).placed("c1")).to eq([unplaced])
    end

    it "names unplaced for a call no park placed" do
      expect(fold.placed("c1")).to eq([unplaced])
    end
  end

  describe "#spawn_parent" do
    it "names the one child that started every call of the turn" do
      expect(fold(started("tp", "sp-a"), child_turn("h1", "tp")).spawn_parent("h1")).to eq("sp-a")
    end

    it "names every lineage for a turn whose calls 2 children started" do
      session = fold(started("t1", "sp-a"), started("t2", "sp-b"), child_turn("h1", "t1", "t2"))

      expect(session.spawn_parent("h1")).to eq(every)
    end

    it "names every lineage for a call 2 children started" do
      expect(fold(started("t1", "sp-a"), started("t1", "sp-b"), child_turn("h1", "t1")).spawn_parent("h1"))
        .to eq(every)
    end

    it "names every lineage for a turn beside a call no start placed, which is main's" do
      expect(fold(started("tp", "sp-a"), child_turn("h1", "tp", "tq")).spawn_parent("h1")).to eq(every)
    end

    it "names main for a turn whose only calls no start placed" do
      expect(fold(child_turn("h1", "tx")).spawn_parent("h1")).to eq(main)
    end

    it "names every lineage for a turn whose call carries a label and no spawn" do
      expect(fold(started("t1", "", who: "worker"), child_turn("h1", "t1")).spawn_parent("h1")).to eq(every)
    end

    it "names nothing for a head no turn shows" do
      expect(fold(started("t1", "sp-a")).spawn_parent("h-unknown")).to be_nil
    end

    it "holds every call of a digest committed twice with different calls" do
      session = fold(started("t1", "sp-a"), started("t2", "sp-b"), child_turn("h1", "t1"), child_turn("h1", "t2"))

      expect(session.spawn_parent("h1")).to eq(every)
    end

    it "holds every call of a digest committed twice, in either order" do
      session = fold(started("t1", "sp-a"), started("t2", "sp-b"), child_turn("h1", "t2"), child_turn("h1", "t1"))

      expect(session.spawn_parent("h1")).to eq(every)
    end

    it "joins the calls 2 halves committed a digest with" do
      halves = [fold(started("t1", "sp-a"), child_turn("h1", "t1")),
                fold(started("t2", "sp-b"), child_turn("h1", "t2"))]

      expect(halves.inject(:combine).spawn_parent("h1")).to eq(every)
    end

    it "does not hold a turn that names no digest" do
      body = { "content" => [{ "type" => "tool_use", "id" => "t1", "name" => "subagent", "input" => {} }] }

      expect(described_class.unit.with_turn(nil, body).spawn_parent(nil)).to be_nil
    end

    it "does not hold a turn that made no call" do
      expect(fold(child_turn("h1")).spawn_parent("h1")).to be_nil
    end

    it "places a start the turn precedes" do
      expect(fold(child_turn("h1", "tp"), started("tp", "sp-a")).spawn_parent("h1")).to eq("sp-a")
    end
  end

  describe "#combine" do
    it "answers what a start in the other half placed" do
      expect(fold(child_turn("h1", "tp")).combine(fold(started("tp", "sp-a"))).spawn_parent("h1")).to eq("sp-a")
    end

    it "is idempotent" do
      lineage = fold(started("t1", "sp-a"), child_turn("h1", "t1"), park("p1", "c1", spawn: "sp-a"))

      expect(lineage.combine(lineage)).to eq(lineage)
    end
  end

  describe "the one placing fold" do
    it "leaves neither projection a copy of it" do
      placing = /def (call_lineages|spawning_lineage|lineage_of|child_lineage|started_by)/
      sources = %w[sandbox/seen_hosts.rb tripwire/marks.rb].map do |file|
        File.read(File.expand_path("../../../../lib/lain/#{file}", __dir__))
      end

      expect(sources.map { _1.scan(placing) }).to eq([[], []])
    end
  end
end
