# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

# Kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module FirstContactSpecSupport
  Board = Struct.new(:judge, :approvals, :sandbox_policy, :mode_switch, keyword_init: true)

  # What a judge answers, and what it was asked.
  class RecordingJudge
    attr_reader :asked

    def initialize(verdict, pause: 0)
      @verdict = verdict
      @pause = pause
      @asked = []
    end

    def call(tool:, input:, place:)
      @asked << [tool, input, place]
      sleep @pause
      @verdict
    end
  end
end

RSpec.describe Lain::Sandbox::FirstContact do
  around do |example|
    Dir.mktmpdir("lain-first-contact") do |dir|
      @base = File.realpath(dir)
      home = Dir.home
      ENV["HOME"] = File.join(@base, "home")
      FileUtils.mkdir_p(root)
      raise "HOME is not the made directory" unless Dir.home == File.join(@base, "home")

      example.run
    ensure
      ENV["HOME"] = home
    end
  end

  let(:root) { File.join(@base, "app") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => Dir.home, "XDG_STATE_HOME" => File.join(@base, "state") }) }
  let(:grants) { Lain::Sandbox::Grants.for(root:, paths:) }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
  let(:level) { :auto }
  let(:levels) { Struct.new(:current).new(Struct.new(:approval).new(Struct.new(:name).new(level))) }
  let(:judge) { FirstContactSpecSupport::RecordingJudge.new(:approve) }
  let(:policy) { Lain::Sandbox::Policy.new(grants:) }
  let(:board) { FirstContactSpecSupport::Board.new(judge:, approvals: queue, sandbox_policy: policy, mode_switch: levels) }
  let(:foreign) { [] }
  let(:seen) do
    hosts = foreign
    instance_double(Lain::Sandbox::SeenHosts).tap do |fold|
      allow(fold).to receive(:foreign?) { |host, **| hosts.include?(host) }
    end
  end
  let(:told) { [] }
  let(:lockfile_hosts) { { "index.crates.io" => "Cargo.lock" } }
  let(:wait) { 2 }
  let(:contact) do
    described_class.new(board: -> { board }, grants:, seen: -> { seen }, lockfile_hosts:, journal:,
                        tell: ->(text:, **) { told << text }, wait:)
  end
  let(:origin) { Lain::CallContext::Origin::MAIN }

  def call_context = Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu", root:, origin:)

  # In a thread of its own, as a proxy connection is, with the memoized helpers read before it starts.
  def reach(host, call: call_context, from: contact)
    Thread.new { Lain::CallContext.within(call) { from.call(host, call:) } }.value
  end

  def admitted = journal_records(journal_io, "proxy_admitted")

  def stored = grants.map { [_1.kind, _1.subject, _1.by] }

  def parked = queue.to_a

  describe "a lockfile host" do
    it "is admitted and journaled, without the judge and without a grant" do
      expect(reach("index.crates.io")).to eq(:admit)
      expect(admitted).to contain_exactly(a_hash_including("host" => "index.crates.io", "reason" => "lockfile",
                                                           "call" => "call-1", "source" => "Cargo.lock"))
      expect([judge.asked, stored, parked]).to eq([[], [], []])
    end
  end

  describe "under auto" do
    it "lets the judge settle a host the human named: the grant is written by the judge and the ruling journaled" do
      expect(reach("huggingface.co")).to eq(:admit)

      expect(stored).to eq([[:host, "huggingface.co", "judge"]])
      expect(admitted).to contain_exactly(a_hash_including("host" => "huggingface.co", "reason" => "judge"))
      expect(judge.asked.sole.first(2)).to eq(["connect", { "host" => "huggingface.co" }])
    end

    context "when a researcher's host is reached again by another agent" do
      let(:researcher) { Lain::CallContext::Origin.child(requester: "researcher", spawn: "blake3:abc") }
      let(:researcher_call) { Lain::CallContext.new(call_id: "c-r", tool_use_id: "t", root:, origin: researcher) }
      let(:other) { Lain::CallContext::Origin.child(requester: "writer", spawn: "blake3:def") }
      let(:other_call) { Lain::CallContext.new(call_id: "c-w", tool_use_id: "t", root:, origin: other) }

      before { reach("huggingface.co", call: researcher_call) }

      it "admits a requester the host is not foreign to from the session, with no second judge child" do
        expect(reach("huggingface.co", call: other_call)).to eq(:admit)
        expect(reach("huggingface.co")).to eq(:admit)

        expect([judge.asked.size, parked]).to eq([1, []])
        expect(admitted.last).to include("host" => "huggingface.co", "reason" => "judge", "call" => "call-1")
        expect(told.last).to eq("the judge admitted host huggingface.co on its first contact")
      end

      it "writes the grant to the researcher alone, so no entry reaches the file for the chat's agent" do
        reach("huggingface.co", call: other_call)

        expect(grants.map(&:requester)).to eq(["researcher"])
      end

      it "does not carry the admit into a fresh first contact" do
        fresh = described_class.new(board: -> { board }, grants:, seen: -> { seen }, lockfile_hosts:, journal:,
                                    tell: ->(text:, **) { told << text }, wait:)

        expect(reach("huggingface.co", call: other_call, from: fresh)).to eq(:admit)
        expect(judge.asked.size).to eq(2)
      end
    end

    it "parks again for a host whose judge grant was revoked" do
      reach("huggingface.co")
      grants.revoke(grants.sole.id)
      board.judge = FirstContactSpecSupport::RecordingJudge.new(:defer)

      expect(reach("huggingface.co")).to have_attributes(parked: true)
    end

    it "sends a host shown to one child to the human even after the judge admitted it for another" do
      shown = Lain::CallContext::Origin.child(requester: "xchild", spawn: "blake3:xxx")
      clean = Lain::CallContext::Origin.child(requester: "ychild", spawn: "blake3:yyy")
      call = ->(id, origin) { Lain::CallContext.new(call_id: id, tool_use_id: "t", root:, origin:) }
      # Foreign to xchild only; the judge settles it for ychild first.
      allow(seen).to receive(:foreign?) { |_host, lineage:| lineage == "blake3:xxx" }

      expect(reach("paste.example", call: call.call("cy", clean))).to eq(:admit)
      expect(reach("paste.example", call: call.call("cx", shown))).to have_attributes(parked: true)
      expect(judge.asked.size).to eq(1)
    end

    it "tells the pane which host the judge admitted, so first contact is never silent" do
      reach("huggingface.co")

      expect(told.sole).to eq("the judge admitted host huggingface.co on its first contact")
    end

    it "tells the judge who asked and where, as it is told of a tool call" do
      reach("huggingface.co")

      expect(judge.asked.sole.last).to have_attributes(root:, cwd: root, requester: "agent", outside: [])
    end

    it "refuses a host the judge denies, and parks nothing" do
      board.judge = FirstContactSpecSupport::RecordingJudge.new(:deny)

      expect(reach("huggingface.co"))
        .to have_attributes(parked: false, klass: :judge_denied,
                            reason: a_string_including("huggingface.co", "judge", "ask the human"))
      expect([stored, parked, admitted]).to eq([[], [], []])
    end

    it "parks to the human when the judge defers or faults" do
      %i[defer fault].each do |verdict|
        board.judge = FirstContactSpecSupport::RecordingJudge.new(verdict)
        host = "#{verdict}.example"

        expect(reach(host)).to have_attributes(parked: true)
        expect(parked.last.call_face).to include("host:#{host}")
      end
    end

    context "when the judge is slower than the bound" do
      let(:wait) { 0.05 }

      it "stops waiting, parks to the human, and grants nothing" do
        board.judge = FirstContactSpecSupport::RecordingJudge.new(:approve, pause: 0.3)

        expect(reach("huggingface.co")).to have_attributes(parked: true)
        expect([stored, admitted]).to eq([[], []])
      end
    end

    it "parks a host that first appeared in tool output without asking the judge" do
      foreign << "paste.example"

      expect(reach("paste.example")).to have_attributes(parked: true)
      expect(judge.asked).to be_empty
    end

    it "parks an IP literal without asking the judge" do
      expect(reach("203.0.113.9")).to have_attributes(parked: true)
      expect(judge.asked).to be_empty
    end

    # The floor reads these as literals too, so the judge must not take them for names.
    where(:shape) { [["134744072"], ["0x08080808"], ["8.8.2056"]] }
    with_them do
      it "parks that shape, which the floor reads as an address, without asking the judge or granting it" do
        expect(reach(shape)).to have_attributes(parked: true)
        expect([judge.asked, stored]).to eq([[], []])
      end
    end

    it "reads where a host was shown from the lineage of the call" do
      child = Lain::CallContext::Origin.child(requester: "dev", spawn: "blake3:abc")
      allow(seen).to receive(:foreign?)

      reach("paste.example", call: Lain::CallContext.new(call_id: "c", tool_use_id: "t", root:, origin: child))

      expect(seen).to have_received(:foreign?).with("paste.example", lineage: "blake3:abc")
    end
  end

  describe "under ask" do
    let(:level) { :ask }

    it "parks to the human and sends the judge no request" do
      expect(reach("huggingface.co")).to have_attributes(parked: true)
      expect(judge.asked).to be_empty
    end
  end

  describe "under bypass" do
    let(:level) { :bypass }

    it "admits a named host for the call, journaled as bypass, with no judge request and no grant" do
      expect(reach("huggingface.co")).to eq(:admit)

      expect(admitted).to contain_exactly(a_hash_including("host" => "huggingface.co", "reason" => "bypass",
                                                           "call" => "call-1"))
      expect([judge.asked, stored, parked]).to eq([[], [], []])
    end

    it "still parks a host from tool output to the human" do
      foreign << "paste.example"

      expect(reach("paste.example")).to have_attributes(parked: true)
      expect(admitted).to be_empty
    end

    where(:shape) { [["134744072"], ["0x08080808"], ["8.8.2056"], ["203.0.113.9"]] }
    with_them do
      it "parks it, an address in any spelling, and admits nothing" do
        expect(reach(shape)).to have_attributes(parked: true)
        expect([judge.asked, stored, admitted]).to eq([[], [], []])
      end
    end
  end

  it "reads the level at each connection, as a leased child's gate reads the chat's mode at each call" do
    first = reach("huggingface.co")
    levels.current = Struct.new(:approval).new(Struct.new(:name).new(:ask))

    expect([first, reach("example.org")]).to match([:admit, have_attributes(parked: true)])
  end

  describe "a host the human is asked about" do
    let(:level) { :ask }

    # Not a `let`: the connection reads the other helpers, and a memoized one holds their lock while it runs.
    def refusal = @refusal ||= reach("paste.example")

    it "is refused at once, naming the grant and saying not to retry" do
      expect(refusal).to be_a(Lain::Sandbox::Proxy::Server::Declined)
      expect(refusal.reason).to eq("host paste.example needs a grant; the human has been asked; " \
                                   "do not retry until told")
    end

    it "parks a decision named for the grant, which no one awaits" do
      refusal

      expect(parked.sole).to have_attributes(kind: "grant", requester: "agent", tool_call?: false, decided?: false)
      expect(parked.sole.call_face).to include("host:paste.example")
    end

    context "when the host first appeared in tool output" do
      let(:foreign) { ["paste.example"] }

      it "journals the host, the spawn that asked and the foreign mark on the park" do
        child = Lain::CallContext::Origin.child(requester: "dev", spawn: "blake3:abc")
        reach("paste.example", call: Lain::CallContext.new(call_id: "c2", tool_use_id: "t", root:, origin: child))

        expect(journal_records(journal_io, "park").sole)
          .to include("grant_subject" => "host:paste.example", "spawn" => "blake3:abc", "foreign" => true)
      end
    end

    it "parks a host once while it waits, however often the command retries" do
      3.times { reach("paste.example") }

      expect(parked.size).to eq(1)
    end

    it "writes the grant on the human's yes and tells the model, journaling no admission under the refused call" do
      refusal
      parked.sole.approve(surface: "tty", authority: :human)

      expect(stored).to eq([[:host, "paste.example", "human"]])
      expect(admitted).to be_empty
      expect(told.sole).to eq("the human granted host paste.example: the command that needed it may be run again")
    end

    it "remembers a no for the chat, and refuses the next connection at once without parking it again" do
      refusal
      parked.sole.deny(surface: "tty", authority: :human)

      expect(reach("paste.example"))
        .to have_attributes(parked: false, reason: a_string_including("paste.example", "refused", "do not retry"))
      expect(parked).to be_empty
    end

    it "remembers a no for the requester that was refused, and asks again for another" do
      refusal
      parked.sole.deny(surface: "tty", authority: :human)
      child = Lain::CallContext::Origin.child(requester: "dev", spawn: "blake3:abc")
      other = Lain::CallContext.new(call_id: "c2", tool_use_id: "t", root:, origin: child)

      expect(reach("paste.example", call: other)).to have_attributes(parked: true)
    end

    it "keeps a human's grant to a researcher with that researcher alone" do
      child = Lain::CallContext::Origin.child(requester: "dev", spawn: "blake3:abc")
      reach("paste.example", call: Lain::CallContext.new(call_id: "c3", tool_use_id: "t", root:, origin: child))
      parked.sole.approve(surface: "tty", authority: :human)

      expect([Lain::Requester.new(name: "dev"), Lain::Requester.main].map do |who|
        grants.granted?(:host, "paste.example", requester: who)
      end).to eq([true, false])
    end

    context "when a human's yes covers the session" do
      let(:policy_journal) { [] }
      let(:policy) { Lain::Sandbox::Policy.new(grants:, journal: policy_journal) }
      let(:researcher) { Lain::CallContext::Origin.child(requester: "researcher", spawn: "blake3:abc") }
      let(:researcher_call) { Lain::CallContext.new(call_id: "c-r", tool_use_id: "t", root:, origin: researcher) }
      let(:sibling) { Lain::CallContext::Origin.child(requester: "scout", spawn: "blake3:def") }
      let(:sibling_call) { Lain::CallContext.new(call_id: "c-s", tool_use_id: "t", root:, origin: sibling) }

      def human_yes(host, call)
        reach(host, call:)
        parked.last.approve(surface: "tty", authority: :human)
      end

      it "admits the chat's agent for a host a researcher was granted, with no second park" do
        human_yes("paste.example", researcher_call)

        expect([reach("paste.example"), parked]).to eq([:admit, []])
        expect(admitted.last).to include("host" => "paste.example", "reason" => "human", "call" => "call-1")
      end

      it "admits a sibling researcher too" do
        human_yes("paste.example", researcher_call)

        expect(reach("paste.example", call: sibling_call)).to eq(:admit)
      end

      it "says the human granted the host, not the judge" do
        human_yes("paste.example", researcher_call)
        reach("paste.example")

        expect(told.last).to eq("host paste.example was granted by the human earlier in this session")
      end

      it "writes no grant for the chat's agent, so nothing reaches the file past the researcher" do
        human_yes("paste.example", researcher_call)
        reach("paste.example")

        expect(grants.map(&:requester)).to eq(["researcher"])
      end

      it "still parks another requester for a host a human refused one" do
        reach("paste.example", call: researcher_call)
        parked.sole.deny(surface: "tty", authority: :human)

        expect(reach("paste.example")).to have_attributes(parked: true)
      end

      it "still parks a different host" do
        human_yes("paste.example", researcher_call)

        expect(reach("other.example")).to have_attributes(parked: true)
      end

      it "parks again for a host whose grant was revoked" do
        human_yes("paste.example", researcher_call)
        grants.revoke(grants.sole.id)

        expect(reach("paste.example")).to have_attributes(parked: true)
      end

      it "admits again when the human grants it anew after a revoke" do
        human_yes("paste.example", researcher_call)
        grants.revoke(grants.sole.id)
        reach("paste.example")
        parked.last.approve(surface: "tty", authority: :human)

        expect(reach("paste.example", call: sibling_call)).to eq(:admit)
      end

      it "parks a main-agent call marked touched_secret, as it would without the earlier yes" do
        human_yes("paste.example", researcher_call)
        marked = Lain::CallContext.new(call_id: "c-m", tool_use_id: "t", root:, marks: Set[:touched_secret])

        expect(reach("paste.example", call: marked)).to have_attributes(parked: true)
      end

      it "admits a main-agent call for a host that is foreign to its lineage, journaling the foreign bit" do
        foreign << "paste.example"
        human_yes("paste.example", researcher_call)

        expect(reach("paste.example")).to eq(:admit)
        expect(admitted.last).to include("reason" => "human", "foreign" => true)
      end

      it "journals the spawn and no foreign bit for a host the lineage has seen" do
        human_yes("paste.example", researcher_call)
        reach("paste.example", call: sibling_call)

        expect(admitted.last).to include("spawn" => "blake3:def").and not_include("foreign")
      end

      it "keeps a human no for a requester when another requester's yes comes after it" do
        reach("paste.example", call: sibling_call)
        parked.last.deny(surface: "tty", authority: :human)
        human_yes("paste.example", researcher_call)

        expect(reach("paste.example", call: sibling_call))
          .to have_attributes(parked: false, reason: a_string_including("already refused"))
      end

      it "keeps a human no for a requester when another requester's yes comes before it" do
        reach("paste.example", call: researcher_call)
        reach("paste.example", call: sibling_call)
        researcher_q, sibling_q = parked.last(2)
        researcher_q.approve(surface: "tty", authority: :human)
        sibling_q.deny(surface: "tty", authority: :human)

        expect(reach("paste.example", call: sibling_call))
          .to have_attributes(parked: false, reason: a_string_including("already refused"))
      end

      it "refuses a role that runs unattended, and records the grant it needs" do
        human_yes("paste.example", researcher_call)
        unattended = Lain::CallContext::Origin.child(
          requester: Lain::Requester.new(name: "evidence_researcher", role: "evidence_researcher")
        )
        call = Lain::CallContext.new(call_id: "c-u", tool_use_id: "tu", root:, origin: unattended)

        expect(reach("paste.example", call:)).to have_attributes(parked: false)
        expect(policy_journal.sole).to have_attributes(subject: "paste.example", refused: true)
      end

      it "refuses with the grants' own wording when they cannot be read to check a revoke" do
        human_yes("paste.example", researcher_call)
        allow(grants).to receive(:revoked_id?).and_raise(Lain::Sandbox::Grants::Unreadable.new("g.ndjson", "gone"))

        expect(reach("paste.example")).to have_attributes(parked: false, reason: a_string_including("refused", "gone"))
      end

      it "parks a main-agent call marked host_run_write at a host foreign to it, journaling the foreign park" do
        human_yes("paste.example", researcher_call)
        foreign << "paste.example"
        marked = Lain::CallContext.new(call_id: "c-w", tool_use_id: "t", root:, marks: Set[:host_run_write])

        expect(reach("paste.example", call: marked)).to have_attributes(parked: true)
        expect(journal_records(journal_io, "park").last).to include("foreign" => true)
      end

      it "admits the same marked call at a host the main agent has seen" do
        human_yes("paste.example", researcher_call)
        marked = Lain::CallContext.new(call_id: "c-w", tool_use_id: "t", root:, marks: Set[:host_run_write])

        expect(reach("paste.example", call: marked)).to eq(:admit)
      end

      context "when the level is auto" do
        let(:level) { :auto }

        before { board.judge = FirstContactSpecSupport::RecordingJudge.new(:defer) }

        it "admits the chat's agent for a host a researcher was granted, with the judge not asked again" do
          human_yes("paste.example", researcher_call)
          asked = board.judge.asked.size

          expect([reach("paste.example"), board.judge.asked.size, parked]).to eq([:admit, asked, []])
          expect(told.last).to eq("host paste.example was granted by the human earlier in this session")
        end

        it "keeps a human no for a requester against the judge's later admit for another" do
          reach("paste.example", call: sibling_call)
          parked.last.deny(surface: "tty", authority: :human)
          board.judge = FirstContactSpecSupport::RecordingJudge.new(:approve)
          reach("paste.example", call: researcher_call)

          expect(reach("paste.example", call: sibling_call))
            .to have_attributes(parked: false, reason: a_string_including("already refused"))
        end

        it "parks a main-agent call marked touched_secret" do
          human_yes("paste.example", researcher_call)
          marked = Lain::CallContext.new(call_id: "c-m", tool_use_id: "t", root:, marks: Set[:touched_secret])

          expect(reach("paste.example", call: marked)).to have_attributes(parked: true)
        end
      end

      it "does not carry into a fresh first contact" do
        human_yes("paste.example", researcher_call)
        fresh = described_class.new(board: -> { board }, grants:, seen: -> { seen }, lockfile_hosts:, journal:,
                                    tell: ->(text:, **) { told << text }, wait:)

        expect(reach("paste.example", from: fresh)).to have_attributes(parked: true)
      end
    end

    it "asks again for a host that was postponed" do
      refusal
      parked.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

      expect(reach("paste.example")).to have_attributes(parked: true)
    end

    it "writes nothing on a no, and tells the model it was refused" do
      refusal
      parked.sole.deny(surface: "tty", authority: :human, reason: "no")

      expect([stored, admitted]).to eq([[], []])
      expect(told.sole).to eq("the human refused host paste.example: do not retry it")
    end

    it "tells the model of a postponement, and writes nothing" do
      refusal
      parked.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

      expect(stored).to eq([])
      expect(told.sole).to include("paste.example").and include("postponed")
    end

    it "does not take a yes that is no human's for a grant" do
      refusal
      parked.sole.approve(surface: "judge", authority: :automatic)

      expect(stored).to eq([])
    end

    it "does not wait on the human: the connection returns before any answer" do
      expect(Timeout.timeout(1) { reach("paste.example") }).to have_attributes(parked: true)
    end
  end

  describe "with nobody to ask" do
    let(:level) { :ask }

    it "refuses, and says no human was asked" do
      board.approvals = nil

      expect(reach("paste.example")).to have_attributes(parked: false, reason: include("no human"))
    end
  end

  describe "a call of a role that runs unattended" do
    let(:policy_journal) { [] }
    let(:human) { Lain::Sandbox::Human.new(kind: :terminal) }
    let(:policy) { Lain::Sandbox::Policy.new(grants:, human:, journal: policy_journal) }
    let(:origin) do
      Lain::CallContext::Origin.child(requester: Lain::Requester.new(name: "evidence_researcher",
                                                                     role: "evidence_researcher"))
    end

    it "refuses the host, with no judge request and nothing parked, and records the grant it needs" do
      expect(reach("huggingface.co")).to have_attributes(parked: false, reason: include("huggingface.co"))
      expect([judge.asked, parked, stored]).to eq([[], [], []])
      expect(policy_journal.sole).to have_attributes(tool_use_id: "tu", kind: :host, subject: "huggingface.co",
                                                     refused: true)
    end

    context "when the phone answers" do
      let(:human) { Lain::Sandbox::Human.new(kind: :remote) }

      it "refuses it as well rather than parking it for the phone" do
        expect(reach("huggingface.co")).to have_attributes(parked: false)
        expect([parked, policy_journal.size]).to eq([[], 1])
      end
    end
  end

  describe "with a grants store that keeps nothing" do
    let(:level) { :ask }
    let(:grants) { Lain::Sandbox::Grants::NONE }

    it "tells the model of the yes without failing to remember it" do
      reach("paste.example")
      parked.sole.approve(surface: "tty", authority: :human)

      expect(told.sole).to start_with("the human granted host paste.example")
    end
  end

  describe "with no human attached" do
    let(:policy_journal) { [] }
    let(:policy) do
      Lain::Sandbox::Policy.new(grants:, journal: policy_journal,
                                human: Lain::Sandbox::Human.new(kind: :none))
    end

    it "refuses the host and records the grant it needs" do
      expect(reach("huggingface.co")).to have_attributes(parked: false, reason: include("no human"))
      expect(policy_journal.sole).to have_attributes(kind: :host, subject: "huggingface.co", refused: true)
    end
  end

  it "refuses with its reason when the grant cannot be written, rather than raising into the proxy" do
    allow(grants).to receive(:grant).and_raise(Errno::EACCES)

    expect(reach("huggingface.co")).to have_attributes(parked: false, reason: include("huggingface.co"))
  end

  describe ".unattended" do
    let(:unattended) { described_class.unattended(grants:, journal:) }

    # Nothing is known of what any tool result showed, so every host not granted is foreign and goes to a human; with
    # no queue to hold the question, the human is nobody.
    it "refuses a host no grant names because its sightings are unread and there is no queue" do
      expect(Lain::Sandbox::SeenHosts.unknown.foreign?("docs.example", lineage: "main")).to be(true)
      expect(reach("docs.example", from: unattended))
        .to have_attributes(parked: false, reason: a_string_including("docs.example", "no human can be asked"))
      expect(parked).to be_empty
    end

    it "records the refusal in the journal it was given, as 1 refused leave" do
      reach("docs.example", from: unattended)

      expect(journal_records(journal_io, "leave_requested").map { _1.slice("kind", "subject", "refused") })
        .to eq([{ "kind" => "host", "subject" => "docs.example", "refused" => true }])
    end
  end
end
