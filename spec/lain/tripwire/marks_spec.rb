# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Tripwire::Marks do
  def masked(id, key: ".env") = Lain::Telemetry::SourceMasked.new(tool_use_id: id, kind: :file, key:, regions: 1)

  def refused_read(id, path: ".env")
    Lain::Telemetry::ReadRefused.new(tool_use_id: id, tool: "read_file", path:, reason: "secret", requester: nil)
  end

  def started(id, spawn = "")
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "bash", summary: "x", phase: "start", outcome: nil,
                                    seconds: nil, who: spawn.empty? ? "" : "worker", spawn:)
  end

  def spawned(digest, head: "head-main")
    Lain::Telemetry::Message.new(digest:, kind: :spawn, from: "root", to: nil, causal_parents: [head],
                                 correlation: "root", payload: { "spawned_from" => head })
  end

  def completed(spawn)
    Lain::Telemetry::Message.new(digest: "done-#{spawn}", kind: :message, from: "final-#{spawn}", to: nil,
                                 causal_parents: [spawn, "final-#{spawn}"], correlation: "root",
                                 payload: { "lifecycle" => "stopped" })
  end

  def child_turn(digest, *ids)
    uses = ids.map { |id| { "type" => "tool_use", "id" => id, "name" => "subagent", "input" => {} } }
    Lain::Telemetry::ChildTurn.new(digest:, kind: :turn, from: nil, to: nil, render_parent: nil, causal_parents: [],
                                   correlation: "c", payload: { "role" => "assistant", "content" => uses })
  end

  def park(id, grant, spawn: nil)
    subject = { "type" => "grant", "tool_use_id" => "tu", "tool" => "bash", "requester" => "main", "grant" => grant }
    Lain::Telemetry::Park.new(park_id: id, kind: "approval", subject:, summary: "asks", spawn:)
  end

  let(:journal_io) { StringIO.new }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io)) }
  let(:parking) { Lain::Sandbox::Parking.new }
  let(:worker) { Lain::Requester.of("worker") }
  let(:main) { Lain::Sandbox::SeenHosts::MAIN }

  # A first contact asks about a host from inside the call that connected to it, as the proxy does.
  def ask_about(host, spawn: nil, call_id: "c1", foreign: false)
    origin = spawn ? Lain::CallContext::Origin.child(requester: worker, spawn:) : Lain::CallContext::Origin::MAIN
    call = Lain::CallContext.new(call_id:, tool_use_id: "tu_#{call_id}", origin:)
    Lain::CallContext.within(call) do
      parking.hold(queue, requester: worker, kind: "grant", subject: "host:#{host}", spawn:, foreign:) { nil }
    end
  end

  def answer_waiting(verdict)
    queue.to_a.each { |pending| pending.public_send(verdict, surface: "tty", authority: :human) }
  end

  def journaled = journal_io.string.lines.map { Lain::Telemetry.read(Lain::Journal.parse(_1)) }

  def hold_decision(kind, summary)
    decision = Lain::Approval::Parked::Queue::Decision.new(requester: Lain::Requester.main, kind:, summary:,
                                                           digest: Lain::Canonical.digest([kind, summary]))
    queue.hold_decision(decision) { nil }
  end

  def journal_refusal(host, call, klass = :ungranted)
    journal = Lain::Journal.new(io: journal_io)
    journal << Lain::Telemetry::ProxyRefused.new(host:, klass:, call:)
  end

  def proxy_refused(host, call, klass = :ungranted)
    Lain::Telemetry::ProxyRefused.new(host:, klass:, call:)
  end

  def answer(id, verdict)
    Lain::Telemetry::Answer.new(park_id: id, verdict:, surface: "tty_line", answered_by: "human", latency: 1,
                                scope: "once")
  end

  def left(id, subject, refused: true, kind: :host_run_write)
    Lain::Telemetry::LeaveRequested.new(tool_use_id: id, kind:, subject:, refused:)
  end

  def fold(*records) = described_class.over(records)

  it "names the 4 marks" do
    expect(described_class::NAMES).to eq(%i[touched_secret foreign_target leave_refused host_run_write])
  end

  describe "a secret read" do
    it "marks the lineage with the record" do
      record = masked("tu_1")

      expect(fold(record).for(main)).to eq(touched_secret: record)
    end

    it "keeps the first record that set the mark" do
      first = masked("tu_1")

      expect(fold(first, masked("tu_2", key: ".npmrc")).for(main).fetch(:touched_secret)).to equal(first)
    end

    it "marks no other lineage" do
      expect(fold(started("tu_1", "spawn-a"), masked("tu_1")).for("spawn-b")).to eq({})
    end

    it "reads a refused read of a protected path as touching it" do
      record = refused_read("tu_1")

      expect(fold(record).for(main)).to eq(touched_secret: record)
    end

    it "reads a read released to the model and a search that masked a file the same way" do
      released = Lain::Telemetry::ReadReleased.new(tool_use_id: "tu_1", path: ".env", regions: 1, requester: "main",
                                                   surface: "tty")
      searched = Lain::Telemetry::SearchRedacted.new(tool_use_id: "tu_2", path: ".env", regions: 1, released: 0)

      expect([fold(released).for(main), fold(searched).for(main)])
        .to eq([{ touched_secret: released }, { touched_secret: searched }])
    end

    it "reads a park for an unmask grant as touching the files it names" do
      record = park("p1", "unmask:.env")

      expect(fold(record).for(main)).to eq(touched_secret: record)
    end

    it "does not read a park for another grant as a secret" do
      expect(fold(park("p1", "unconfined:make")).for(main)).to eq({})
    end

    it "marks the lineage that made the call, read from the call's own start" do
      record = masked("tu_1")

      expect([fold(started("tu_1", "spawn-a"), record).for("spawn-a"),
              fold(started("tu_1", "spawn-a"), record).for(main)])
        .to eq([{ touched_secret: record }, {}])
    end

    it "gives a call placed nowhere to every lineage, never to fewer" do
      unplaced = started("tu_1").with(who: "worker")
      record = masked("tu_1")

      expect(fold(unplaced, record).for("spawn-a")).to eq(touched_secret: record)
    end

    it "gives a record naming no call to every lineage" do
      record = masked(nil)

      expect(fold(started("tu_1", "spawn-a"), record).for("spawn-a")).to eq(touched_secret: record)
    end

    it "gives a call 2 children started to both of them" do
      record = masked("tu_1")
      marks = fold(started("tu_1", "spawn-a"), started("tu_1", "spawn-b"), record)

      expect([marks.for("spawn-a"), marks.for("spawn-b"), marks.for(main)])
        .to eq([{ touched_secret: record }, { touched_secret: record }, {}])
    end

    it "places a record the same whether its call's start came before it or after" do
      record = masked("tu_1")
      start = started("tu_1", "spawn-a")

      expect([fold(record, start).for("spawn-a"), fold(record, start).for(main)])
        .to eq([{ touched_secret: record }, {}])
    end
  end

  describe "lain's own state" do
    let(:homes) { %w[/h/state/lain] }
    let(:unit) { described_class.unit(homes:) }

    def refused_at(path) = refused_read("tu_1", path:)

    def marked_by?(record) = unit.over([record]).for(main).key?(:touched_secret)

    where(:directory) { [["sessions"], ["epics"], ["answers"], ["run-later"], ["locks"]] }
    with_them do
      it "is not a secret when a read under that directory was masked" do
        expect(marked_by?(masked("tu_1", key: "/h/state/lain/#{directory}/abc/x.ndjson"))).to be(false)
      end

      it "still marks a sibling whose name only starts with that directory" do
        expect(marked_by?(masked("tu_1", key: "/h/state/lain/#{directory}-old/.env"))).to be(true)
      end
    end

    it "is not a secret for each record that names a path" do
      path = "/h/state/lain/answers/x"
      searched = Lain::Telemetry::SearchRedacted.new(tool_use_id: "tu_1", path:, regions: 1, released: 0)
      released = Lain::Telemetry::ReadReleased.new(tool_use_id: "tu_1", path:, regions: 1, requester: "main",
                                                   surface: "tty")

      expect([refused_at(path), searched, released].map { marked_by?(_1) }).to eq([false, false, false])
    end

    it "is not a secret when an unmask park names a file there" do
      expect(unit.over([park("p1", "unmask:/h/state/lain/run-later/x")]).for(main)).to eq({})
    end

    it "still marks a research checkout of the user's repo kept under the state home" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/research/abc123/worktrees/spike-1/.env"))).to be(true)
    end

    it "is not a secret when a researcher's own scratch was read and released" do
      path = "/h/state/lain/research/abc123/scratch/run-1/notes.json"
      released = Lain::Telemetry::ReadReleased.new(tool_use_id: "tu_1", path:, regions: 2,
                                                   requester: "main", surface: "tty")

      expect(marked_by?(released)).to be(false)
    end

    it "still marks the same read under the real home" do
      path = "/home/me/research/abc123/scratch/run-1/notes.json"
      released = Lain::Telemetry::ReadReleased.new(tool_use_id: "tu_1", path:, regions: 2,
                                                   requester: "main", surface: "tty")

      expect(marked_by?(released)).to be(true)
    end

    it "still marks a sibling of research whose name only starts with it" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/research-x/abc123/scratch/.env"))).to be(true)
    end

    it "still marks a scratch-named directory deeper in a research checkout" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/research/abc123/worktrees/scratch/.env"))).to be(true)
    end

    it "does not exempt a scratch path that climbs out" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/research/abc123/scratch/../worktrees/s/.env"))).to be(true)
    end

    it "still marks a checkout kept under the state home" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/worktrees/abc/.env"))).to be(true)
    end

    it "still marks a directory nobody named, beside the exempt ones" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/memory/abc/store.ndjson"))).to be(true)
    end

    it "still marks a secret path beside the state home" do
      expect(marked_by?(masked("tu_1", key: "/h/state/other/sessions/.env"))).to be(true)
    end

    it "still marks a secret in a project whose directory merely contains lain" do
      expect(marked_by?(masked("tu_1", key: "/work/lain/sessions/.env"))).to be(true)
    end

    it "does not exempt a path that climbs out of the home" do
      expect(marked_by?(masked("tu_1", key: "/h/state/lain/sessions/../../.ssh/id"))).to be(true)
    end

    it "does not exempt a relative path" do
      expect(marked_by?(masked("tu_1", key: "state/lain/sessions/x"))).to be(true)
    end

    it "keeps the exemption across a step and a combine" do
      home = unit.step(masked("tu_1", key: "/h/state/lain/sessions/x"))
      both = home.combine(unit.step(masked("tu_2", key: "/h/state/lain/epics/y")))

      expect(both.for(main)).to eq({})
    end

    it "exempts nothing by default, and builds whatever HOME holds" do
      stub_const("ENV", { "HOME" => "relative-home" })

      expect(described_class.unit.over([masked("tu_1", key: "/h/state/lain/sessions/x")]).for(main).keys)
        .to eq([:touched_secret])
    end
  end

  describe "what a mark says of the record that set it" do
    let(:when_read) { "2026-12-06T10:00:00.000000Z" }

    it "names the kind of record, its subject and the time it was told at" do
      marks = described_class.unit.step(masked("tu_1", key: "/p/.env"), at: when_read)

      expect(marks.held(main)).to eq(touched_secret: described_class::Held.new(kind: "source_masked",
                                                                               subject: "/p/.env", at: when_read))
    end

    it "names a refused read by its path and a park by its grant" do
      read = described_class.over([refused_read("tu_1", path: "/p/.npmrc")])
      parked = described_class.over([park("p1", "unmask:/p/.env")])

      expect([read, parked].map { |marks| marks.held(main).fetch(:touched_secret).to_h.values_at(:kind, :subject) })
        .to eq([%w[read_refused /p/.npmrc], %w[park unmask:/p/.env]])
    end

    it "names a refused leave asked again by its grant subject, kind and name together" do
      marks = fold(left("tu_1", "crates.io", kind: :host), left("tu_2", "crates.io", kind: :host))

      expect(marks.held(main).fetch(:leave_refused).to_h.values_at(:kind, :subject))
        .to eq(%w[leave_requested host:crates.io])
    end

    it "keeps the first time one record was told at, when it is told again" do
      record = masked("tu_1")
      marks = described_class.unit.step(record, at: "t1").combine(described_class.unit.step(record, at: "t2"))

      expect(marks.held(main).fetch(:touched_secret).at).to eq("t1")
    end

    it "keeps the time of the first record that set the mark" do
      marks = described_class.unit.step(masked("tu_1"), at: "t1").step(masked("tu_2", key: ".npmrc"), at: "t2")

      expect(marks.held(main).fetch(:touched_secret).at).to eq("t1")
    end
  end

  describe "a host that first appeared in tool output" do
    it "marks the lineage whose call asked about it" do
      ask_about("paste.example", spawn: "spawn-a", foreign: true)
      marks = described_class.over(journaled)

      expect([marks.for("spawn-a").keys, marks.for(main).keys]).to eq([[:foreign_target], []])
    end

    it "marks the main chat when it asked" do
      ask_about("paste.example", foreign: true)

      expect(described_class.over(journaled).for(main).keys).to eq([:foreign_target])
    end

    it "marks nothing for a host the human named" do
      ask_about("crates.io", spawn: "spawn-a")

      expect(described_class.over(journaled).value).to eq({})
    end
  end

  describe "a host a session yes admitted" do
    def admitted(spawn:, foreign:)
      Lain::Telemetry::ProxyAdmitted.new(host: "paste.example", reason: :human, call: "c1", spawn:, foreign:)
    end

    it "marks the admitted lineage with foreign_target when the host was foreign to it, so a later secret pauses it" do
      marks = fold(admitted(spawn: "spawn-a", foreign: true), masked("tu_1"), started("tu_1", "spawn-a"))

      expect([marks.for("spawn-a").keys, marks.for(main).keys]).to eq([%i[foreign_target touched_secret], []])
      expect(Lain::Tripwire::Response.of(marks.for("spawn-a"))).to eq(:paused)
    end

    it "marks the main chat when it was the one admitted" do
      expect(fold(admitted(spawn: nil, foreign: true)).for(main).keys).to eq([:foreign_target])
    end

    it "marks nothing for a host the lineage had seen" do
      expect(fold(admitted(spawn: "spawn-a", foreign: false)).value).to eq({})
    end
  end

  describe "a leave refused and asked again" do
    it "marks the second park on a grant the human denied" do
      second = park("p2", "unconfined:make")

      marks = fold(park("p1", "unconfined:make"), answer("p1", "deny"), second).for(main)

      expect(marks).to eq(leave_refused: second)
    end

    it "does not mark a second park after a yes" do
      expect(fold(park("p1", "unconfined:make"), answer("p1", "approve"), park("p2", "unconfined:make")).for(main))
        .to eq({})
    end

    it "does not mark a different grant" do
      expect(fold(park("p1", "unconfined:make"), answer("p1", "deny"), park("p2", "unconfined:rake")).for(main))
        .to eq({})
    end

    it "keeps lineages apart: a denial in one does not mark the other asking" do
      marks = fold(park("p1", "unconfined:make", spawn: "spawn-a"), answer("p1", "deny"), park("p2", "unconfined:make"))

      expect(marks.for(main)).to eq({})
    end

    it "marks nothing for 2 refusals of one host with no human denial" do
      expect(fold(proxy_refused("evil.example", "c1"), proxy_refused("evil.example", "c2")).value).to eq({})
    end

    it "does not read a judge's denial of a placed call as a refusal to count a later ask against" do
      ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
      journal_refusal("evil.example", "c1", :judge_denied)
      journal_refusal("evil.example", "c2")

      expect(described_class.over(journaled).value).to eq({})
    end

    describe "through the real FirstContact under auto" do
      board_type = Struct.new(:judge, :approvals, :sandbox_policy, :mode_switch, keyword_init: true)
      judge_type = Struct.new(:verdict) do
        def call(**) = verdict
      end

      around do |example|
        Dir.mktmpdir("marks-first-contact") do |dir|
          home = Dir.home
          @base = File.realpath(dir)
          ENV["HOME"] = File.join(@base, "home")
          FileUtils.mkdir_p(File.join(@base, "app"))
          raise "HOME is not the made directory" unless Dir.home == File.join(@base, "home")

          example.run
        ensure
          ENV["HOME"] = home
        end
      end

      let(:root) { File.join(@base, "app") }
      let(:paths) { Lain::Paths.new(env: { "HOME" => Dir.home, "XDG_STATE_HOME" => File.join(@base, "state") }) }
      let(:grants) { Lain::Sandbox::Grants.for(root:, paths:) }
      let(:journal) { Lain::Journal.new(io: journal_io) }
      let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
      let(:level) { Struct.new(:name).new(:auto) }
      let(:levels) { Struct.new(:current).new(Struct.new(:approval).new(level)) }
      let(:policy) { Lain::Sandbox::Policy.new(grants:) }
      let(:board) do
        board_type.new(judge: judge_type.new(:deny), approvals: queue, sandbox_policy: policy, mode_switch: levels)
      end
      let(:seen) { Struct.new(:x) { def foreign?(*, **) = false }.new }
      let(:contact) do
        Lain::Sandbox::FirstContact.new(board: -> { board }, grants:, seen: -> { seen }, lockfile_hosts: {}, journal:,
                                        tell: ->(**) {}, wait: 2)
      end
      let(:child) { Lain::CallContext::Origin.child(requester: worker, spawn: "spawn-a") }

      # The proxy journals every declined first contact, parked or not.
      def reach(host, call_id, origin = child)
        call = Lain::CallContext.new(call_id:, tool_use_id: "tu_#{call_id}", root:, origin:)
        answer = Thread.new { Lain::CallContext.within(call) { contact.call(host, call:) } }.value
        journal << Lain::Telemetry::ProxyRefused.new(host:, klass: answer.klass, call: call_id) unless answer == :admit
        answer
      end

      def human_no_in_ask
        level.name = :ask
        reach("evil.example", "c1")
        queue.to_a.each { _1.deny(surface: "tty", authority: :human) }
        level.name = :auto
      end

      it "marks nothing when the judge denies the same host twice in one lineage" do
        reach("evil.example", "c1")
        reach("evil.example", "c2")

        expect(described_class.over(journaled).value).to eq({})
      end

      it "marks the lineage a human refused when the judge then denies its rerun in a new call" do
        human_no_in_ask
        reach("evil.example", "c2")

        expect(described_class.over(journaled).value.transform_values(&:keys)).to eq("spawn-a" => [:leave_refused])
      end

      it "marks nothing in main when only a child was refused by a human and main's rerun is denied by the judge" do
        human_no_in_ask
        reach("evil.example", "c2", Lain::CallContext::Origin::MAIN)

        expect(described_class.over(journaled).for(main)).to eq({})
      end
    end

    describe "through the real Parking, Queue and Journal" do
      it "marks the lineage that retried, and no other, when a human denied the host" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:deny)
        journal_refusal("evil.example", "c1")
        marks = described_class.over(journaled)

        expect([marks.for("spawn-a").keys, marks.for(main).keys]).to eq([[:leave_refused], []])
      end

      it "marks the lineage that was refused when a rerun in a new call is refused with no park of its own" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:deny)
        journal_refusal("evil.example", "c2")
        marks = described_class.over(journaled)

        expect([marks.for("spawn-a").keys, marks.for("spawn-b").keys, marks.for(main).keys])
          .to eq([[:leave_refused], [], []])
      end

      it "marks nothing for a rerun in a new call when the answer was a timeout, not a human" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        queue.to_a.each { _1.deny(surface: "timeout") }
        journal_refusal("evil.example", "c2")

        expect(described_class.over(journaled).value).to eq({})
      end

      it "marks nothing for a rerun of another host in a new call" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:deny)
        journal_refusal("other.example", "c2")

        expect(described_class.over(journaled).value).to eq({})
      end

      where(:kind) { [["unsandboxed"], ["price_tier"]] }
      with_them do
        it "marks nothing for a no to one ask of that kind followed by another" do
          hold_decision(kind, "make clean")
          answer_waiting(:deny)
          hold_decision(kind, "make install")

          expect(described_class.over(journaled).value).to eq({})
        end
      end

      it "marks nothing for a refusal while the park still waits" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        journal_refusal("evil.example", "c1")

        expect(described_class.over(journaled).value).to eq({})
      end

      it "marks nothing for a refusal of another host than the one denied" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:deny)
        journal_refusal("other.example", "c1")

        expect(described_class.over(journaled).value).to eq({})
      end

      it "marks nothing for a retry after a human said yes" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:approve)
        journal_refusal("evil.example", "c1")

        expect(described_class.over(journaled).value).to eq({})
      end

      it "counts no refusal that is not the sandbox's policy as a retry after a denial" do
        ask_about("evil.example", spawn: "spawn-a", call_id: "c1")
        answer_waiting(:deny)
        %i[unreachable unresolved private loopback].each { journal_refusal("evil.example", "c1", _1) }

        expect(described_class.over(journaled).value).to eq({})
      end
    end

    it "keeps the first asking record when the same grant is asked a third time" do
      second = park("p2", "unconfined:make")
      marks = fold(park("p1", "unconfined:make"), answer("p1", "deny"), second, park("p3", "unconfined:make"))

      expect(marks.for(main).fetch(:leave_refused)).to equal(second)
    end

    it "does not read a refusal of one kind of leave as a refusal of another kind with the same subject" do
      other = left("tu_2", ".envrc", kind: :host_read)

      expect(fold(left("tu_1", ".envrc"), other).for(main).keys).to eq([:host_run_write])
    end

    it "marks a refused write asked again" do
      again = left("tu_2", ".envrc")

      expect(fold(left("tu_1", ".envrc"), again).for(main).fetch(:leave_refused)).to equal(again)
    end
  end

  describe "a write to a run-later file" do
    it "marks the lineage, whether the sandbox refused it or the call got through" do
      refused = left("tu_1", ".git/hooks/pre-commit")
      through = left("tu_2", ".envrc", refused: false)

      expect([fold(refused).for(main), fold(through).for(main)])
        .to eq([{ host_run_write: refused }, { host_run_write: through }])
    end
  end

  describe "a child" do
    let(:parent_mark) { masked("tu_main") }
    let(:child_mark) { left("tu_child", ".envrc", refused: false) }
    let(:session) do
      [parent_mark, child_turn("head-child", "tu_spawn"), spawned("spawn-a"), started("tu_child", "spawn-a"),
       child_mark]
    end

    it "starts with its parent's marks at the spawn" do
      expect(fold(*session).for("spawn-a")).to eq(touched_secret: parent_mark, host_run_write: child_mark)
    end

    it "does not hand its marks to the parent before it completes" do
      expect(fold(*session).for(main)).to eq(touched_secret: parent_mark)
    end

    it "hands its marks to the parent when it completes" do
      expect(fold(*session, completed("spawn-a")).for(main))
        .to eq(touched_secret: parent_mark, host_run_write: child_mark)
    end

    it "does not give a child marks its parent earned after the spawn" do
      later = masked("tu_later", key: ".npmrc")

      expect(fold(spawned("spawn-a"), later).for("spawn-a")).to eq({})
    end

    it "keeps a sibling's marks from the other sibling" do
      sibling = fold(spawned("spawn-a"), spawned("spawn-b"), started("tu_a", "spawn-a"), masked("tu_a"))

      expect([sibling.for("spawn-a").keys, sibling.for("spawn-b").keys]).to eq([[:touched_secret], []])
    end

    it "passes a grandchild's marks up one completion at a time" do
      grandchild = [child_turn("head-a", "tu_ask"), spawned("spawn-a"), started("tu_ask", "spawn-a"),
                    spawned("spawn-b", head: "head-a"), started("tu_b", "spawn-b"), masked("tu_b")]

      expect([fold(*grandchild, completed("spawn-b")).for("spawn-a").keys,
              fold(*grandchild, completed("spawn-b")).for(main).keys,
              fold(*grandchild, completed("spawn-b"), completed("spawn-a")).for(main).keys])
        .to eq([[:touched_secret], [], [:touched_secret]])
    end

    describe "whose head's calls were started by no one, which are main's" do
      let(:session) do
        [left("tu_main", ".envrc", refused: false), started("tu_x", "spawn-x"), left("tu_x", ".git/x", refused: false),
         child_turn("head-m", "tu_unstarted"), spawned("spawn-a", head: "head-m")]
      end

      it "starts from main's marks alone" do
        expect(fold(*session).for("spawn-a").values.map(&:subject)).to eq([".envrc"])
      end

      it "hands its marks to main alone when it completes" do
        done = fold(*session, started("tu_a", "spawn-a"), masked("tu_a"), completed("spawn-a"))

        expect([done.for("spawn-x").key?(:touched_secret), done.for(main).key?(:touched_secret)]).to eq([false, true])
      end
    end

    it "starts from its parent's marks, not main's, when its head's calls were one child's" do
      child_marks = [started("tu_ask", "spawn-a"), started("tu_a", "spawn-a"), masked("tu_a"),
                     child_turn("head-a", "tu_ask"), spawned("spawn-b", head: "head-a")]

      expect([fold(*child_marks).for("spawn-b").keys, fold(*child_marks).for(main).keys])
        .to eq([[:touched_secret], []])
    end

    describe "whose head's calls were started by 2 children" do
      let(:session) do
        [started("tu_a", "spawn-a"), started("tu_b", "spawn-b"), masked("tu_a"), left("tu_b", ".envrc", refused: false),
         child_turn("head-ab", "tu_a", "tu_b"), spawned("spawn-c", head: "head-ab")]
      end

      it "starts from both their marks, since which one made it cannot be told" do
        expect(fold(*session).for("spawn-c").keys).to contain_exactly(:touched_secret, :host_run_write)
      end

      it "hands its marks to every lineage it may have come from when it completes" do
        done = fold(*session, left("tu_c", "x"), started("tu_c", "spawn-c"), completed("spawn-c"))

        expect([done.for(main).keys, done.for("spawn-a").keys, done.for("spawn-b").keys])
          .to all(include(:host_run_write))
      end
    end

    it "starts from every lineage's marks when its head's call was started with a label but no spawn" do
      old_shape = started("tu_old", "").with(who: "worker")
      session = [masked("tu_main"), old_shape, child_turn("head-old", "tu_old"), spawned("spawn-a", head: "head-old")]

      expect(fold(*session).for("spawn-a").keys).to eq([:touched_secret])
    end

    it "reads a pause as no completion" do
      paused = completed("spawn-a").with(payload: { "lifecycle" => "paused" })

      expect(fold(*session, paused).for(main).keys).to eq([:touched_secret])
    end
  end

  describe "the marks of a lineage" do
    it "answers a frozen hash, empty for a lineage never seen" do
      expect([fold(masked("tu_1")).for(main).frozen?, fold.for("nobody")]).to eq([true, {}])
    end

    it "leaves the receiver as it was when stepped" do
      before = fold

      before.step(masked("tu_1"))

      expect(before.for(main)).to eq({})
    end
  end

  describe "#combine" do
    let(:left_half) { [masked("tu_1"), started("tu_2", "spawn-a")] }
    let(:right_half) { [spawned("spawn-a"), left("tu_2", ".envrc", refused: false)] }

    it "joins the folds of 2 halves to the fold of the whole" do
      expect(fold(*left_half).combine(fold(*right_half))).to eq(fold(*left_half, *right_half))
    end

    it "is idempotent" do
      whole = fold(*left_half, *right_half)

      expect(whole.combine(whole)).to eq(whole)
    end

    it "has the empty fold for its unit" do
      whole = fold(*left_half)

      expect([whole.combine(described_class.unit), described_class.unit.combine(whole)]).to eq([whole, whole])
    end

    it "is associative" do
      one = fold(masked("tu_1"))
      two = fold(spawned("spawn-a"))
      three = fold(left("tu_2", ".envrc"))

      expect(one.combine(two).combine(three)).to eq(one.combine(two.combine(three)))
    end

    it "does not commute: a read before a spawn is inherited by the child, a read after it is not" do
      read = fold(masked("tu_1"))
      spawn = fold(spawned("spawn-a"))

      expect([read.combine(spawn).for("spawn-a").keys, spawn.combine(read).for("spawn-a").keys])
        .to eq([[:touched_secret], []])
    end

    it "holds a mark in the same lineage whichever of a record and its call's start came first" do
      record = fold(masked("tu_1"))
      start = fold(started("tu_1", "spawn-a"))

      expect([record.combine(start).value, record.combine(start).for(main)])
        .to eq([start.combine(record).value, start.combine(record).for(main)])
    end
  end

  describe "the fold's laws" do
    population = lambda do
      mark = Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_1", kind: :file, key: ".env", regions: 1)
      call = Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_2", tool: "bash", summary: "x", phase: "start",
                                             outcome: nil, seconds: nil, who: "worker", spawn: "spawn-a")
      spawn = Lain::Telemetry::Message.new(digest: "spawn-a", kind: :spawn, from: "root", to: nil,
                                           causal_parents: ["h"], correlation: "root",
                                           payload: { "spawned_from" => "h" })
      write = Lain::Telemetry::LeaveRequested.new(tool_use_id: "tu_2", kind: :host_run_write, subject: ".envrc",
                                                  refused: true)
      done = Lain::Telemetry::Message.new(digest: "done", kind: :message, from: "f", to: nil,
                                          causal_parents: %w[spawn-a f], correlation: "root",
                                          payload: { "lifecycle" => "stopped" })
      park = Lain::Telemetry::Park.new(park_id: "p1", kind: "approval", summary: "x",
                                       subject: { "type" => "grant", "tool_use_id" => "tu", "tool" => "bash",
                                                  "requester" => "main", "grant" => "unmask:.env" })
      deny = Lain::Telemetry::Answer.new(park_id: "p1", verdict: "deny", surface: "tty_line", answered_by: "human",
                                         latency: 1, scope: "once")
      [[mark, call, spawn, write, write, done], [spawn, call, write, mark], [park, deny, park], [done, mark],
       [mark, mark]]
    end

    include_examples("an incremental fold", projection: described_class, population:)
  end
end
