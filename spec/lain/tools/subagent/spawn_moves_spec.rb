# frozen_string_literal: true

require "async"
require "stringio"

# The spawn table is read off records the writers already write, so each example folds what a
# real writer put down: a recorded journal, the real one-shot writers, or a real actor's run.
RSpec.describe Lain::Tools::Subagent::SpawnMoves do
  let(:table) { described_class::TABLE }

  def marks(records) = records.map { |record| Lain::StatusFeed::SpawnLifecycle.new(record).mark }

  def states_by_spawn(records)
    records.each_with_object({}) do |record, states|
      states[record.digest] = table.initial if record.kind == :spawn
      states.keys.select { |spawn| described_class.moves?(record, spawn) }.each do |spawn|
        states[spawn] = table.move(states[spawn], described_class.event_of(record), subject: spawn, at: record.digest)
      end
    end
  end

  describe "the recorded one-shot paths" do
    let(:fixture) { File.expand_path("../../../fixtures/spawn_marks/one_shot_paths.ndjson", __dir__) }
    let(:records) { Lain::Journal.records(File.readlines(fixture), typed: true).to_a }

    it "folds every spawn without raising, each to an ending" do
      expect(states_by_spawn(records).values).to eq(%i[answered failed])
    end
  end

  describe "a real actor's paths" do
    let(:session_io) { StringIO.new }
    let(:session_file) { Lain::Journal.new(io: session_io) }
    let(:parent) { CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => "hi" }]) }

    let(:clock) do
      Class.new do
        attr_reader :now

        def initialize(now) = @now = now
        def until(time) = @now = [time, @now].max
      end.new(Time.utc(2026, 11, 21, 12))
    end

    def quota(headers = {})
      Lain::Provider::HTTP::QuotaError.new(Struct.new(:status, :body, :headers).new(429, "", headers), "limit reached")
    end

    def provider_raising_then_answering(*errors)
      Class.new(Lain::Provider::Mock) do
        define_method(:complete) do |request, **opts|
          raise errors.shift unless errors.empty?

          super(request, **opts)
        end
      end.new(responses: [text_response("ready")])
    end

    def run_actor(provider, sleeper: clock)
      tool = CoreGraph.subagent(provider:, parent:, journal: session_file,
                                observer: CoreGraph.scribe(journal: session_file), mode: :actor)
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:, sleeper:) }
        yield actor
      ensure
        supervisor&.stop
      end
      journal_records(session_io, "message").map { |record| Lain::Telemetry.read(record) }
    end

    it "folds paused twice, resumed, answered, then stopped, to stopped" do
      limits = [quota("retry-after" => "600"), quota("retry-after" => "1200")]
      records = run_actor(provider_raising_then_answering(*limits), &:settle)

      expect(marks(records)).to eq(%i[launched paused paused settled stopped])
      expect(states_by_spawn(records).values).to eq([:stopped])
    end

    it "folds paused, then its probes exhausted, to failed" do
      records = run_actor(provider_raising_then_answering(*Array.new(17) { quota })) do |actor|
        expect { actor.settle }.to raise_error(Lain::Provider::HTTP::QuotaError)
      end

      expect(marks(records)).to eq(%i[launched paused failed])
      expect(states_by_spawn(records).values).to eq([:failed])
    end

    it "folds paused, then stopped during the wait, to stopped" do
      records = run_actor(provider_raising_then_answering(quota("retry-after" => "3600")), sleeper: Lain::Agent::QuotaWait::Sleeper.new,
                          &:stop)

      expect(marks(records)).to eq(%i[launched paused stopped])
      expect(states_by_spawn(records).values).to eq([:stopped])
    end
  end

  describe "a mark whose spawn sorts after the child's head" do
    # causal_parents is a sorted set, so the spawn lands last only for some prompts.
    def answered_with_spawn_last
      (1..).lazy.map { |attempt| SpawnRecords.new.tap { _1.answered(_1.spawn("work #{attempt}")) } }
           .find { |written| written.records.last.causal_parents.last == written.records.first.digest }
    end

    it "moves the spawn" do
      written = answered_with_spawn_last

      expect(states_by_spawn(written.records)).to eq(written.records.first.digest => :answered)
    end
  end

  describe "an ending_not_recorded record" do
    it "moves nothing, so the failed message alone ends the spawn" do
      written = SpawnRecords.new.one_shot(refusing: [Lain::Telemetry::QuestionsConsumed]) do |shot|
        shot.built(SpawnRecords::Child.new(shot.parent, ["blake3:q"]))
        raise "boom"
      end
      endings = written.records.drop(1).map { |record| [record.class, marks([record]).first] }

      expect(endings).to eq([[Lain::Ext::Event, :failed], [Lain::Tools::Subagent::Lineage::EndingNotRecorded, :failed]])
      expect(states_by_spawn(written.records).values).to eq([:failed])
    end
  end

  describe "a mark after a terminal one" do
    it "raises, naming the spawn, its state, the event and the record" do
      written = SpawnRecords.new
      spawn = written.spawn
      written.ended(spawn, lifecycle: "failed")
      stopped = written.ended(spawn, lifecycle: "stopped")

      expect { states_by_spawn(written.records) }.to raise_error(Lain::TransitionTable::IllegalMove) { |error|
        expect([error.subject, error.state, error.event, error.at])
          .to eq([spawn.digest, :failed, :stopped, stopped.digest])
      }
    end
  end

  describe ".moves?" do
    let(:written) { SpawnRecords.new }
    let(:spawn) { written.spawn }

    it "is moved by neither a resume's spawn citing it nor a note with no lifecycle" do
      resume = Lain::Dag::Factory.event(kind: :spawn, body: { "resumed_from" => spawn.digest },
                                        causal_parents: [spawn.digest])

      expect([described_class.moves?(resume, spawn.digest),
              described_class.moves?(written.note(spawn, "narrow it"), spawn.digest)]).to eq([false, false])
    end

    it "is not moved by a spawn that carries a terminal mark and cites it" do
      marked = Lain::Dag::Factory.event(kind: :spawn, body: { "lifecycle" => "stopped" },
                                        causal_parents: [spawn.digest])

      expect(described_class.moves?(marked, spawn.digest)).to be(false)
    end

    it "is moved by an actor's paused note, which cites the child's head beside the spawn" do
      note = written.note(spawn, "paused: usage quota", lifecycle: "paused")

      expect([note.causal_parents.size, described_class.moves?(note, spawn.digest)]).to eq([2, true])
    end

    it "is moved by a nested spawn's marks only for that nested spawn" do
      nested = written.spawn("nested work")
      ending = written.ended(nested, lifecycle: "failed")

      expect([described_class.moves?(ending, spawn.digest), described_class.moves?(ending, nested.digest)])
        .to eq([false, true])
    end
  end

  describe ".event_of" do
    it "maps each lifecycle record to its event" do
      bodies = [{ "lifecycle" => "settled" }, { "lifecycle" => "stopped", "result" => "x" },
                { "lifecycle" => "stopped" }, { "lifecycle" => "paused" }, { "lifecycle" => "failed" },
                { "lifecycle" => "launched" }, { "text" => "hi" }]
      records = bodies.map { |body| Lain::Dag::Factory.event(kind: :message, body:) }

      expect(records.map { described_class.event_of(_1) })
        .to eq([:settled, :answered, :stopped, :limited, :raised, nil, nil])
    end
  end

  describe "SpawnRecords, the writer this file folds" do
    it "lets a raise from a writer out, keeping only the one the played child raised" do
      written = SpawnRecords.new
      allow(Lain::Tools::Subagent::Lineage).to receive(:new).and_wrap_original do |original, **options|
        original.call(**options).tap { |lineage| allow(lineage).to receive(:spawn).and_raise(ArgumentError, "broke") }
      end

      expect { SpawnRecords.new.one_shot { raise "child raised" } }.to raise_error(ArgumentError, "broke")
      expect(written.one_shot { raise "child raised" }.records.map(&:kind)).to eq(%i[spawn message])
    end
  end

  describe "TABLE" do
    it "holds the edges declared, from launched" do
      ways_on = [%i[settled settled], %i[answered answered], %i[stopped stopped], %i[limited paused], %i[raised failed]]

      expect(table.initial).to eq(:launched)
      expect(table.edges).to eq([*ways_on.map { [:launched, *_1] }, *ways_on.map { [:paused, *_1] },
                                 %i[settled stopped stopped], %i[settled raised failed]])
    end

    it "is shareable" do
      expect(Ractor.shareable?(table)).to be(true)
    end
  end
end
