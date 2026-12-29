# frozen_string_literal: true

require "async"
require "fileutils"
require_relative "tripwire_replay_fixtures"

# The session files under spec/fixtures/sessions/approval_replay, and how they were made: each
# gated call was ruled by the stack a chat builds -- {Lain::CLI::Switchboard.for} and
# {Lain::Approval::ToolGuard.stack}, wired here -- with a
# scripted human and judge and a mock interpreter answering each call's scripted output. The
# bytes are what the record writers produce, so a writer that changes shape makes the committed
# files stale, and the journals spec says so. Regenerate them, with every other session
# fixture, through bin/regenerate-session-fixtures.
#
# The committed files are ruled over {Lain::FileFacts::Recorded}, not the live disk: their project
# is the placeholder /home/user/project, which exists on no machine, and a real one cannot stand in
# for it afterwards because the judge's prompt names the project root, so rewriting the path would
# leave every judged call's recorded prompt digest naming a different question. A spec that needs
# the live disk calls {.record} with {Lain::FileFacts::LIVE} over a project it makes itself.
module LadderSessionFixtures
  include TripwireReplayFixtures

  # These sessions were replayed against the ladder, whatever a fresh chat runs.
  LADDER_ARMS = Lain::CLI::Arms::DEFAULT.with(boundary: :ladder).to_header
  CLOCK = -> { "1970-01-01T00:00:00Z" }
  MODEL = "claude-sonnet-4-6"
  SECRET = "API_KEY=sk-live-9tKq2mR7xT4wL8nB3jH6yD1sA5fG0pE\n"

  # One gated call as the session made it: who asked, the human's answers to each park in order,
  # what the judge said under auto, what the tool printed, and whether its block survived.
  Scripted = Data.define(:id, :tool, :input, :requester, :answers, :judged, :drift, :joined, :output) do
    def initialize(id:, tool:, input:, requester: "agent", answers: [], judged: nil, drift: false, joined: true,
                   output: "")
      super
    end

    def child? = requester != "agent"
  end

  ASK = [
    Scripted.new(id: "tu_1", tool: "bash", input: { "command" => "pwd" }),
    Scripted.new(id: "tu_2", tool: "read_file", input: { "path" => ".env" }, answers: %i[approve deny],
                 output: SECRET),
    Scripted.new(id: "tu_3", tool: "write_file", input: { "path" => "/home/user/notes.md", "content" => "x" },
                 answers: %i[deny]),
    Scripted.new(id: "tu_4", tool: "bash", input: { "command" => "cat ~/.ssh/id_rsa" }),
    Scripted.new(id: "tu_5", tool: "bash", input: { "command" => "ls src" }, requester: "researcher",
                 answers: %i[approve]),
    Scripted.new(id: "tu_6", tool: "bash", input: { "command" => "make" }, answers: %i[approve], joined: false)
  ].freeze

  AUTO = [
    Scripted.new(id: "tu_1", tool: "bash", input: { "command" => "make test" }, judged: :approve),
    Scripted.new(id: "tu_2", tool: "bash", input: { "command" => "rm -rf build" }, judged: :deny),
    Scripted.new(id: "tu_3", tool: "bash", input: { "command" => "curl http://example.com" }, judged: :defer,
                 answers: %i[approve]),
    Scripted.new(id: "tu_4", tool: "bash", input: { "command" => "make lint" }, judged: :approve, drift: true)
  ].freeze

  # Where a chat's guards journal: kept as written, for the session file.
  Chronicle = Struct.new(:record_journal) do
    def instrumentation = Lain::Agent::Instrumentation.new(journal: record_journal)
  end

  module_function

  def place = TripwireReplayFixtures.place

  def recorded(at) = Lain::FileFacts::Recorded.new(places: [at.cwd, at.root, at.home])

  # What `pwd` resolved to when it ran, as {Lain::Tools::Bash} journals it.
  def pwd
    Lain::Shell::Executable.new(name: "pwd", resolved: "/usr/bin/pwd", realpath: "/usr/lib/coreutils/pwd",
                                chain: ["/usr/bin/pwd"], shadowed: [], anomalies: [], klass: :system,
                                fresh: false, run_files: [], wrappers: [])
  end

  def write(dir = DIR)
    FileUtils.mkdir_p(dir)
    [record(File.join(dir, "ask.ndjson"), ASK, approval: :ask, rules: File.join(dir, "rules_a.rb"),
                                               policy: "blake3:#{"0" * 64}"),
     record(File.join(dir, "auto.ndjson"), AUTO, approval: :auto, policy: nil)]
  end

  # A nil policy digest writes a provenance that names no place, as a session from before it recorded one.
  def record(path, script, approval:, policy:, rules: nil, at: place, facts: recorded(at))
    FileUtils.rm_f(path)
    journal = Lain::Journal.open(path, clock: CLOCK)
    begin
      journal << header(policy, at)
      turns, heads = turns(script)
      turns.each { journal << _1 }
      ruled(script, heads, journal, approval:, rules:, at:, facts:)
    ensure
      journal.close
    end
    path
  end

  def header(policy, at)
    context = Lain::Context.new(model: MODEL, max_tokens: 1024, system: "be terse")
    unrecorded = Lain::SessionRecord::Provenance::UNRECORDED
    stamp = Lain::SessionRecord::Provenance.new(harness: "unrecorded", tool_surface: toolset.digest, effort: nil,
                                                policy: policy || unrecorded, cwd: policy ? at.cwd : unrecorded,
                                                root: policy ? at.root : unrecorded,
                                                home: policy ? at.home : unrecorded)
    writer = Lain::Liveness::Writer.new(pid: 1, start: "0", host: "approval-replay-fixture")
    Lain::SessionRecord.header(context:, toolset:, writer:,
                               sections: SessionSections.complete(arms: LADDER_ARMS, provenance: stamp.to_header))
  end

  def toolset
    Lain::Toolset.new([Lain::Tools::Bash.new, Lain::Tools::ReadFile.new, Lain::Tools::WriteFile.new,
                       Lain::Tools::EditFile.new, Lain::Tools::ListFiles.new, Lain::Tools::Glob.new,
                       Lain::Tools::Grep.new, Lain::Tools::AstSearch.new, Lain::Tools::FileSymbols.new])
  end

  # Every record each call drew, written to the session as the stack journals it, with a scripted human
  # answering the queue from a sibling fiber as a chat's surfaces do. The journal stamps each record with its
  # call's id, so the guards must write into it while the call runs rather than be copied in afterwards.
  def ruled(script, heads, journal, approval:, rules:, at:, facts:)
    chronicle = Chronicle.new(journal)
    board = board(chronicle, script, approval:, rules:, at:, facts:)
    answers = script.to_h { [_1.id, _1.answers.dup] }
    Sync do |task|
      human = task.async { loop { answer(board.approvals.dequeue, answers) } }
      script.each { |call| ran(call, heads.fetch(call.id), chronicle, board, at) }
    ensure
      human&.stop
    end
  end

  def board(chronicle, script, approval:, rules:, at:, facts:)
    remembered, denied_tools = rule_set(rules)
    classifier = Lain::Sensitivity.new(home: at.home, cwd: at.cwd, root: at.root)
    sensitivity = Lain::Sensitivity::Policy.new(sensitivity: classifier, home: at.home, root: at.root,
                                                file_facts: facts)
    # The counter, because `park` is the one field a regeneration would otherwise change; the comparison spec
    # already drops `deadline` and `latency`.
    Lain::CLI::Switchboard.for(
      human: Lain::Sandbox::Human.new(kind: :terminal),
      chronicle:, options: { approval: }, model: MODEL, toolset:, judge: Judge.new(script), rules: remembered,
      denied_tools:, sensitivity:, park_ids: Lain::Approval::Parked::Queue.counted_parks,
      classifiers: Lain::CLI::Wiring::BoardBuild::Classifiers.new(home: at.home, cwd: at.cwd, root: at.root),
      test_layout: Lain::Middleware::GuardTestLayout::Run.new(layout: Lain::TestLayout::None, root: at.root,
                                                              file_facts: facts)
    )
  end

  def rule_set(path)
    return [[], Set[]] unless path

    built = Lain::Config::Builder.evaluate(File.read(path), path:)
    [[Lain::Approval::Remembered.from(built)].reject(&:empty?), built.approval.deny_tools]
  end

  def answer(pending, answers)
    given = answers.fetch(pending.tool_use_id).shift or raise "no scripted answer for #{pending.tool_use_id}"
    return pending.approve(surface: "tty", authority: :human) if given == :approve

    pending.deny(surface: "tty", authority: :human)
  end

  def ran(call, head, chronicle, board, at)
    chronicle.record_journal << resolution(call, head) if call.input["command"] == "pwd"
    dispatch(call, head, chronicle, board, at)
  end

  def dispatch(call, head, chronicle, board, at)
    worker_env = Lain::WorkerEnv.new(cwd: at.cwd, env: {})
    origin = call.child? ? Lain::CallContext::Origin.child(requester: call.requester) : Lain::CallContext::Origin::MAIN
    runner = Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Mock.new { |*| call.output },
                                         middleware: guards(call, chronicle, board, worker_env),
                                         toolset: board.toolset, origin:, head: -> { head })
    runner.run(Lain::Response.new(content: [block(call)], stop_reason: :tool_use),
               context: Lain::Session.new(worker_env:, root: at.root))
  end

  def guards(call, chronicle, board, worker_env)
    return Lain::Approval::ToolGuard.child_stack(chronicle, board, worker_env) if call.child?

    Lain::Approval::ToolGuard.stack(chronicle, board)
  end

  # The one `exec` record a bash call journals, stamped with the id its runner will mint for the call.
  def resolution(call, head)
    stamped = Lain::CallContext.mint(turn: head, index: 0, tool_use_id: call.id).journal_fields
    Lain::Telemetry::Exec.new(tool_use_id: call.id, plan: { stages: [pwd.to_journal] }).to_journal.merge(stamped)
  end

  # Each call that has a block gets a turn of its own, so the id its runner mints (the head and the block's
  # position, always the first) is its own. A call with no block is minted from a head no turn holds.
  class Chain
    attr_reader :records, :heads

    def initialize
      @store = Lain::Dag::Factory.store
      opening = [LadderSessionFixtures.text("tidy the project")]
      @main = Lain::Dag::Factory.timeline(store: @store).commit(role: :user, content: opening)
      @records = [Lain::SessionRecord.turn(@main.head)]
      @heads = {}
    end

    def add(call)
      @heads[call.id] =
        if !call.joined then Lain::Canonical.digest(["unjoined", call.id])
        elsif call.child? then child(call)
        else main(call)
        end
    end

    private

    def child(call)
      event = Lain::Dag::Factory.timeline(store: @store).commit(role: :assistant, content: [block(call)]).head
      @records << Lain::Telemetry::ChildTurn.from_event(event)
      event.digest
    end

    def main(call)
      @main = @main.commit(role: :assistant, content: [block(call)])
      head = @main.head.digest
      @records << Lain::SessionRecord.turn(@main.head)
      @main = @main.commit(role: :user, content: [LadderSessionFixtures.result(call)])
      @records << Lain::SessionRecord.turn(@main.head)
      head
    end

    def block(call) = LadderSessionFixtures.block(call)
  end

  # @return [Array(Array, Hash{String => String})] the turn records, and each call's head by its id
  def turns(script)
    chain = Chain.new
    script.each { chain.add(_1) }
    [chain.records, chain.heads]
  end

  # What the model was shown: a live session's masker has already rewritten the output by the time a turn holds it.
  def result(call)
    shown = Lain::Sensitivity::TextMask.text(call.output, secrets: [])
    { "type" => "tool_result", "tool_use_id" => call.id, "content" => shown, "is_error" => false }
  end

  def block(call) = { "type" => "tool_use", "id" => call.id, "name" => call.tool, "input" => call.input }

  def text(words) = { "type" => "text", "text" => words }

  # The judge a live session asked, scripted per call. A drifted call was asked under a prompt
  # worded differently from today's, as a session recorded by an older lain was.
  class Judge
    # The provider behind the prompt builder: the prompt is read and never sent.
    module NoModel
      def self.complete(*) = raise(Lain::Error, "a fixture judge asks no model")
    end

    def initialize(script)
      @script = script
      @prompter = Lain::Approval::Judge.new(provider: NoModel,
                                            model: "replay", slots: Lain::Prompt::Slots.new(fills: {}))
    end

    def prompt(tool:, input:, place:)
      worded = @prompter.prompt(tool:, input:, place:)
      scripted(tool, input)&.drift ? "#{worded}(an older wording)\n" : worded
    end

    def call(tool:, input:, **) = scripted(tool, input)&.judged || :defer

    private

    def scripted(tool, input) = @script.find { _1.tool == tool && _1.input == input }
  end
end
