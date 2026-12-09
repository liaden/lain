# frozen_string_literal: true

require "fileutils"
require "stringio"
require "timeout"
require "tmpdir"

# The unit's own seam. {Lain::CLI::Wiring} drives this module with everything
# defaulted, so the production assertions live beside that assembler in
# wiring_spec.rb; what belongs HERE is the `paths:` injection Wiring does not
# expose, and the vocabularies the module exists to keep apart -- approval
# rules, the path boundary, and the shell verdict, which is the one it builds
# and hands back rather than keeps.
RSpec.describe Lain::CLI::Wiring::BoardBuild do
  # A REAL journal behind the chronicle, because the production-path examples
  # below read the ladder's own record: "which rung refused, and what it said"
  # is the assertion, and {Chronicle::Null} writes it to the null device.
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:chronicle) { instance_double(Lain::CLI::Chronicle, record_journal: journal) }
  # A REAL Toolset, for switchboard_spec's reason: the ladder's deterministic
  # rung reads the tier off the live capability set, so a call that is not
  # gated at all never reaches a rung and every example here would pass vacuously.
  let(:toolset) { Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) }) }

  def in_tree(config: nil)
    Dir.mktmpdir("lain-board-build") do |dir|
      base = File.realpath(dir)
      root = File.join(base, "repo")
      FileUtils.mkdir_p(File.join(root, ".lain"))
      home = File.join(base, "home")
      if config
        write_config(root, config)
        trust_project(root, paths: paths_at(home))
      end
      yield(root, home)
    end
  end

  def project_at(root, cwd = root) = Lain::Project.new(root:, cwd:, kind: :project, detected_by: :flag)

  def paths_at(home) = Lain::Paths.new(env: { "HOME" => home })

  # `.classifier` takes the COMPILED table: the file is evaluated once, by
  # `.for`, and handed to all three readers. This composes the two the way
  # `.for` does.
  def classifier_at(root, home, cwd: root)
    project = project_at(root, cwd)
    paths = paths_at(home)
    described_class.classifier(project:, paths:, table: described_class.rules(project:, paths:))
  end

  def board_for(root, home, options: {}, judge: Lain::CLI::Switchboard::DEFERRING,
                human: Lain::CLI::Human.new(kind: :terminal), **rest)
    described_class.for(chronicle:, options:, judge:, human:, model: "m", toolset:, project: project_at(root),
                        paths: paths_at(home), **rest)
  end

  # What {Lain::CLI::Wiring} does: ONE verdict, read off this project's config,
  # handed to the board here and to the bash tool at the other seam. Spelled
  # out at every call site that needs it rather than defaulted inside `.for`,
  # because the whole point of the object is that the toolset holds the SAME
  # instance and a default built here could not be shared.
  def board_over(root, home, **rest)
    board_for(root, home, verdict: described_class.shell_verdict(project: project_at(root), paths: paths_at(home)),
                          **rest)
  end

  def read_of(path) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => path })

  it "hands the board the Human it is given, so nobody attached wires no queue" do
    Dir.mktmpdir("board-human") do |dir|
      base = File.realpath(dir)
      root, home = %w[repo home].map { File.join(base, _1).tap { |made| FileUtils.mkdir_p(made) } }

      expect(board_for(root, home, human: Lain::CLI::Human.new(kind: :none)).approvals).to be_nil
    end
  end

  describe "whether the session can contain a call" do
    it "reaches the board's queue as the toolset says it" do
      Dir.mktmpdir("board-containment") do |dir|
        base = File.realpath(dir)
        root, home = %w[repo home].map { File.join(base, _1).tap { |made| FileUtils.mkdir_p(made) } }
        containment = Lain::Confine::Sandbox::Containment::ABLE

        expect(board_for(root, home, containment:).approvals.containment).to be(containment)
        expect(board_for(root, home).approvals.containment).to be(Lain::Confine::Sandbox::Containment::NONE)
      end
    end

    it "asks the box nothing about a private network while the board is built, attended or not" do
      Dir.mktmpdir("board-containment") do |dir|
        base = File.realpath(dir)
        root, home = %w[repo home].map { File.join(base, _1).tap { |made| FileUtils.mkdir_p(made) } }
        asked = []
        runner = lambda do |argv|
          asked << argv
          [argv.include?("--status") ? '{"abi":3,"reap":true,"private_net":false}' : "", true]
        end
        probe = Lain::Confine::Probe.new(fence: "/srv/lain-fence", journal:, runner:, ptrace_scope: -> { "0" })
        sandbox = Lain::Confine::Sandbox.new(root:, home:, probe:, fence: "/srv/lain-fence", journal:,
                                             masks: Lain::Confine::MaskList.new(root:, policy: -> { :the_policy }))

        %i[terminal none].product(%i[ask auto bypass]).each do |kind, approval|
          board_for(root, home, options: { approval: }, human: Lain::CLI::Human.new(kind:),
                                containment: sandbox.containment)
        end

        expect(asked.flatten).not_to include("--unshare-net")
      end
    end
  end

  def bash_of(command, **rest)
    Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => command }.merge(rest))
  end

  def rulings = journal_records(journal_io, "escalation")

  # The ladder BLOCKS on the queue when every deterministic rung abstains, which
  # is itself the assertion for two of these examples. Driven the way
  # switchboard_spec drives it: the call runs in a task, the pending is drained
  # so the ask is observable, and the task is stopped rather than answered.
  def while_parked(board, effect)
    Sync do |task|
      call = task.async { board.policy_switch.call(effect, nil) }
      task.with_timeout(1) { board.approvals.dequeue }
      yield
    ensure
      call&.stop
    end
  end

  describe "the approval timeout" do
    it "reaches the board's approval queue from a trusted config" do
      in_tree(config: "approval timeout: 0.01\n") do |root, home|
        board = board_for(root, home)

        expect(Sync { board.approvals.call(bash_of("ls"), nil) }).to be(false)
      end
    end
  end

  describe "the approval silence" do
    it "reaches the board's approval queue from a trusted config, so a chosen deny denies a silent park" do
      in_tree(config: "approval timeout: 0.01, silence: :deny\n") do |root, home|
        pending = Sync { board_for(root, home).approvals.adjudicate(bash_of("ls"), nil) }

        expect([pending.decision, pending.reason]).to eq([:deny, "timeout"])
      end
    end

    it "postpones a silent park when the project leaves it unset" do
      in_tree(config: "approval timeout: 0.01\n") do |root, home|
        expect(Sync { board_for(root, home).approvals.adjudicate(bash_of("ls"), nil) }.decision).to eq(:postpone)
      end
    end
  end

  describe "the judge's memo" do
    def judged_twice(config: nil)
      in_tree(config:) do |root, home|
        asked = []
        board = board_over(root, home, options: { approval: "auto" }, judge: ->(**) { asked.push(:judge) && :approve })

        2.times { expect(board.policy_switch.call(bash_of("make test", "cwd" => root), nil)).to be(true) }
        yield asked
      end
    end

    it "asks the judge once for an exact repeat on the real auto ladder, and records it as remembered" do
      judged_twice do |asked|
        expect(asked).to eq([:judge])
        expect(rulings.last).to include("rung" => "auto", "verdict" => "allow",
                                        "reason" => Lain::Approval::Judged::REMEMBERED)
      end
    end

    it "asks the judge every time when the project turns it off" do
      judged_twice(config: "approval judge_memo: false\n") { |asked| expect(asked).to eq(%i[judge judge]) }
    end
  end

  describe "the sandbox rung" do
    let(:asked) { [] }
    let(:judge) { ->(**) { asked.push(:judge) && :approve } }

    def rungs(board, level) = board.send(:ladders, board.instance_variable_get(:@classifiers)).fetch(level).map(&:name)

    def boxed(root, home, approval: "auto", **)
      grants = Lain::Sandbox::Grants.for(root:, paths: paths_at(home))
      board_over(root, home, options: { approval: }, judge:, sandbox_boundary: true, sandbox_grants: grants, **)
    end

    def ruled(board, command, root)
      call = Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", root:)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
      Lain::CallContext.within(call) { board.policy_switch.rule(bash_of(command), session) }
    end

    it "is in no ladder, and answers nothing, for a board handed no boundary" do
      in_tree do |root, home|
        board = board_over(root, home, options: { approval: "auto" }, judge:)

        expect(%i[ask auto bypass].map { rungs(board, _1) })
          .to eq([%w[triage rules surfaces], %w[triage rules auto], %w[triage rules bypass]])
        expect(ruled(board, "cargo build", root).rung).to eq("auto")
        expect(ruled(board, "git push", root).rung).to eq("auto")
        expect(rulings.map { _1.fetch("rung") }.uniq).to contain_exactly("triage", "rules", "auto")
      end
    end

    it "sits in every ladder after triage and the rules' denies, before the rules approve" do
      in_tree do |root, home|
        board = boxed(root, home)

        expect(%i[ask auto bypass].map { rungs(board, _1) })
          .to eq(%w[surfaces auto bypass].map { ["triage", "rules", "sandbox", "rules", _1] })
        plan = board.send(:plan_ladders, board.instance_variable_get(:@classifiers), root)
        expect(plan.values.map { |ladder| ladder.map(&:name).first(4) })
          .to all(eq(%w[triage rules sandbox rules]))
      end
    end

    it "is one object in every ladder, a leased worker's included" do
      in_tree do |root, home|
        board = boxed(root, home)
        classifiers = board.instance_variable_get(:@classifiers)
        ladders = [*board.send(:ladders, classifiers).values, *board.send(:plan_ladders, classifiers, root).values]

        expect(ladders.flat_map { _1.grep(Lain::Sandbox::Policy) }.uniq(&:object_id).size).to eq(1)
      end
    end

    it "approves an in-checkout build at every level, asking no judge and parking nothing" do
      in_tree do |root, home|
        %w[ask auto bypass].each do |approval|
          expect(ruled(boxed(root, home, approval:), "cargo build", root)).to have_attributes(verdict: :allow,
                                                                                              rung: "sandbox")
        end
        expect(asked).to be_empty
      end
    end

    it "reads the store it is handed" do
      in_tree do |root, home|
        board = boxed(root, home)
        Lain::Sandbox::Grants.for(root:, paths: paths_at(home))
                             .grant(kind: :write, subject: "/opt/lain-elsewhere", requester: Lain::Requester.main,
                                    by: "human")

        expect(ruled(board, "touch /opt/lain-elsewhere", root).rung).to eq("sandbox")
        expect(ruled(board, "touch /opt/lain-other", root).rung).to eq("auto")
      end
    end

    it "lets a project's rule refuse before it is asked" do
      in_tree(config: "approval do\n  deny \"bash\", command: \"rm -rf build\"\nend\n") do |root, home|
        board = boxed(root, home)

        expect(ruled(board, "rm -rf build", root)).to have_attributes(verdict: :deny, rung: "rules")
        expect(rulings.map { _1.fetch("rung") }).to eq(%w[triage rules])
        expect(asked).to be_empty
      end
    end

    it "never lets a remembered allow answer for a push" do
      in_tree(config: "approval do\n  allow \"bash\", command: \"git push\"\nend\n") do |root, home|
        board = boxed(root, home)
        Sync do |task|
          call = task.async { ruled(board, "git push", root) }
          parked = task.with_timeout(5) { board.approvals.dequeue }
          parked.deny(surface: "tty", authority: :human)

          expect(call.wait.allow?).to be(false)
        end
      end
    end

    it "lets triage refuse first" do
      in_tree do |root, home|
        expect(ruled(boxed(root, home), "cat /etc/shadow", root)).to have_attributes(verdict: :deny, rung: "triage")
      end
    end

    it "writes a human's secrets answer into the run's ledger at ask, as the ladder arm does" do
      in_tree do |root, home|
        [true, false].each do |sandbox_boundary|
          board = board_over(root, home, options: { approval: "ask" }, judge:, sandbox_boundary:)
          bottom = board.send(:ladders, board.instance_variable_get(:@classifiers)).fetch(:ask).to_a.last

          expect(bottom).to be_a(Lain::Approval::Escalation::Releasing)
          expect(bottom.queue).to be(board.approvals)
        end
      end
    end

    it "asks the sandbox before a judge's preview of bash, and of no other tool" do
      in_tree do |root, home|
        board = boxed(root, home)
        read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "write_file",
                                          input: { "path" => File.join(root, "x"), "content" => "y" })
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
        call = Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", root:)
        previewed = [read, bash_of("cargo build"), bash_of("touch /opt/lain-elsewhere")].map do |effect|
          Lain::CallContext.within(call) { board.send(:judge_inquiry, effect, session) }
        end

        expect(previewed.map(&:nil?)).to eq([false, true, false])
      end
    end

    describe "a leave the judge approved before" do
      def repeated(root, home)
        grants = Lain::Sandbox::Grants.for(root:, paths: paths_at(home))
        board = board_over(root, home, options: { approval: "auto" }, judge:, sandbox_boundary: true,
                                       sandbox_grants: grants)
        call = Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", root:)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
        repeat = -> { ruled(board, "touch /opt/lain-elsewhere", root) }
        preview = lambda do
          Lain::CallContext.within(call) { board.send(:judge_inquiry, bash_of("touch /opt/lain-elsewhere"), session) }
        end
        yield grants, repeat, preview
      end

      it "is remembered: 3 identical calls make 1 judge request, and no preview asks again" do
        in_tree do |root, home|
          repeated(root, home) do |_grants, repeat, preview|
            3.times { expect(repeat.call.allow?).to be(true) }

            expect([asked.size, preview.call]).to eq([1, nil])
          end
        end
      end

      it "is remembered on the ladder arm as it always was, with no mark on what its preview reads" do
        allow(Lain::Sandbox::Decision).to receive(:leaves).and_call_original
        in_tree do |root, home|
          board = board_over(root, home, options: { approval: "auto" }, judge:)
          2.times { ruled(board, "touch /opt/lain-elsewhere", root) }
          session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
          call = Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", root:)
          preview = Lain::CallContext.within(call) do
            board.send(:judge_inquiry, bash_of("touch /opt/lain-elsewhere"), session)
          end

          expect([asked.size, preview]).to eq([1, nil])
          expect(Lain::Sandbox::Decision).not_to have_received(:leaves)
        end
      end

      it "is asked about again, and previewed, once a grant of it was revoked" do
        in_tree do |root, home|
          repeated(root, home) do |grants, repeat, preview|
            repeat.call
            main = Lain::Requester.main
            grants.revoke(grants.grant(kind: :write, subject: "/opt/lain-elsewhere", requester: main, by: "human").id)
            previewed = preview.call
            repeat.call

            expect([asked.size, previewed.nil?]).to eq([2, false])
          end
        end
      end
    end

    it "keeps an unattended ask refusing every call" do
      in_tree do |root, home|
        board = boxed(root, home, approval: "ask", human: Lain::CLI::Human.new(kind: :none))

        expect(ruled(board, "cargo build", root)).to have_attributes(verdict: :deny, rung: "unattended")
      end
    end

    it "refuses an unattended push by name, at auto and bypass" do
      in_tree do |root, home|
        %w[auto bypass].each do |approval|
          ruling = ruled(boxed(root, home, approval:, human: Lain::CLI::Human.new(kind: :none)), "git push", root)

          expect(ruling).to have_attributes(verdict: :deny, told: start_with('it needs the grant "danger:git push"'))
        end
      end
    end
  end

  describe ".classifier" do
    it "anchors the home-relative table at the INJECTED home, not the process's" do
      in_tree do |root, home|
        classifier = classifier_at(root, home)

        expect(classifier.denied?(File.join(home, ".kube", "config"))).to be(true)
        expect(classifier.denied?(File.join(Dir.home, ".kube", "config"))).to be(false)
      end
    end

    # The `cwd:` half of the same injection, and the one the panel found
    # mattered: a relative path is joined LEXICALLY to the project's cwd, so a
    # tool call written the way a model writes one still classifies.
    #
    # The `.env` line alone does NOT see cwd -- it is a BASENAME rule, so it
    # answers gated at any cwd whatever, and mutating `cwd: project.cwd` to
    # `paths.home` survives it. `.kube/config` is the discriminator: it is a
    # HOME-ANCHORED rule, so resolving this relative path against the project's
    # cwd puts it outside home and ordinary, while resolving it against home
    # would deny it. One assertion, and it is the only one here that can tell
    # which directory the classifier was given.
    it "resolves a relative path against the project's cwd" do
      in_tree do |root, home|
        cwd = File.join(root, "services")
        FileUtils.mkdir_p(cwd)
        classifier = classifier_at(root, home, cwd:)

        expect(classifier.gated?(".env")).to be(true)
        expect(classifier.classify(".kube/config").reason).to eq(:none)
      end
    end

    it "compiles the project's own [sensitivity] table into the rules" do
      in_tree(config: "sensitivity denied: %w[*.secret]\n") do |root, home|
        classifier = classifier_at(root, home)

        expect(classifier.classify(File.join(root, "prod.secret")).reason).to eq(:configured)
      end
    end

    # Loud, and unrescued: this table RESTRICTS, so a session that ran with it
    # silently un-parsed would be running with the project's denials off.
    it "refuses a malformed table by name, and names the file" do
      in_tree(config: "sensitivity denied: \"*.secret\"\n") do |root, home|
        expect { classifier_at(root, home) }
          .to raise_error(Lain::Config::Refusal, /config\.rb.*denied/)
      end
    end
  end

  describe "lain's own records under a non-default XDG home, on the production path" do
    def xdg_paths(home, base)
      Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => File.join(base, "state"),
                             "XDG_CONFIG_HOME" => File.join(base, "conf") })
    end

    def in_xdg_tree
      in_tree do |root, home|
        base = File.dirname(root)
        yield(root, xdg_paths(home, base), File.join(base, "state", "lain"), File.join(base, "conf", "lain"))
      end
    end

    it "gates a read of them where the session's Paths really puts them" do
      in_xdg_tree do |root, paths, state, conf|
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {}, model: "m",
                                    toolset:, project: project_at(root), paths:,
                                    judge: Lain::CLI::Switchboard::DEFERRING)

        ["#{state}/sessions/0a1b2c3d4e5f/s.ndjson", "#{state}/grants/0a1b2c3d4e5f/grants.ndjson",
         "#{conf}/config.rb"].each do |path|
          expect(board.sensitivity.classify(path).reason).to eq(:lain_records), path
        end
      end
    end

    it "gates a bash word naming them, at the session's cwd and in a leased checkout" do
      in_xdg_tree do |root, paths, state, _conf|
        project = project_at(root)
        factory = described_class.classifiers(project:, paths:, table: described_class.rules(project:, paths:))
        checkout = File.join(File.dirname(root), "checkout")
        FileUtils.mkdir_p(checkout)
        leased = factory.for(Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:))

        [factory.call(root), leased.call(checkout)].each do |classifier|
          expect(classifier.classify("#{state}/queue/log.ndjson").reason).to eq(:lain_records)
        end
      end
    end

    it "compiles the record rules once for the factory, not once per bash call or per lease" do
      in_xdg_tree do |root, paths, _state, _conf|
        allow(Lain::Sensitivity::Records).to receive(:of).and_call_original
        project = project_at(root)
        factory = described_class.classifiers(project:, paths:, table: described_class.rules(project:, paths:))
        3.times { factory.call(root).classify("x") }
        checkout = File.join(File.dirname(root), "checkout")
        FileUtils.mkdir_p(checkout)
        factory.for(Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:)).call(checkout).classify("x")

        expect(Lain::Sensitivity::Records).to have_received(:of).once
      end
    end

    describe "a write of the project's grants" do
      def write_of(tool, path)
        input = { "path" => path, "content" => "x", "old_string" => "a", "new_string" => "b" }
        Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: tool, input:)
      end

      %w[write_file edit_file].product(%w[grants.ndjson grants.lock]).each do |tool, name|
        it "gates #{tool} of #{name} as lain's own record, by its path and through a link in the project" do
          in_xdg_tree do |root, paths, _state, _conf|
            dir = FileUtils.mkdir_p(paths.container("grants", key: paths.project_hash(root))).first
            File.write(File.join(dir, name), "a")
            File.symlink(dir, File.join(root, "notes"))
            File.symlink(File.join(dir, name), File.join(root, "plain.txt"))
            policy = described_class.for(human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {},
                                         model: "m", toolset:, project: project_at(root), paths:,
                                         judge: Lain::CLI::Switchboard::DEFERRING).sensitivity

            [File.join(dir, name), "notes/#{name}", "plain.txt"].each do |path|
              expect(policy.gates?(write_of(tool, path), cwd: root)).to be(true), path
              expect(policy.judge(path, cwd: root).reason).to eq(:lain_records), path
            end
          end
        end
      end
    end

    context "with the state and config homes reached through a symlink" do
      def in_linked_tree
        in_tree do |root, home|
          base = File.dirname(root)
          FileUtils.mkdir_p(["#{base}/state-real/lain/sessions/0a1b2c3d4e5f", "#{base}/conf-real/lain"])
          File.write("#{base}/state-real/lain/sessions/0a1b2c3d4e5f/s.ndjson", "{}")
          File.write("#{base}/conf-real/lain/config.rb", "")
          File.symlink("#{base}/state-real", "#{base}/state-link")
          File.symlink("#{base}/conf-real", "#{base}/conf-link")
          File.symlink("#{base}/state-real/lain/sessions", "#{root}/notes")
          paths = Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => "#{base}/state-link",
                                         "XDG_CONFIG_HOME" => "#{base}/conf-link" })
          yield(root, paths, base)
        end
      end

      def board_at(root, paths)
        described_class.for(human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {}, model: "m",
                            toolset:, project: project_at(root), paths:, judge: Lain::CLI::Switchboard::DEFERRING)
      end

      it "gates the real spelling for a read, and a project link into the sessions" do
        in_linked_tree do |root, paths, base|
          board = board_at(root, paths)

          %W[#{base}/state-real/lain/sessions/0a1b2c3d4e5f/s.ndjson #{base}/conf-real/lain/config.rb].each do |path|
            expect(board.sensitivity.classify(path).reason).to eq(:lain_records), path
          end
          expect(board.sensitivity.gates?(read_of("notes/0a1b2c3d4e5f/s.ndjson"), cwd: root)).to be(true)
        end
      end

      it "gates the real spelling for a bash word" do
        in_linked_tree do |root, paths, base|
          project = project_at(root)
          factory = described_class.classifiers(project:, paths:, table: described_class.rules(project:, paths:))

          expect(factory.call(root).classify("#{base}/state-real/lain/sessions/x").reason).to eq(:lain_records)
        end
      end
    end

    context "with a link inside the state or config home" do
      def board_in(env)
        in_tree do |root, home|
          base = File.dirname(root)
          paths = Lain::Paths.new(env: { "HOME" => home }.merge(env.call(base)))
          yield(base, described_class.for(human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {},
                                          model: "m", toolset:, project: project_at(root), paths:,
                                          judge: Lain::CLI::Switchboard::DEFERRING))
        end
      end

      def lain_record?(board, path) = board.sensitivity.classify(path).reason == :lain_records

      it "gates each record under its real path when the lain folder itself is a link" do
        linked = lambda do |base|
          FileUtils.mkdir_p(%W[#{base}/state #{base}/data-lain/sessions/0a1b2c3d4e5f #{base}/data-lain/queue
                               #{base}/data-lain/trust #{base}/data-lain/grants])
          File.write("#{base}/data-lain/improvements.ndjson", "")
          File.symlink("#{base}/data-lain", "#{base}/state/lain")
          { "XDG_STATE_HOME" => "#{base}/state" }
        end

        board_in(linked) do |base, board|
          %W[#{base}/data-lain/sessions/0a1b2c3d4e5f/s.ndjson #{base}/data-lain/queue/log.ndjson
             #{base}/data-lain/trust/0a1b2c3d4e5f #{base}/data-lain/grants/0a1b2c3d4e5f/grants.ndjson
             #{base}/data-lain/improvements.ndjson].each do |path|
            expect(lain_record?(board, path)).to be(true), path
          end
        end
      end

      it "gates a container created after the session starts, under the linked lain folder's real path" do
        linked = lambda do |base|
          FileUtils.mkdir_p(%W[#{base}/state #{base}/data-lain])
          File.symlink("#{base}/data-lain", "#{base}/state/lain")
          { "XDG_STATE_HOME" => "#{base}/state" }
        end

        board_in(linked) do |base, board|
          FileUtils.mkdir_p("#{base}/data-lain/queue")
          File.write("#{base}/data-lain/queue/x", "")

          expect(lain_record?(board, "#{base}/data-lain/queue/x")).to be(true)
          expect(board.sensitivity.gates?(read_of("#{base}/data-lain/queue/x"), cwd: base)).to be(true)
        end
      end

      it "gates config.rb under a linked lain config folder's real path before it exists" do
        linked = lambda do |base|
          FileUtils.mkdir_p(%W[#{base}/conf #{base}/dot-lain])
          File.symlink("#{base}/dot-lain", "#{base}/conf/lain")
          { "XDG_CONFIG_HOME" => "#{base}/conf" }
        end

        board_in(linked) { |base, board| expect(lain_record?(board, "#{base}/dot-lain/config.rb")).to be(true) }
      end

      it "refuses to build, naming the path, when a linked lain state folder cannot be read" do
        in_tree do |root, home|
          base = File.dirname(root)
          FileUtils.mkdir_p(%W[#{base}/state #{base}/data-lain])
          File.symlink("#{base}/data-lain", "#{base}/state/lain")
          File.chmod(0o000, "#{base}/data-lain")
          paths = Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => "#{base}/state" })

          expect do
            described_class.for(human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {}, model: "m",
                                toolset:, project: project_at(root), paths:, judge: Lain::CLI::Switchboard::DEFERRING)
          end.to raise_error(described_class::UnreadableRecords, /#{Regexp.escape("#{base}/state/lain/")}/o)
        ensure
          File.chmod(0o755, "#{base}/data-lain")
        end
      end

      it "gates the file a linked config.rb lands on" do
        linked = lambda do |base|
          FileUtils.mkdir_p(%W[#{base}/conf/lain #{base}/dotfiles])
          File.write("#{base}/dotfiles/config.rb", "")
          File.symlink("#{base}/dotfiles/config.rb", "#{base}/conf/lain/config.rb")
          { "XDG_CONFIG_HOME" => "#{base}/conf" }
        end

        board_in(linked) { |base, board| expect(lain_record?(board, "#{base}/dotfiles/config.rb")).to be(true) }
      end

      it "gates a read or a write of config.rb under a linked config home's real path before it exists" do
        linked = lambda do |base|
          FileUtils.mkdir_p("#{base}/conf-real")
          File.symlink("#{base}/conf-real", "#{base}/conf-link")
          { "XDG_CONFIG_HOME" => "#{base}/conf-link" }
        end

        board_in(linked) do |base, board|
          real = "#{base}/conf-real/lain/config.rb"
          write = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "write_file",
                                             input: { "path" => real, "content" => "x" })

          expect(lain_record?(board, real)).to be(true)
          expect(board.sensitivity.gates?(read_of(real), cwd: base)).to be(true)
          expect(board.sensitivity.gates?(write, cwd: base)).to be(true)
        end
      end
    end
  end

  describe ".for" do
    it "hands the board a live policy rather than the Null" do
      in_tree do |root, home|
        board = board_for(root, home)

        expect(board.sensitivity).not_to equal(Lain::Sensitivity::Policy::Null.instance)
        expect(board.sensitivity.gates?(read_of(File.join(root, ".env")), cwd: root)).to be(true)
      end
    end

    it "reads the answers dir and the XDG epic home as the session's read roots, and writes neither" do
      in_tree do |root, home|
        paths = paths_at(home)
        container = Lain::Epic::Home.container(config: Lain::Config.load(root:, paths: Lain::Paths.new), paths:, root:)
        policy = board_for(root, home).sensitivity

        expect(policy.read_roots).to eq([Lain::Tool::Spill.home(paths, root), container])
        expect(policy.confined(policy.bounds).writes_outside?(File.join(container, "a", "epic.md"), cwd: root))
          .to be(true)
      end
    end

    it "refuses a raw write into the XDG epic home, naming epic_write and epic_graph" do
      in_tree do |root, home|
        container = Lain::Epic::Home.container(config: Lain::Config.load(root:, paths: Lain::Paths.new),
                                               paths: paths_at(home), root:)
        write = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "write_file",
                                           input: { "path" => File.join(container, "k", "epic.md"), "content" => "x" })

        expect(board_for(root, home).sensitivity.denial(write, cwd: root))
          .to have_attributes(advice: /epic_write and epic_graph/)
      end
    end

    it "lends no epic home when epics live in the repository, which the project root already holds" do
      in_tree(config: "epics home: :repo\n") do |root, home|
        expect(board_for(root, home).sensitivity.read_roots)
          .to eq([Lain::Tool::Spill.home(paths_at(home), root)])
      end
    end

    describe "a Rust project's package caches" do
      def caches(home) = [File.join(home, ".cargo/registry/src"), File.join(home, ".cargo/git/checkouts")]

      def cargo_project(root) = File.write(File.join(root, "Cargo.toml"), "[package]\nname = \"x\"\n")

      def crate_source(home)
        File.join(home, ".cargo/registry/src/index.crates.io-1949cf8c6b5b557f/whisper-rs-0.16.0/src/lib.rs").tap do |rs|
          FileUtils.mkdir_p(File.dirname(rs))
          File.write(rs, "pub fn run() {}\n")
        end
      end

      it "reads the cargo registry sources and git checkouts as read roots, between the answers dir and epics" do
        in_tree do |root, home|
          cargo_project(root)
          paths = paths_at(home)
          container = Lain::Epic::Home.container(config: Lain::Config.load(root:, paths: Lain::Paths.new), paths:,
                                                 root:)

          expect(board_for(root, home).sensitivity.read_roots)
            .to eq([Lain::Tool::Spill.home(paths, root), *caches(home), container])
        end
      end

      it "lends the caches under CARGO_HOME where it names one, and none where it is not absolute" do
        in_tree do |root, home|
          cargo_project(root)
          project = project_at(root)
          caches_at = lambda do |env|
            described_class.read_roots(project:, paths: paths_at(home), epics: nil, env:).drop(1)
          end

          expect([caches_at.call({ "CARGO_HOME" => "/opt/cargo" }), caches_at.call({ "CARGO_HOME" => "cargo" })])
            .to eq([%w[/opt/cargo/registry/src /opt/cargo/git/checkouts], []])
        end
      end

      it "lends no other cache, leaving one the project relates to its own related entry" do
        in_tree(config: "sensitivity related: %w[~/.cache/huggingface]\n") do |root, home|
          cargo_project(root)
          policy = board_for(root, home).sensitivity

          expect(policy.read_roots & [*caches(home), File.join(home, ".cache/huggingface")]).to eq(caches(home))
          expect(policy.related_directories).to eq([File.join(home, ".cache/huggingface")])
        end
      end

      it "asks nothing of a read_file of a crate's source, nor of a bash listing of the registry" do
        in_tree do |root, home|
          cargo_project(root)
          source = crate_source(home)
          board = board_over(root, home)

          ruling = board.ladder.rule(bash_of("ls #{caches(home).first}", "cwd" => root), nil)

          expect(board.sensitivity.gates?(read_of(source), cwd: root)).to be(false)
          expect([ruling.allow?, ruling.rule]).to eq([true, "composed_term"])
        end
      end

      it "still gates a secret-shaped name inside a cache, as anywhere else" do
        in_tree do |root, home|
          cargo_project(root)
          key = File.join(File.dirname(crate_source(home), 2), "tests/key.pem")

          expect(board_for(root, home).sensitivity.gates?(read_of(key), cwd: root)).to be(true)
        end
      end
    end

    it "hands the board's guard stack the child env it is given" do
      in_tree do |root, home|
        child_env = Lain::Exec::ChildEnv.new(env: { "API_TOKEN" => "tok-abc123lowentropy" })
        board = board_for(root, home, child_env:)

        expect(board.guard_inputs.secrets.child_env).to be(child_env)
      end
    end

    it "hands the board's guard stack the tripwire stops it is given" do
      in_tree do |root, home|
        stops = Lain::Tripwire::Stops.new

        expect(board_for(root, home, stops:).guard_inputs.stops).to be(stops)
      end
    end

    describe "the lineage" do
      let(:quiet) do
        Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written: [], stat: Lain::Shell::Executable::Stat.new)
      end

      it "hands the guard stack the lineage it is given" do
        in_tree do |root, home|
          expect(board_for(root, home, fresh: quiet).guard_inputs.fresh).to be(quiet)
        end
      end
    end

    it "journals one capability_degraded naming only the file when a credentials file will not decrypt" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(root, "config"))
        File.write(File.join(root, "config/master.key"), "0" * 32)
        File.write(File.join(root, "config/credentials.yml.enc"), "not-decryptable")
        sink = []
        secrets = described_class.secrets(project: project_at(root), sensitivity: board_for(root, home).sensitivity,
                                          child_env: Lain::Exec::ChildEnv::DEFAULT, journal: sink,
                                          paths: paths_at(home))
        2.times { secrets.history.to_a }

        degraded = have_attributes(capability: :rails_credentials, requirer: "Lain::Sensitivity::RailsCredentials",
                                   provider: "config/credentials.yml.enc did not decrypt")
        expect(sink).to match([an_instance_of(Lain::Telemetry::CapabilityDegraded).and(degraded)])
      end
    end

    it "journals a degraded credentials file onto the chronicle's journal through the board's own build" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(root, "config"))
        File.write(File.join(root, "config/master.key"), "0" * 32)
        File.write(File.join(root, "config/credentials.yml.enc"), "not-decryptable")
        sink = []
        allow(chronicle).to receive(:record_journal).and_return(sink)

        board_for(root, home).guard_inputs.secrets.history.to_a

        degraded = have_attributes(capability: :rails_credentials,
                                   provider: "config/credentials.yml.enc did not decrypt")
        expect(sink).to match([an_instance_of(Lain::Telemetry::CapabilityDegraded).and(degraded)])
      end
    end

    it "hands the board's guard stack a history over the project, already priming" do
      in_tree do |root, home|
        primed = []
        allow(Lain::Sensitivity::HistoryLiterals).to receive(:new).and_wrap_original do |original, **kwargs|
          original.call(**kwargs).tap do |history|
            allow(history).to(receive(:prime).and_wrap_original { |prime| primed << history and prime.call })
          end
        end
        board = board_for(root, home)

        expect(primed).to eq([board.guard_inputs.secrets.history])
        expect(Lain::Sensitivity::HistoryLiterals).to have_received(:new).with(root:, policy: board.sensitivity,
                                                                               paths: an_instance_of(Lain::Paths),
                                                                               report: an_instance_of(Proc))
      end
    end

    it "writes the history's pointer file under the board's own state home" do
      in_tree do |root, home|
        SeedRepo.git(root, "init", "-q")

        board_for(root, home).guard_inputs.secrets.history.to_a

        paths = paths_at(home)
        container = paths.container("history-pointers", key: paths.project_hash(root))
        expect(Dir.glob(File.join(container, "pointers-*.json"))).not_to be_empty
      end
    end

    it "starts no priming thread for a board built without :primes" do
      in_tree do |root, home|
        allow(Thread).to receive(:new).and_call_original
        board_for(root, home)

        expect(Thread).not_to have_received(:new)
      end
    end

    it "primes the history in the background for an example tagged :primes", :primes do
      in_tree do |root, home|
        allow(Thread).to receive(:new).and_call_original
        board_for(root, home)

        expect(Thread).to have_received(:new).once
      end
    end

    it "hands the board the judge it is given, so auto approves what the judge approves" do
      in_tree do |root, home|
        judge = ->(**) { :approve }
        board = board_over(root, home, options: { approval: "auto" }, judge:)

        expect(board.policy_switch.call(bash_of("rm -rf build"), nil)).to be(true)
        expect(board.approvals.to_a).to eq([])
      end
    end

    it "refuses a build that names no judge" do
      in_tree do |root, home|
        expect do
          described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                              chronicle:, options: {}, model: "m", toolset:, project: project_at(root),
                              paths: paths_at(home))
        end.to raise_error(ArgumentError, /judge/)
      end
    end

    # A link's landing is a REAL path, while the home-anchored rules are spelled
    # under HOME as configured; when HOME is itself a link the two differ.
    it "refuses a link landing under a home that is itself a symlink" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(home, ".kube"))
        File.write(File.join(home, ".kube", "config"), "token: x\n")
        linked_home = File.join(File.dirname(home), "home-link")
        File.symlink(home, linked_home)
        File.symlink(File.join(linked_home, ".kube", "config"), File.join(root, "k"))

        denial = board_for(root, linked_home).sensitivity.denial(read_of("k"), cwd: root)

        expect(denial&.reason).to eq(:protected)
      end
    end

    # The two vocabularies, asserted apart. A project that RESTRICTS paths and
    # grants no call shapes must come back with a live path boundary and NO
    # remembered answer -- the `[sensitivity]` table must never arrive at the
    # deterministic rung as one. The term-approval rule is the whole chain here,
    # which is what makes its absence readable.
    it "keeps the sensitivity table out of the approval rung" do
      in_tree(config: "sensitivity denied: %w[*.secret]\n") do |root, home|
        board = board_for(root, home)

        expect(board.ladder.to_a[1].instance_variable_get(:@rules).map(&:name)).to eq(%w[composed_term])
        expect(board.sensitivity.denial(read_of(File.join(root, "a.secret")), cwd: root)&.reason).to eq(:configured)
      end
    end
  end

  # The `[tests]` table restricts where a test may be written, and a file the
  # project wrote wrong refuses the launch like every other reader of it.
  describe ".test_layout" do
    def run_at(root) = described_class.test_layout(project: project_at(root), paths: Lain::Paths.new)

    it "holds the project to the layout its [tests] table declares" do
      in_tree(config: "tests preset: :rspec, source_roots: %w[app]\n") do |root, _home|
        expect(run_at(root).guard.layout.in_force?).to be(true)
      end
    end

    it "holds a project with no [tests] table to nothing" do
      in_tree(config: "isolation retain_days: 3\n") do |root, _home|
        expect(run_at(root).guard.layout).to be(Lain::TestLayout::None)
      end
    end

    it "refuses a malformed [tests] table, naming the file and line" do
      in_tree(config: "\ntests prest: :rspec\n") do |root, _home|
        expect { run_at(root) }.to raise_error(Lain::Config::Refusal, /config\.rb:2.*prest/)
      end
    end

    # `.for` is what a chat reaches, so the run it builds is the board's.
    it "hands the board the project's layout, which every tool guard reads" do
      in_tree(config: "tests preset: :rspec, source_roots: %w[app]\n") do |root, home|
        expect(board_for(root, home).test_layout.guard.layout.in_force?).to be(true)
      end
    end
  end

  describe "a policy over recorded file facts" do
    def board_over_recorded(root, home)
      recorded = Lain::FileFacts::Recorded.new(places: [root, home])
      project = project_at(root)
      policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:),
                                             home:, root:, file_facts: recorded)
      allow(described_class).to receive(:policy).and_return(policy)
      [recorded, described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                     chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "m",
                                     toolset:, project:, paths: paths_at(home))]
    end

    it "classifies a write under its root without asking the live disk" do
      in_tree do |root, home|
        _recorded, board = board_over_recorded(root, home)
        factory = board.ladder.first.instance_variable_get(:@sensitivity)
        inside = nil

        asked = live_asks { inside = factory.confinement(nil).contains?("src/a.rb") }

        expect(asked).to eq([])
        expect(inside).to be(true)
      end
    end

    it "hands the test-layout run the policy's facts" do
      in_tree do |root, home|
        recorded, board = board_over_recorded(root, home)

        expect(board.test_layout.file_facts).to be(recorded)
      end
    end
  end

  # The file is evaluated whole, so a failure anywhere in it refuses every
  # reader: there is no table a session can carry on without.
  describe "a config that will not load" do
    {
      "an excluded program that is not a list" => %(shell exclude: "curl"),
      "a verb nothing declares" => "nosuch_verb 1",
      "a retention of zero days" => "isolation retain_days: 0",
      "an unknown test preset" => "tests preset: :nose",
      "a raise" => %(raise "boom")
    }.each do |what, line|
      it "refuses every reader at the file and line, given #{what}" do
        in_tree(config: "\n#{line}\n") do |root, home|
          project = project_at(root)
          readers = [-> { described_class.rules(project:, paths: paths_at(home)) },
                     -> { described_class.shell_verdict(project:, paths: Lain::Paths.new) },
                     -> { described_class.test_layout(project:, paths: Lain::Paths.new) },
                     -> { board_for(root, home) }]

          readers.each { |reader| expect(&reader).to raise_error(Lain::Config::Refusal, /config\.rb:2/) }
        end
      end
    end
  end

  describe ".shell_verdict" do
    def verdict_at(root) = described_class.shell_verdict(project: project_at(root), paths: Lain::Paths.new)

    it "compiles the project's own [shell] table into the capability set" do
      in_tree(config: %(shell exclude: %w[curl]\n)) do |root, _home|
        expect(verdict_at(root).call("curl http://example.com")).to be_deny
      end
    end

    # The other half of the same question: a project that says nothing
    # restricts nothing, so a session with no config behaves exactly as it did
    # before the table existed.
    it "restricts no program when the project has no table" do
      in_tree do |root, _home|
        expect(verdict_at(root).call("curl http://example.com")).to be_allow
      end
    end

    it "expands a word-leading tilde to the HOME every bash child is lent" do
      in_tree do |root, _home|
        home = Lain::WorkerEnv.default.env.fetch("HOME")
        expect(verdict_at(root).call("cat ~/x").term).to eq(Lain::Shell::Term.of(["cat", "#{home}/x"]))
      end
    end

    # Loud, and unrescued, on `.rules`' argument for the `[sensitivity]` table:
    # this one RESTRICTS, so a session running with it silently un-parsed would
    # be running with the project's refusals off.
    it "refuses a malformed [shell] table by name, and names the file" do
      in_tree(config: %(shell exclude: "curl"\n)) do |root, _home|
        expect { verdict_at(root) }
          .to raise_error(Lain::Config::Refusal, /config\.rb.*list of program names/)
      end
    end
  end

  # A whole-tool deny on a tool that asks no approval, through the stack the
  # board's guard builds, so the refusal is the one a model would read.
  describe "a remembered deny_tool, on the production path" do
    def fetched(root, home, ran)
      board = board_over(root, home)
      handler = Lain::Effect::Handler::Mock.new do |effect, _context|
        ran << effect.name
        Lain::Tool::Result.ok("fetched")
      end
      layers = Lain::CLI::ToolGuard.stack(Lain::CLI::ToolGuard::Journaled.new(journal:), board).to_a
      result = dispatch_call("web_fetch", { "url" => "https://example.com" },
                             toolset:, layers:, handler:, context: Lain::Session.new)
      [board, result]
    end

    it "refuses web_fetch naming the config's deny, and nothing runs" do
      in_tree(config: %(approval do\n  deny_tool "web_fetch"\nend\n)) do |root, home|
        ran = []
        _, result = fetched(root, home, ran)

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include('refused tool "web_fetch"', "`deny_tool`", "no approval will lift this")
        expect(ran).to be_empty
        expect(rulings).to contain_exactly(hash_including("tool" => "web_fetch", "rung" => "config",
                                                          "verdict" => "deny", "requester" => "agent"))
      end
    end

    it "runs web_fetch with no approval asked when no deny_tool names it" do
      in_tree do |root, home|
        ran = []
        board, result = fetched(root, home, ran)

        expect(result).to eq(Lain::Tool::Result.ok("fetched"))
        expect(ran).to eq(%w[web_fetch])
        expect(board.approvals.each.count).to eq(0)
      end
    end
  end

  # What this chunk's spine buys, driven through the REAL construction path: a
  # program a project ruled out becomes a NAMED REFUSAL where there was a
  # prompt. `Shell::Verdict`'s `capability_set` has existed, unwired, since it
  # was written -- `AnyProgram` permits everything and nothing in lib/ ever
  # built another -- so these examples are what make the deny path reachable in
  # production for the first time.
  describe "the project's [shell] exclusions, on the production path" do
    it "denies an excluded program at the triage rung, naming it and the session's table" do
      in_tree(config: %(shell exclude: %w[curl]\n)) do |root, home|
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("curl http://example.com"), nil)).to be(false)
        expect(rulings.first).to include("rung" => "triage", "verdict" => "deny", "faulted" => false)
        expect(rulings.first["reason"]).to include("curl", "the session's shell exclusion covers bash commands")
      end
    end

    # The half a human would otherwise lift. This rung answers BEFORE the
    # queue, so nothing parks and no surface is ever asked.
    it "parks no approval for a human, because the rung already answered" do
      in_tree(config: %(shell exclude: %w[curl]\n)) do |root, home|
        board = board_over(root, home)
        board.policy_switch.call(bash_of("curl http://example.com"), nil)

        expect(board.approvals.each.count).to eq(0)
        expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage])
      end
    end

    # And the same command with no table parks exactly as it did before any of
    # this existed, with the ladder reading as it always has -- which is what
    # makes the deny above evidence about the TABLE rather than about the rung.
    it "leaves the same command parking when the project excludes nothing" do
      in_tree do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("curl http://example.com")) do
          expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage rules])
          expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain", "faulted" => false)
        end
      end
    end

    # The exclusion is gated on the parse having COVERED the command, and that
    # gate is the honest one: a denial names a program, and a parse that was
    # not understood has no reliable name to offer. So a loop mentioning `sh`
    # abstains to a human rather than claiming a refusal it cannot ground.
    it "abstains rather than denying on a command the parser could not read" do
      in_tree(config: %(shell exclude: %w[sh]\n)) do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("for i in a; do sh; done")) do
          expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain", "faulted" => false)
        end
      end
    end

    # The same refusal one step further out: the word that would be asked about
    # is a substitution, so the name the parse reconstructs is not the name that
    # would run. Abstention is the only answer a denylist can honestly give.
    it "abstains when the program name is not one the parse stands behind" do
      in_tree(config: %(shell exclude: %w[sh]\n)) do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("$(echo sh) -c hi")) do
          expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain", "faulted" => false)
        end
      end
    end

    # IDENTITY at the construction site, on the classifier example's shape and
    # for its reason: `verdict:` has a permissive default, so dropping the
    # argument at the one call site restores it and disarms the deny path with
    # a fully green suite.
    it "hands the triage rung the session's own verdict rather than the permissive default" do
      in_tree(config: %(shell exclude: %w[curl]\n)) do |root, home|
        verdict = described_class.shell_verdict(project: project_at(root), paths: Lain::Paths.new)
        board = board_for(root, home, verdict:)

        expect(board.ladder.first.instance_variable_get(:@verdict)).to be(verdict)
      end
    end
  end

  describe "a value git history holds at a sensitive path, on the production path", :seam do
    def commit_then_delete_env(root)
      SeedRepo.derived("board build: a deleted .env", into: root) do |dir|
        File.write(File.join(dir, ".env"), "ADMIN_PIN=48291377\n")
        SeedRepo.git(dir, "add", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "add env")
        SeedRepo.git(dir, "rm", "-q", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop env")
      end
    end

    def run_bash(board, command, channel:)
      layers = Lain::CLI::ToolGuard.stack(Lain::CLI::ToolGuard::Journaled.new(journal:), board).to_a
      handler = Lain::Effect::Handler::Live.new(channel:, display: board.live_display)
      context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: board.sensitivity.root, env: {}))
      Sync do |task|
        call = task.async do
          dispatch_call("bash", { "command" => command }, toolset: board.toolset, layers:, handler:, context:)
        end
        task.with_timeout(5) { board.approvals.dequeue }.approve(surface: "tty", authority: :human)
        call.wait
      end
    end

    it "masks it in the tool result and on the live display alike" do
      in_tree do |root, home|
        commit_then_delete_env(root)
        board = board_over(root, home)
        channel = RecordingChannel.new

        result = run_bash(board, "git --git-dir=.git show HEAD~1:.env", channel:)
        shown = channel.events.map(&:bytes).join

        expect([shown, result.content]).to all(include("ADMIN_PIN=<redacted:1>"))
        expect([shown, result.content]).to all(satisfy { |text| !text.include?("48291377") })
      end
    end
  end

  # The outside-write clause is armed by the root the board hands its path
  # policy, so a board that stops passing one goes red here.
  describe "a write outside the project root, on the production path" do
    it "parks for a human, saying the write lands outside the project" do
      in_tree do |root, home|
        board = board_for(root, home)
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
        outside = File.join(File.dirname(root), "elsewhere", "main.rs")
        layers = Lain::CLI::ToolGuard.stack(Lain::CLI::ToolGuard::Journaled.new(journal:), board).to_a

        input = { "path" => outside, "content" => "x\n" }

        pending = Sync do |task|
          call = task.async { dispatch_call("write_file", input, toolset: board.toolset, layers:, context:) }
          task.with_timeout(1) { board.approvals.dequeue }.tap { _1.deny(surface: "tty", authority: :human) }
        ensure
          call&.wait
        end

        expect(pending.notes)
          .to include("outside the project, its related directories and every directory this session was given")
        expect(File.exist?(outside)).to be(false)
      end
    end
  end

  # The defect this whole group exists for: {Approval::Escalation::Triage}'s argv
  # check has been implemented and spec'd from the start and has never once run,
  # because nothing built a board that handed it a classifier. These examples
  # drive the REAL construction path -- `BoardBuild.for` and nothing injected --
  # so a call site that stops passing one goes red here rather than passing
  # everywhere and protecting nothing.
  describe "the triage rung's path classifier, on the production path" do
    def key_under(home) = File.join(home, ".ssh", "id_rsa")

    it "denies a bash call whose argv names a protected path, at the triage rung" do
      in_tree do |root, home|
        board = board_for(root, home)

        expect(board.policy_switch.call(bash_of("cat #{key_under(home)}"), nil)).to be(false)
        expect(rulings.first).to include("rung" => "triage", "verdict" => "deny", "faulted" => false)
        expect(rulings.first["reason"])
          .to include(key_under(home), Lain::Approval::Escalation::Triage::PROTECTED)
      end
    end

    # The other half of the same refusal, and the half a human would otherwise
    # lift: this rung answers BEFORE the queue, so nothing parks.
    it "parks no approval for a human, because the rung already answered" do
      in_tree do |root, home|
        board = board_for(root, home)
        board.policy_switch.call(bash_of("cat #{key_under(home)}"), nil)

        expect(board.approvals.each.count).to eq(0)
        expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage])
      end
    end

    it "leaves an ordinary command to park exactly as it did before" do
      in_tree do |root, home|
        board = board_for(root, home)

        while_parked(board, bash_of("du -sh lib")) do
          expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage rules])
          expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain", "faulted" => false)
        end
      end
    end

    it "parks a relative read after a builtin that may have moved the shell, though a judge would approve it" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(home, ".ssh"))
        File.write(File.join(root, "config"), "decoy\n")
        board = board_over(root, home, options: { approval: "auto" }, judge: ->(**) { :approve })

        parked = false
        while_parked(board, bash_of("trap 'cd ~/.ssh' DEBUG; cat config", "cwd" => root)) { parked = true }

        expect(parked).to be(true)
      end
    end

    # `cwd` is MODEL-CONTROLLED (`bash.rb:50`), so what the factory does with one
    # it cannot resolve IS the security question. Two answers are wrong and one
    # is right. Raising is a {Escalation::RUNG_BROKE} fault, and a fault turns
    # this deny into an abstention a human then approves. Falling back to
    # {Triage::AnyPath} protects nothing, which is the same disarm without the
    # fault -- and the call's cwd contributes NOTHING to classifying an absolute
    # path, so discarding the whole classifier over a bad one is over-broad
    # besides. The fallback is the SESSION's own classifier, anchored on `home`
    # and the project cwd, both of which come from the wiring.
    it "still denies a protected absolute path when the cwd cannot be resolved" do
      in_tree do |root, home|
        board = board_for(root, home)

        expect(board.policy_switch.call(bash_of("cat #{key_under(home)}", "cwd" => "bad\0dir"), nil)).to be(false)
        expect(rulings.first).to include("rung" => "triage", "verdict" => "deny", "faulted" => false)
        expect(board.approvals.each.count).to eq(0)
      end
    end

    # Every one of these is JSON a model can put in the `cwd` field, and the
    # factory has to stay TOTAL over all of them: nothing raises, nothing
    # faults, and none of them costs the refusal.
    it "denies under every hostile cwd shape a model can write, and raises on none" do
      in_tree do |root, home|
        board = board_for(root, home)
        hostile = ["bad\0dir", 42, { "a" => 1 }, true, "~nosuchuser999", [1], "",
                   (+"/tmp/\xC3\x28").force_encoding("UTF-8")]

        answers = hostile.map { |cwd| board.policy_switch.call(bash_of("cat #{key_under(home)}", "cwd" => cwd), nil) }

        expect(answers).to eq([false] * hostile.size)
        expect(rulings.map { |ruling| ruling["verdict"] }).to eq(["deny"] * hostile.size)
        expect(rulings.map { |ruling| ruling["faulted"] }).to eq([false] * hostile.size)
        expect(board.approvals.each.count).to eq(0)
      end
    end

    # A cwd it CAN resolve still anchors the relative words -- the fallback is a
    # fallback, not the whole behaviour.
    it "still anchors a relative word on the cwd the call named" do
      in_tree do |root, home|
        board = board_for(root, home)

        answer = board.policy_switch.call(bash_of("cat .kube/config", "cwd" => root), nil)

        expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain", "faulted" => false)
        # And what the abstention now COSTS, said out loud rather than left to a
        # discarded return value: anchored on the project root this path is
        # ordinary, so the term rule approves it with no human. Anchored on home
        # it would have DENIED at triage, which is what makes this the example
        # that can tell the two cwds apart.
        expect(answer).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow")
      end
    end

    # IDENTITY at the construction site, not merely behaviour, and on
    # tool_guard_spec's shape. The keyword has a default, and a default is how
    # this rung gets silently re-disarmed: deleting the argument from
    # `BoardBuild.for` restores {Triage::AnyPath} and every behavioural example
    # above still passes on a board that protects nothing.
    it "hands the triage rung a real classifier factory rather than the inert default" do
      in_tree do |root, home|
        board = board_for(root, home)
        triage = board.ladder.first
        factory = triage.instance_variable_get(:@sensitivity)

        expect(triage.name).to eq("triage")
        expect(factory).not_to be_a(Lain::Approval::Escalation::Triage::AnyPath)
        expect(factory).to be_a(described_class::Classifiers)
      end
    end
  end

  # The rung that can APPROVE, driven through a real assembled ladder rather
  # than against the rule. What is under test here is the WIRING: a rule built
  # but never appended, or appended holding a classifier that protects nothing,
  # passes every example in composed_term_spec.rb and decides nothing in a live
  # session -- which is how the three unwired guards in this codebase shipped.
  describe "the term-approval rule, on the production path" do
    it "approves a fully safe pipeline at the rules rung, with no human asked" do
      in_tree do |root, home|
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("cat README.md | head -20", "cwd" => root), nil)).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow", "faulted" => false)
        expect(rulings.last["reason"]).to start_with("composed_term:")
        expect(board.approvals.each.count).to eq(0)
      end
    end

    # The motivating pipeline from the Intent, and the one the `-r` refusal
    # narrowed: `grep -rn foo lib | wc -l` no longer qualifies, `grep -n` does.
    it "approves the non-recursive pipeline and leaves the recursive one to a human" do
      in_tree do |root, home|
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("grep -n foo lib | wc -l", "cwd" => root), nil)).to be(true)
        while_parked(board, bash_of("grep -rn foo lib | wc -l", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    # The blocker, through the shipped ladder: triage DOWNGRADES a bare denied
    # word to an abstention, so this rung is the only thing standing between
    # `cat .netrc` and an approval nobody made.
    it "leaves a denied path written as a bare word parking for a human" do
      in_tree do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("cat .netrc", "cwd" => root)) do
          expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage rules])
          expect(rulings.first).to include("rung" => "triage", "verdict" => "abstain")
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "leaves a gated credential parking for a human, though nothing denies it" do
      in_tree do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("cat .env", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    # THE BLOCKER, pinned where the review round found it: through the real
    # assembled ladder, not against the rule. `/proc/self/root` aliases `/`, so
    # a home-anchored DENIED path wearing that prefix stops matching every
    # `Rule.homed` entry -- and the deny that the plain spelling earns at triage
    # simply does not happen. Measured before the fix: approved, rules:allow,
    # no human.
    it "does not approve a denied path reached through the /proc/self/root alias" do
      in_tree do |root, home|
        board = board_over(root, home)
        aliased = bash_of("cat /proc/self/root#{home}/.kube/config", "cwd" => root)

        expect(board.policy_switch.call(bash_of("cat #{home}/.kube/config", "cwd" => root), nil)).to be(false)
        expect(board.policy_switch.call(aliased, nil)).to be(false)
        expect(rulings.last).to include("rung" => "triage", "verdict" => "deny", "final" => true)
      end
    end

    it "tells the term rule's allow from a config rule's allow, on the ruling and in the journal" do
      in_tree(config: %(approval do\n  allow "bash", command: "make check"\nend\n)) do |root, home|
        board = board_over(root, home)

        composed = board.ladder.rule(bash_of("cat README.md | head -20", "cwd" => root), nil)
        remembered = board.ladder.rule(bash_of("make check"), nil)

        expect([composed.rule, remembered.rule]).to eq(%w[composed_term remembered])
        expect(rulings.select { |ruling| ruling["verdict"] == "allow" }.map { |ruling| ruling["rule"] })
          .to eq(%w[composed_term remembered])
      end
    end

    # IDENTITY at the construction site, on the triage-factory example's shape:
    # every behavioural example above still passes on a board whose rule was
    # handed a classifier refusing nothing, so the object is asserted directly.
    it "appends the rule to the remembered chain, holding the real factory" do
      in_tree do |root, home|
        rules = board_over(root, home).ladder.to_a[1].instance_variable_get(:@rules)

        expect(rules.map(&:name)).to eq(%w[composed_term])
        expect(rules.last.instance_variable_get(:@sensitivity)).to be_a(described_class::Classifiers)
      end
    end

    # A commit runs hooks that read files the chat may have edited, so the rule
    # approving one is built only where the workspace sandbox was built to hold
    # the call: the arm says workspace and the toolset wrapped bash in it.
    it "builds the lease commit rule where the workspace sandbox was built, and nowhere else" do
      in_tree do |root, home|
        built = Lain::Approval::Judgement::Masking.new(Object.new)
        boards = { "workspace" => built, "workspace on a degraded box" => Lain::Approval::Judgement::Unmasked,
                   "reader" => built, "classes" => built, "off" => built }
        names = boards.to_h do |label, masks|
          arms = Lain::CLI::Arms.from(confine: label.split.first)
          [label, board_over(root, home, arms:, masks:).ladder.to_a[1].instance_variable_get(:@rules).map(&:name)]
        end

        expect(names).to eq("workspace" => %w[lease_commit composed_term],
                            "workspace on a degraded box" => %w[composed_term], "reader" => %w[composed_term],
                            "classes" => %w[composed_term], "off" => %w[composed_term])
      end
    end

    # The board's own child env is what the rule judges git's env by: a pass list that keeps an
    # inherited GIT_DIR makes it abstain, and the same env without that pass list does not.
    it "judges the lease commit by the env the board's child env gives git" do
      in_tree do |root, home|
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", root)
        SeedRepo.git(root, "branch", "-M", "main")
        lease = Lain::CLI::IsolationBackend.resolve("worktree", root:).acquire("board")
        path = lease.origin.path
        lent = { "PATH" => "/usr/bin", "HOME" => home.tap { FileUtils.mkdir_p(_1) },
                 "GIT_DIR" => File.join(root, ".git") }
        call = Lain::Approval::Rule::Call.for(tool: Lain::Tools::Bash.new(verdict: Lain::Shell::Verdict.new),
                                              input: { "command" => "git commit -m x", "cwd" => path })
        answers = [["GIT_DIR"], []].map do |pass|
          board = board_over(path, home, arms: Lain::CLI::Arms.from(confine: "workspace"),
                                         masks: Lain::Approval::Judgement::Masking.new(Object.new),
                                         child_env: Lain::Exec::ChildEnv.new(pass:, env: lent),
                                         resolver: Lain::Shell::Executable::Resolver.new(
                                           root: path, fresh: Lain::Shell::Executable::Resolver::NeverFresh
                                         ),
                                         worker_env: Lain::WorkerEnv.new(cwd: path, env: lent))
          rules = board.ladder.to_a[1].instance_variable_get(:@rules)
          rules.find { _1.name == "lease_commit" }.decide(call)&.verdict
        end

        expect(answers).to eq([nil, :allow])
      ensure
        lease&.release(discard: true)
      end
    end

    # The reader reaches the rule through the board's own construction, and a leased worker's chain
    # is composed again by the same lambda, so one reader answers both.
    it "hands the lease commit rule the reader of the packages that block a commit" do
      in_tree do |root, home|
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", root)
        SeedRepo.git(root, "branch", "-M", "main")
        lease = Lain::CLI::IsolationBackend.resolve("worktree", root:).acquire("board")
        path = lease.origin.path
        File.write(File.join(path, "Gemfile.lock"), "GEM\n")
        lent = { "PATH" => "/usr/bin", "HOME" => home.tap { FileUtils.mkdir_p(_1) } }
        block = Lain::Sandbox::Packages::Block.new(file: "Gemfile.lock", name: "rexml", version: "2.0.0",
                                                   state: :waiting, raw: "rexml", pin_version: "2.0.0")
        reader = Object.new.tap { |one| one.define_singleton_method(:blocking) { |_root, **| [block] } }
        call = Lain::Approval::Rule::Call.for(tool: Lain::Tools::Bash.new(verdict: Lain::Shell::Verdict.new),
                                              input: { "command" => "git add Gemfile.lock && git commit -m x",
                                                       "cwd" => path })
        board = board_over(path, home, arms: Lain::CLI::Arms.from(confine: "workspace"), blocking: reader,
                                       masks: Lain::Approval::Judgement::Masking.new(Object.new),
                                       child_env: Lain::Exec::ChildEnv.new(pass: [], env: lent),
                                       resolver: Lain::Shell::Executable::Resolver.new(
                                         root: path, fresh: Lain::Shell::Executable::Resolver::NeverFresh
                                       ),
                                       worker_env: Lain::WorkerEnv.new(cwd: path, env: lent))

        decision = board.ladder.to_a[1].instance_variable_get(:@rules).find { _1.name == "lease_commit" }.decide(call)

        expect(decision).to have_attributes(verdict: :deny, reason: a_string_including("rexml 2.0.0"))
      ensure
        lease&.release(discard: true)
      end
    end

    it "approves a reader of a file in the XDG epic home, a read root of the session" do
      in_tree do |root, home|
        board = board_over(root, home)
        epic = File.join(board.sensitivity.read_roots.last, "demo").tap { FileUtils.mkdir_p(_1) }
        File.write(File.join(epic, "epic.md"), "an epic\n")

        ruling = board.ladder.rule(bash_of("cat #{epic}/epic.md", "cwd" => root), nil)

        expect([ruling.allow?, ruling.rule]).to eq([true, "composed_term"])
      end
    end

    it "does not approve a bash write into the XDG epic home, which parks for a human" do
      in_tree do |root, home|
        board = board_over(root, home)
        epic = File.join(board.sensitivity.read_roots.last, "demo").tap { FileUtils.mkdir_p(_1) }

        while_parked(board, bash_of("tee #{epic}/epic.md", "cwd" => root)) do
          expect(rulings.map { |ruling| ruling["verdict"] }).not_to include("allow")
        end
      end
    end

    describe "a home-relative word, with the HOME the bash child is lent", :seam do
      # The bash tool holds the board's verdict, as {Lain::CLI::Wiring} hands it,
      # because the term rule reads the term off the tool it would dispatch.
      def homed_board(root, home)
        verdict = described_class.shell_verdict(project: project_at(root), paths: Lain::Paths.new, home:)
        tools = toolset.to_a.map { _1.name == "bash" ? Lain::Tools::Bash.new(verdict:) : _1 }
        board_for(root, home, verdict:, toolset: Lain::Toolset.new(tools))
      end

      def epic_under(board, home)
        epic = File.join(board.sensitivity.read_roots.last, "nyotes").tap { FileUtils.mkdir_p(_1) }
        File.write(File.join(epic, "epic.md"), "Blocked: nothing\n")
        "~/#{Pathname.new(epic).relative_path_from(home)}/epic.md"
      end

      def expect_left_by_the_rules(board, command, root)
        while_parked(board, bash_of(command, "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain"), command
        end
      end

      it "approves a reader of the XDG epic home with no model asked" do
        in_tree do |root, home|
          board = homed_board(root, home)
          epic = epic_under(board, home)

          ruling = board.ladder.rule(bash_of("grep -n Blocked #{epic}", "cwd" => root), nil)

          expect([ruling.allow?, ruling.rule]).to eq([true, "composed_term"])
        end
      end

      it "still denies a home-relative private key at triage" do
        in_tree do |root, home|
          board = homed_board(root, home)

          expect(board.policy_switch.call(bash_of("cat ~/.ssh/id_rsa", "cwd" => root), nil)).to be(false)
          expect(rulings.last).to include("rung" => "triage", "verdict" => "deny", "final" => true)
        end
      end

      it "leaves a home-relative credential parking for a human" do
        in_tree do |root, home|
          board = homed_board(root, home)

          while_parked(board, bash_of("cat ~/.env", "cwd" => root)) do
            expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
          end
        end
      end

      it "does not approve a write into the epic home" do
        in_tree do |root, home|
          board = homed_board(root, home)
          epic = epic_under(board, home)

          ["sed -i s/a/b/ #{epic}", "sort -o #{epic} #{epic}"].each { expect_left_by_the_rules(board, _1, root) }
        end
      end

      it "does not approve another user's home, the HOME itself, or a climb out of it" do
        in_tree do |root, home|
          board = homed_board(root, home)
          epic_under(board, home)

          ["cat ~other/secret", "cat ~root/x", "cat ~", "cat ~/../../etc/passwd"]
            .each { expect_left_by_the_rules(board, _1, root) }
        end
      end
    end

    it "leaves a reader of a path outside the project root parking for a human" do
      in_tree do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("cat #{home}/notes.txt", "cwd" => root)) do
          expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage rules])
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "does not approve a call whose cwd escapes the root" do
      in_tree do |root, home|
        board = board_over(root, home)

        while_parked(board, bash_of("cat README.md", "cwd" => "/")) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    # `$HOME` as the root is intent when a flag says so, and it is still no
    # boundary: everything the user owns lies under it.
    it "approves nothing automatically when the project root is the home directory" do
      in_tree do |_root, home|
        FileUtils.mkdir_p(home)
        project = Lain::Project.new(root: home, cwd: home, kind: :home, detected_by: :flag)
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                    chronicle:, options: {}, model: "m", toolset:, project:, paths: paths_at(home),
                                    judge: Lain::CLI::Switchboard::DEFERRING)

        while_parked(board, bash_of("cat README.md", "cwd" => home)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    # No marker was found, so the root is merely wherever the process started --
    # evidence of nothing, and no boundary to approve inside.
    it "approves nothing automatically when no project was detected" do
      in_tree do |root, home|
        project = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :none)
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                    chronicle:, options: {}, model: "m", toolset:, project:, paths: paths_at(home),
                                    judge: Lain::CLI::Switchboard::DEFERRING)

        while_parked(board, bash_of("cat README.md", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "leaves a named credential file inside the root to a human, on both read paths" do
      in_tree do |root, home|
        key = File.join(root, "config", "master.key")
        FileUtils.mkdir_p(File.dirname(key))
        File.write(key, "0123456789abcdef")
        board = board_over(root, home)

        while_parked(board, bash_of("cat config/master.key", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
        expect(board.sensitivity.gates?(read_of(key), cwd: root)).to be(true)
        expect(board.sensitivity.classify(key)).to have_attributes(level: :gated, reason: :credential)
      end
    end

    # A flag or config root ABOVE home holds every file its user owns: measured,
    # `cat home/notes.txt` was approved there with nobody asked.
    it "approves nothing automatically when the project root lies above the home directory" do
      in_tree do |root, home|
        FileUtils.mkdir_p(home)
        base = File.dirname(root)
        project = Lain::Project.new(root: base, cwd: base, kind: :project, detected_by: :flag)
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                    chronicle:, options: {}, model: "m", toolset:, project:, paths: paths_at(home),
                                    judge: Lain::CLI::Switchboard::DEFERRING)

        while_parked(board, bash_of("cat home/notes.txt", "cwd" => base)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    # A symlink in the checkout -- git stores them, so a clone can ship one --
    # spells a file outside the root with a path that is lexically inside it.
    # The approving rule checks where the path really lands.
    it "refuses a read through an in-root symlink to a protected file outside the root" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(home, ".config", "gh"))
        File.symlink(home, File.join(root, "h"))
        File.symlink("/", File.join(root, "link"))
        board = board_over(root, home)

        %w[h/.config/gh/hosts.yml link/etc/shadow].each do |path|
          expect(board.policy_switch.call(bash_of("cat #{path}", "cwd" => root), nil)).to be(false)
          expect(rulings.last).to include("rung" => "triage", "verdict" => "deny", "final" => true)
        end
      end
    end

    # The cwd a bash call runs in is the CLEANED one: `inner/../h` is `h`, and
    # `h` links to home, so the read below is of home's own credential file.
    it "refuses a call whose cleaned cwd lands on a protected file through a symlink" do
      in_tree do |root, home|
        FileUtils.mkdir_p([File.join(root, "lib", "deep"), File.join(home, ".config", "gh")])
        File.write(File.join(home, ".config", "gh", "hosts.yml"), "oauth_token: ghp_FAKE\n")
        File.symlink(home, File.join(root, "h"))
        File.symlink(File.join(root, "lib", "deep"), File.join(root, "inner"))
        board = board_over(root, home)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
        call = bash_of("cat .config/gh/hosts.yml", "cwd" => "inner/../h")

        expect(board.policy_switch.call(call, session)).to be(false)
        expect(rulings.last).to include("rung" => "triage", "verdict" => "deny", "final" => true)
      end
    end

    # The name classifier reads no bytes, so a key under an ordinary name was
    # released by `cat` while `read_file` of the same file masked it. Driven
    # through the assembled board, over files on disk.
    it "leaves a 0600 file behind an ordinary name parking for a human" do
      in_tree do |root, home|
        key = File.join(root, "deploy_key")
        File.write(key, "opaque bytes\n")
        File.chmod(0o600, key)
        board = board_over(root, home)

        while_parked(board, bash_of("cat deploy_key", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "leaves a world-readable file holding a private key parking for a human" do
      in_tree do |root, home|
        notes = File.join(root, "notes.txt")
        File.write(notes, "-----BEGIN PRIVATE KEY-----\nMIIBVgIBADANBgkqhkiG9w0BAQEFAASCAUAwggE8AgEAAkEAqwertyuiop\n" \
                          "-----END PRIVATE KEY-----\n")
        File.chmod(0o644, notes)
        board = board_over(root, home)

        while_parked(board, bash_of("cat notes.txt", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "approves an ordinary read of a file that exists, with nobody asked" do
      in_tree do |root, home|
        readme = File.join(root, "README.md")
        File.write(readme, "# A project\n\nNothing to see.\n")
        File.chmod(0o644, readme)
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("cat README.md | head -20", "cwd" => root), nil)).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow")
      end
    end

    it "settles sleep by the rules rung under auto, never asking the judge" do
      in_tree do |root, home|
        asked = []
        board = board_over(root, home, options: { approval: "auto" }, judge: ->(**) { asked.push(:judge) && :deny })

        expect(board.policy_switch.call(bash_of("sleep 1", "cwd" => root), nil)).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow", "rule" => "composed_term")
        expect(asked).to eq([])
      end
    end

    it "approves a read-only probe with nobody asked, sequences included" do
      in_tree do |root, home|
        board = board_over(root, home)

        ["pwd", "ls -la", "pwd && ls -la", "which cargo", "rustc --version"].each do |command|
          expect(board.policy_switch.call(bash_of(command, "cwd" => root), nil)).to be(true)
          expect(rulings.last).to include("rung" => "rules", "verdict" => "allow")
        end
        expect(board.approvals.each.count).to eq(0)
      end
    end

    it "leaves a rustup proxy's --version and a listing of credentials parking for a human" do
      in_tree do |root, home|
        File.write(File.join(root, "rust-toolchain.toml"), "[toolchain]\npath = \"/proc/self/cwd/tc\"\n")
        FileUtils.mkdir_p(File.join(root, "keys"))
        File.write(File.join(root, "keys", "id_rsa"), "opaque\n")
        board = board_over(root, home)

        ["rustc --version", "ls -la keys"].each do |command|
          while_parked(board, bash_of(command, "cwd" => root)) do
            expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
          end
        end
      end
    end

    it "leaves each probe hazard parking for a human" do
      in_tree do |root, home|
        board = board_over(root, home)

        ["ls -R", "ls --recursive", "ls -L link", "rustc -V", "rustc --version extra", "./x --version",
         "mytool --version"].each do |command|
          while_parked(board, bash_of(command, "cwd" => root)) do
            expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
          end
        end
      end
    end

    # Over the real file, whose base64 blob is a high-entropy run: the approval
    # holds only while the detector knows a public key is not a secret.
    it "still approves the public half of a key pair with nobody asked" do
      in_tree do |root, home|
        pub = File.join(root, "id_ed25519.pub")
        line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRIVMdBD52mo93GQUaBiP1vMNsCtBXvXV5RzHSnbH8E dev@example.com"
        File.write(pub, "#{line}\n")
        File.chmod(0o644, pub)
        expect(File.file?(pub)).to be(true)
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("cat id_ed25519.pub", "cwd" => root), nil)).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow")
      end
    end
  end

  # The auto ladder under `--confine classes`, handed a resolver and a worker
  # env as Wiring hands them, and a judge that records being asked so "left
  # to the judge" is observable without parking.
  describe "the term-approval rule, ruled by the resolved class" do
    let(:asked) { [] }
    let(:judge) { ->(**) { asked.push(:judge) && :deny } }

    # By default the lineage starts in the future, so no file reads as fresh.
    def classed_board(root, home, path:, confine: :classes, since: Time.now + 3600)
      fresh = Lain::Shell::Executable::Fresh.for_lineage([], clock: -> { since })
      board_over(root, home, options: { approval: "auto" }, judge:,
                             arms: Lain::CLI::Arms.from(confine: confine.to_s),
                             resolver: Lain::Shell::Executable::Resolver.new(root:, fresh:),
                             worker_env: Lain::WorkerEnv.new(cwd: root, env: { "PATH" => path }))
    end

    def planted_cat(dir)
      FileUtils.mkdir_p(dir)
      File.join(dir, "cat").tap do |cat|
        File.write(cat, "#!/bin/sh\nexec /usr/bin/cat \"$@\"\n")
        File.chmod(0o755, cat)
      end
      dir
    end

    it "allows a system stage, naming the file that runs" do
      in_tree do |root, home|
        File.write(File.join(root, "README.md"), "# A project\n")
        board = classed_board(root, home, path: "/usr/bin")

        expect(board.policy_switch.call(bash_of("cat README.md", "cwd" => root), nil)).to be(true)
        expect(rulings.last).to include("rung" => "rules", "verdict" => "allow", "rule" => "composed_term")
        expect(rulings.last["reason"]).to include("/usr/bin/cat")
        expect(asked).to eq([])
      end
    end

    it "leaves a project file to the judge" do
      in_tree do |root, home|
        File.write(File.join(root, "README.md"), "# A project\n")
        board = classed_board(root, home, path: "#{planted_cat(File.join(root, "bin"))}:/usr/bin")

        expect(board.policy_switch.call(bash_of("cat README.md", "cwd" => root), nil)).to be(false)
        expect(rulings.find { |ruling| ruling["rung"] == "rules" }).to include("verdict" => "abstain")
        expect(asked).to eq([:judge])
      end
    end

    it "rules a leased child by its own PATH" do
      in_tree do |root, home|
        checkout = File.join(File.dirname(root), "lease")
        File.write(File.join(FileUtils.mkdir_p(checkout).first, "x"), "x\n")
        # The lineage starts in the future, so nothing is fresh: the planted cat
        # is refused for lying in the checkout, not for being new.
        board = classed_board(root, home, path: "/usr/bin")
        leased = Lain::WorkerEnv.new(cwd: checkout, checkout:,
                                     env: { "PATH" => "#{planted_cat(File.join(checkout, "bin"))}:/usr/bin" })

        expect(board.policy_for(leased).call(bash_of("cat x", "cwd" => checkout), nil)).to be(false)
        expect(asked).to eq([:judge])
        expect(board.policy_switch.call(bash_of("cat README.md", "cwd" => root), nil)).to be(true)
      end
    end

    it "changes nothing under --confine off" do
      in_tree do |root, home|
        File.write(File.join(root, "README.md"), "# A project\n")
        board = classed_board(root, home, path: "#{planted_cat(File.join(root, "bin"))}:/usr/bin", confine: :off)

        expect(board.policy_switch.call(bash_of("cat README.md", "cwd" => root), nil)).to be(true)
        expect(asked).to eq([])
      end
    end
  end

  # An exemption subtracts from the gated half, so one pattern broad enough to
  # lift a whole class of credential names is the table turned off by a
  # different spelling -- `.*` loaded and ungated every dot-named credential.
  describe "an exemption that lifts a class of credentials" do
    it "refuses the chat at load, naming the config file and the entries it would lift" do
      in_tree(config: %(sensitivity exempt: %w[.*]\n)) do |root, home|
        expect { board_for(root, home) }
          .to raise_error(Lain::Config::Refusal, %r{\.lain/config\.rb.*exempt.*\.env.*\.envrc}m)
      end
    end

    # APPENDED and not prepended, which is the precedence: a human's remembered
    # refusal of a call shape still wins over an allowlisted pipeline.
    it "keeps a remembered answer ahead of it, so a human's refusal still wins" do
      in_tree do |root, home|
        shape = %(command: "cat README.md | head -20", cwd: #{root.inspect})
        write_config(root, %(approval do\n  deny "bash", #{shape}\nend\n), paths: paths_at(home))
        board = board_over(root, home)
        rules = board.ladder.to_a[1].instance_variable_get(:@rules)

        expect(rules.map(&:name)).to eq(%w[remembered composed_term])
        expect(board.policy_switch.call(bash_of("cat README.md | head -20", "cwd" => root), nil)).to be(false)
        expect(rulings.last["reason"]).to start_with("remembered:")
      end
    end

    # The exclusion reaches this rule as a verdict DENY carrying no term, so
    # predicate 1 refuses it -- and triage answers first regardless, which is
    # what makes the ordering a convenience rather than the safety property.
    it "does not approve an excluded program that is on the allowlist" do
      in_tree(config: %(shell exclude: %w[cat]\n)) do |root, home|
        board = board_over(root, home)

        expect(board.policy_switch.call(bash_of("cat README.md | head -20", "cwd" => root), nil)).to be(false)
        expect(rulings.map { |ruling| ruling["rung"] }).to eq(%w[triage])
      end
    end
  end

  # A committed config names project files from the root, wherever the checkout
  # lives. Driven from a real config file through the board every attended chat
  # is built from, and through the real tools its listing half guards.
  describe "a project-anchored [sensitivity] pattern, on the production path" do
    def write(root, name, body, mode: 0o644)
      File.join(root, name).tap do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, body)
        File.chmod(mode, path)
      end
    end

    def listed(board, root, name, tool, input)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
      stack = Lain::Middleware::Stack.new([Lain::Middleware::WithholdSecretPaths.new(filter: board.sensitivity.filter)])
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)
      stack.call({ effect:, context: session }) do |inner|
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: inner.fetch(:context))
        inner.merge(result: tool.call(input, invocation))
      end.fetch(:result).content
    end

    it "refuses a read inside an anchored denied directory, and withholds it from a listing and a grep", :seam do
      in_tree(config: %(sensitivity denied: %w[/vault/]\n)) do |root, home|
        write(root, "vault/a.txt", "TOKEN=inside\n")
        write(root, "notes.txt", "TOKEN=outside\n")
        board = board_for(root, home)

        expect(board.sensitivity.denial(read_of("vault/a.txt"), cwd: root)).to have_attributes(reason: :configured)
        expect(board.sensitivity.denial(read_of(File.join(root, "vault", "a.txt")), cwd: root)).not_to be_nil
        listing = listed(board, root, "list_files", Lain::Tools::ListFiles.new, { "path" => ".", "recursive" => true })
        hits = listed(board, root, "grep", Lain::Tools::Grep.new, { "pattern" => "TOKEN", "path" => "." })

        expect(listing).to include("notes.txt", "withheld (configured")
        expect(listing).not_to include("vault")
        expect(hits).to include("notes.txt:1:", "1 match withheld (configured)")
        expect(hits).not_to include("inside")
      end
    end

    it "reads an anchored exempt file without a prompt, while cat of it still parks for a human" do
      in_tree(config: %(sensitivity exempt: %w[/fixtures/.env]\n)) do |root, home|
        fixture = write(root, "fixtures/.env", "PLAIN=value\n")
        write(root, ".env", "PLAIN=value\n")
        board = board_over(root, home)

        expect(board.sensitivity.gates?(read_of(fixture), cwd: root)).to be(false)
        expect(board.sensitivity.gates?(read_of("fixtures/.env"), cwd: root)).to be(false)
        expect(board.sensitivity.gates?(read_of(File.join(root, ".env")), cwd: root)).to be(true)
        while_parked(board, bash_of("cat fixtures/.env", "cwd" => root)) do
          expect(rulings.last).to include("rung" => "rules", "verdict" => "abstain")
        end
      end
    end

    it "withholds a directory's contents from a read, a listing and a grep when the denial has no trailing slash",
       :seam do
      in_tree(config: %(sensitivity denied: %w[/vault]\n)) do |root, home|
        write(root, "vault/a.txt", "TOKEN=inside\n")
        write(root, "notes.txt", "TOKEN=outside\n")
        board = board_for(root, home)

        listing = listed(board, root, "list_files", Lain::Tools::ListFiles.new, { "path" => ".", "recursive" => true })
        hits = listed(board, root, "grep", Lain::Tools::Grep.new, { "pattern" => "TOKEN", "path" => "." })

        expect(board.sensitivity.denial(read_of("vault/a.txt"), cwd: root)).to have_attributes(reason: :configured)
        expect(listing).not_to include("vault")
        expect(hits).to include("notes.txt:1:")
        expect(hits).not_to include("inside")
      end
    end

    it "refuses an exemption naming a directory that exists, though it carries no trailing slash" do
      in_tree(config: %(sensitivity exempt: %w[/fixtures]\n)) do |root, home|
        write(root, "fixtures/.env", "PLAIN=value\n")

        expect { board_for(root, home) }
          .to raise_error(Lain::Config::Refusal, %r{\.lain/config\.rb.*exempt.*"/fixtures"}m)
      end
    end

    it "refuses an anchored directory exemption at load, naming the pattern" do
      in_tree(config: %(sensitivity exempt: %w[/fixtures/]\n)) do |root, home|
        expect { board_for(root, home) }
          .to raise_error(Lain::Config::Refusal, %r{\.lain/config\.rb.*exempt.*"/fixtures/"}m)
      end
    end

    # The same table reaches the triage and approving rungs through the factory,
    # anchored on the same root the policy uses.
    it "anchors the factory's classifiers on the project root, not on the call's cwd" do
      in_tree(config: %(sensitivity denied: %w[/vault/]\n)) do |root, home|
        FileUtils.mkdir_p(File.join(root, "lib"))
        project = project_at(root)
        paths = paths_at(home)
        factory = described_class.classifiers(project:, paths:, table: described_class.rules(project:, paths:))

        expect(factory.call(File.join(root, "lib")).classify("../vault/a.txt")).to be_denied
        expect(factory.call("bad\0dir").classify(File.join(root, "vault", "a.txt"))).to be_denied
      end
    end

    it "anchors on the project root even where the root confines nothing" do
      in_tree(config: %(sensitivity denied: %w[/vault/]\n)) do |root, home|
        project = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :none)
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                    chronicle:, options: {}, model: "m", toolset:, project:, paths: paths_at(home),
                                    judge: Lain::CLI::Switchboard::DEFERRING)

        expect(board.policy_switch.call(bash_of("cat #{root}/vault/a.txt", "cwd" => root), nil)).to be(false)
        expect(rulings.first).to include("rung" => "triage", "verdict" => "deny")
      end
    end
  end

  # The factory's own seam. Everything it needs to anchor on comes from the
  # WIRING -- `home` from {Paths}, `cwd` from the resolved {Project} -- so a
  # value it cannot use is a startup bug and belongs at startup. Built eagerly
  # for exactly that reason: a lazily-discovered bad home made the rung inert
  # for the whole session and said nothing, and the only thing making that loud
  # was that `.for` happens to evaluate `sensitivity:` before `classifiers:`.
  # Loudness must not rest on Ruby's keyword evaluation order.
  describe described_class::Classifiers do
    it "refuses a home it cannot anchor on, at construction rather than per call" do
      expect { described_class.new(home: "", cwd: "/tmp") }
        .to raise_error(ArgumentError, /home must be an absolute path/)
      expect { described_class.new(home: "/", cwd: "/tmp") }
        .to raise_error(ArgumentError, /home must not be the filesystem root/)
    end

    it "refuses a session cwd it cannot anchor on, for the same reason" do
      expect { described_class.new(home: "/home/u", cwd: "relative") }
        .to raise_error(ArgumentError, /cwd must be an absolute path/)
      expect { described_class.new(home: "/home/u", cwd: nil) }
        .to raise_error(ArgumentError, /cwd must be an absolute path/)
    end

    # Total over the model's half regardless, which is the asymmetry that
    # matters: the wiring's values are refused loudly, and the model's are
    # absorbed onto the session's own classifier.
    it "answers a real classifier for a cwd nothing could resolve" do
      factory = described_class.new(home: "/home/u", cwd: "/home/u/work")

      expect(factory.call("bad\0dir").denied?("/home/u/.ssh/id_rsa")).to be(true)
      expect(factory.call(nil).denied?("/home/u/.ssh/id_rsa")).to be(true)
    end

    # The same fallback would be fail-OPEN for the root predicate: the session's
    # cwd is inside the root by construction, so falling back to it would place
    # an unresolvable call inside the project. The root answer fails CLOSED.
    it "confines nothing for a cwd nothing could resolve, where the classifier falls back" do
      in_tree do |root, home|
        factory = described_class.new(home:, cwd: root, confinement: Lain::Approval::Root.new(root))

        expect(factory.confinement(nil).contains?("README.md")).to be(true)
        expect(factory.confinement("lib").contains?("../README.md")).to be(true)
        expect(factory.confinement("bad\0dir").contains?("README.md")).to be(false)
        expect(factory.confinement(42).contains?("README.md")).to be(false)
        expect(factory.confinement("/").contains?(root.delete_prefix("/"))).to be(false)
      end
    end

    # A root that is not a real directory has no real path to be under, and
    # the real half of the question fails closed on it.
    it "confines nothing under a root that does not exist" do
      factory = described_class.new(home: "/home/u", cwd: "/home/u/work",
                                    confinement: Lain::Approval::Root.new("/home/u/work"))

      expect(factory.confinement(nil).contains?("README.md")).to be(false)
    end

    # Closed by default, so a factory built without a confinement -- the triage
    # rung's own examples build one -- can never be the thing that approves.
    it "confines nothing when it was given no confinement" do
      expect(described_class.new(home: "/home/u", cwd: "/home/u/work").confinement(nil).contains?("x")).to be(false)
    end

    # The directory the command will really run in, which this factory has to
    # resolve anyway to answer the root question -- so it says the answer
    # rather than making a per-word caller resolve the same cwd again. It is
    # exactly the landing of `.`, and the approving rule reads it once per
    # decision instead of once per word.
    it "names the landing of the cwd it already resolved" do
      in_tree do |root, home|
        FileUtils.mkdir_p(File.join(root, "docs"))
        File.symlink(File.join(root, "docs"), File.join(root, "manual"))
        factory = described_class.new(home:, cwd: root, confinement: Lain::Approval::Root.new(root))

        expect(factory.confinement(nil).real_landing).to eq(root)
        expect(factory.confinement("manual").real_landing).to eq(File.join(root, "docs"))
        expect(factory.confinement("manual").real_landing).to eq(factory.confinement("manual").landing_of("."))
      end
    end

    # This factory is documented never to raise, so every confinement it hands
    # back answers every message -- including the one that confines nothing,
    # which the approving rule short-circuits past and never asks. Totality,
    # not a live caller: the unresolved spelling is the answer because nobody
    # is there to need a resolved one.
    it "answers a landing even where it confines nothing, rather than raising" do
      factory = described_class.new(home: "/home/u", cwd: "/home/u/work")

      expect(factory.confinement("bad\0dir").real_landing).to eq("/home/u/work")
    end

    describe "#content" do
      def confined_factory(home, root)
        described_class.new(home:, cwd: root, confinement: Lain::Approval::Root.new(root))
      end

      def put(root, name, body, mode: 0o644)
        File.join(root, name).tap do |path|
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, body)
          File.chmod(mode, path)
        end
      end

      it "admits a world-readable regular file with no region in it" do
        in_tree do |root, home|
          put(root, "lib/app.rb", "puts 1\n")

          expect(confined_factory(home, root).content(nil).admits?("lib/app.rb")).to be(true)
          expect(confined_factory(home, root).content("lib").admits?("app.rb")).to be(true)
        end
      end

      it "refuses a regular file that is not world-readable" do
        in_tree do |root, home|
          put(root, "deploy_key", "opaque\n", mode: 0o640)

          expect(confined_factory(home, root).content(nil).admits?("deploy_key")).to be(false)
        end
      end

      it "refuses a world-readable file whose first bytes carry a region" do
        in_tree do |root, home|
          put(root, "notes.txt", "API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n")

          expect(confined_factory(home, root).content(nil).admits?("notes.txt")).to be(false)
        end
      end

      # The scan is bounded because it is paid on every judged call, and what it
      # did not read it does not vouch for: `tail` prints exactly those bytes.
      it "refuses a file larger than the scan, whatever lies past it" do
        in_tree do |root, home|
          put(root, "big.log", "#{"x" * (64 * 1024)}\nplain\n")
          put(root, "exact.log", "x" * (64 * 1024))
          factory = confined_factory(home, root)

          expect(factory.content(nil).admits?("big.log")).to be(false)
          expect(factory.content(nil).admits?("exact.log")).to be(true)
        end
      end

      it "judges the file a symlink lands on, not the link" do
        in_tree do |root, home|
          put(root, "keys/deploy", "opaque\n", mode: 0o600)
          File.symlink(File.join(root, "keys", "deploy"), File.join(root, "keylink"))

          expect(confined_factory(home, root).content(nil).admits?("keylink")).to be(false)
        end
      end

      # The name is the classifier's question, asked by the predicate before
      # this one; a second name rule here would be a second table to drift.
      it "judges a file by its bytes alone, whatever its name says" do
        in_tree do |root, home|
          %w[password.txt secrets/prod.yml].each { |name| put(root, name, "hunter2\n") }
          factory = confined_factory(home, root)

          expect(%w[password.txt secrets/prod.yml].map { |word| factory.content(nil).admits?(word) }).to all(be(true))
        end
      end

      # A word that names nothing on disk -- a flag, a pattern, a file not yet
      # there -- has no bytes to ask about; and `grep -n foo lib` reads no
      # directory as content.
      it "admits a word naming nothing, and a directory" do
        in_tree do |root, home|
          FileUtils.mkdir_p(File.join(root, "lib"))
          FileUtils.chmod(0o700, File.join(root, "lib"))
          factory = confined_factory(home, root)

          expect(%w[-n foo missing.txt lib].map { |word| factory.content(nil).admits?(word) }).to all(be(true))
        end
      end

      # Nothing outside the root is opened to answer, and the content answer
      # fails closed wherever the root answer does.
      it "admits nothing the confinement does not contain" do
        in_tree do |root, home|
          FileUtils.mkdir_p([root, home])
          outside = put(home, "notes.txt", "plain\n")
          factory = confined_factory(home, root)

          expect(factory.content(nil).admits?(outside)).to be(false)
          expect(factory.content("bad\0dir").admits?("missing.txt")).to be(false)
          expect(described_class.new(home:, cwd: root).content(nil).admits?("missing.txt")).to be(false)
        end
      end

      # A FIFO blocks an open for read until a writer arrives, and a device can
      # block a read forever. Neither may hang the ladder, and neither is a file
      # whose bytes can be asked about, so neither is admitted.
      it "refuses a named pipe without blocking on it" do
        in_tree do |root, home|
          FileUtils.mkdir_p(root)
          File.mkfifo(File.join(root, "pipe"))
          factory = confined_factory(home, root)

          allow(File).to receive(:open).and_call_original

          answer = Timeout.timeout(2) { factory.content(nil).admits?("pipe") }

          expect(answer).to be(false)
          expect(File).not_to have_received(:open).with(File.join(root, "pipe"), anything)
        end
      end

      # The path is judged, then opened, and it can change in between. Each swap
      # below is REAL, made on disk the moment the pre-open check has answered.
      describe "a path swapped between the check and the open" do
        def swap_after_check(path)
          allow(File).to receive(:file?).and_wrap_original do |original, asked|
            original.call(asked).tap { yield if asked == path }
          end
        end

        # Opened non-blocking, or the open waits for a writer forever; and the
        # descriptor is asked again, or a writer-less FIFO reads as an empty,
        # clean file.
        it "refuses a regular file that became a named pipe, without blocking" do
          in_tree do |root, home|
            path = put(root, "notes.txt", "plain\n")
            swap_after_check(path) do
              File.delete(path)
              File.mkfifo(path)
            end

            answer = Timeout.timeout(2) { confined_factory(home, root).content(nil).admits?("notes.txt") }

            expect(answer).to be(false)
          end
        end

        # The word's landing is already resolved, so a link at the open is a
        # swap, and following it would read a file nothing placed in the root.
        it "refuses a regular file that became a link to a clean file outside the root" do
          in_tree do |root, home|
            outside = put(home, "clean.txt", "plain\n")
            path = put(root, "notes.txt", "plain\n")
            swap_after_check(path) do
              File.delete(path)
              File.symlink(outside, path)
            end

            expect(confined_factory(home, root).content(nil).admits?("notes.txt")).to be(false)
          end
        end
      end
    end

    # A leased worker runs its commands in its own checkout, which sits outside
    # the project root, so the factory it is judged by is anchored there.
    describe "#for" do
      def leased_at(checkout) = Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:)

      def project_factory(root, home, table: Lain::Sensitivity::Rules.empty)
        described_class.new(home:, cwd: root, rules: table, root:, confinement: Lain::Approval::Root.new(root))
      end

      def in_checkout(config: nil)
        in_tree(config:) do |root, home|
          checkout = File.join(File.dirname(root), "lease")
          FileUtils.mkdir_p([checkout, home, File.join(root, "lib")])
          yield(root, home, checkout)
        end
      end

      it "answers itself for a worker no lease cut a checkout for" do
        in_checkout do |root, home, checkout|
          factory = project_factory(root, home)

          expect(factory.for(Lain::WorkerEnv.new(cwd: File.join(root, "lib"), env: {}))).to be(factory)
          expect(factory.for(Lain::WorkerEnv.new(cwd: checkout, env: {}))).to be(factory)
        end
      end

      it "confines a leased worker's words to its checkout, where the project's factory confines them to the root" do
        in_checkout do |root, home, checkout|
          File.write(File.join(checkout, "README.md"), "a readme\n")
          leased = project_factory(root, home).for(leased_at(checkout))

          expect(leased.confinement(nil).contains?("README.md")).to be(true)
          expect(leased.confinement(checkout).contains?("README.md")).to be(true)
          expect(leased.confinement(root).contains?("README.md")).to be(false)
          expect(leased.content(nil).admits?("README.md")).to be(true)
        end
      end

      it "asks what a word holds in the checkout, following a link there" do
        in_checkout do |root, home, checkout|
          File.write(File.join(checkout, "key.txt"), "opaque\n")
          File.chmod(0o600, File.join(checkout, "key.txt"))
          File.symlink("key.txt", File.join(checkout, "keylink"))

          expect(project_factory(root, home).for(leased_at(checkout)).content(nil).admits?("keylink")).to be(false)
          expect(project_factory(root, home).content(nil).admits?("keylink")).to be(true)
        end
      end

      def table_at(root, home) = Lain::CLI::Wiring::BoardBuild.rules(project: project_at(root), paths: paths_at(home))

      # The checkout carries a copy of the tracked tree, and the project's own is
      # one absolute word away, so an anchored pattern denies under either root.
      it "denies an anchored pattern under the checkout AND under the project root, and its home rules as before" do
        in_checkout(config: %(sensitivity denied: %w[/vault/]\n)) do |root, home, checkout|
          leased = project_factory(root, home, table: table_at(root, home)).for(leased_at(checkout))

          expect(leased.call(nil).denied?("vault/token")).to be(true)
          expect(leased.call(nil).denied?(File.join(root, "vault", "token"))).to be(true)
          expect(leased.call("bad\0dir").denied?(File.join(root, "vault", "token"))).to be(true)
          expect(leased.call(nil).denied?(File.join(home, ".ssh", "id_rsa"))).to be(true)
          expect(leased.call(nil).denied?("README.md")).to be(false)
        end
      end

      it "gates an anchored pattern under either root, and answers the stricter of the two verdicts" do
        config = %(sensitivity gated: %w[/notes/], exempt: %w[/fixtures/.env]\n)
        in_checkout(config:) do |root, home, checkout|
          leased = project_factory(root, home, table: table_at(root, home)).for(leased_at(checkout))

          expect(leased.call(nil).classify(File.join(root, "notes", "a.txt"))).to be_gated
          expect(leased.call(nil).classify("notes/a.txt")).to be_gated
          expect(leased.call(nil).classify("fixtures/.env")).to be_gated
        end
      end

      it "confines a leased worker to its checkout alone, whichever root denies" do
        in_checkout(config: %(sensitivity denied: %w[/vault/]\n)) do |root, home, checkout|
          leased = project_factory(root, home, table: table_at(root, home)).for(leased_at(checkout))

          expect(leased.confinement(nil).contains?(File.join(root, "README.md"))).to be(false)
        end
      end

      it "answers the checkout-anchored factory itself when the checkout is the project root" do
        in_checkout do |root, home|
          leased = project_factory(root, home).for(leased_at(root))

          expect(leased.call(nil)).to be_a(Lain::Sensitivity)
        end
      end

      it "confines nothing in a checkout holding the home directory" do
        in_checkout do |root, home|
          above = File.dirname(home)

          expect(project_factory(root, home).for(leased_at(above)).confinement(nil).contains?("README.md"))
            .to be(false)
        end
      end

      # A root the parent confines nothing under -- a home, or a directory
      # nothing detected -- gives its workers nothing to be confined to either.
      it "confines nothing for a worker of a factory that confines nothing" do
        in_checkout do |root, home, checkout|
          File.write(File.join(checkout, "README.md"), "a readme\n")
          unconfined = described_class.new(home:, cwd: root, root:)

          expect(unconfined.for(leased_at(checkout)).confinement(nil).contains?("README.md")).to be(false)
        end
      end
    end
  end

  describe ".classifiers" do
    def confined?(project, home, word)
      described_class.classifiers(project:, paths: paths_at(home), table: Lain::Sensitivity::Rules.empty)
                     .confinement(nil).contains?(word)
    end

    it "confines a detected project to its root" do
      in_tree do |root, home|
        expect(confined?(project_at(root), home, "README.md")).to be(true)
        expect(confined?(project_at(root), home, "../elsewhere")).to be(false)
      end
    end

    it "confines nothing when the root is the home directory or nothing was detected" do
      in_tree do |root, home|
        FileUtils.mkdir_p(home)
        homed = Lain::Project.new(root: home, cwd: home, kind: :home, detected_by: :flag)
        undetected = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :none)

        expect(confined?(homed, home, "README.md")).to be(false)
        expect(confined?(undetected, home, "README.md")).to be(false)
      end
    end

    # Equality missed a root spelled differently from HOME, and a root ABOVE
    # it -- `--root /home` -- holds everything its users own just as surely.
    it "confines nothing when the root contains the home directory, however HOME is spelled" do
      in_tree do |root, home|
        FileUtils.mkdir_p(home)
        base = File.dirname(root)
        above = Lain::Project.new(root: base, cwd: base, kind: :project, detected_by: :flag)
        same = Lain::Project.new(root: home, cwd: home, kind: :project, detected_by: :git)

        expect(confined?(above, home, "home/notes.txt")).to be(false)
        expect(confined?(same, "#{home}/", "notes.txt")).to be(false)
      end
    end
  end

  describe Lain::CLI::Wiring::BoardBuild::Classifiers::Strictest do
    def answering(level, reason)
      verdict = Lain::Sensitivity::Verdict.new(level:, reason:)
      Struct.new(:verdict) { def classify(_path) = verdict }.new(verdict)
    end

    def strictest(*answers) = described_class.of(answers.map { answering(*_1) }).classify("x")

    it "takes an exemption over an ordinary match, whichever root answers first" do
      expect([strictest(%i[ordinary none], %i[ordinary exempt]), strictest(%i[ordinary exempt], %i[ordinary none])])
        .to all(have_attributes(reason: :exempt))
    end

    it "takes a secret-naming match over a credential one, whichever root answers first" do
      expect([strictest(%i[gated credential], %i[gated named]), strictest(%i[gated named], %i[gated credential])])
        .to all(have_attributes(reason: :named))
    end
  end

  # The answers dir a spawner spills into, read off the session's own paths,
  # so a leased parent's guard holds the same dir the spill was written to.
  describe "the answers root the guard is built over" do
    it "is the project's answers dir under the injected state home, not the process's" do
      in_tree do |root, home|
        state = File.join(File.dirname(home), "elsewhere-state")
        paths = Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => state })
        board = described_class.for(human: Lain::CLI::Human.new(kind: :terminal),
                                    chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "m",
                                    toolset:, project: project_at(root), paths:)

        expect(board.sensitivity.read_roots.first).to eq(Lain::Tool::Spill.home(paths, root))
        expect(board.sensitivity.read_roots.first).to start_with(File.join(state, "lain", "answers"))
      end
    end
  end
end

RSpec.configure do |config|
  config.append_after(:each, :joins_primes) do
    leaked = @primed_threads.select(&:alive?)
    raise "#{leaked.size} priming thread(s) outlived the example" if leaked.any?
  end
end

RSpec.describe QuietPriming do
  let(:ledger) { described_class::Ledger.new(timeout: 0.2) }

  it "ends the priming thread of a :primes example before the example is over", :joins_primes, :primes do
    primer = Class.new do
      def prime
        @priming = Thread.new { sleep 0.05 }
        self
      end
    end
    primer.prepend(described_class::Prime)
    @primed_threads = [primer.new.prime.instance_variable_get(:@priming)]

    expect(@primed_threads.size).to eq(1)
  end

  it "kills a priming thread that outlives its bound and names the example" do
    hung = Thread.new { sleep }
    ledger.started(hung)

    expect { ledger.join_started("hung example") }.to raise_error(/hung example/)
    expect(hung.join(1)).to be(hung)
  end

  it "fails loudly when a primed object no longer holds its priming thread" do
    renamed = Class.new { def prime = self }
    renamed.prepend(described_class::Prime)
    described_class::LEDGER.allowed = true

    expect { renamed.new.prime }.to raise_error(/@priming/)
  end
end
