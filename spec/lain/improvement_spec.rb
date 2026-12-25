# frozen_string_literal: true

require "json"

RSpec.describe Lain::Improvement do
  def improvement(**overrides)
    described_class.new(
      note: "the judge times out on slow bash tools, so give it longer",
      kind: "config",
      target: "project",
      change: "approval judge_timeout: 60",
      signal: "rephrase_loop:bash",
      evidence_digests: %w[deadbeef],
      project_hash: "abc123def456",
      session: "sess-1",
      **overrides
    )
  end

  describe "construction" do
    it "carries note, kind, target, change, signal, evidence_digests, project_hash, session, and at" do
      record = improvement(evidence_digests: %w[deadbeef cafebabe])

      expect(record.note).to eq("the judge times out on slow bash tools, so give it longer")
      expect(record.kind).to eq("config")
      expect(record.target).to eq("project")
      expect(record.change).to eq("approval judge_timeout: 60")
      expect(record.signal).to eq("rephrase_loop:bash")
      expect(record.evidence_digests).to eq(%w[deadbeef cafebabe])
      expect(record.project_hash).to eq("abc123def456")
      expect(record.session).to eq("sess-1")
      expect(record.at).to be_a(String)
    end

    it "is deeply immutable, hence Ractor-shareable without make_shareable" do
      expect(improvement(evidence_digests: %w[deadbeef cafebabe])).to be_deeply_frozen
    end

    it "offers the kinds a lain user can act on" do
      expect(described_class::KINDS).to eq(%w[config slot skill])
    end

    it "rejects a kind outside the closed vocabulary" do
      expect { improvement(kind: "vibes") }.to raise_error(ArgumentError, /kind/)
    end

    where(:kind) { [["slot"], ["skill"]] }
    with_them do
      it "accepts a note of this kind with no target and no change" do
        expect(improvement(kind:, target: nil, change: nil).kind).to eq(kind)
      end
    end

    it "rejects a config note with no target" do
      expect { improvement(target: nil) }.to raise_error(ArgumentError, /target/)
    end

    it "rejects a target other than the user or the project file" do
      expect { improvement(target: "system") }.to raise_error(ArgumentError, /target/)
    end

    it "rejects a config note with no change" do
      expect { improvement(change: nil) }.to raise_error(ArgumentError, /change/)
    end

    it "accepts a signal named by its kind alone" do
      expect(improvement(signal: "cache_rewrites").signal).to eq("cache_rewrites")
    end

    it "rejects a signal whose kind the friction report never raises" do
      expect { improvement(signal: "vibes:bash") }.to raise_error(ArgumentError, /signal/)
    end

    it "rejects a signal written with a colon and no subject" do
      expect { improvement(signal: "rephrase_loop:") }.to raise_error(ArgumentError, /signal/)
    end

    it "accepts a subject-bearing kind named alone" do
      expect(improvement(signal: "rephrase_loop").signal).to eq("rephrase_loop")
    end

    it "rejects a blank signal" do
      expect { improvement(signal: "") }.to raise_error(ArgumentError, /signal/)
    end

    it "rejects a note with no evidence digests" do
      expect { improvement(evidence_digests: []) }.to raise_error(ArgumentError, /evidence_digests/)
    end

    it "rejects a blank note" do
      expect { improvement(note: "") }.to raise_error(ArgumentError, /note/)
    end

    it "rejects a nil project_hash" do
      expect { improvement(project_hash: nil) }.to raise_error(ArgumentError, /project_hash/)
    end

    it "rejects a nil session" do
      expect { improvement(session: nil) }.to raise_error(ArgumentError, /session/)
    end

    it "rejects a note over 600 bytes" do
      expect { improvement(note: "a" * 601) }.to raise_error(ArgumentError, /note/)
    end

    it "accepts a note of exactly 600 bytes" do
      expect(improvement(note: "a" * 600).note.bytesize).to eq(600)
    end

    it "raises loudly, rather than writing a torn line, when evidence_digests alone would blow the line budget" do
      huge_digests = Array.new(200) { "a" * 64 }
      expect { improvement(evidence_digests: huge_digests) }.to raise_error(ArgumentError, /budget/)
    end
  end

  describe "#id" do
    it "digests the kind, the target, the project and the change for a project-file change" do
      expect(improvement.id)
        .to eq(Lain::Canonical.digest(["config", "project", "abc123def456", "approval judge_timeout: 60"]))
    end

    it "differs for the same project-file change from another project" do
      expect(improvement(project_hash: "0123456789ab").id).not_to eq(improvement.id)
    end

    it "is the same for the same user-file change from any project, since every project reads that file" do
      expect(improvement(target: "user", project_hash: "0123456789ab").id).to eq(improvement(target: "user").id)
    end

    it "is the same for the same change whatever the note, session or evidence" do
      other = improvement(note: "a different reason", session: "sess-2", evidence_digests: %w[cafebabe])

      expect(other.id).to eq(improvement.id)
    end

    it "differs when the same change lands in the other file" do
      expect(improvement(target: "user").id).not_to eq(improvement.id)
    end

    it "digests the note for a note with no change" do
      slot = improvement(kind: "slot", target: nil, change: nil)

      expect(slot.id).to eq(Lain::Canonical.digest(["slot", nil, slot.note]))
    end
  end

  describe "#line" do
    it "is one JSON object per line, newline-terminated, tagged type: improvement" do
      record = improvement
      line = record.line

      expect(line).to end_with("\n")
      expect(line.count("\n")).to eq(1)

      parsed = JSON.parse(line)
      expect(parsed).to include(
        "type" => "improvement",
        "id" => record.id,
        "note" => record.note,
        "kind" => "config",
        "target" => "project",
        "change" => "approval judge_timeout: 60",
        "signal" => "rephrase_loop:bash",
        "evidence_digests" => ["deadbeef"],
        "project_hash" => "abc123def456",
        "session" => "sess-1"
      )
      expect(parsed["at"]).to be_a(String)
    end
  end
end

RSpec.describe "Lain::Improvement::Status" do
  def status(**overrides) = Lain::Improvement::Status.new(id: "blake3:abc", status: "accepted", **overrides)

  it "is one improvement_status line naming the note's id and what the human decided" do
    parsed = JSON.parse(status.line)

    expect(parsed).to include("type" => "improvement_status", "id" => "blake3:abc", "status" => "accepted")
    expect(parsed["at"]).to be_a(String)
  end

  it "accepts dismissed" do
    expect(status(status: "dismissed").status).to eq("dismissed")
  end

  it "rejects a status other than accepted or dismissed" do
    expect { status(status: "maybe") }.to raise_error(ArgumentError, /status/)
  end

  it "rejects a blank id" do
    expect { status(id: "") }.to raise_error(ArgumentError, /id/)
  end

  it "is deeply immutable" do
    expect(status).to be_deeply_frozen
  end

  it "journals as improvement_status, never as an improvement a reader would list" do
    expect(status.to_journal.fetch("type")).to eq("improvement_status")
  end
end

RSpec.describe Lain::Improvement::Sink do
  subject(:sink) { described_class.new(paths:, session: "sess-1") }

  let(:tmp) { Dir.mktmpdir }
  let(:paths) { Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => tmp }) }
  let(:path) { File.join(tmp, "lain", "improvements.ndjson") }

  after { FileUtils.remove_entry(tmp) }

  def note(**overrides)
    sink.append(note: "first note", kind: "slot", signal: "cache_rewrites", evidence_digests: %w[deadbeef],
                **overrides)
  end

  def config_note(into, **overrides)
    into.append(note: "the judge needs longer", kind: "config", target: "project",
                change: "approval judge_timeout: 60", signal: "rephrase_loop:bash",
                evidence_digests: %w[deadbeef], **overrides)
  end

  describe "#appended" do
    it "counts only the appends that completed" do
      note
      expect { note(note: "") }.to raise_error(ArgumentError)
      note(note: "second note", kind: "skill")

      expect(sink.appended).to eq(2)
    end

    it "does not count a repeated note" do
      expect(note(note: "same")).not_to be_nil
      expect(note(note: "same")).to be_nil
      expect(sink.appended).to eq(1)
    end

    it "raises again on a retry of an oversize note instead of calling it recorded" do
      oversize = "a" * (Lain::Improvement::NOTE_MAX_BYTES + 1)
      2.times { expect { note(note: oversize) }.to raise_error(ArgumentError) }
    end

    it "stores a retry after a failed write" do
      calls = 0
      allow(File).to receive(:open).and_wrap_original do |original, *args, &block|
        calls += 1
        raise IOError, "disk gone" if calls == 1

        original.call(*args, &block)
      end

      expect { note(note: "again") }.to raise_error(IOError)
      expect(note(note: "again")).not_to be_nil
      expect(sink.appended).to eq(1)
    end

    it "starts at zero" do
      expect(sink.appended).to eq(0)
    end
  end

  describe "an improvement lands durably under XDG state" do
    it "appends one NDJSON line under <XDG_STATE_HOME>/lain/improvements.ndjson carrying project_hash and session" do
      record = config_note(sink)

      expect(File.exist?(path)).to be(true)

      lines = File.readlines(path, chomp: true)
      expect(lines.size).to eq(1)

      parsed = JSON.parse(lines.first)
      expect(parsed["id"]).to eq(record.id)
      expect(parsed["project_hash"]).to eq(paths.project_hash)
      expect(parsed["session"]).to eq("sess-1")
      expect(parsed["note"]).to eq(record.note)
      expect(parsed["evidence_digests"]).to eq(%w[deadbeef])
    end

    it "appends a second call as a second line, never truncating the first" do
      note
      note(note: "second note", kind: "skill")

      lines = File.readlines(path, chomp: true)

      expect(lines.size).to eq(2)
      expect(JSON.parse(lines[0])["note"]).to eq("first note")
      expect(JSON.parse(lines[1])["note"]).to eq("second note")
    end
  end

  describe "a repeat across passes" do
    it "stores the same kind, target and change once, though 2 passes over 2 sessions wrote it" do
      config_note(described_class.new(paths:, session: "sess-1"))
      repeat = config_note(described_class.new(paths:, session: "sess-2"), note: "said again, in other words")

      records = File.readlines(path).map { |line| JSON.parse(line) }
      expect(repeat).to be_nil
      expect(records.size).to eq(1)
      expect(records.first["session"]).to eq("sess-1")
    end

    it "stores the same change again when it targets the other file" do
      config_note(described_class.new(paths:, session: "sess-1"))
      config_note(described_class.new(paths:, session: "sess-2"), target: "user")

      expect(File.readlines(path).size).to eq(2)
    end

    it "stores the same project-file change once per project" do
      config_note(described_class.new(paths:, session: "sess-1", project_hash: "aaaaaaaaaaaa"))
      config_note(described_class.new(paths:, session: "sess-2", project_hash: "bbbbbbbbbbbb"))

      expect(File.readlines(path).size).to eq(2)
    end

    it "does not count a status record carrying the id as the note itself" do
      id = Lain::Improvement.new(note: "the judge needs longer", kind: "config", target: "project",
                                 change: "approval judge_timeout: 60", signal: "rephrase_loop:bash",
                                 evidence_digests: %w[deadbeef], project_hash: paths.project_hash,
                                 session: "sess-1").id
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, Lain::Improvement::Status.new(id:, status: "dismissed").line)

      expect(config_note(sink)).not_to be_nil
      expect(File.readlines(path).size).to eq(2)
    end

    it "reads past a torn line and a foreign record to find an earlier id" do
      config_note(sink)
      File.write(path, "[1,2,3]\n{\"type\":\"improvement_status\",\"id\":\"x\"}\n{\"type\":\"impro", mode: "a")
      File.write(path, "\n", mode: "a")

      expect(config_note(described_class.new(paths:, session: "sess-2"))).to be_nil
    end
  end

  it "defaults project_hash to the injected Paths' own project_hash" do
    note

    expect(JSON.parse(File.readlines(path).first)["project_hash"]).to eq(paths.project_hash)
  end

  it "accepts an explicit project_hash override" do
    overridden = described_class.new(paths:, session: "sess-1", project_hash: "otherproj00")
    overridden.append(note: "n", kind: "skill", signal: "unbacked_claim", evidence_digests: %w[deadbeef])

    expect(JSON.parse(File.readlines(path).first)["project_hash"]).to eq("otherproj00")
  end

  describe "the line-atomicity budget boundary" do
    # Pads evidence_digests with one string to make a record's #line
    # serialize to an EXACT target byte size -- measured off a same-shaped
    # probe record rather than hand-counted, so this proof survives any
    # future change to JSON key order, spacing, or escaping. `project_hash`/
    # `session` match what `sink` itself attaches, so the measured probe and
    # the record actually appended are the same shape end to end.
    #
    # Replacing a one-element array of an empty string ("[\"\"]") with one of L
    # plain (unescaped) ASCII characters adds exactly L bytes -- solving for L
    # given a target line size.
    def digest_padded_to(target_bytes)
      probe = Lain::Improvement.new(note: "boundary probe", kind: "slot", signal: "cache_rewrites",
                                    project_hash: paths.project_hash, session: "sess-1", evidence_digests: [""])
      padding = target_bytes - probe.line.bytesize
      if padding.negative?
        raise "target #{target_bytes} too small for this record's fixed overhead (#{probe.line.bytesize})"
      end

      "a" * padding
    end

    it "accepts and appends a record that serializes to exactly LINE_MAX_BYTES" do
      record = note(note: "boundary probe", evidence_digests: [digest_padded_to(Lain::Improvement::LINE_MAX_BYTES)])

      expect(record.line.bytesize).to eq(Lain::Improvement::LINE_MAX_BYTES)
      expect(File.readlines(path).size).to eq(1)
    end

    it "raises the line-budget error one byte over LINE_MAX_BYTES, before any write is attempted" do
      digest = digest_padded_to(Lain::Improvement::LINE_MAX_BYTES + 1)

      expect { note(note: "boundary probe", evidence_digests: [digest]) }
        .to raise_error(ArgumentError, /#{Lain::Improvement::LINE_MAX_BYTES}-byte line budget/o)

      expect(File.exist?(path)).to be(false)
    end
  end
end

RSpec.describe Lain::Tools::ImprovementWrite do
  subject(:tool) { described_class.new(sink:) }

  let(:tmp) { Dir.mktmpdir }
  let(:paths) { Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => tmp }) }
  let(:sink) { Lain::Improvement::Sink.new(paths:, session: "sess-1") }
  let(:path) { File.join(tmp, "lain", "improvements.ndjson") }

  after { FileUtils.remove_entry(tmp) }

  it "is not gated by approval and is tier 1 (no subprocess involved)" do
    expect(tool.requires_approval?).to be(false)
  end

  it "requires note, kind, signal and evidence_digests, and takes target and change for a config note" do
    schema = tool.input_schema
    expect(schema["properties"].keys).to eq(%w[note kind target change signal evidence_digests])
    expect(schema["required"]).to eq(%w[note kind signal evidence_digests])
  end

  it "advertises the closed kind vocabulary in its schema" do
    expect(tool.input_schema["properties"]["kind"]["enum"]).to match_array(Lain::Improvement::KINDS)
  end

  it "describes notes on the user's own lain setup, not on lain itself" do
    text = [tool.description, *tool.input_schema["properties"].values.map { |field| field["description"] }].join(" ")

    expect(text).not_to include("maintainers")
  end

  describe "an improvement lands durably under XDG state" do
    it "appends one NDJSON line under XDG_STATE_HOME/lain/improvements.ndjson carrying project_hash and session" do
      result = tool.call(note: "slow suites need a longer judge", kind: "slot", signal: "tool_steering:bash",
                         evidence_digests: "deadbeef, cafebabe")

      expect(result.is_error).to be(false)

      lines = File.readlines(path, chomp: true)
      expect(lines.size).to eq(1)

      parsed = JSON.parse(lines.first)
      expect(parsed["project_hash"]).to eq(paths.project_hash)
      expect(parsed["session"]).to eq("sess-1")
      expect(parsed["kind"]).to eq("slot")
      expect(parsed["evidence_digests"]).to eq(%w[deadbeef cafebabe])
    end
  end

  describe "input rejection" do
    it "raises Tool::InvalidInput on a blank note, before #perform ever runs" do
      expect { tool.call(note: "   ", kind: "slot", signal: "cache_rewrites", evidence_digests: "deadbeef") }
        .to raise_error(Lain::Tool::InvalidInput)
      expect(File.exist?(path)).to be(false)
    end

    it "raises Tool::InvalidInput on a kind outside the closed vocabulary" do
      expect { tool.call(note: "n", kind: "vibes", signal: "cache_rewrites", evidence_digests: "deadbeef") }
        .to raise_error(Lain::Tool::InvalidInput)
    end
  end
end
