# frozen_string_literal: true

# Arrived here from spec/lain/friction_spec.rb, which held this alongside
# Lain::Friction::Report's own examples before the mirror-path split
# (CLAUDE.md's "one spec file per code file").
RSpec.describe Lain::CLI::Friction do
  subject(:cli) { described_class.new(paths:) }

  let(:tmpdir) { Dir.mktmpdir }
  let(:sessions_dir) { File.join(tmpdir, "sessions").tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:paths) { instance_double(Lain::Paths, filing_dir: sessions_dir) }

  before do
    fixture_path = File.join(__dir__, "..", "..", "fixtures", "friction", "clean.ndjson")
    FileUtils.cp(fixture_path, File.join(sessions_dir, "20260721T000000-1.ndjson"))
  end

  after { FileUtils.remove_entry(tmpdir) }

  it "resolves a bare filename under this project's session dir and renders the report" do
    expect(cli.report("20260721T000000-1.ndjson")).to include("no friction found")
  end

  it "resolves a filename missing its .ndjson suffix" do
    expect(cli.report("20260721T000000-1")).to include("no friction found")
  end

  it "resolves an explicit path directly" do
    explicit = File.join(sessions_dir, "20260721T000000-1.ndjson")

    expect(cli.report(explicit)).to include("no friction found")
  end

  it "names the cause of each cache rebill in a session file" do
    sent = lambda do |digest, system|
      { "type" => "request_sent", "digest" => "blake3:req", "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION,
        "payload" => { "model" => "claude-opus-4-8", "tools" => [], "system" => system },
        "prefix_digests" => [[0, digest]] }
    end
    paid = { "type" => "turn_usage", "digest" => "blake3:turn", "model" => "claude-opus-4-8",
             "usage" => { "input_tokens" => 1, "output_tokens" => 1,
                          "cache_creation_input_tokens" => 900, "cache_read_input_tokens" => 0 } }
    lines = [sent.call("a", "s"), paid, sent.call("b", "t"), paid].map { |record| JSON.generate(record) }
    File.write(File.join(sessions_dir, "broken.ndjson"), "#{lines.join("\n")}\n")

    expect(cli.report("broken")).to include("system changed 1")
  end

  describe "a session whose second request broke the prefix" do
    let(:fixture) { File.join(__dir__, "..", "..", "fixtures", "sessions", "variance", "one.ndjson") }
    let(:user_turn) { "blake3:e99b1c7c69cdf4d948a30965dd21599f068a3cb14e12fbd2b9c15fc4e3644165" }
    let(:first_reply) { "blake3:765203f546d1ff3da23e23276c926b714b97d3c627ffe13ab239e0119cf89f65" }
    let(:final_reply) { "blake3:43dc5b323e09e9fb7f4c506177dbc22a828f73e2933cdb2d47fd8cedc1c65c41" }

    # The fixture's requests share no chain position, so the copy gives them one that differs and
    # a second payment that bought cache, which is what makes the break a rebill.
    def write_session(name, earlier:, later:)
      records = File.foreach(fixture).map { |line| JSON.parse(line) }
      anchor_requests(records, [earlier, later])
      records.reverse.find { |record| record["type"] == "turn_usage" }["usage"]["cache_creation_input_tokens"] = 500
      File.write(File.join(sessions_dir, "#{name}.ndjson"), records.map { |record| JSON.generate(record) }.join("\n"))
    end

    def anchor_requests(records, anchors)
      requests = records.select { |record| record["type"] == "request_sent" }
      requests.zip(%w[a b], anchors).each do |record, tag, anchor|
        record.merge!("prefix_digests" => [[0, "blake3:#{tag}"]], "stands_on" => anchor)
      end
    end

    it "reads a history that only grew as a changed render" do
      write_session("grew", earlier: user_turn, later: first_reply)

      expect(cli.report("grew")).to include("the render changed (compaction, recall or workspace) 1")
    end

    it "names where a rewound session went back to" do
      write_session("rewound", earlier: final_reply, later: user_turn)

      expect(cli.report("rewound")).to include("rewound to #{Lain::Canonical.abbreviate(user_turn)}, turn 1")
    end

    it "still reports a session file the loader cannot rebuild, reading the break as an edit" do
      write_session("damaged", earlier: user_turn, later: first_reply)
      path = File.join(sessions_dir, "damaged.ndjson")
      damaged = File.readlines(path).map do |line|
        line.include?('"type":"turn",') ? line.sub("aspirin dosing", "aspirin dosage") : line
      end
      File.write(path, damaged.join)

      expect(cli.report("damaged")).to include("earlier messages edited 1")
    end
  end

  it "lists a claim the session's calls do not back" do
    claims = File.join(__dir__, "..", "..", "fixtures", "friction", "claims", "false_tests.ndjson")
    FileUtils.cp(claims, File.join(sessions_dir, "claims.ndjson"))

    expect(cli.report("claims")).to include("unbacked_claim at d-claim: ran the tests")
  end

  # The ONE session-resolution refusal, shared with `lain consolidate` and
  # `lain improve` ({CLI::SessionFile}) -- this class no longer owns a copy, so
  # a rescuer naming the type catches all three surfaces.
  it "raises SessionFile::SessionNotFound, naming what it looked at, for an unresolvable selector" do
    expect { cli.report("does-not-exist") }
      .to raise_error(Lain::CLI::SessionFile::SessionNotFound, /does-not-exist/)
  end

  # Lineage-bearing sessions, recorded by a real Scribe: friction reads their
  # child work from the file, and refuses only real damage, naming the file.
  describe "a session that spawned subagents" do
    def boom_session(**options)
      RecordedSpawnSession.new(
        tools: [BoomTool.new], child_tools: [BoomTool.new],
        parent_responses: [tool_response(["tu_b1", "boom", {}], ["tu_s", "subagent", { "prompt" => "try boom" }]),
                           text_response("parent done")],
        child_responses: [tool_response(["tu_c1", "boom", {}]), text_response("child gave up")], **options
      )
    end

    it "reports a child's repeat of a failing call in a resumed session that spawned" do
      prior = RecordedSpawnSession.new(parent_responses: [text_response("hello")], child_responses: []).run
      prior.write(File.join(sessions_dir, "prior.ndjson"))
      boom_session(resuming: [prior, "prior.ndjson"]).run("again").write(File.join(sessions_dir, "resumed.ndjson"))

      expect(cli.report("resumed")).to include("1 friction signal(s)", "rephrase_loop")
    end

    it "reports on a live session whose child is still running" do
      session = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_a", "subagent", { "prompt" => "first" }]),
                           tool_response(["tu_b", "subagent", { "prompt" => "second" }]), text_response("done")],
        child_responses: [text_response("first done"), tool_response(["tu_snap", "snapshot", {}]),
                          text_response("second done")]
      ).run
      File.write(File.join(sessions_dir, "live.ndjson"), session.snapshots.first)

      expect(cli.report("live")).to include("friction")
    end

    it "refuses a closed session with a torn child_turn line, naming the file" do
      lines = boom_session.run.lines
      torn = lines.index { |line| JSON.parse(line)["type"] == Lain::SessionRecord::CHILD_TURN_TYPE }
      lines[torn] = "#{lines[torn][0, 40]}\n"
      path = File.join(sessions_dir, "torn.ndjson")
      File.write(path, lines.join)

      expect { cli.report("torn") }.to raise_error(Lain::Error, /#{Regexp.escape(path)}: /)
    end
  end
end
