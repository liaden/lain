# frozen_string_literal: true

RSpec.describe Lain::CLI::Improvements do
  subject(:cli) { described_class.new(paths:) }

  let(:tmp) { Dir.mktmpdir }
  let(:paths) { Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => tmp }) }
  let(:improvements_path) { File.join(tmp, "lain", "improvements.ndjson") }

  after { FileUtils.remove_entry(tmp) }

  def append(project_hash:, session: "sess-1", **overrides)
    sink = Lain::Improvement::Sink.new(paths:, session:, project_hash:)
    sink.append(note: "a note", kind: "config", target: "project", change: "approval judge_timeout: 60",
                signal: "rephrase_loop:bash", evidence_digests: %w[d-t1], **overrides)
  end

  # A record Improvement itself could never build: the sink guards every field,
  # so damage only ever arrives through the file, and only the file can stage it.
  def append_raw(**record)
    FileUtils.mkdir_p(File.dirname(improvements_path))
    line = JSON.generate({ "type" => "improvement" }.merge(record.transform_keys(&:to_s)))
    File.open(improvements_path, "a") { |file| file.write("#{line}\n") }
  end

  describe "before any dogfooding" do
    it "states no improvements are recorded yet and names the file path it looked for, when no file exists" do
      expect(File.exist?(improvements_path)).to be(false)

      expect(cli.report).to eq("no improvements recorded yet -- looked for #{improvements_path}")
    end

    it "renders the same friendly message for an empty existing file" do
      FileUtils.mkdir_p(File.dirname(improvements_path))
      FileUtils.touch(improvements_path)

      expect(cli.report).to eq("no improvements recorded yet -- looked for #{improvements_path}")
    end
  end

  describe "notes group across projects" do
    before do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "raise the bash timeout",
             evidence_digests: %w[deadbeef])
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "friction report double-counts",
             evidence_digests: %w[cafebabe])
      append_raw(project_hash: "bbbbbbbbbbbb", kind: "skill", note: "no mention of the sink in CLAUDE.md",
                 signal: "unbacked_claim", session: "sess-1", at: "2026-08-23T00:00:00.000000Z",
                 evidence_digests: [])
    end

    it "renders both projects as sections with their notes and evidence digests" do
      report = cli.report

      expect(report).to include("project aaaaaaaaaaaa:")
      expect(report).to include("project bbbbbbbbbbbb:")
      expect(report).to include("raise the bash timeout")
      expect(report).to include("evidence: deadbeef")
      expect(report).to include("friction report double-counts")
      expect(report).to include("no mention of the sink in CLAUDE.md")
      expect(report).to include("no evidence")
      expect(report).to include("[session sess-1")
    end

    it "groups a project's notes under their own kind, in the closed-vocabulary order" do
      report = cli.report
      section = report[/project aaaaaaaaaaaa:.*?(?=\nproject|\z)/m]

      expect(section.index("config:")).to be < section.index("slot:")
    end

    it "omits the other project when filtering by one project hash" do
      report = cli.report(project: "aaaaaaaaaaaa")

      expect(report).to include("project aaaaaaaaaaaa:")
      expect(report).not_to include("project bbbbbbbbbbbb:")
      expect(report).not_to include("no mention of the sink in CLAUDE.md")
    end

    it "resolves a --project value that is not a 12-hex-char hash via Paths#project_hash" do
      resolved = paths.project_hash("/some/repo")
      append(project_hash: resolved, kind: "skill", note: "needs a --project path form")

      report = cli.report(project: "/some/repo")

      expect(report).to include("needs a --project path form")
      expect(report).not_to include("raise the bash timeout")
    end

    it "filters by kind across all projects" do
      report = cli.report(kind: "skill")

      expect(report).to include("no mention of the sink in CLAUDE.md")
      expect(report).not_to include("raise the bash timeout")
      expect(report).not_to include("friction report double-counts")
    end

    it "combines --project and --kind" do
      report = cli.report(project: "aaaaaaaaaaaa", kind: "slot")

      expect(report).to include("friction report double-counts")
      expect(report).not_to include("raise the bash timeout")
      expect(report).not_to include("project bbbbbbbbbbbb:")
    end

    # NOT the empty-store message. Two projects' notes are sitting right there,
    # so "no improvements recorded yet" answers a question nobody asked and
    # reads as a store that was never written -- which is how a mistyped
    # --project passes for a clean dogfood queue.
    it "names the project when a project filter matches nothing at all" do
      report = cli.report(project: "cccccccccccc")

      expect(report).to eq("no improvements are recorded for cccccccccccc -- looked for #{improvements_path}")
    end

    # A path is not the hash it resolves to, and the operator typed the path:
    # the message says both, so it can be read without recomputing a sha256.
    it "names a path-form project as it was typed, beside the hash it resolved to" do
      report = cli.report(project: "/some/repo")

      expect(report)
        .to eq("no improvements are recorded for /some/repo (project #{paths.project_hash("/some/repo")}) " \
               "-- looked for #{improvements_path}")
    end

    it "names the count within the project scope when --kind matches nothing there, not the empty-store message" do
      report = cli.report(project: "aaaaaaaaaaaa", kind: "skill")

      expect(report).to eq("no skill improvements among 2 recorded")
    end

    it "counts records and projects in the header line" do
      expect(cli.report).to start_with("3 improvement(s) across 2 project(s):")
    end
  end

  describe "the same note written twice" do
    it "lists it once, since 2 passes can both append it before either sees the other's line" do
      append(project_hash: "aaaaaaaaaaaa", note: "raise the judge timeout")
      FileUtils.cp(improvements_path, "#{improvements_path}.one")
      File.write(improvements_path, File.read("#{improvements_path}.one"), mode: "a")

      report = cli.report

      expect(report).to start_with("1 improvement(s) across 1 project(s):")
      expect(report.scan("raise the judge timeout").size).to eq(1)
    end
  end

  describe "a note with embedded newlines" do
    it "keeps the bullet on one physical line, replacing the newlines rather than breaking the layout" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "line one\nline two\r\nline three")

      report = cli.report
      bullet_lines = report.lines.grep(/^    - /)

      expect(bullet_lines.size).to eq(1)
      expect(bullet_lines.first).to include("line one").and include("line two").and include("line three")
      expect(bullet_lines.first).not_to match(/\r/)
    end
  end

  # {Improvement::Sink} appends one whole line per record under O_APPEND, so
  # the only line a writer can be mid-way through is the one at the end of the
  # file. That one is tolerated. A damaged line with a complete record after it
  # was damaged by something else, and skipping it drops a dogfood note while
  # the report still reads as complete -- {CLI::SessionJournals}' rule, for its
  # reason.
  describe "a torn line in the improvements file" do
    def tear(text) = File.open(improvements_path, "a") { |file| file.write(text) }

    it "tolerates an unterminated last line, which is what a crash mid-append leaves" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "an intact note before the tear")
      tear(%({"type":"improvement","note":"cut off mid))

      report = cli.report

      expect(report).to include("an intact note before the tear")
      expect(report).not_to include("cut off mid")
    end

    it "refuses a damaged line a complete record follows, rather than dropping a note in silence" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "an intact note before the tear")
      tear(%({"type":"improvement","note":"cut off mid\n))
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "an intact note after the tear")

      expect { cli.report }
        .to raise_error(Lain::CLI::Improvements::UnreadableRecord, /line 2 .*#{Regexp.escape(improvements_path)}/m)
    end

    # A complete last line that is not one of our records was not interrupted
    # either: nothing was still being written when the file ended.
    it "refuses a damaged last line that carries its own newline" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "an intact note")
      tear(%({"type":"improvement","note":"cut off mid\n))

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord, /line 2/)
    end
  end

  # Damage is a line that is not JSON at all. These two are neither damage nor
  # ours, and refusing the whole cross-project queue over either would be a
  # false diagnosis on a file whose own refusal invites a human to edit it.
  describe "lines that are neither ours nor damage" do
    def raw(text) = File.open(improvements_path, "a") { |file| file.write(text) }

    it "skips a blank line, the commonest accidental edit to the file it tells operators to repair" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "a good note")
      raw("\n")
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "a note after the blank")

      expect(cli.report).to include("a good note", "a note after the blank")
    end

    it "skips a trailing blank line, where the file simply ends in two newlines" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "a good note")
      raw("\n")

      expect(cli.report).to include("a good note")
    end

    # {Journal.parse} answers nil for valid JSON that is not an object, exactly
    # as it does for damage, so the two are told apart by re-parsing. This is
    # the promise every Journal reader makes about a foreign record.
    it "filters a valid-JSON non-object line by type rather than refusing the report" do
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "a good note")
      raw("[1,2,3]\n")
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "a note after the array")

      expect(cli.report).to include("a good note", "a note after the array")
    end
  end

  describe "a --kind outside the closed vocabulary" do
    before do
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "friction report double-counts")
      append(project_hash: "aaaaaaaaaaaa", kind: "config", note: "raise the bash timeout")
    end

    it "refuses a mistyped kind, naming the valid kinds, rather than reporting an empty store" do
      expect { cli.report(kind: "bugs") }
        .to raise_error(Lain::CLI::Improvements::UnknownKind,
                        %(--kind must be one of ["config", "slot", "skill"], got "bugs"))
    end

    it "names the count it passed over for a valid kind that matches nothing, rather than claiming an empty store" do
      expect(cli.report(kind: "skill")).to eq("no skill improvements among 2 recorded")
    end
  end

  # Nothing is seeded here on purpose. Resolution used to happen inside the
  # `select` block, so a --project this process cannot resolve was invisible
  # against an empty store and raised a raw ArgumentError against a populated
  # one -- past Boundary#render, with a backtrace.
  describe "a --project value this process cannot resolve" do
    it "refuses a `~user` that does not exist, rather than letting File.expand_path's ArgumentError escape" do
      expect { cli.report(project: "~definitelynosuchuser99") }
        .to raise_error(Lain::CLI::Improvements::UnusableProject, /~definitelynosuchuser99.*doesn't exist/m)
    end

    it "refuses a value carrying a NUL byte" do
      expect { cli.report(project: "a\0b") }
        .to raise_error(Lain::CLI::Improvements::UnusableProject, /null byte/)
    end

    it "refuses invalid UTF-8, which HASH_FORMAT.match? itself rejects before any path expansion" do
      expect { cli.report(project: (+"\xff\xfe").force_encoding("UTF-8")) }
        .to raise_error(Lain::CLI::Improvements::UnusableProject, /invalid byte sequence/)
    end

    it "refuses an empty --project instead of silently meaning this process's working directory" do
      expect { cli.report(project: "") }
        .to raise_error(Lain::CLI::Improvements::UnusableProject, /empty/)
    end

    it "refuses the same way whether the store is empty or populated, since it resolves before reading" do
      unresolvable = -> { cli.report(project: "a\0b") }

      expect(&unresolvable).to raise_error(Lain::CLI::Improvements::UnusableProject)

      append(project_hash: "aaaaaaaaaaaa")

      expect(&unresolvable).to raise_error(Lain::CLI::Improvements::UnusableProject)
    end
  end

  describe "a record whose kind is outside the closed vocabulary" do
    it "refuses by name rather than counting it in the header and printing no bullet under the project" do
      append_raw(kind: "bugs", note: "THIS NOTE WOULD BE INVISIBLE", project_hash: "aaaaaaaaaaaa",
                 session: "sess-badkind", at: "2026-08-23T00:00:01.000000Z", evidence_digests: [])

      expect { cli.report }
        .to raise_error(Lain::CLI::Improvements::UnreadableRecord, /sess-badkind.*"bugs".*config/m)
    end

    it "refuses when the kind is null, which group_by keys as nil and KIND_ORDER silently drops" do
      append_raw(kind: nil, note: "ALSO INVISIBLE", project_hash: "aaaaaaaaaaaa",
                 session: "sess-nilkind", at: "2026-08-23T00:00:02.000000Z", evidence_digests: [])

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord, /sess-nilkind/)
    end

    it "refuses even when a well-formed record beside it would have rendered on its own" do
      append(project_hash: "aaaaaaaaaaaa", kind: "slot", note: "a real bug")
      append_raw(kind: "bugs", note: "invisible", project_hash: "aaaaaaaaaaaa",
                 session: "sess-badkind", at: "2026-08-23T00:00:03.000000Z", evidence_digests: [])

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord)
    end
  end

  describe "a record damaged in a way an intact JSON line still parses" do
    let(:damaged) do
      { kind: "config", note: "a note", project_hash: "aaaaaaaaaaaa", session: "sess-damaged",
        at: "2026-08-23T00:00:00.000000Z" }
    end

    it "refuses by name when a record carries no evidence_digests, rather than raising NoMethodError" do
      append_raw(**damaged)

      expect { cli.report }
        .to raise_error(Lain::CLI::Improvements::UnreadableRecord, /sess-damaged.*evidence_digests/m)
    end

    it "refuses the same way when evidence_digests is present but is not a list" do
      append_raw(**damaged, evidence_digests: nil)

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord)
    end

    it "refuses a list holding something that is not a digest string, not merely a non-list" do
      append_raw(**damaged, evidence_digests: [nil])

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord, /\[nil\]/)
    end

    it "refuses a list holding an object, which would otherwise render as inspected Ruby in the bullet" do
      append_raw(**damaged, evidence_digests: [{ "a" => 1 }])

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord)
    end

    it "names what the record actually carries, so the message cannot contradict itself" do
      append_raw(**damaged, evidence_digests: "deadbeef")

      expect { cli.report }.to raise_error(Lain::CLI::Improvements::UnreadableRecord) do |error|
        expect(error.message).to include(%(carries "deadbeef"))
        expect(error.message).not_to include("carries no")
      end
    end
  end
end
