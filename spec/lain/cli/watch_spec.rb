# frozen_string_literal: true

require "json"
require "socket"
require "stringio"
require "tmpdir"
require "fileutils"

# `lain watch SELECTOR` -- a read-only live view of ONE actor's stream.
# It tails a live session journal, admits only records whose lineage chains
# to the watched spawn S (decided from the Message records' explicit NDJSON
# fields alone -- from/to/causal_parents -- never by Store reconstruction),
# renders each through an injected sink, and exits 0 on session_closed -- or
# 1 once the writer its header records is gone without having closed it.
RSpec.describe Lain::CLI::Watch do
  around do |example|
    Dir.mktmpdir { |dir| @state_home = dir and example.run }
  end

  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @state_home })) }
  let(:context) { Lain::Context.new(model: "recorded-model", max_tokens: 512, system: "be terse") }
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }

  let(:parent_correlation) { "9f00111122223333444455556666777788889999aaaabbbbccccddddeeeeffff" }
  let(:s_spawn_digest)     { "5aaa111122223333444455556666777788889999aaaabbbbccccddddeeeeffff" }
  let(:t_spawn_digest)     { "7bbb111122223333444455556666777788889999aaaabbbbccccddddeeeeffff" }
  let(:s_reply_digest)     { "5ccc111122223333444455556666777788889999aaaabbbbccccddddeeeeffff" }
  let(:selector) { "5aaa" }

  let(:output) { StringIO.new }

  let(:parent_chain) do
    Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                      .commit(role: :user, content: [{ "type" => "text", "text" => "find the papers" }])
  end

  def header_record
    Lain::SessionRecord.header(context:, toolset:, writer: CoreGraph::NO_WRITER, sections: SessionSections.complete)
                       .merge("ts" => "2026-07-23T00:00:00.000000Z")
  end

  def spawn_record(digest:)
    Lain::Telemetry::Message.new(
      digest:, kind: :spawn, from: parent_correlation, to: nil,
      payload: { "prefix" => "worker", "posture" => "trusted", "only" => nil,
                 "spawned_from" => parent_chain.head_digest, "lifecycle" => "launched" },
      causal_parents: [parent_chain.head_digest], correlation: parent_correlation
    ).to_journal
  end

  def message_record(digest:, from:, to:, text:, causal_parents:, lifecycle: nil)
    payload = lifecycle.nil? ? { "text" => text } : { "text" => text, "lifecycle" => lifecycle }
    Lain::Telemetry::Message.new(digest:, kind: :message, from:, to:, payload:,
                                 causal_parents:, correlation: parent_correlation).to_journal
  end

  def closed_record = Lain::Telemetry::SessionClosed.new(head: parent_chain.head_digest, reason: :exit).to_journal

  # The parent's tell, addressed TO the spawn -- chains by `to`, not `from`.
  def tell_record
    message_record(digest: "1add#{s_spawn_digest[4..]}", from: parent_correlation, to: s_spawn_digest,
                   text: "narrow to RCTs", causal_parents: [s_spawn_digest])
  end

  # The session's opening act: header, one parent turn, and BOTH actors'
  # spawns -- present before the interleaved traffic in every scenario.
  def opening_records
    [header_record] +
      parent_chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) } +
      [spawn_record(digest: s_spawn_digest), spawn_record(digest: t_spawn_digest), tell_record]
  end

  # The interleaved tails of both actors, plus one record that chains to S
  # only TRANSITIVELY (its causal parent is S's reply, not S's spawn).
  def traffic_records
    [message_record(digest: "7ddd#{t_spawn_digest[4..]}", from: t_spawn_digest, to: parent_correlation,
                    text: "T finished", causal_parents: [t_spawn_digest], lifecycle: "settled"),
     message_record(digest: s_reply_digest, from: s_spawn_digest, to: parent_correlation,
                    text: "S found 3 papers", causal_parents: [s_spawn_digest], lifecycle: "settled"),
     message_record(digest: "5eee#{s_reply_digest[4..]}", from: "otherchain", to: parent_correlation,
                    text: "S addendum", causal_parents: [s_reply_digest])]
  end

  def write_journal(records, name: "20260723T000000-1.ndjson")
    path = File.join(paths.sessions_dir, name)
    File.write(path, "#{records.map { |record| JSON.generate(record) }.join("\n")}\n")
    path
  end

  def append_journal(path, records)
    File.open(path, "ab") { |io| records.each { |record| io.write("#{JSON.generate(record)}\n") } }
  end

  def append_bytes(path, bytes)
    File.open(path, "ab") { |io| io.write(bytes) }
  end

  describe "following one actor's stream" do
    subject(:watch) { described_class.new(selector:, path:, sink: output, paths:) }

    let!(:path) { write_journal(opening_records + traffic_records + [closed_record]) }

    it "exits 0 on session_closed" do
      expect(watch.run).to eq(0)
    end

    it "renders S's spawn, the messages addressed to and from S, and the transitive chain" do
      watch.run
      expect(output.string).to include("narrow to RCTs").and include("S found 3 papers").and include("S addendum")
    end

    it "renders nothing of the other actor's stream" do
      watch.run
      expect(output.string).not_to include("T finished")
      expect(output.string).not_to include(t_spawn_digest[0, 8])
    end

    it "renders no parent turn records" do
      watch.run
      expect(output.string).not_to include("find the papers")
    end
  end

  # Every fixture above spells its digests bare (no "blake3:" scheme) for
  # brevity; a REAL session records the full "blake3:<hex>" address
  # ({Canonical#digest_of}), and a human copies a bare hex prefix off wherever
  # they saw it -- `lain watch`'s own {View}, a journal line, a spawn's
  # `lineage.rb` note -- never the scheme. This group is the one place the
  # fixture carries the real shape, so the selector's own hex-below-the-scheme
  # matching (`CLI::ForkPoint`'s idiom) is exercised rather than accidentally
  # passing because every digest here happens to start with hex already.
  describe "a bare hex prefix, against a digest recorded with its full blake3: scheme" do
    subject(:watch) { described_class.new(selector: "c81907db9d1c", path:, sink: output, paths:) }

    let(:scheme_spawn_digest) { "blake3:c81907db9d1c111122223333444455556666777788889999aaaabbbbccccdddd" }
    let!(:path) do
      write_journal([header_record, spawn_record(digest: scheme_spawn_digest), closed_record])
    end

    it "anchors and renders the lineage" do
      expect(watch.run).to eq(0)
      expect(output.string).to include("spawned from")
    end
  end

  # A one-shot that answered and one that was killed both write the "stopped"
  # mark; the line has to say which, since the operator reads it to decide
  # whether work came back.
  describe "a one-shot child's completion" do
    subject(:watch) { described_class.new(selector:, path:, sink: output, paths:) }

    let(:policy) { Lain::Tool::SpawnPolicy.new(prefix: :fresh, posture: :schema, only: []) }
    let(:lineage) { Lain::Tools::Subagent::Lineage.new(policy:) }
    let(:child) do
      Lain::Dag::Factory.timeline(store: parent_chain.store)
                        .commit(role: :user, content: [{ "type" => "text", "text" => "go" }])
    end
    let(:spawned) { lineage.spawn(parent_chain, prompt: "go") }
    let!(:path) { write_journal(opening_records + [completion_for(completion_body), closed_record]) }

    def completion_for(body)
      Lain::Telemetry::Message.new(
        digest: "5fff#{s_reply_digest[4..]}", kind: :message, from: s_spawn_digest,
        to: parent_correlation, payload: body,
        causal_parents: [s_spawn_digest], correlation: parent_correlation
      ).to_journal
    end

    context "when it answered" do
      let(:completion_body) do
        lineage.message(parent_chain, spawned, child, Data.define(:text).new(text: "child answer")).body
      end

      it "reads done behind the result" do
        watch.run

        expect(output.string).to include("(done) child answer")
      end
    end

    context "when it failed with a reason" do
      let(:completion_body) do
        lineage.ended(parent_chain, spawned, child, lifecycle: "failed", error: "Lain::Budget::Exceeded",
                                                    message: "loop ran 25 iterations").body
      end

      it "reads the reason inside the failed mark" do
        watch.run

        expect(output.string).to include("(failed: loop ran 25 iterations)")
      end
    end

    context "when its message is long, multi-line and carries an escape byte" do
      let(:completion_body) do
        lineage.ended(parent_chain, spawned, child, lifecycle: "failed", error: "RuntimeError",
                                                    message: "\e[31m#{"x" * 300}\nsecond line").body
      end

      it "reads one bounded line with the byte escaped" do
        watch.run

        mark = output.string.lines.grep(/\(failed: /).first
        expect(mark).to include("\\e[31m")
        expect(mark).not_to include("\e", "second line")
        expect(mark.chomp.length).to be < 200
      end
    end

    context "when it failed without a message" do
      let(:completion_body) { lineage.ended(parent_chain, spawned, child, lifecycle: "failed").body }

      it "reads a bare failed mark" do
        watch.run

        expect(output.string).to match(/\(failed\)\n/)
      end
    end

    context "when it was stopped before answering" do
      let(:completion_body) do
        lineage.ended(parent_chain, spawned, child, lifecycle: "stopped").body
      end

      it "reads stopped with nothing after it" do
        watch.run

        expect(output.string).to match(/\(stopped\)\n/)
      end
    end
  end

  # The address `--windows` hands a pane: two subagent calls in one assistant
  # turn spawn from one head, and a watch given one of them has to follow that
  # child alone. Every record comes from the real writer, since what separates
  # the two is the spawn body it writes and nothing a fixture could stamp.
  describe "one of two one-shots spawned from one head" do
    let(:policy) { Lain::Tool::SpawnPolicy.new(prefix: :fresh, posture: :schema, only: []) }
    let(:lineage) { Lain::Tools::Subagent::Lineage.new(policy:) }
    let(:answer) { Data.define(:text) }

    def child_of(prompt)
      Lain::Dag::Factory.timeline(store: parent_chain.store)
                        .commit(role: :user, content: [{ "type" => "text", "text" => prompt }])
    end

    def journaled(event) = Lain::Telemetry::Message.from_event(event).to_journal

    it "renders only the watched child's result" do
      aspirin = lineage.spawn(parent_chain, prompt: "survey the aspirin trials")
      statin = lineage.spawn(parent_chain, prompt: "survey the statin trials")
      completions = [lineage.message(parent_chain, aspirin, child_of("aspirin"), answer.new(text: "ASPIRIN-RESULT")),
                     lineage.message(parent_chain, statin, child_of("statin"), answer.new(text: "STATIN-RESULT"))]
      records = [header_record] + parent_chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) } +
                [aspirin, statin, *completions].map { |event| journaled(event) } + [closed_record]
      path = write_journal(records)

      described_class.new(selector: aspirin.digest, path:, sink: output, paths:).run

      expect(output.string).to include("ASPIRIN-RESULT")
      expect(output.string).not_to include("STATIN-RESULT")
    end
  end

  describe "tailing a live file" do
    it "picks up records appended after EOF and exits 0 once the closer lands" do
      path = write_journal(opening_records)
      appended = false
      sleeper = lambda do |_seconds|
        raise "watch polled again after the closer was appended" if appended

        appended = true
        append_journal(path, traffic_records + [closed_record])
      end
      watch = described_class.new(selector:, path:, sink: output, paths:, sleeper:)

      expect(watch.run).to eq(0)
      expect(output.string).to include("S found 3 papers")
    end
  end

  describe "a move the spawn table refuses, in a live file" do
    def mark_record(digest:, text:, lifecycle: nil)
      message_record(digest: "#{digest}#{s_spawn_digest[4..]}", from: s_spawn_digest, to: parent_correlation,
                     text:, causal_parents: [s_spawn_digest], lifecycle:)
    end

    it "prints 1 line naming the spawn and both states, and keeps following" do
      path = write_journal(opening_records)
      later = [mark_record(digest: "2222", text: "gave up", lifecycle: "failed"),
               mark_record(digest: "3333", text: "farewell", lifecycle: "stopped"),
               mark_record(digest: "4444", text: "LATER-NOTE"), closed_record]
      sleeper = ->(_seconds) { append_journal(path, later.shift(later.size)) }

      status = described_class.new(selector:, path:, sink: output, paths:, sleeper:).run

      notices = output.string.lines.grep(/:failed/)
      expect([status, notices.size]).to eq([0, 1])
      expect(notices.first).to include(s_spawn_digest, ":stopped")
      expect(output.string).to include("(stopped) farewell", "LATER-NOTE")
    end
  end

  describe "writing to a file sink" do
    it "has each line in the file before watch exits" do
      path = write_journal(opening_records + traffic_records)
      out_path = File.join(@state_home, "watch.out")
      seen_at_poll = nil
      sleeper = lambda do |_seconds|
        seen_at_poll = File.read(out_path)
        append_journal(path, [closed_record])
      end

      File.open(out_path, "w") do |sink|
        sink.sync = false
        described_class.new(selector:, path:, sink:, paths:, sleeper:).run
      end

      expect(seen_at_poll).to include("S found 3 papers")
    end
  end

  describe "a sink that cannot be flushed" do
    it "still receives every line" do
      lines = []
      sink = Object.new
      sink.define_singleton_method(:puts) { |line| lines << line }
      path = write_journal(opening_records + traffic_records + [closed_record])

      described_class.new(selector:, path:, sink:, paths:).run

      expect(lines.join("\n")).to include("S found 3 papers")
    end
  end

  describe "a reader that leaves" do
    it "ends the watch quietly with status 0" do
      path = write_journal(opening_records + traffic_records + [closed_record])
      reader, sink = IO.pipe
      reader.close

      status = described_class.new(selector:, path:, sink:, paths:).run

      expect(status).to eq(0)
    ensure
      sink&.close unless sink&.closed?
    end
  end

  # A writer's line can be torn at the tail: IO#gets at EOF returns the
  # written half WITHOUT a newline. A tailer that consumes it desyncs -- both
  # halves fail parse separately and the record is silently lost.
  describe "torn writes" do
    let(:torn_reply) do
      JSON.generate(message_record(digest: s_reply_digest, from: s_spawn_digest, to: parent_correlation,
                                   text: "TORN-RECORD-TEXT", causal_parents: [s_spawn_digest]))
    end

    def watch_with_steps(path, steps)
      exhausted = -> { raise "watch polled again after the closer landed" }
      described_class.new(selector:, path:, sink: output, paths:,
                          sleeper: ->(_seconds) { (steps.shift || exhausted).call })
    end

    it "holds a torn record's fragment and renders it whole once the second half lands" do
      path = write_journal(opening_records)
      half = torn_reply.bytesize / 2
      steps = [
        -> { append_bytes(path, torn_reply.byteslice(0, half)) },
        -> { append_bytes(path, "#{torn_reply.byteslice(half..)}\n") },
        -> { append_journal(path, [closed_record]) }
      ]

      expect(watch_with_steps(path, steps).run).to eq(0)
      expect(output.string).to include("TORN-RECORD-TEXT")
    end

    it "recognizes a session_closed record torn across two polls" do
      path = write_journal(opening_records)
      closer = JSON.generate(closed_record)
      half = closer.bytesize / 2
      steps = [
        -> { append_bytes(path, closer.byteslice(0, half)) },
        -> { append_bytes(path, "#{closer.byteslice(half..)}\n") }
      ]

      expect(watch_with_steps(path, steps).run).to eq(0)
    end
  end

  # The bytes a foreign or killed writer leaves, each read as lain watch has always read it.
  describe "lines that are not plain records" do
    let(:never_poll) { ->(_seconds) { raise "watch polled a session whose writer is gone" } }

    def reply_line(text, digest: s_reply_digest)
      JSON.generate(message_record(digest:, from: s_spawn_digest, to: parent_correlation, text:,
                                   causal_parents: [s_spawn_digest]))
    end

    def gone_writer
      { "writer" => { "pid" => Process.spawn("true").tap { |pid| Process.wait(pid) },
                      "start" => File.read("/proc/#{Process.pid}/stat").rpartition(")").last.split.fetch(19),
                      "host" => Socket.gethostname } }
    end

    def watched(bytes)
      path = write_journal([header_record.merge(gone_writer), *opening_records.drop(1)])
      append_bytes(path, bytes)
      [described_class.new(selector:, path:, sink: output, paths:, sleeper: never_poll).run, output.string]
    end

    it "skips a line holding a NUL and reads the record after it" do
      nul = reply_line("NUL-TEXT").sub("NUL-TEXT", "NUL\0TEXT")
      said = watched("#{nul}\n#{reply_line("AFTER-NUL", digest: "5ddd#{s_reply_digest[4..]}")}\n").last

      expect([said.include?("AFTER-NUL"), said.include?("NUL\0TEXT")]).to eq([true, false])
    end

    it "reads a line holding a lone CR between its tokens, which JSON reads as space" do
      expect(watched("#{reply_line("LONE-CR").sub(",", ",\r")}\n").last).to include("LONE-CR")
    end

    it "skips a line holding a lone CR inside a string" do
      expect(watched("#{reply_line("LONE-CR").sub("LONE-CR", "LONE\rCR")}\n").last).not_to include("LONE")
    end

    it "reads a line ending in CR LF" do
      expect(watched("#{reply_line("CRLF-TEXT")}\r\n").last).to include("CRLF-TEXT")
    end

    it "holds a torn session_closed, so a writer gone with one reads as ended without closing" do
      closer = JSON.generate(closed_record)
      status, said = watched(closer[0, closer.size / 2])

      expect([status, said]).to match([1, a_string_including("ended without closing the session")])
    end

    it "closes on a session_closed whose reason this build does not know" do
      closer = JSON.generate(closed_record.merge("reason" => "vanished"))

      expect(watched("#{closer}\n").first).to eq(0)
    end

    it "skips a chained message whose bytes are not UTF-8 rather than failing on it" do
      bad = "#{reply_line("BAD-TEXT")}\n".b.sub("BAD-TEXT".b, "BAD\xFFTEXT".b)
      status, said = watched("#{bad}#{reply_line("AFTER-BAD", digest: "5ddd#{s_reply_digest[4..]}")}\n")

      expect([status, said]).to match([1, a_string_including("AFTER-BAD")])
    end
  end

  describe "an ambiguous selector" do
    subject(:watch) { described_class.new(selector: "5", path:, sink: output, paths:) }

    let(:second_spawn_digest) { "5bbb222233334444555566667777888899990000aaaabbbbccccddddeeeeffff" }

    let!(:path) do
      write_journal([header_record,
                     spawn_record(digest: s_spawn_digest),
                     spawn_record(digest: second_spawn_digest),
                     message_record(digest: "1111#{s_spawn_digest[4..]}", from: s_spawn_digest,
                                    to: parent_correlation, text: "FROM-ACTOR-ONE",
                                    causal_parents: [s_spawn_digest]),
                     message_record(digest: "2222#{second_spawn_digest[4..]}", from: second_spawn_digest,
                                    to: parent_correlation, text: "FROM-ACTOR-TWO",
                                    causal_parents: [second_spawn_digest]),
                     closed_record])
    end

    it "anchors the FIRST matching spawn only" do
      watch.run
      expect(output.string).to include("FROM-ACTOR-ONE")
      expect(output.string).not_to include("FROM-ACTOR-TWO")
    end

    it "names the ignored spawn loudly" do
      watch.run
      expect(output.string)
        .to include("selector also matches #{second_spawn_digest}; watching #{s_spawn_digest} only")
    end
  end

  # Old-reader tolerance: raw garbage, unknown record types, journal_error
  # records, and a CHAINED message whose payload is not a Hash (an old or
  # foreign writer's shape) must all be tolerated, never crash the tail.
  describe "malformed and foreign lines" do
    subject(:watch) { described_class.new(selector:, path:, sink: output, paths:) }

    let!(:path) do
      write_journal(opening_records).tap do |journal|
        append_bytes(journal, "this is not json at all\n")
        append_journal(journal, [{ "type" => "future_record", "digest" => "x" },
                                 { "type" => "journal_error", "error" => "boom" },
                                 { "type" => "message", "kind" => "message", "digest" => "3333#{"c" * 60}",
                                   "from" => s_spawn_digest, "to" => parent_correlation,
                                   "payload" => ["weird"], "causal_parents" => [s_spawn_digest] },
                                 { "type" => "message", "kind" => "message", "digest" => "4444#{"d" * 60}",
                                   "from" => s_spawn_digest, "to" => parent_correlation,
                                   "payload" => nil, "causal_parents" => [s_spawn_digest] },
                                 closed_record])
      end
    end

    it "survives them all and still exits 0 on the closer" do
      expect(watch.run).to eq(0)
    end

    it "renders a chained non-Hash payload as nothing, like other tolerated garbage" do
      watch.run
      expect(output.string).not_to include("weird")
    end
  end

  describe "a selector matching no spawn" do
    subject(:watch) { described_class.new(selector: "beef", path:, sink: output, paths:) }

    let!(:path) { write_journal(opening_records + [closed_record]) }

    it "says so instead of ending silent, naming the session file it searched" do
      watch.run
      expect(output.string).to include('no spawn matched selector "beef"', File.basename(path))
    end

    it "answers exit status 1, distinguishable from a quiet actor" do
      expect(watch.run).to eq(1)
    end
  end

  describe "a selector matching nothing yet on a live session" do
    let(:notice) { 'no spawn matched selector "beef" yet (still watching)' }
    let(:beef_digest) { "beef#{s_spawn_digest[4..]}" }

    def watch_with_polls(path, polls)
      sleeper = lambda do |_seconds|
        step = polls.shift
        raise "watch polled again after the closer landed" if step.nil?

        step.call
      end
      described_class.new(selector: "beef", path:, sink: output, paths:, sleeper:)
    end

    it "says so exactly once across repeated polls, before the session closes" do
      path = write_journal(opening_records)
      polls = [-> {}, -> {}, -> { append_journal(path, [closed_record]) }]
      watch_with_polls(path, polls).run

      expect(output.string.scan(notice).size).to eq(1)
      expect(output.string.index(notice)).to be < output.string.index("no spawn matched selector \"beef\" in")
    end

    it "still follows the lineage once a matching spawn is appended" do
      path = write_journal(opening_records)
      reply = message_record(digest: "5fff#{s_reply_digest[4..]}", from: beef_digest, to: parent_correlation,
                             text: "BEEF-RESULT", causal_parents: [beef_digest])
      polls = [-> { append_journal(path, [spawn_record(digest: beef_digest), reply, closed_record]) }]

      expect(watch_with_polls(path, polls).run).to eq(0)
      expect(output.string).to include(notice, "BEEF-RESULT")
    end

    it "stays silent when the selector matched before the first wait" do
      path = write_journal(opening_records + [spawn_record(digest: beef_digest)])
      polls = [-> { append_journal(path, [closed_record]) }]
      watch_with_polls(path, polls).run

      expect(output.string).not_to include(notice)
    end
  end

  describe "read-only by construction" do
    subject(:watch) { described_class.new(selector:, path:, sink: output, paths:) }

    let!(:path) { write_journal(opening_records + [closed_record]) }

    it "opens the journal read-only and leaves its bytes untouched" do
      modes = []
      allow(File).to receive(:open).and_wrap_original do |original, *args, **kwargs, &block|
        modes << args[1]
        original.call(*args, **kwargs, &block)
      end
      before_bytes = File.binread(path)

      watch.run

      expect(modes).to eq(["r"])
      expect(File.binread(path)).to eq(before_bytes)
    end

    it "holds no Store, no provider, and no Channel" do
      watch.run
      held = watch.instance_variables.map { |name| watch.instance_variable_get(name) }
      expect(held.grep(Lain::Dag::Factory.store.class)).to be_empty
      expect(held.grep(Lain::Provider)).to be_empty
      expect(held.grep(Lain::Channel)).to be_empty
    end
  end

  describe "refusals" do
    it "refuses an empty selector loudly" do
      expect { described_class.new(selector: "", path: "anywhere", sink: output) }
        .to raise_error(Lain::Error, /selector/)
    end

    it "refuses a bare scheme as an empty selector" do
      expect { described_class.new(selector: "blake3:", path: "anywhere", sink: output) }
        .to raise_error(Lain::Error, /selector/)
    end

    it "refuses to guess when no session exists" do
      watch = described_class.new(selector:, sink: output, paths:)
      expect { watch.run }.to raise_error(Lain::Error, /no sessions/)
    end
  end

  # A fix round: the newest-session pick filtered on the ".ndjson" suffix
  # ALONE, so it admitted both a zero-byte file (Journal.open creates the file
  # before the header lands) and a `.btw` scratch session that `lain sessions`
  # and `--resume` both hide. Tailing an empty file is unbounded by
  # construction: the session_closed that stops the poll can never arrive in a
  # file nobody is writing.
  describe "choosing the newest session with no --session" do
    # Any poll here is the bug: every fixture below either closes or refuses.
    subject(:watch) { described_class.new(selector:, sink: output, paths:, sleeper:) }

    let(:sleeper) { ->(_seconds) { raise "watch polled a file that can never close" } }

    def write_empty(name) = File.write(File.join(paths.sessions_dir, name), "")

    it "refuses a zero-byte newest session with a message instead of polling it forever" do
      write_empty("20260724T000000-1.ndjson")

      expect { watch.run }.to raise_error(Lain::Error, /no sessions/)
    end

    # "No sessions" while `ls` shows files is a refusal the user stops
    # believing. Name what was passed over, and why it could never have ended.
    it "counts what it skipped rather than claiming an empty directory" do
      write_empty("20260724T000000-1.ndjson")
      write_empty("20260725T000000-1.ndjson")
      write_journal(opening_records, name: "20260726T000000-9.btw.ndjson")

      expect { watch.run }
        .to raise_error(Lain::Error) { |error|
              expect(error.message).to include(paths.sessions_dir, "2 empty", "1 ephemeral")
            }
    end

    it "skips a zero-byte newest for the newest session that can actually close" do
      write_journal(opening_records + traffic_records + [closed_record])
      write_empty("20260724T000000-1.ndjson")

      expect(watch.run).to eq(0)
      expect(output.string).to include("S found 3 papers")
    end

    it "ignores an ephemeral newest, choosing the newest durable session instead" do
      write_journal(opening_records + traffic_records + [closed_record])
      write_journal(opening_records, name: "20260724T000000-9.btw.ndjson")

      expect(watch.run).to eq(0)
      expect(output.string).to include("S found 3 papers")
    end
  end

  # An explicitly named file is an instruction, not a guess, so watch honors it
  # even when it holds nothing yet -- a live session IS empty for the instant
  # between Journal.open and its header. But an unbounded wait with no output
  # and no exit is indistinguishable from a hang, and the reviewer's probe sat
  # through 500+ polls in silence. Saying so costs one line and turns it into a
  # deliberate wait.
  describe "an explicit --session naming a file with no records yet" do
    it "says it is waiting, naming the file, before the first poll" do
      path = File.join(paths.sessions_dir, "20260723T000000-1.ndjson")
      File.write(path, "")
      polls = 0
      sleeper = lambda do |_seconds|
        polls += 1
        raise "polled without ever saying why" if output.string.empty?

        append_journal(path, [closed_record])
      end

      described_class.new(selector:, path:, sink: output, paths:, sleeper:).run

      expect(output.string).to include("waiting for records", path)
      expect(polls).to eq(1)
    end

    it "stays silent about waiting for a file that already has records" do
      path = write_journal(opening_records + traffic_records + [closed_record])

      described_class.new(selector:, path:, sink: output, paths:).run

      expect(output.string).not_to include("waiting for records")
    end
  end

  # A live chat's header records its writer as a lease does: pid, start in
  # clock ticks since boot, and host. A session killed before it could write
  # session_closed leaves nothing else that would ever end the tail.
  describe "a session whose writer is gone without closing it" do
    let(:never_poll) { ->(_seconds) { raise "watch polled a session whose writer is gone" } }

    def start_of(pid) = File.read("/proc/#{pid}/stat").rpartition(")").last.split.fetch(19)

    def dead_pid = Process.spawn("true").tap { |pid| Process.wait(pid) }

    def writer(pid, start) = { "writer" => { "pid" => pid, "start" => start, "host" => Socket.gethostname } }

    def opened_by(fields) = [header_record.merge(fields), *opening_records.drop(1)]

    it "renders what the writer left, says it ended without closing the session, and exits 1" do
      path = write_journal(opened_by(writer(dead_pid, start_of(Process.pid))) + traffic_records)

      status = described_class.new(selector:, path:, sink: output, paths:, sleeper: never_poll).run

      expect(status).to eq(1)
      expect(output.string).to include("S found 3 papers")
      expect(output.string).to include("ended without closing the session", File.basename(path))
    end

    it "reads a pid now held by a later process as the writer gone" do
      path = write_journal(opened_by(writer(Process.pid, "1")))

      expect(described_class.new(selector:, path:, sink: output, paths:, sleeper: never_poll).run).to eq(1)
    end

    it "still says no spawn matched, beside the writer's end" do
      path = write_journal(opened_by(writer(dead_pid, "1")))

      described_class.new(selector: "beef", path:, sink: output, paths:, sleeper: never_poll).run

      expect(output.string).to include("ended without closing the session", 'no spawn matched selector "beef"')
    end

    # The writer can land its last records and exit between the read that hit
    # the end of the file and the question whether it still runs.
    it "reads what the writer landed before it exited, once it is found gone" do
      path = write_journal(opened_by(writer(Process.pid, start_of(Process.pid))))
      probe = instance_double(Lain::Liveness::Probe)
      allow(probe).to receive(:of) do
        append_journal(path, traffic_records)
        :dead
      end

      status = described_class.new(selector:, path:, sink: output, paths:, probe:, sleeper: never_poll).run

      expect([status, output.string]).to match([1, a_string_including("S found 3 papers")])
    end
  end

  # bench record writes through the chat's Scribe, so its header names the
  # process that wrote it and a watch can ask after that process.
  describe "a session bench record wrote and never closed" do
    it "asks after the writer its header names, and exits 1 once that writer is gone" do
      path = Lain::Bench::CLI::RunRecorder.new(
        provider: Lain::Provider::Mock.new(responses: [text_response("325-650 mg q4h")]),
        context:, attribution: Lain::Telemetry::SlotFills.new(digests: {}, fills: {}), prompts: ["dosing?"],
        profile: SessionSections.complete.profile
      ).record(File.join(paths.sessions_dir, "20260723T000000-1.ndjson"))
      File.write(path, File.readlines(path).reject { |line| line.include?('"type":"session_closed"') }.join)
      probe = instance_double(Lain::Liveness::Probe)
      allow(probe).to receive(:of).with(Process.pid, started_at: anything).and_return(:dead)

      status = described_class.new(selector:, path:, sink: output, paths:, probe:,
                                   sleeper: ->(_seconds) { raise "watch polled a session whose writer is gone" }).run

      expect(status).to eq(1)
      expect(output.string).to include("ended without closing the session")
    end
  end

  describe "a session whose writer may still be writing it" do
    def start_of(pid) = File.read("/proc/#{pid}/stat").rpartition(")").last.split.fetch(19)

    def writer(pid, start) = { "writer" => { "pid" => pid, "start" => start, "host" => Socket.gethostname } }

    # Appends the closer on the third poll, so a watch that concluded early
    # returns before it and one that waited returns 0.
    def watch_until_closed(path, **)
      polls = 0
      sleeper = lambda do |_seconds|
        polls += 1
        append_journal(path, [closed_record]) if polls == 3
      end
      [described_class.new(selector:, path:, sink: output, paths:, sleeper:, **).run, polls]
    end

    it "keeps tailing while the writer its header records is live" do
      path = write_journal([header_record.merge(writer(Process.pid, start_of(Process.pid))),
                            *opening_records.drop(1)])

      expect(watch_until_closed(path)).to eq([0, 3])
    end

    # The system clock stepping forward moves nothing a start in clock ticks is
    # compared against, so a live writer stays live however far it steps.
    it "keeps tailing a live writer after the wall clock steps forward by hours" do
      in_tmpdir(prefix: "lain-proc") do |proc_root|
        FileUtils.mkdir_p(File.join(proc_root, Process.pid.to_s))
        # Read and written rather than copied: a procfs file reports its size as zero.
        File.write(File.join(proc_root, Process.pid.to_s, "stat"), File.read("/proc/#{Process.pid}/stat"))
        stepped = File.read("/proc/stat").sub(/^btime (\d+)$/) { "btime #{Integer(Regexp.last_match(1)) + (3 * 3600)}" }
        File.write(File.join(proc_root, "stat"), stepped)
        name = "#{Time.now.utc.strftime("%Y%m%dT%H%M%S")}-#{Process.pid}.ndjson"
        path = write_journal([header_record.merge(writer(Process.pid, start_of(Process.pid)))] +
                             opening_records.drop(1), name:)

        expect(watch_until_closed(path, probe: Lain::Liveness::Probe.new(proc_root:))).to eq([0, 3])
      end
    end

    # A header written before writers were recorded says nothing about its
    # writer, whatever pid its file's name carries.
    it "keeps tailing a session whose header records no writer" do
      gone = Process.spawn("true").tap { |pid| Process.wait(pid) }
      path = write_journal(opening_records, name: "#{Time.now.utc.strftime("%Y%m%dT%H%M%S")}-#{gone}.ndjson")

      expect(watch_until_closed(path)).to eq([0, 3])
    end

    it "keeps waiting on an empty file, which has no header to name a writer yet" do
      path = File.join(paths.sessions_dir, "20260723T000000-1.ndjson")
      File.write(path, "")

      expect(watch_until_closed(path).last).to eq(3)
    end
  end

  describe "the newest session across the root's directory and the working directory's" do
    around do |example|
      @root = File.join(File.realpath(@state_home), "project")
      @sub = File.join(@root, "sub")
      FileUtils.mkdir_p([File.join(@root, ".lain"), @sub])
      with_env("HOME" => File.realpath(@state_home)) { example.run }
    end

    def closed_session
      (opening_records + traffic_records + [closed_record]).map { |record| "#{JSON.generate(record)}\n" }.join
    end

    def tail_from_subdirectory
      Dir.chdir(@sub) do
        watch = described_class.new(selector:, sink: output, paths:, sleeper: ->(_seconds) { raise "polled" })
        watch.run
      end
    end

    it "tails a session filed under the root when run from a subdirectory" do
      root_dir = paths.sessions_dir(project: paths.project_hash(@root))
      File.write(File.join(root_dir, "20260723T000000-1.ndjson"), closed_session)

      expect(tail_from_subdirectory).to eq(0)
    end
  end

  describe "reporting the watched child to herdr" do
    let(:child) { "blake3:3f2a#{"b" * 60}" }
    let(:sibling) { "blake3:7e1c#{"d" * 60}" }
    let(:herdr_dir) { @herdr_dir ||= File.realpath(Dir.mktmpdir("watch-herdr")) }
    let(:calls_path) { File.join(herdr_dir, "calls") }
    let(:session) { File.join(herdr_dir, "child.ndjson") }
    let(:herdr_env) do
      { "HERDR_ENV" => "1", "HERDR_PANE_ID" => "w1:p9", "HERDR_BIN_PATH" => stub_herdr,
        "HERDR_SOCKET_PATH" => File.join(herdr_dir, "herdr.sock") }
    end

    after { FileUtils.remove_entry(@herdr_dir) if @herdr_dir }

    def stub_herdr
      path = File.join(herdr_dir, "herdr")
      File.write(path, <<~SH, perm: 0o755)
        #!/bin/sh
        printf '%s\\037' "$@" >> #{calls_path.shellescape}
        printf '\\n' >> #{calls_path.shellescape}
        if [ "$1" = agent ]; then echo '{"error":{"code":"agent_not_found"}}' >&2; exit 1; fi
        exit 0
      SH
      path
    end

    def calls
      return [] unless File.exist?(calls_path)

      File.readlines(calls_path, chomp: true).map { |line| line.split("\x1f") }
    end

    def reports = calls.select { _1.first(2) == %w[pane report-agent] }

    def flag(call, name) = call.index(name)&.then { call[_1 + 1] }

    def spawn_of(digest, **payload)
      Lain::Telemetry::Message.new(
        digest:, kind: :spawn, from: parent_correlation, to: nil,
        payload: { "prefix" => "worker", "posture" => "trusted", "only" => nil, "role" => "dev",
                   "spawned_from" => parent_chain.head_digest, "lifecycle" => "launched" }
                   .merge(payload.stringify_keys),
        causal_parents: [parent_chain.head_digest], correlation: parent_correlation
      ).to_journal
    end

    def blocked_on_bash(spawn, id)
      subject = { "type" => "call", "tool_use_id" => id, "tool" => "bash", "requester" => "dev" }
      Lain::Telemetry::Park.new(park_id: "park-#{id}", kind: "approval", summary: "bash: make", subject:, spawn:)
                           .to_journal
    end

    def main_request
      Lain::Telemetry::RequestSent.new(digest: "blake3:#{"e" * 64}", payload: {}, stream: true, extra: {},
                                       prefix_digests: nil, prefix_chain_version: nil, requester: nil).to_journal
    end

    def decided(id)
      Lain::Telemetry::Answer.new(park_id: "park-#{id}", verdict: "approve", surface: "line_editor",
                                  answered_by: "human", latency: 0.0, scope: "project").to_journal
    end

    def child_done
      message_record(digest: "blake3:9#{child[8..]}", from: child, to: parent_correlation, text: "done",
                     causal_parents: [child], lifecycle: "stopped")
    end

    # A sibling blocks and the main chat works around the watched child, whose own states are the only ones told.
    def child_session(spawn: dev_spawn)
      [header_record, main_request, spawn, spawn_of(sibling), blocked_on_bash(sibling, "call_9"),
       blocked_on_bash(child, "call_1"), decided("call_1"), child_done, decided("call_9"), closed_record]
    end

    def dev_spawn = spawn_of(child)

    def append_session(spawn: dev_spawn)
      File.write(session, child_session(spawn:).map { "#{JSON.generate(_1)}\n" }.join)
    end

    def watch_with(env, notes: output, spawn: dev_spawn)
      append_session(spawn:)
      described_class.new(selector: "3f2a", path: session, sink: notes, paths:, env:).run
    end

    it "reports the child under its own name, working, blocked, working, idle, with no resume command" do
      expect(watch_with(herdr_env)).to eq(0)

      expect(reports.map { flag(_1, "--state") }).to eq(%w[working blocked working idle])
      expect(reports.map { [flag(_1, "--source"), flag(_1, "--agent")] }.uniq).to eq([%w[lain lain-dev-3f2a]])
      expect(reports.map { _1.include?("--") }).to all(be(false))
    end

    it "labels the pane with the child's role and what it waits on, and sends no message" do
      watch_with(herdr_env)

      metadata = calls.select { _1.first(2) == %w[pane report-metadata] }
      expect([metadata.map { flag(_1, "--display-agent") }.uniq, metadata.filter_map { flag(_1, "--state-label") },
              reports.map { flag(_1, "--message") }.uniq]).to eq([%w[dev], ["blocked=approve bash"], [nil]])
    end

    it "releases the pane when the watch ends" do
      watch_with(herdr_env)

      releases = calls.select { _1.first(2) == %w[pane release-agent] }
      expect(releases.map { _1[2] }).to eq(["w1:p9"])
      expect(flag(releases.first, "--agent")).to eq("lain-dev-3f2a")
    end

    it "spawns no herdr process in a tmux window, nor asks tmux anything" do
      tmux_log = File.join(herdr_dir, "tmux.log")
      File.write(File.join(herdr_dir, "tmux"), "#!/bin/sh\necho called >> #{tmux_log.shellescape}\n", perm: 0o755)
      path = "#{herdr_dir}:#{ENV.fetch("PATH")}"

      with_env("PATH" => path) do
        expect(watch_with(herdr_env.merge("TMUX" => "/tmp/tmux-1/default,1,0", "TMUX_PANE" => "%3"))).to eq(0)
      end

      expect([calls, File.exist?(tmux_log)]).to eq([[], false])
    end

    it "names a child with no role by its prefix label, and one with neither by a fixed word" do
      watch_with(herdr_env, spawn: spawn_of(child, role: nil))
      expect(reports.map { flag(_1, "--agent") }.uniq).to eq(["lain-worker-3f2a"])

      File.delete(calls_path)
      watch_with(herdr_env, spawn: spawn_of(child, role: nil, prefix: nil))
      expect(reports.map { flag(_1, "--agent") }.uniq).to eq(["lain-child-3f2a"])
    end

    it "spawns no herdr process outside herdr" do
      expect(watch_with({})).to eq(0)

      expect(calls).to be_empty
    end

    it "says on the watch's own output when herdr cannot be told" do
      env = herdr_env.merge("HERDR_BIN_PATH" => File.join(herdr_dir, "missing"))

      expect(watch_with(env)).to eq(0)
      expect(output.string).to match(/herdr: reporting to pane w1:p9 failed|herdr did not answer/)
    end

    it "reports from a real lain watch process over a real session file", :seam do
      append_session
      log = File.join(herdr_dir, "watch.log")
      env = herdr_env.merge("TMUX" => nil, "TMUX_PANE" => nil, "XDG_STATE_HOME" => @state_home)
      exe = File.expand_path("../../../exe/lain", __dir__)
      pid = Process.spawn(env, RbConfig.ruby, exe, "watch", "3f2a", "--session", session,
                          chdir: herdr_dir, in: File::NULL, %i[out err] => log)
      _, status = Process.wait2(pid)

      expect(status).to be_success, File.read(log)
      expect(reports.map { flag(_1, "--state") }).to eq(%w[working blocked working idle]), File.read(log)
      expect(calls.count { _1.first(2) == %w[pane release-agent] }).to eq(1)
    end
  end
end
