# frozen_string_literal: true

RSpec.describe Lain::CLI::Improvements do
  subject(:cli) { described_class.new(paths:, root: tmp) }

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
  # the report still reads as complete -- {Journal::SessionJournals}' rule, for its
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

  describe "the list a human reads" do
    let(:user_line) { 'roles dev: { model: "qwen3:4b" }' }

    it "shows each note's id, target, change and signal beside its evidence" do
      note = append(project_hash: "aaaaaaaaaaaa", target: "user", change: user_line, signal: "rephrase_loop:bash")

      report = cli.report

      expect(report).to include(note.id, "user", user_line, "rephrase_loop:bash", "evidence: d-t1")
    end

    it "lists the newest note of a kind first" do
      append(project_hash: "aaaaaaaaaaaa", note: "older note", change: "approval judge_timeout: 30",
             at: "2026-11-01T00:00:00.000000Z")
      append(project_hash: "aaaaaaaaaaaa", note: "newer note", change: "approval judge_timeout: 90",
             at: "2026-11-02T00:00:00.000000Z")

      report = cli.report

      expect(report.index("newer note")).to be < report.index("older note")
    end

    it "hides a note the human has accepted or dismissed" do
      kept = append(project_hash: "aaaaaaaaaaaa", note: "still open", change: "approval judge_timeout: 30")
      gone = append(project_hash: "aaaaaaaaaaaa", note: "already settled", change: "approval judge_timeout: 90")
      FileUtils.mkdir_p(File.dirname(improvements_path))
      File.write(improvements_path, Lain::Improvement::Status.new(id: gone.id, status: "dismissed").line, mode: "a")

      report = cli.report

      expect(report).to include("still open", kept.id)
      expect(report).not_to include("already settled")
    end
  end

  describe "settling a note" do
    let(:paths) do
      Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => tmp,
                             "XDG_CONFIG_HOME" => File.join(tmp, "config") })
    end
    let(:root) { File.join(tmp, "project") }
    let(:output) { StringIO.new }
    let(:user_config) { paths.user_config }
    let(:project_config) { File.join(root, ".lain", "config.rb") }
    let(:user_line) { 'roles dev: { model: "qwen3:4b" }' }
    let(:allow_line) { 'approval do allow "bash", command: "bundle exec rspec" end' }
    let(:here) { paths.project_hash(root) }

    before { FileUtils.mkdir_p(File.join(root, ".lain")) }

    def settle(answers) = described_class.new(paths:, input: StringIO.new(answers), output:, root:)

    def statuses
      File.readlines(improvements_path).map { |line| JSON.parse(line) }
          .select { |record| record["type"] == "improvement_status" }
    end

    def user_note(**fields) = append(project_hash: here, target: "user", change: user_line, **fields)

    describe "accepting a config note for the user file" do
      let!(:note) { user_note }

      before do
        FileUtils.mkdir_p(File.dirname(user_config))
        File.write(user_config, "theme name: \"dark\"\n")
      end

      it "prints a unified diff and says the change loosens access, since a user verb reaches prompts or models" do
        settle("yes\ny\n").accept(note.id)

        expect(output.string).to include("--- #{user_config}", "+++ #{user_config}", "+#{user_line}", "loosens access")
      end

      it "writes nothing on a bare y" do
        expect { settle("y\n").accept(note.id) }.to raise_error(described_class::Declined)
        expect(File.read(user_config)).to eq("theme name: \"dark\"\n")
      end

      it "appends the line to the file and records the note as accepted" do
        settle("yes\ny\n").accept(note.id)

        expect(File.read(user_config)).to eq("theme name: \"dark\"\n#{user_line}\n")
        expect(statuses).to contain_exactly(include("id" => note.id, "status" => "accepted"))
      end

      it "follows with the user trust prompt, showing the whole file, and trusts the new bytes" do
        settle("yes\ny\n").accept(note.id)

        expect(output.string).to include("==> #{user_config} <==", "theme name: \"dark\"", user_line)
        expect(Lain::Project::Trust.for_user(paths:)).to be_trusted
      end

      it "keeps the change and the status when the human then declines to trust" do
        result = settle("yes\nn\n").accept(note.id)

        expect(result).to include("not trusted", "lain trust --user")
        expect(File.read(user_config)).to end_with("#{user_line}\n")
        expect(statuses.size).to eq(1)
      end

      it "hides the note from the list afterwards" do
        settle("yes\ny\n").accept(note.id)

        expect(described_class.new(paths:, root:).report)
          .to eq("no improvements recorded yet -- looked for #{improvements_path}")
      end
    end

    describe "a change that would loosen the project file" do
      let!(:note) { append(project_hash: here, target: "project", change: allow_line) }

      it "writes nothing when the human types only y" do
        expect { settle("y\n").accept(note.id) }.to raise_error(described_class::Declined)

        expect(File.exist?(project_config)).to be(false)
        expect(File.read(improvements_path)).not_to include("improvement_status")
        expect(output.string).to include("loosens access")
      end

      it "applies it on the typed word yes and then offers the project trust prompt" do
        settle("yes\ny\n").accept(note.id)

        expect(File.read(project_config)).to eq("#{allow_line}\n")
        expect(statuses).to contain_exactly(include("id" => note.id, "status" => "accepted"))
        expect(output.string).to include("==> #{project_config} <==")
      end
    end

    describe "a change that only tightens the project file" do
      let!(:note) do
        append(project_hash: here, target: "project", change: 'approval do deny "bash", command: "rm" end')
      end

      it "says so and applies on a plain y" do
        settle("y\ny\n").accept(note.id)

        expect(output.string).to include("this tightens or leaves access unchanged")
        expect(File.read(project_config)).to eq("approval do deny \"bash\", command: \"rm\" end\n")
      end
    end

    describe "a result that would not end in the change" do
      def project_note(change = "keys a: 1") = append(project_hash: here, target: "project", change:)

      it "refuses a file whose unclosed block would swallow the line, so Prism's refusal is what stops it" do
        File.write(project_config, "approval do\n")
        note = append(project_hash: here, target: "project", change: "budget iterations: {}")

        expect { settle("yes\n").accept(note.id) }.to raise_error(described_class::Refused, /does not parse/)
        expect(File.read(project_config)).to eq("approval do\n")
      end

      it "refuses a file with a trailing backslash or __END__" do
        note = append(project_hash: here, target: "project", change: "budget iterations: {}")
        ["think \"low\" \\\n", "__END__\n"].each do |body|
          File.write(project_config, body)

          expect { settle("yes\n").accept(note.id) }.to raise_error(described_class::Refused)
          expect(File.read(project_config)).to eq(body)
        end
      end
    end

    describe "a file that changed while the human answered" do
      it "writes nothing and says so" do
        note = user_note
        FileUtils.mkdir_p(File.dirname(user_config))
        File.write(user_config, "theme name: \"dark\"\n")
        racer = Object.new
        config = user_config
        racer.define_singleton_method(:gets) do
          File.write(config, "theme name: \"dark\"\n# edited meanwhile\n")
          "yes\n"
        end
        cli = described_class.new(paths:, input: racer, output:, root:)

        expect { cli.accept(note.id) }.to raise_error(described_class::Refused, /changed/)
        expect(File.read(user_config)).to eq("theme name: \"dark\"\n# edited meanwhile\n")
        expect(File.read(improvements_path)).not_to include("improvement_status")
      end
    end

    describe "a config file that is a symlink" do
      it "updates the file it points at and keeps the link" do
        note = user_note
        real = File.join(tmp, "dotfiles.rb")
        File.write(real, "theme name: \"dark\"\n")
        File.chmod(0o600, real)
        FileUtils.mkdir_p(File.dirname(user_config))
        File.symlink(real, user_config)

        settle("yes\nn\n").accept(note.id)

        expect(File.symlink?(user_config)).to be(true)
        expect(File.read(real)).to eq("theme name: \"dark\"\n#{user_line}\n")
        expect(File.stat(real).mode & 0o777).to eq(0o600)
      end
    end

    describe "a config file that is a dangling symlink" do
      it "refuses it, leaving the link, since replacing it would sever a dotfiles link" do
        note = user_note
        FileUtils.mkdir_p(File.dirname(user_config))
        File.symlink(File.join(tmp, "missing", "config.rb"), user_config)

        expect { settle("yes\nn\n").accept(note.id) }.to raise_error(described_class::Refused, /dangling/)

        expect(File.symlink?(user_config)).to be(true)
        expect(File.read(improvements_path)).not_to include("improvement_status")
      end
    end

    describe "a note whose target is not a known file" do
      it "refuses a nil target by name" do
        note = user_note
        lines = File.readlines(improvements_path).map { |l| JSON.generate(JSON.parse(l).merge("target" => nil)) }
        File.write(improvements_path, "#{lines.join("\n")}\n")

        expect { settle("yes\n").accept(note.id) }.to raise_error(described_class::Refused, /target/)
      end
    end

    describe "a failure to write" do
      it "reports a file it cannot write as a refusal and records nothing" do
        note = user_note
        FileUtils.mkdir_p(File.dirname(user_config))
        FileUtils.chmod(0o500, File.dirname(user_config))

        expect { settle("yes\n").accept(note.id) }.to raise_error(described_class::Refused, /could not write/)
        expect(File.read(improvements_path)).not_to include("improvement_status")
      ensure
        FileUtils.chmod(0o700, File.dirname(user_config))
      end

      it "reports both states when the change landed but the status could not be recorded" do
        note = user_note
        File.chmod(0o444, improvements_path)

        expect { settle("yes\nn\n").accept(note.id) }
          .to raise_error(described_class::Refused, /applied to .*but could not record/m)
        expect(File.read(user_config)).to eq("#{user_line}\n")
      end
    end

    describe "a human who declines" do
      it "writes neither the config file nor the improvements file" do
        note = user_note
        before_bytes = File.read(improvements_path)

        expect { settle("N\n").accept(note.id) }.to raise_error(described_class::Declined)

        expect(File.exist?(user_config)).to be(false)
        expect(File.read(improvements_path)).to eq(before_bytes)
      end

      it "treats end of input as a decline" do
        note = user_note

        expect { settle("").accept(note.id) }.to raise_error(described_class::Declined)
        expect(File.exist?(user_config)).to be(false)
      end
    end

    describe "a note that is advice" do
      where(:kind) { [["slot"], ["skill"]] }
      with_them do
        it "prints that kind of note, writes no file, asks nothing and marks it accepted" do
          note = append(project_hash: here, kind:, note: "fill the #{kind} like this", signal: "unbacked_claim")

          result = settle("").accept(note.id)

          expect(result).to include("fill the #{kind} like this")
          expect([File.exist?(user_config), File.exist?(project_config)]).to eq([false, false])
          expect(statuses).to contain_exactly(include("id" => note.id, "status" => "accepted"))
        end
      end
    end

    describe "a change the file as it is now would refuse" do
      it "refuses a line whose verb the file already declares, and writes nothing" do
        note = user_note
        FileUtils.mkdir_p(File.dirname(user_config))
        File.write(user_config, "roles dev: { model: \"other\" }\n")

        expect { settle("y\ny\n").accept(note.id) }
          .to raise_error(described_class::Refused, /already declares roles/)

        expect(File.read(user_config)).to eq("roles dev: { model: \"other\" }\n")
        expect(File.read(improvements_path)).not_to include("improvement_status")
      end

      it "refuses a stored line that no longer passes the verb check" do
        note = append(project_hash: here, target: "project", change: "approval judge_timeout: -1")

        expect { settle("y\n").accept(note.id) }.to raise_error(described_class::Refused, /judge_timeout/)
        expect(File.exist?(project_config)).to be(false)
      end
    end

    describe "a project note and the project it was written in" do
      it "refuses to edit this project's file with another project's note" do
        note = append(project_hash: "aaaaaaaaaaaa", target: "project", change: "approval judge_timeout: 60")

        expect { settle("y\n").accept(note.id) }
          .to raise_error(described_class::WrongProject, /aaaaaaaaaaaa/)
        expect(File.exist?(project_config)).to be(false)
      end

      it "edits the project's file when run from that project" do
        note = append(project_hash: here, target: "project", change: "approval judge_timeout: 60")

        settle("yes\ny\n").accept(note.id)

        expect(File.read(project_config)).to eq("approval judge_timeout: 60\n")
      end
    end

    describe "naming a note" do
      it "refuses an id nothing recorded" do
        user_note

        expect { settle("y\n").accept("blake3:nope") }.to raise_error(described_class::UnknownNote, /blake3:nope/)
      end

      it "refuses a note already settled, by the status it carries" do
        note = append(project_hash: here, kind: "slot", note: "advice")
        settle("").accept(note.id)

        expect { settle("").accept(note.id) }.to raise_error(described_class::AlreadySettled, /already accepted/)
      end
    end

    describe "dismissing" do
      it "records dismissed, writes no config and hides the note" do
        note = user_note

        result = settle("").dismiss(note.id)

        expect(result).to include("dismissed")
        expect(statuses).to contain_exactly(include("id" => note.id, "status" => "dismissed"))
        expect(File.exist?(user_config)).to be(false)
        expect(described_class.new(paths:, root:).report).not_to include(note.id)
      end
    end

    describe "who can reach it" do
      it "is named by no tool, so a model never settles a note" do
        tool_sources = Dir[File.expand_path("../../../lib/lain/tools/**/*.rb", __dir__)]

        expect(tool_sources).not_to be_empty
        expect(tool_sources.select { |path| File.read(path).include?("Improvements") }).to be_empty
      end
    end
  end

  describe "#unsettled_ids" do
    it "lists the ids of one project's unsettled notes, not another project's or a settled one's" do
      mine = append(project_hash: "aaaaaaaaaaaa")
      done = append(project_hash: "aaaaaaaaaaaa", change: "approval judge_timeout: 90")
      append(project_hash: "bbbbbbbbbbbb", change: "approval judge_timeout: 70")
      cli.dismiss(done.id)

      expect(cli.unsettled_ids(project_hash: "aaaaaaaaaaaa")).to eq([mine.id])
    end

    it "is empty before any file exists" do
      expect(cli.unsettled_ids(project_hash: "aaaaaaaaaaaa")).to eq([])
    end
  end
end
