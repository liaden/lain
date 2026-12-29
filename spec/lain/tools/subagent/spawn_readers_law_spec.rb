# frozen_string_literal: true

require "stringio"

# The readers of a spawn's records each speak their own vocabulary, and whether the spawn has ended
# is what they all answer.
module SpawnReadersLaw
  NEVER_WRITTEN = { actor: :answered, one_shot: :settled }.freeze
  ENDINGS = %i[answered stopped failed].freeze
  PAUSE_AS_ENDING = %i[paused stopped failed].freeze
  MOST_PAUSES = 2
  RETRY_AFTER = [600, 1200].freeze
  # Past the longest wait, so the wait gives up and journals the stop it does not resume from.
  TOO_FAR = 30_000
  LANE = "issue.demo.a.1"
  ROLE = "researcher"

  Case = Data.define(:path, :shape, :interrupted) do
    def state
      path.inject(Lain::Tools::Subagent::SpawnMoves::TABLE.initial) do |from, event|
        Lain::Tools::Subagent::SpawnMoves::TABLE.move(from, event)
      end
    end

    def ended? = ENDINGS.include?(state)

    def failed? = state == :failed

    def to_s = "[#{path.join(" ")}], #{shape}#{" after run_interrupted" if interrupted}"
  end

  Clock = Struct.new(:now) do
    def until(time) = self.now = [time, now].max
  end

  Held = Struct.new(:timeline, :errors) do
    def resume(**) = attempt

    def attempt
      raise errors.shift unless errors.empty?
    end
  end

  Surface = Struct.new(:titles) do
    def window(**) = nil
    def window_state(**) = Struct.new(:status).new(0)
    def rename_window(name:, **) = titles << name
  end

  module_function

  def walks(state = Lain::Tools::Subagent::SpawnMoves::TABLE.initial, walked = [])
    edges = Lain::Tools::Subagent::SpawnMoves::TABLE.edges.select { |from, _, _| from == state }
    edges = edges.reject { |_, event, _| event == :limited && walked.count(:limited) == MOST_PAUSES }
    [walked, *edges.flat_map { |_, event, to| walks(to, [*walked, event]) }]
  end

  def cases
    allowed = walks.product(NEVER_WRITTEN.keys)
                   .reject { |path, shape| path.include?(NEVER_WRITTEN.fetch(shape)) }
    allowed.flat_map do |path, shape|
      bare = Case.new(path:, shape:, interrupted: false)
      bare.ended? ? [bare, bare.with(interrupted: true)] : [bare]
    end
  end

  def quota(seconds)
    response = Struct.new(:status, :body, :headers).new(429, "", { "retry-after" => seconds.to_s })
    Lain::Provider::HTTP::QuotaError.new(response, "limit reached")
  end

  def held(written, kase)
    waits = RETRY_AFTER.first(kase.path.count(:limited))
    waits += [TOO_FAR] if kase.interrupted
    Held.new(written.parent, waits.map { quota(_1) })
  end

  def waited(wait, agent)
    wait.call { agent.attempt }
  rescue Lain::Provider::HTTP::QuotaError
    nil
  end

  # @return [Array] the lifecycle records, in the order the writers put them
  def write(kase) = kase.shape == :actor ? actor(kase) : one_shot(kase)

  def actor(kase)
    written = SpawnRecords.new
    spawn = written.spawn(lifecycle: Lain::StatusFeed::SpawnLifecycle::LAUNCHED)
    agent = held(written, kase)
    waited(actor_wait(written, spawn, agent), agent) unless agent.errors.empty?
    (kase.path - [:limited]).each { |event| actor_note(written, spawn, event) }
    written.records
  end

  def actor_wait(written, spawn, agent)
    pause = lambda do |error, resume|
      written.note(spawn, Lain::Agent::QuotaWait.note(error, resume),
                   lifecycle: Lain::StatusFeed::SpawnLifecycle::PAUSED)
    end
    Lain::Agent::QuotaWait.new(agent:, sleeper: Clock.new(Time.utc(2026, 11, 21, 12)), journal: written.records,
                               spawn: spawn.digest, on_pause: pause)
  end

  def actor_note(written, spawn, event)
    text, lifecycle = { settled: %w[ready settled], stopped: ["actor stopped", "stopped"],
                        raised: ["RuntimeError: boom", "failed"] }.fetch(event)
    written.note(spawn, text, lifecycle:)
  end

  # A one-shot that has not ended is read while its dispatch is still running, since leaving
  # the block is itself an ending.
  def one_shot(kase)
    in_flight = nil
    written = SpawnRecords.new
    catch(:cancelled) do
      written.one_shot do |shot|
        shot.built(SpawnRecords::Child.new(written.child, []))
        dispatch(written, shot, kase)
        in_flight = written.records.dup unless kase.ended?
      end
    end
    in_flight || written.records
  end

  def dispatch(written, shot, kase)
    agent = held(written, kase)
    unless agent.errors.empty?
      sleeper = Clock.new(Time.utc(2026, 11, 21, 12))
      waited(shot.quota_wait(agent, sleeper:, journal: written.records), agent)
    end
    finish(written, shot, kase.path.last)
  end

  def finish(written, shot, event)
    case event
    when :answered then shot.finished(written.child("answer"), Struct.new(:text).new("found it"))
    when :raised then raise "boom"
    when :stopped then throw :cancelled
    end
  end

  # What a session's tee carries: each lineage event as the message record the scribe journals.
  def live(records)
    records.map { |record| record.is_a?(Lain::Ext::Event) ? Lain::Telemetry::Message.from_event(record) : record }
  end

  def messages(records) = live(records).grep(Lain::Telemetry::Message)

  def spawn_digest(records) = records.first.digest

  def fleet_state(records)
    fleet = Lain::StatusFeed::Fleet.new
    messages(records).each { |record| record.kind == :spawn ? fleet.launched(record) : fleet.completed(record) }
    fleet.tree.fetch(0).fetch("state")
  end

  def lineage_ended?(records)
    Lain::Journal::Projection::Lineage.over(messages(records))[spawn_digest(records)].complete?
  end

  def agent_state(records)
    agents = Lain::Journal::Projection::AgentStates.over(live(records)).agents
    agents.find { _1.id == spawn_digest(records) }.state
  end

  def view_lines(records)
    view = Lain::CLI::Watch::View.new
    messages(records).flat_map { view.lines(_1) }
  end

  def window_titles(records)
    surface = Surface.new([])
    windows = Lain::CLI::FleetWindows.new(child_argv: Lain::CLI::ChildArgv.bare, surface:, notice: [],
                                          spawner: ->(&_pump) {})
    live(records).each { windows << _1 }
    windows.drain_pending
    surface.titles
  end

  # A pause is a stop this reader words as a wait, and no stop at all is its other way of saying
  # the spawn has not ended.
  def earlier_stop(records)
    io = StringIO.new
    journal = Lain::Journal.new(io:)
    live(records).each { journal << _1 }
    journals = -> { Lain::Journal.records(io.string.lines).to_a }
    Lain::CLI::EpicDriver::IssueActor::EarlierAttempts.new(journals:).call([LANE]).of(ROLE).stop
  end

  def earlier_ended?(records)
    stop = earlier_stop(records)
    stop != Lain::CLI::EpicDriver::IssueActor::EarlierAttempts::NO_STOP &&
      !stop.include?("waiting out a usage limit")
  end

  ENDED = {
    "Fleet" => ->(records) { fleet_state(records) != "running" },
    "Lineage" => ->(records) { lineage_ended?(records) },
    "AgentStates" => ->(records) { %i[done stopped].include?(agent_state(records)) },
    "Watch::View" => ->(records) { view_lines(records).any? { _1.match?(/\] \((done|stopped|failed)\b/) } },
    "EarlierAttempts" => ->(records) { earlier_ended?(records) },
    "FleetWindows" => ->(records) { window_titles(records).any? { _1.match?(/\[(done|stopped|failed)\]\z/) } }
  }.freeze

  FAILED = {
    "Fleet" => ->(records) { fleet_state(records) == "failed" },
    "Watch::View" => ->(records) { view_lines(records).any? { _1.match?(/\] \(failed\b/) } },
    "EarlierAttempts" => ->(records) { earlier_stop(records).start_with?("run ended (failed)") },
    "FleetWindows" => ->(records) { window_titles(records).any? { _1.end_with?("[failed]") } }
  }.freeze

  # @param readers [Hash{String=>#call}] each reader by name, answering the question for a case's records
  # @param question [Symbol] :ended? or :failed?, asked of the table's state
  # @param records_by_case [Hash{Case=>Array}] each case with the records written for it
  # @return [Array<String>] one line for each reader that answers a case unlike the table
  def disagreements(readers, question, records_by_case)
    records_by_case.flat_map do |kase, records|
      expected = kase.public_send(question)
      readers.filter_map do |name, reader|
        answer = reader.call(records)
        "#{name} on #{kase}: reader says #{question} #{answer}, table says #{expected}" unless answer == expected
      end
    end
  end
end

RSpec.describe "the spawn readers against SpawnMoves::TABLE" do
  # The attempt reader finds a spawn by its issue lane, which only a lineage told one writes.
  before do
    allow(Lain::Tools::Subagent::Lineage).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options, lane: SpawnReadersLaw::LANE, role: SpawnReadersLaw::ROLE)
    end
  end

  let(:records_by_case) { SpawnReadersLaw.cases.to_h { [_1, SpawnReadersLaw.write(_1)] } }

  it "writes, for each case, the moves its path names" do
    moves = Lain::Tools::Subagent::SpawnMoves
    wrote = records_by_case.map do |_, records|
      spawn = records.first.digest
      records.grep(Lain::Ext::Event).select { moves.moves?(_1, spawn) }.map { moves.event_of(_1) }
    end

    expect(wrote).to eq(records_by_case.keys.map(&:path))
    expect(records_by_case.keys.group_by(&:shape).transform_values(&:size)).to eq(actor: 30, one_shot: 21)
  end

  it "journals a run_interrupted that is not a pause exactly where a case names one" do
    gave_up = records_by_case.map do |_, records|
      records.grep(Lain::Telemetry::RunInterrupted).any? { !_1.paused }
    end

    expect(gave_up).to eq(records_by_case.keys.map(&:interrupted))
  end

  it "reads a spawn ended exactly when the table has ended it" do
    expect(SpawnReadersLaw.disagreements(SpawnReadersLaw::ENDED, :ended?, records_by_case)).to eq([])
  end

  it "reads a spawn failed exactly when the table has, for the readers that name failure" do
    expect(SpawnReadersLaw.disagreements(SpawnReadersLaw::FAILED, :failed?, records_by_case)).to eq([])
  end

  it "names the reader, path, writer shape and both answers when a reader disagrees" do
    paused_is_ended = lambda do |records|
      SpawnReadersLaw.messages(records).any? do |record|
        SpawnReadersLaw::PAUSE_AS_ENDING.include?(Lain::StatusFeed::SpawnLifecycle.new(record).mark)
      end
    end

    expect(SpawnReadersLaw.disagreements({ "Pausing" => paused_is_ended }, :ended?, records_by_case))
      .to include("Pausing on [limited], one_shot: reader says ended? true, table says false",
                  "Pausing on [limited limited], actor: reader says ended? true, table says false")
  end
end
