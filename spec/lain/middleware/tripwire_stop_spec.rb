# frozen_string_literal: true

RSpec.describe Lain::Middleware::TripwireStop do
  let(:stops) { Lain::Tripwire::Stops.new }
  let(:journal) { [] }
  let(:session) { Lain::Session.new }

  def at(level) = Struct.new(:approval).new(Lain::Mode::Approval.for(level))

  def layer(level = :ask, requester: nil, attended: true, over: stops)
    @call = requester ? a_child_call(requester:) : a_call
    described_class.new(stops: over, journal:, mode: at(level), attended:)
  end

  def call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => "README.md" })

  def through(via)
    reached = []
    asked = @call || a_call
    env = Lain::CallContext.within(asked) do
      Lain::Middleware::Stack.new([via]).call({ effect: call, tool: Lain::Toolset::Unheld.new("unused"),
                                                context: session, call_context: asked }) do |inner|
        reached << inner
        inner.merge(result: Lain::Tool::Result.ok("downstream ran"))
      end
    end
    [env, reached]
  end

  def escalations = journal.map { Lain::Journal.hash_of(_1) }.select { _1["type"] == "escalation" }

  describe "a requester the tripwire stopped" do
    before { stops.trip("researcher") }

    where(:level) { [[:ask], [:auto], [:bypass]] }
    with_them do
      it "refuses its next call outright at that level, saying a running call was left to finish" do
        env, reached = through(layer(level, requester: "researcher"))

        expect(reached).to be_empty
        expect(env.fetch(:result)).to have_attributes(is_error: true)
        expect(env.fetch(:result).content)
          .to include("the tripwire stopped researcher", "a call already running when it tripped was left to finish",
                      "no approval will lift this")
      end
    end

    it "journals the refusal as a final deny on its own rung, saying the stop applies from the next call" do
      through(layer(requester: "researcher"))

      expect(escalations.sole).to include("tool" => "read_file", "tool_use_id" => "tu_1", "requester" => "researcher",
                                          "verdict" => "deny", "rung" => "tripwire", "final" => true)
      expect(escalations.sole["reason"]).to include("from the next call on")
    end

    it "passes another subagent's call on untouched" do
      env, reached = through(layer(requester: "writer"))

      expect([env.fetch(:result).content, reached.sole.fetch(:effect).approval?]).to eq(["downstream ran", false])
      expect(journal).to be_empty
    end
  end

  describe "a main agent the tripwire paused" do
    before { stops.trip("researcher") }

    where(:level) { [[:ask], [:auto]] }
    with_them do
      it "hands its next call to the asking rung at that level, barred from automatic approval" do
        env, reached = through(layer(level))
        handed = reached.sole

        expect(handed.fetch(:effect)).to have_attributes(approval?: true)
        expect(handed.fetch(:context).automatic_approval_barred?).to be(true)
        expect(env.fetch(:context)).to be(session)
        expect(journal).to be_empty
      end
    end

    it "tells the human who tripped it when the call parks" do
      _, reached = through(layer(:ask))

      expect(reached.sole.fetch(:context).parked_because.map(&:text).join)
        .to include("the tripwire paused the main agent after researcher tripped it")
    end

    it "refuses its call under bypass, naming who tripped it and how a human resumes" do
      env, reached = through(layer(:bypass))

      expect(reached).to be_empty
      expect(env.fetch(:result).content)
        .to include("the tripwire paused the main agent after researcher tripped it",
                    "a call already running when it tripped was left to finish",
                    "switch approval to ask, and a human is asked about each of main's calls")
      expect(env.fetch(:result).content).not_to include("no approval will lift this")
      expect(escalations.sole).to include("requester" => "agent", "rung" => "tripwire", "verdict" => "deny",
                                          "final" => true)
    end

    where(:level) { [[:ask], [:auto]] }
    with_them do
      it "refuses its call in its own words when unattended at that level, where nobody can be asked" do
        env, reached = through(layer(level, attended: false))

        expect(reached).to be_empty
        expect(env.fetch(:result).content)
          .to include("the tripwire paused the main agent after researcher", "no approval will lift this")
        expect(escalations.sole).to include("rung" => "tripwire", "verdict" => "deny", "final" => true)
      end
    end

    it "refuses under a mode that asks nobody" do
      env, reached = through(described_class.new(stops:, journal:))

      expect([reached, env.fetch(:result).is_error]).to eq([[], true])
    end

    it "reads where main stands once, so a second trip landing during the read cannot let the call through" do
      racing = Class.new(SimpleDelegator) do
        %i[standing].each do |read|
          define_method(read) do |requester|
            __getobj__.public_send(read, requester).tap { __getobj__.trip("writer") }
          end
        end
      end

      _, reached = through(layer(:bypass, over: racing.new(stops)))

      expect(reached).to be_empty
    end
  end

  describe "a lineage whose marks call for a pause" do
    let(:read) { Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/p/.env", at: "2026-12-06T10:00:00Z") }
    let(:pausing) { { touched_secret: read, leave_refused: nil } }
    let(:named) { 'touched_secret (source_masked "/p/.env" at 2026-12-06T10:00:00Z), leave_refused' }

    def marked_layer(level, marks, over: stops, attended: true, requester: nil)
      @call = requester ? a_child_call(requester:, marks:) : a_call(marks:)
      described_class.new(stops: over, journal:, mode: at(level), attended:)
    end

    it "hands its next call to the asking rung, barred from automatic approval, naming the agent and the marks" do
      _, reached = through(marked_layer(:ask, pausing))
      handed = reached.sole.fetch(:context)

      expect([handed.automatic_approval_barred?, Lain::Approval::Escalation.barred?(handed)]).to eq([true, true])
      expect(handed.parked_because.map(&:text).join).to include("agent holds the marks #{named}")
    end

    it "refuses its call under bypass, where no human can be asked, in words that name no trip" do
      env, reached = through(marked_layer(:bypass, pausing))
      told = env.fetch(:result).content

      expect([reached, env.fetch(:result).is_error]).to eq([[], true])
      expect(told).to include("the tripwire paused agent because it holds the marks #{named}", "switch approval to ask")
      expect(told).not_to include("tripped it")
    end

    it "tells a child it is the child that is paused, and not main, even after an earlier trip by another" do
      stops.trip("writer")
      env, = through(marked_layer(:bypass, pausing, requester: "researcher"))

      expect(env.fetch(:result).content).to include("paused researcher because it holds the marks")
      expect(env.fetch(:result).content).not_to include("paused the main agent", "writer")
    end

    it "refuses unattended with the unattended words" do
      env, = through(marked_layer(:ask, pausing, attended: false))

      expect(env.fetch(:result).content).to include("holds the marks", "no approval will lift this")
    end

    it "passes a call holding one mark untouched, since no single mark pauses" do
      env, reached = through(marked_layer(:ask, { touched_secret: read }))

      expect([env.fetch(:result).content, reached.sole.fetch(:effect).approval?]).to eq(["downstream ran", false])
    end

    it "refuses an automatic approve and keeps a human's, as a trip does" do
      layer = marked_layer(:ask, pausing)
      approve = ->(authority) { Lain::Approval::Escalation::Ruling.allow(rung: "x", because: "y", authority:) }
      ruled = %i[automatic human].map do |authority|
        Lain::CallContext.within(@call) { layer.over(->(_e, _c) { approve.call(authority) }).rule(call, session) }
      end

      expect(ruled.map(&:allow?)).to eq([false, true])
    end

    describe "where the stop arm is off, so the stops hold no one" do
      let(:observed) { journal.map { Lain::Journal.hash_of(_1) }.select { _1["type"] == "tripwire" } }

      it "pauses nothing, and journals would_stop naming the marks, so the bench can count them" do
        env, reached = through(marked_layer(:bypass, pausing, over: Lain::Tripwire::Stops::None))

        expect([env.fetch(:result).content, reached.size]).to eq(["downstream ran", 1])
        expect(observed.sole).to include("requester" => "agent", "signal" => "marks_pause", "stop" => "would_stop")
        expect(observed.sole.fetch("evidence").map { _1["mark"] }).to eq(%w[touched_secret leave_refused])
      end

      it "says in its evidence what set each mark: the record's kind, its subject and when" do
        through(marked_layer(:bypass, pausing, over: Lain::Tripwire::Stops::None))

        expect(observed.sole.fetch("evidence"))
          .to eq([{ "mark" => "touched_secret", "kind" => "source_masked", "subject" => "/p/.env",
                    "at" => "2026-12-06T10:00:00Z" }, { "mark" => "leave_refused" }])
      end

      it "journals one record for a call the ladder approves, not one more for the recheck" do
        layer = marked_layer(:bypass, pausing, over: Lain::Tripwire::Stops::None)
        through(layer)
        Lain::CallContext.within(@call) do
          layer.over(->(_e, _c) { Lain::Approval::Escalation::Ruling.allow(rung: "x", because: "y") })
               .rule(call, session)
        end

        expect(observed.size).to eq(1)
      end

      it "journals one record for a call the ladder denies" do
        layer = marked_layer(:bypass, pausing, over: Lain::Tripwire::Stops::None)
        through(layer)
        Lain::CallContext.within(@call) do
          layer.over(->(_e, _c) { Lain::Approval::Escalation::Ruling.deny(rung: "x", because: "y") })
               .rule(call, session)
        end

        expect(observed.size).to eq(1)
      end

      it "journals nothing for a call holding one mark" do
        through(marked_layer(:bypass, { touched_secret: read }, over: Lain::Tripwire::Stops::None))

        expect(observed).to be_empty
      end
    end
  end

  it "refuses main outright once every requester is stopped" do
    stops.trip("agent")

    env, reached = through(layer(:ask))

    expect(reached).to be_empty
    expect(env.fetch(:result).content).to include("the tripwire stopped agent")
  end

  it "passes every call on while nobody tripped" do
    _, reached = through(layer(:ask))

    expect(reached.sole.fetch(:context)).to be(session)
    expect(reached.sole.fetch(:effect).approval?).to be(false)
  end

  describe "#over, the gate policy read again once the ladder settles" do
    def settling(verdict, authority: :automatic)
      ruling = Lain::Approval::Escalation::Ruling.public_send(verdict, rung: "spec", because: "settled", authority:)
      ->(_effect, _context) { ruling }
    end

    def ruled(policy, via: layer(:ask))
      Lain::CallContext.within(@call) { via.over(policy).rule(call, session) }
    end

    it "refuses an approve when the requester was stopped while its call was judged or parked" do
      stopping = lambda do |_effect, _context|
        stops.trip("researcher")
        Lain::Approval::Escalation::Ruling.allow(rung: "spec", because: "settled", authority: :human)
      end

      ruling = ruled(stopping, via: layer(:ask, requester: "researcher"))

      expect(ruling).to have_attributes(verdict: :deny, rung: "tripwire", final: true, liftable: false)
      expect(ruling.told).to include("the tripwire stopped researcher")
      expect(escalations.sole).to include("requester" => "researcher", "rung" => "tripwire", "verdict" => "deny")
    end

    it "refuses a paused main's automatic approve" do
      stops.trip("researcher")

      expect(ruled(settling(:allow))).to have_attributes(verdict: :deny, rung: "tripwire", liftable: true)
    end

    it "refuses a paused main's approve for good on a board nobody attends" do
      stops.trip("researcher")

      expect(ruled(settling(:allow), via: layer(:ask, attended: false)))
        .to have_attributes(verdict: :deny, rung: "tripwire", liftable: false)
    end

    it "keeps a paused main's approve when a human gave it" do
      stops.trip("researcher")

      expect(ruled(settling(:allow, authority: :human))).to have_attributes(verdict: :allow, rung: "spec")
      expect(journal).to be_empty
    end

    it "keeps a stopped requester's deny as the ladder settled it" do
      stops.trip("agent")

      expect(ruled(settling(:deny))).to have_attributes(verdict: :deny, rung: "spec")
    end

    it "keeps every ruling while nobody tripped" do
      expect(ruled(settling(:allow))).to have_attributes(verdict: :allow, rung: "spec")
    end
  end
end
