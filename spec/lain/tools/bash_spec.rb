# frozen_string_literal: true

require "stringio"
require "tmpdir"

RSpec.describe Lain::Tools::Bash do
  subject(:tool) { described_class.new }

  let(:channel) { RecordingChannel.new }

  def invocation(tool_use_id: "tu_1")
    Lain::Tool::Invocation.new(tool_use_id:, channel:,
                               live_display: Lain::Sensitivity::Display.new(secrets: Lain::Sensitivity::Secrets::Source::DEFAULT))
  end

  # A backend whose every call raises the timeout a real one would, carrying
  # the report it is handed: the rescue-to-Result mapping with no subprocess.
  def timing_out(report)
    Class.new do
      define_method(:takes_term?) { |_term| true }
      define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
      define_method(:call) { |**| raise Lain::Exec::Timeout, report }
    end.new
  end

  # A real Exec::Local whose runner records the shape each call reached it in,
  # so which arm ran is read from the backend rather than inferred from a
  # result the rendering deliberately makes the same.
  def recording_local(run: false)
    seen = []
    real = Lain::Shell::Pipeline.new
    pipeline = lambda do |term, capture:, **options|
      seen << term
      run ? real.call(term, capture:, **options) : capture.finish(0)
    end
    [Lain::Exec::Local.new(pipeline:), seen]
  end

  def sh(command) = Lain::Shell::Term.of(["/bin/sh", "-c", command])

  def term_of(*argvs) = Lain::Shell::Term.of(*argvs)

  it "runs a command and captures its stdout" do
    result = tool.call({ command: "echo hello" }, invocation)
    expect(result).to be_ok
    expect(result.content).to include("exit status: 0")
    expect(result.content).to include("hello")
  end

  it "captures stderr alongside stdout" do
    result = tool.call({ command: "echo oops 1>&2" }, invocation)
    expect(result.content).to include("oops")
  end

  it "reports a nonzero exit status in the content, not as is_error" do
    # A nonzero exit is often exactly what the model asked to observe (grep
    # with no matches); the tool ran correctly, so this is not a tool failure.
    # `sh -c` in the command keeps this on the STRING arm -- Shell::Verdict
    # abstains on `sh` -- which is where `exit` is a builtin that works.
    result = tool.call({ command: %(sh -c "exit 3") }, invocation)
    expect(result).to be_ok
    expect(result.content).to include("exit status: 3")
  end

  it "reports a nonzero exit status from the term arm too" do
    result = tool.call({ command: "grep -q lain-no-such-pattern /dev/null" }, invocation)
    expect(result).to be_ok
    expect(result.content).to include("exit status: 1")
  end

  it "runs in the given cwd" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "marker.txt"), "here")
      result = tool.call({ command: "ls", cwd: dir }, invocation)
      expect(result.content).to include("marker.txt")
    end
  end

  describe "timeout" do
    # The real process-group kill, end to end: TERM actually hits a live
    # `sleep 5` group. The injected runner only shortens the TERM->KILL grace,
    # because three idle seconds would dominate the whole suite's runtime.
    #
    # `sh -c` keeps this on the STRING arm; a bare `sleep 5` is literal and
    # would be run as a term.
    it "kills a command that runs past its timeout" do
      result = described_class.new(exec: Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1)))
                              .call({ command: %(sh -c "sleep 5"), timeout: 1 }, invocation)
      expect(result).to be_error
      expect(result.content).to include("timed out")
    end

    # The same posture on the term arm, because a timeout is the tool failing to
    # produce a result rather than a command exiting non-zero.
    it "kills a term that runs past its timeout" do
      tool = described_class.new(exec: Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1)))

      result = tool.call({ command: "sleep 5", timeout: 1 }, invocation)
      expect(result).to be_error
      expect(result.content).to include("timed out after 1s")
    end

    # The rescue->Result mapping in isolation: no subprocess, no clock.
    it "maps Exec::Timeout to an error Result naming the timeout" do
      tool = described_class.new(exec: timing_out("killed after 7s"))

      result = tool.call({ command: %(sh -c "sleep 5"), timeout: 7 }, invocation)
      expect(result).to be_error
      expect(result.content).to include("timed out after 7s")
    end
  end

  describe "attributed live streaming" do
    it "emits stdout bytes as Telemetry::ToolOutput carrying the invocation's tool_use_id and stream" do
      tool.call({ command: "echo from_stdout" }, invocation(tool_use_id: "tu_abc"))

      stdout_events = channel.events.select { |e| e.stream == :stdout }
      expect(stdout_events).not_to be_empty
      expect(stdout_events).to all(be_a(Lain::Telemetry::ToolOutput))
      expect(stdout_events).to all(have_attributes(tool_use_id: "tu_abc"))
      expect(stdout_events.map(&:bytes).join).to include("from_stdout")
    end

    it "emits stderr bytes on the :stderr stream, distinct from stdout" do
      tool.call({ command: "echo to_err 1>&2" }, invocation(tool_use_id: "tu_xyz"))

      stderr_events = channel.events.select { |e| e.stream == :stderr }
      expect(stderr_events).not_to be_empty
      expect(stderr_events).to all(have_attributes(tool_use_id: "tu_xyz"))
      expect(stderr_events.map(&:bytes).join).to include("to_err")
    end
  end

  it "does nothing observable when no channel is injected (Null Object default)" do
    bare = Lain::Tool::Invocation.new(tool_use_id: "tu_1")
    expect { tool.call({ command: "echo quiet" }, bare) }.not_to raise_error
  end

  # The WorkerEnv the Session lends: the default is byte-identical to today
  # (process ENV + Dir.pwd), an injected one isolates env and cwd.
  describe "worker env (session-lent env and cwd)" do
    def invocation_with(session)
      Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session, channel:)
    end

    it "inherits the process env under the default WorkerEnv" do
      ENV["LAIN_WE_PROBE"] = "from_process"
      result = tool.call({ command: "echo $LAIN_WE_PROBE" }, invocation_with(Lain::Session.new))
      expect(result.content).to include("from_process")
    ensure
      ENV.delete("LAIN_WE_PROBE")
    end

    it "exposes an injected env var to the command" do
      env = ENV.to_h.merge("DATABASE_URL" => "postgres://sandbox/db")
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env:))
      result = tool.call({ command: "echo $DATABASE_URL" }, invocation_with(session))
      expect(result.content).to include("postgres://sandbox/db")
    end

    it "runs in the WorkerEnv cwd when the input names none" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "marker.txt"), "here")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: ENV.to_h))
        result = tool.call({ command: "ls" }, invocation_with(session))
        expect(result.content).to include("marker.txt")
      end
    end

    it "resolves a relative input cwd against the WorkerEnv cwd" do
      Dir.mktmpdir do |dir|
        Dir.mkdir(File.join(dir, "sub"))
        File.write(File.join(dir, "sub", "inner.txt"), "x")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: ENV.to_h))
        result = tool.call({ command: "ls", cwd: "sub" }, invocation_with(session))
        expect(result.content).to include("inner.txt")
      end
    end

    # WorkerEnv is an OVERRIDE, not confinement: the runner applies
    # `environment:` per-key onto the child's already-inherited ENV and never
    # clears it, so a host var the injected env omits still reaches the command.
    # This pins that true behavior -- probe tmp/b1-probes/env_semantics.rb.
    it "leaks a host env var the injected WorkerEnv omits (additive override, not confinement)" do
      ENV["LAIN_HOST_ONLY"] = "leaked"
      curated = { "DATABASE_URL" => "postgres://sandbox" } # deliberately omits LAIN_HOST_ONLY
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env: curated))

      result = tool.call({ command: "echo host=[$LAIN_HOST_ONLY]" }, invocation_with(session))

      expect(result.content).to include("host=[leaked]")
    ensure
      ENV.delete("LAIN_HOST_ONLY")
    end

    # The sanctioned scrub: an explicit nil VALUE (not an absent key) removes a
    # var, because Process.spawn unsets a variable whose env value is nil.
    # WorkerEnv preserves the nil marker through make_shareable.
    it "scrubs a host env var mapped to nil in the injected WorkerEnv" do
      ENV["LAIN_SCRUB_ME"] = "leaked"
      scrubbed = ENV.to_h.merge("LAIN_SCRUB_ME" => nil)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env: scrubbed))

      result = tool.call({ command: "echo host=[$LAIN_SCRUB_ME]" }, invocation_with(session))

      expect(result.content).to include("host=[]")
    ensure
      ENV.delete("LAIN_SCRUB_ME")
    end

    it "runs a TERM in the WorkerEnv's cwd and environment" do
      Dir.mktmpdir do |dir|
        env = ENV.to_h.merge("LAIN_TERM_PROBE" => "from_worker_env")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env:))

        expect(tool.call({ command: "pwd" }, invocation_with(session)).content).to include(File.realpath(dir))
        expect(tool.call({ command: "printenv LAIN_TERM_PROBE" }, invocation_with(session)).content)
          .to include("from_worker_env")
      end
    end

    # End to end through the tool the model actually calls. lain runs under
    # `bundle exec`, so WorkerEnv.default carries BUNDLE_GEMFILE naming LAIN's
    # own Gemfile -- and a child that inherits it resolves lain's bundle instead
    # of the project it was pointed at. Lain::Exec is where that is taken away;
    # these examples pin that the tool goes through it.
    describe "lain's own toolchain is not lent to the command" do
      it "reports no BUNDLE_GEMFILE, though this process carries one" do
        with_env("BUNDLE_GEMFILE" => "/home/tara/dev/lain/Gemfile") do
          result = tool.call({ command: %(sh -c 'echo "[$BUNDLE_GEMFILE]"') },
                             invocation_with(Lain::Session.new))

          expect(result.content).to include("[]")
        end
      end

      it "takes the whole framework family away, not one variable" do
        family = { "BUNDLE_GEMFILE" => "/lain/Gemfile", "BUNDLER_SETUP" => "/lain/setup.rb",
                   "RUBYOPT" => "-rbundler/setup", "RSPEC_OPTS" => "--seed 1" }

        with_env(family) do
          result = tool.call({ command: %(sh -c 'env | grep -E "^(BUNDLE_|BUNDLER_|RSPEC_|RUBYOPT=)"; echo scanned') },
                             invocation_with(Lain::Session.new))

          expect(result.content).to include("--- stdout ---\nscanned\n")
        end
      end

      it "still delivers a variable the session deliberately lent" do
        env = ENV.to_h.merge("LAIN_LENT" => "on loan")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env:))

        result = tool.call({ command: %(sh -c 'echo "[$LAIN_LENT]"') }, invocation_with(session))

        expect(result.content).to include("[on loan]")
      end

      it "keeps GEM_HOME, because the command still has to find its gems" do
        with_env("GEM_HOME" => "/tmp/lain-t1-gems") do
          result = tool.call({ command: %(sh -c 'echo "[$GEM_HOME]"') },
                             invocation_with(Lain::Session.new))

          expect(result.content).to include("[/tmp/lain-t1-gems]")
        end
      end
    end
  end

  # Which arm ran is a decision of Shell::Verdict's, and the tool's job is to
  # make it invisible in the result. These examples pin the choice, not the
  # execution -- Shell::Pipeline's own spec owns what a term does once chosen.
  describe "choosing an arm" do
    # A verdict stand-in that abstains on everything, which is how a command the
    # real verdict would ALLOW can be run through the string arm for comparison.
    let(:abstaining) do
      lambda do |command|
        Lain::Shell::Verdict::Decision.new(name: :abstain, reason: "pinned", term: Lain::Shell::Term::NONE,
                                           parse: Lain::Shell::Parse.new.call(command))
      end
    end

    it "runs an allowed command as a term, with no shell process at all" do
      backend, seen = recording_local(run: true)

      result = described_class.new(exec: backend).call({ command: "printf hi" }, invocation)

      expect(seen).to eq([term_of(%w[printf hi])])
      expect(result).to be_ok
      expect(result.content).to include("exit status: 0", "hi")
    end

    # bash reads the `0` of `0>` as a descriptor where the grammar reads a word,
    # so the shell has to be the one that runs it.
    it "sends a redirect touching a digit to the shell arm" do
      backend, seen = recording_local

      tool = described_class.new(exec: backend)
      tool.call({ command: "ls 0>/dev/null" }, invocation)
      tool.call({ command: "echo 0>/dev/null" }, invocation)

      expect(seen).to eq([sh("ls 0>/dev/null"), sh("echo 0>/dev/null")])
    end

    # The dispatch half of the card's misparse scenario. `time { echo PWNED; }`
    # is broken=false and fully covered -- neither the node-kind tier nor the
    # byte-coverage backstop sees anything -- so it abstains via the program-
    # runner denylist and reaches the STRING arm and the gate above it, exactly
    # as it does today. What the reconstructed argv would have done instead is
    # pinned in spec/lain/shell/pipeline_spec.rb.
    it "sends an abstained command to the shell arm, as the original string" do
      backend, seen = recording_local

      tool = described_class.new(exec: backend)
      tool.call({ command: "time { echo PWNED; }" }, invocation)
      tool.call({ command: "echo $(id)" }, invocation)

      expect(seen).to eq([sh("time { echo PWNED; }"), sh("echo $(id)")])
    end

    # The flag describes the TOOL, which still takes a string the model wrote.
    # A term arm is not a reason to flip it; which CALLS may skip a human is the
    # escalation ladder's question, asked per call.
    it "still declares that it requires approval" do
      expect(tool.requires_approval?).to be(true)
    end

    # Byte-identity is what keeps the term arm a transparent optimization rather
    # than a behavior change: same exit status, same stdout, same stderr, same
    # encoding, through the one shared template.
    #
    # WHAT HOLDS IT UP IS ONE LINE, `Exec::Local#takes_term?` answering true for
    # every term: nothing that reaches the term arm here can fall back to the
    # string arm, so the two arms never run one command two ways. Narrowing that
    # answer -- a subclass saying `term.size == 1` is enough -- sends
    # `cat README.md | head -20` down the string arm on a term-capable backend
    # and this comparison stops being about the same execution at all.
    it "renders byte-identical content on either arm" do
      ["printf hi", "grep -q lain-no-such-pattern /dev/null", "cat /nonexistent/lain/probe",
       "ls -d ."].each do |command|
        term = described_class.new.call({ command: }, invocation)
        string = described_class.new(verdict: abstaining).call({ command: }, invocation)

        expect(term.content).to eq(string.content), command
        expect(term.content.encoding).to eq(string.content.encoding), command
        expect(term.is_error).to eq(string.is_error), command
      end
    end

    # A shell BUILTIN has no binary to exec, so the term arm could only answer
    # 127. The verdict abstains on one instead, in any pipeline of a sequence,
    # and the string arm runs it as a shell would.
    it "runs a shell builtin on the string arm, alone or in a && sequence" do
      expect(tool.call({ command: "exit 3" }, invocation).content).to include("exit status: 3")
      expect(tool.call({ command: "cd /tmp && pwd" }, invocation).content).to include("exit status: 0", "/tmp")
    end
  end

  # Not every backend has a shape for every term -- a container takes one argv,
  # the daemon takes none -- so the tool ASKS before it offers one. The fallback
  # is the string the model itself wrote, which on such a backend is the only
  # arm that command ever had; this tool still never composes a string out of a
  # term it was given.
  describe "asking the backend whether it can take the term" do
    # A REAL Exec::Docker -- the predicate and the refusal under test are its
    # own -- with only the docker client's spawn recorded, so these examples
    # need no container and no client on PATH.
    def recording_docker
      inner = Class.new do
        attr_reader :command

        def call(command:, **)
          @command = command
          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new
      [Lain::Exec::Docker.new(project: Dir.pwd, image: "img:1", exec: inner,
                              prober: ->(_timeout) { "Docker version 27.3.1" }), inner]
    end

    # What the container is asked to run, at the tail of the client's argv.
    def entrypoint(inner) = inner.command.stages.first.argv.last(3)

    it "hands the term to a backend that takes any term" do
      backend, seen = recording_local

      described_class.new(exec: backend).call({ command: "cat README.md | head -20" }, invocation)

      expect(seen).to eq([term_of(%w[cat README.md], %w[head -20])])
    end

    # The user-visible win: `--exec docker` stops erroring on an ordinary
    # pipeline. What reaches the container is what the model wrote, byte for
    # byte, because the fallback is the input string and never a rejoined term.
    it "hands the model's own string to a backend that takes only a one-stage term" do
      backend, inner = recording_docker
      command = "grep -r foo . | wc -l"

      result = described_class.new(exec: backend).call({ command: }, invocation)

      expect(result).to be_ok
      expect(entrypoint(inner)).to eq(["sh", "-c", command])
      expect(entrypoint(inner).last.encoding).to eq(command.encoding)
    end

    it "still offers a one-stage term to that backend, which has a shape for one" do
      backend, inner = recording_docker

      described_class.new(exec: backend).call({ command: "ls -la" }, invocation)

      expect(inner.command.stages.first.argv.last(3)).to eq(["img:1", "ls", "-la"])
    end

    # An abstention produces no term to offer, so the predicate is never
    # consulted and every backend sees the string the model wrote.
    it "runs an abstained command as the string, whatever the backend can take" do
      backend, seen = recording_local
      docker, inner = recording_docker

      described_class.new(exec: backend).call({ command: "echo a || echo b" }, invocation)
      described_class.new(exec: docker).call({ command: "echo a || echo b" }, invocation)

      expect(seen).to eq([sh("echo a || echo b")])
      expect(entrypoint(inner)).to eq(["sh", "-c", "echo a || echo b"])
    end

    it "hands a && sequence to that backend as the model's own string" do
      backend, inner = recording_docker

      described_class.new(exec: backend).call({ command: "pwd && ls" }, invocation)

      expect(entrypoint(inner)).to eq(["sh", "-c", "pwd && ls"])
    end

    # Through the floor `--exec docker` really builds, because the seam that
    # matters is the one a session assembles rather than the one a spec does.
    it "runs an ordinary pipeline through the tool floor --exec docker builds" do
      docker, inner = recording_docker
      floor = Lain::CLI::Wiring::BaseTools.build(Lain::Memory::Recorder.new, exec: docker)

      result = floor.find { |tool| tool.name == "bash" }
                    .call({ command: "grep -r foo . | wc -l" }, invocation)

      expect(result).to be_ok
      expect(entrypoint(inner)).to eq(["sh", "-c", "grep -r foo . | wc -l"])
    end
  end

  # The description and the command field are the only channel that reaches
  # every consumer of this tool, and they are what the model reads to decide
  # what to send. Two arms run a command here, so prose promising `sh -c`
  # outright is false for every command Shell::Verdict allows -- and the shape
  # that earns the shell-free arm is something the model has no other way to
  # learn. These examples hold the prose to the code by asking the real verdict
  # rather than by restating its rule.
  describe "what the model is told about the two arms" do
    let(:command_field) { tool.input_schema.dig("properties", "command", "description") }

    # `--exec docker` ends the CONTAINER on a timeout too, not just the
    # client -- a fact only the model's own reading of these two fields can
    # tell it, since a container it started is otherwise invisible to it.
    let(:timeout_field) { tool.input_schema.dig("properties", "timeout", "description") }

    it "conditions the shell on the command not being fully understood" do
      expect(tool.description).to include("fully understood")
      expect(tool.description).not_to include("Runs a shell command via `sh -c`")
    end

    # An allow is not on its own enough -- #arm_for asks takes_term? too, and
    # Exec::Docker refuses a multi-stage term. Both halves of the request carry
    # that caveat, so neither can be read alone and come away with the property
    # that is kept but not the one that is surrendered.
    it "carries the backend caveat in its own half, not only on the shared field" do
      expect(tool.description).to include("wherever the backend running it takes argv")
      expect(command_field).to include("wherever the backend running it takes argv")
    end

    it "names the shape that earns the shell-free arm, on the shared command field" do
      expect(command_field).to include("literal", "pipes", "cat README.md | head -20")
    end

    it "names the constructs that lose it" do
      expect(command_field).to include("more than one line", "`||`", "redirection", "globs", "git", "sudo")
    end

    it "names && among the joins that keep the shell-free arm, not among the constructs that lose it" do
      expect(command_field).to include("joined by pipes or `&&`")
      expect(command_field[/Everything else.*/m]).not_to include("&&")
    end

    # The rule the list generalises over is itself a claim the model reasons
    # from, and it takes TWO arms: a program can reach the shell arm by running
    # something its own arguments name, or by having a documented escape into a
    # shell. Naming only the first made the prose wrong about `less`, which is
    # one of the second.
    it "states both reasons a program loses the shell-free arm" do
      expect(command_field).to include("run a program named in its own arguments",
                                       "drop the user into a shell")
    end

    it "advertises only shapes the verdict really allows" do
      decisions = ["ls -la", "cat README.md | head -20", "grep -rn foo lib | wc -l", "pwd && ls -la"]
                  .map { |command| Lain::Shell::Verdict.new.call(command) }

      expect(decisions).to all(be_allow)
      expect(decisions[1].term).to eq(term_of(%w[cat README.md], %w[head -20]))
    end

    it "warns off constructs the verdict really abstains on" do
      warned = ["echo a || echo b", "echo a ; echo b", "sleep 1 &",
                %(echo "hello world"), "echo foo\\ bar", "echo hi > out.txt", "echo $HOME",
                "ls *.rb", "echo ~/x", "echo a\necho b",
                "git log --oneline -5", "tar -cf x.tar dir", "rsync -a a b",
                "python3 script.py", "sudo ls", "less README.md"]

      expect(warned.map { |command| Lain::Shell::Verdict.new.call(command) }).to all(be_abstain)
    end

    # "More than one line" and not "no newlines": a TRAILING newline still
    # allows, so the stricter wording would have been a fresh false claim.
    it "still allows a single command carrying a trailing newline" do
      expect(Lain::Shell::Verdict.new.call("ls -la\n")).to be_allow
    end

    # Every program the prose names, measured -- the lesson from the wording
    # that was wrong about its own example. The list is held here rather than
    # scraped from the string, so it pins the prose against the verdict in the
    # direction that matters: a name that stops abstaining reds, and so does a
    # name deleted from the description.
    it "names only programs the verdict really abstains on" do
      named = %w[git tar rsync sudo less vim man psql sh python awk]
      commands = ["git status", "tar -cf x.tar dir", "rsync -a a b", "sudo ls", "less README.md",
                  "vim README.md", "man ls", "psql -c select", "sh script.sh", "python script.py",
                  "awk BEGIN"]

      expect(named.all? { |program| command_field.include?(program) }).to be(true)
      expect(commands.map { |command| Lain::Shell::Verdict.new.call(command) }).to all(be_abstain)
    end

    # The family the corrected clause generalises over. None of these is named
    # in the description, so they are what proves the RULE carries rather than
    # the list -- a model reasoning from "can drop the user into a shell"
    # reaches the right answer for each.
    it "generalises correctly to the escape-capable programs it does not name" do
      unnamed = ["nano README.md", "more README.md", "info coreutils", "sqlite3 db.sqlite",
                 "vi README.md", "nvim README.md", "ed README.md", "emacs README.md",
                 "most README.md", "mysql -e select"]

      expect(unnamed.map { |command| Lain::Shell::Verdict.new.call(command) }).to all(be_abstain)
    end

    it "says a container backend stops and removes the container too, on both channels" do
      expect(tool.description).to include("stopped and removed")
      expect(timeout_field).to include("stopped and removed")
    end
  end

  # A command's output is a whole artifact -- its first N bytes read like
  # the answer and are not -- so an oversized one is REFUSED, and the refusal
  # keeps the one fact truncation would have kept: the exit status.
  #
  # The bound lives in .render_output because that is the single rendering every
  # exec arm goes through, in process and over the daemon alike, so it cannot be
  # applied to one arm and missed on another.
  describe "refusing output too large to hand back" do
    let(:ceiling) { Lain::Tools::Bash::OUTPUT_BOUND.limit }
    let(:oversized_file) do
      File.join(@tmpdir, "big.txt").tap { |path| File.write(path, "x" * (ceiling + 1024)) }
    end
    let(:abstaining) do
      lambda do |command|
        Lain::Shell::Verdict::Decision.new(name: :abstain, reason: "pinned", term: Lain::Shell::Term::NONE,
                                           parse: Lain::Shell::Parse.new.call(command))
      end
    end

    around do |example|
      Dir.mktmpdir do |dir|
        @tmpdir = dir
        example.run
      end
    end

    # `tr` over /dev/zero rather than `yes | head`: an exact byte count, and no
    # SIGPIPE race to make the size depend on scheduling.
    def flooding(bytes, char = "x") = "head -c #{bytes} /dev/zero | tr '\\0' #{char}"

    it "refuses output over the ceiling, naming its size and the ceiling" do
      result = tool.call({ command: flooding(ceiling + 1024) }, invocation)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include((ceiling + 1024).to_s, ceiling.to_s)
    end

    it "keeps the exit status a refused command reported" do
      result = tool.call({ command: "#{flooding(ceiling + 1024)}; exit 3" }, invocation)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("exit status: 3")
    end

    it "refuses 30 KiB of output, naming the exact size and exit status 3" do
      result = tool.call({ command: "#{flooding(30 * 1024)}; exit 3" }, invocation)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("is #{30 * 1024} bytes", "ceiling of 16384", "exit status: 3")
    end

    it "carries none of the refused output" do
      result = tool.call({ command: flooding(ceiling + 1024, "S") }, invocation)

      expect(result.content).not_to include("SS")
    end

    it "names a narrower action rather than leaving the model to re-run it" do
      content = tool.call({ command: flooding(ceiling + 1024) }, invocation).content

      expect(content).to match(/head|tail|grep/)
      expect(content).to include("read_file")
    end

    it "counts stdout and stderr together, since both ride the one result" do
      half = (ceiling / 2) + 1024
      command = "#{flooding(half)}; #{flooding(half, "y")} 1>&2"

      expect(tool.call({ command: }, invocation)).to have_attributes(is_error: true)
    end

    it "leaves output under the ceiling untouched" do
      result = tool.call({ command: flooding(1024) }, invocation)

      expect(result).to be_ok
      expect(result.content).to include("exit status: 0", "x" * 1024)
    end

    # The reason the bound is in .render_output rather than in either
    # arm: the same oversized command through the term arm and the string arm
    # must refuse with the same bytes, exactly as a permitted one returns the
    # same bytes (the byte-identity example above).
    it "refuses byte-identically on either arm" do
      command = "cat #{oversized_file}"

      term = described_class.new.call({ command: }, invocation)
      string = described_class.new(verdict: abstaining).call({ command: }, invocation)

      expect(term.content).to eq(string.content)
      expect(term.content.encoding).to eq(string.content.encoding)
      expect(term.is_error).to eq(string.is_error)
      expect(term).to have_attributes(is_error: true)
    end

    # The daemon arm reaches the same ceiling because it reaches the same
    # method: the wire's fields render through this one entry point, so there is
    # no second place for the bound to be missing from.
    it "refuses through the shared rendering the daemon arm also calls" do
      capture = Lain::Exec::Capture.new(exit_status: 3, stdout: "x" * (ceiling + 1), stderr: "")
      rendered = described_class.render_output(capture)

      expect(rendered).to have_attributes(is_error: true)
      expect(rendered.content).to include("exit status: 3", (ceiling + 1).to_s)
    end

    # A backend holding less than the tool's bound must still refuse what it
    # cut: a result rendered from part of an artifact reads as the whole of it.
    it "refuses rather than truncates when the backend's own ceiling is below the tool's" do
      tool = described_class.new(exec: Lain::Exec::Local.new(ceiling: 10))

      result = tool.call({ command: "printf %s 0123456789ABCDEFGHIJ" }, invocation)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("is 20 bytes", "ceiling of 10")
    end

    # The size a refusal names is the size the command printed, which a bounded
    # capture counts rather than holds.
    it "names the counted size of a capture that held only part of it" do
      held = Lain::Exec::Capture.new(exit_status: 0, stdout: "x" * (ceiling + 1), stderr: "", size: 200_000_000)

      expect(described_class.render_output(held).content).to include("is 200000000 bytes")
    end

    describe "with a spill to keep the whole in" do
      let(:answers) { File.join(@tmpdir, "answers", "abc") }
      let(:spill) { Lain::Tool::Spill.new(dir: answers) }
      let(:api_key) { "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE" }
      let(:printed) do
        tail = "API_KEY=#{api_key}\n"
        filler = 20_028 - tail.bytesize
        ("line\n" * (filler / 5)) + ("\n" * (filler % 5)) + tail
      end
      let(:script) { File.join(@tmpdir, "out.txt").tap { File.write(_1, printed) } }
      let(:beside) { "exit status: 0\n--- stdout and stderr, as they arrived ---\n" }

      def kept_path(content) = content[/the full output is at (\S+); read it/, 1]

      # The ceiling holds the result whole, so the head is what is left once the
      # exit status, the separator line and the notice are counted.
      def shown_for(path)
        notice = "20028 of 20028 bytes; the full output is at #{path}; read it in slices with read_file, " \
                 "and a line too long for read_file by bytes: tail -c +START #{path} | head -c COUNT"
        ceiling - beside.bytesize - 1 - notice.bytesize
      end

      it "keeps a 20,028-byte output whole and says how much of it the result shows" do
        result = described_class.new(spill:).call({ command: "cat #{script}" }, invocation)
        path = kept_path(result.content)

        expect(result).to be_ok
        expect(File.binread(path)).to eq(printed)
        expect(result.content).to include("#{shown_for(path)} of 20028 bytes")
        expect(result.content).to start_with(beside + printed.byteslice(0, shown_for(path)))
        expect(result.content.bytesize).to be <= ceiling
      end

      it "names a kept file, leaving no pending one, when no layer decides on it" do
        path = kept_path(described_class.new(spill:).call({ command: "cat #{script}" }, invocation).content)

        expect(path).to end_with(".txt")
        expect(Dir.children(answers)).to eq([File.basename(path)])
      end

      it "reads back through read_file with its credential masked" do
        path = kept_path(described_class.new(spill:).call({ command: "cat #{script}" }, invocation).content)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @tmpdir, env: {}))
        queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new), timeout: 0.1)
        stack = Lain::Middleware::Stack.new([
                                              Lain::Middleware::RedactSecretReads.new(
                                                identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                ledger: Lain::Sensitivity::Ledger.new, queue:, journal: []
                                              )
                                            ])
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_2", name: "read_file",
                                            input: { "path" => path, "offset" => 3990 })

        read = Sync do
          stack.call({ effect:, context: session }) do |inner|
            through = Lain::Tool::Invocation.new(tool_use_id: "tu_2", context: inner.fetch(:context))
            inner.merge(result: Lain::Tools::ReadFile.new.call(inner.fetch(:effect).input, through))
          end.fetch(:result)
        end

        expect(read.content).to include("line", "API_KEY=")
        expect(read.content).not_to include(api_key)
      end

      it "still refuses through its Null, keeping nothing" do
        result = described_class.new.call({ command: "cat #{script}" }, invocation)

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include("is 20028 bytes")
        expect(Dir.exist?(answers)).to be(false)
      end

      it "ends a spilled result with the tier line the exec appended, which the spill does not count" do
        tier = "[ran: reader; no network; no /dev/dri; home masked]\n"
        tiered = Class.new(SimpleDelegator) do
          define_method(:call) do |**kwargs|
            super(**kwargs).then { Lain::Exec::Capture.new(**_1.to_h, stderr: _1.stderr + tier) }
          end
        end.new(Lain::Exec::Local.new)

        result = described_class.new(exec: tiered, spill:).call({ command: "cat #{script}" }, invocation)

        expect(result.content).to include("the full output is at").and end_with("\n#{tier}")
      end

      it "spills nothing for output under the ceiling" do
        result = described_class.new(spill:).call({ command: flooding(1024) }, invocation)

        expect(result.content).not_to include("full output")
        expect(Dir.exist?(answers) ? Dir.children(answers) : []).to be_empty
      end

      it "leaves no file behind a command that timed out" do
        exec = Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1))
        result = described_class.new(exec:, spill:).call({ command: "#{flooding(40_000)}; sleep 5", timeout: 1 },
                                                         invocation)

        expect(result).to be_error
        expect(Dir.exist?(answers) ? Dir.children(answers) : []).to be_empty
      end

      it "hands a layer that decides the pending file, naming it until the layer settles" do
        decided = []
        context = Class.new(SimpleDelegator) { define_method(:spilled) { |held| decided << held } }
                       .new(Lain::Session::Null.instance)
        through = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context:)

        result = described_class.new(spill:).call({ command: "cat #{script}" }, through)
        settled = decided.first.commit

        expect(result.content).to include(".pending")
        expect(kept_path(settled.content)).to end_with(".txt")
        expect(File.binread(kept_path(settled.content))).to eq(printed)
      end
    end

    describe "while the output is being captured" do
      # A real backend whose every capture, and every timeout report, is kept,
      # so an example reads how much of a flood was held without measuring memory.
      def keeping(backend)
        Class.new(SimpleDelegator) do
          attr_reader :captures, :reports

          def initialize(backend)
            super
            @captures = []
            @reports = []
          end

          def call(**)
            __getobj__.call(**).tap { |capture| @captures << capture }
          rescue Lain::Exec::Timeout => e
            @reports << e.message
            raise
          end
        end.new(backend)
      end

      def held(capture) = capture.stdout.bytesize + capture.stderr.bytesize

      # Nothing records the live stream here: 200 MiB of chunks held by a
      # recording channel would measure the spec rather than the tool.
      let(:quiet) { Lain::Tool::Invocation.new(tool_use_id: "tu_1") }
      let(:flood) { "head -c 200000000 /dev/zero | tr '\\0' a" }
      let(:as_term) do
        term = Lain::Shell::Term.of(["head", "-c", "200000000", "/dev/zero"], ["tr", "\\0", "a"])
        lambda do |command|
          Lain::Shell::Verdict::Decision.new(name: :allow, reason: "approved", term:,
                                             parse: Lain::Shell::Parse.new.call(command))
        end
      end

      it "bounds a flood approved as a term, naming its size and exit status 0" do
        exec = keeping(Lain::Exec::Local.new)

        result = described_class.new(exec:, verdict: as_term).call({ command: flood }, quiet)

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include("is 200000000 bytes", "exit status: 0")
        expect(exec.captures.map { |capture| held(capture) }).to eq([ceiling + 1])
      end

      it "refuses the same over-ceiling output byte-identically from the string arm and the term arm" do
        term_exec = keeping(Lain::Exec::Local.new)
        string_exec = keeping(Lain::Exec::Local.new)
        command = flooding(ceiling * 64)
        term = term_of(["head", "-c", (ceiling * 64).to_s, "/dev/zero"], ["tr", "\\0", "x"])

        by_term = described_class.new(exec: term_exec, verdict: lambda { |written|
          Lain::Shell::Verdict::Decision.new(name: :allow, reason: "approved", term:,
                                             parse: Lain::Shell::Parse.new.call(written))
        }).call({ command: }, quiet)
        by_string = described_class.new(exec: string_exec, verdict: abstaining).call({ command: }, quiet)

        expect(by_term.content).to eq(by_string.content)
        expect(by_term.is_error).to be(true)
        expect((term_exec.captures + string_exec.captures).map { |capture| held(capture) }).to all(eq(ceiling + 1))
      end

      it "keeps a timeout after a 1 MiB flood out of the result, quoting at most the ceiling" do
        exec = keeping(Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1)))

        result = described_class.new(exec:).call({ command: "#{flooding(1_048_576)}; sleep 5", timeout: 1 }, quiet)

        expect(result).to be_error
        expect(result.content).to include("command timed out after 1s")
        expect(result.content.count("x")).to be <= ceiling
        expect(exec.reports.map { |report| report.count("x") }).to all(be <= ceiling + 1)
      end
    end
  end

  # Which arm ran is a decision this tool makes on every call, and until now
  # nothing wrote it down where no ladder ran: the gate journals a `shell
  # verdict` line from inside its escalation record, but a gate over ApproveAll
  # consults no rung. So the tool records the
  # decision itself, on both arms -- an abstention that went through `sh -c` is
  # as much a datapoint as an allow that ran as argv.
  # The one message that exposes this tool's verdict. The approval ladder's
  # rules rung fetches the tool the executor would dispatch and asks it, which
  # is how Approval::Rule::Call#term reaches a parse without the approval
  # namespace constructing a Shell::Verdict of its own.
  describe "the parse it offers a caller that must decide about a call" do
    it "answers the arm, its reason and the term for an input it would run" do
      input = described_class::Input.build({ "command" => "cat README.md | head -20" })

      expect(described_class.new.decision_for(input))
        .to have_attributes(name: :allow, term: term_of(%w[cat README.md], %w[head -20]))
    end

    it "answers from the INJECTED verdict, never one of its own" do
      pinned = Lain::Shell::Verdict::Decision.new(name: :allow, reason: "spec pins", term: term_of(%w[true]),
                                                  parse: Lain::Shell::Parse.new.call("true"))
      tool = described_class.new(verdict: ->(_command) { pinned })

      expect(tool.decision_for(described_class::Input.build({ "command" => "ls -la" }))).to be(pinned)
    end

    it "is the same verdict #perform picks its arm from, so the two cannot disagree" do
      recorder = RecordingChannel.new
      tool = described_class.new(journal: recorder)
      input = described_class::Input.build({ "command" => "echo a || echo b" })
      tool.call({ command: input.command }, invocation)

      expect(tool.decision_for(input).name)
        .to eq(recorder.events.grep(Lain::Telemetry::Exec).map { _1.plan["verdict"].to_sym }.last)
    end
  end

  describe "journalling which arm ran" do
    let(:journal) { RecordingChannel.new }

    def arms = journal.events.grep(Lain::Telemetry::Exec)

    def plans = arms.map(&:plan)

    it "records the allow verdict, the call it belongs to, and the term it authorised" do
      described_class.new(journal:).call({ command: "cat README.md | head -20" },
                                         invocation(tool_use_id: "tu_term"))

      expect(arms.map { |arm| [arm.tool_use_id, arm.plan.values_at("verdict", "arm", "term")] })
        .to eq([["tu_term", ["allow", "term", term_of(%w[cat README.md], %w[head -20]).to_journal]]])
    end

    it "runs a && sequence as a term on the production backend, stopping at the first failure" do
      result = described_class.new(journal:).call({ command: "false && echo no" }, invocation)

      expect(result.content).to eq("exit status: 1\n--- stdout ---\n--- stderr ---\n")
      expect(plans.map { _1["arm"] }).to eq(["term"])
      expect(plans.last["term"]["pipelines"].size).to eq(2)
    end

    it "runs a pipeline as a term on the production backend, journalling 1 pipeline of 2 stages" do
      result = described_class.new(journal:).call({ command: "ls -la | wc -l" }, invocation)

      expect(result).to be_ok
      expect(plans.map { _1["arm"] }).to eq(["term"])
      expect(plans.last.dig("term", "pipelines").map { |stages| stages.map { |stage| stage["argv"] } })
        .to eq([[%w[ls -la], %w[wc -l]]])
    end

    # The decision's own sentence, verbatim, rather than one composed here: a
    # reader joining this record to the gate's `shell verdict` line is reading
    # two accounts of ONE Decision, and a paraphrase would make them look like
    # two judgements that happened to agree.
    it "carries the decision's own reason" do
      described_class.new(journal:).call({ command: "ls -la" }, invocation)

      expect(plans.map { _1["reason"] }).to eq([Lain::Shell::Verdict.new.call("ls -la").reason])
    end

    it "records an abstention, which carries no term because no arm chose one" do
      described_class.new(journal:).call({ command: "echo a || echo b" }, invocation)

      expect(plans.map { _1.values_at("verdict", "arm", "term") })
        .to eq([["abstain", "string", Lain::Shell::Term::NONE.to_journal]])
    end

    # What a bench asks of these records is what FRACTION of commands earn the
    # deterministic arm, so a denominator missing every uninteresting call
    # cannot answer it.
    it "writes exactly one record per call, on both arms" do
      tool = described_class.new(journal:)
      ["ls -la", "echo a || echo b", "printf hi"].each { |command| tool.call({ command: }, invocation) }

      expect(plans.map { _1["verdict"] }).to eq(%w[allow abstain allow])
    end

    # The record is about the DECISION and not the outcome: a nonzero exit
    # rides in the tool result's content and `is_error` means the tool could not
    # produce a result, so neither is a fact about which arm was chosen.
    it "holds nothing about how the command came out" do
      described_class.new(journal:).call({ command: "grep -q lain-no-such-pattern /dev/null" }, invocation)

      expect(arms.map { |arm| arm.plan.keys }).to eq([%w[verdict arm reason term stages]])
    end

    # A REAL {Exec::Docker} -- the predicate and the fallback under test are its
    # own -- with only the docker client's spawn recorded, so these examples need
    # no container and no client on PATH.
    def recording_docker
      inner = Class.new do
        attr_reader :command

        def call(command:, **)
          @command = command
          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new
      [Lain::Exec::Docker.new(project: Dir.pwd, image: "img:1", exec: inner,
                              prober: ->(_timeout) { "Docker version 27.3.1" }), inner]
    end

    # THE CASE A VERDICT ALONE GETS WRONG, and it is this chunk's own headline
    # command. {Exec::Docker#takes_term?} is `term.size == 1`, so under
    # `--exec docker` an allowed PIPE falls back to the model's own string and
    # runs as `["sh", "-c", command]` inside the container -- a shell, on a
    # record that named only the allow. The verdict is still an allow, because
    # the verdict is what was DECIDED; the arm is the string one, because that
    # is what RAN. Keeping both is what makes the divergence readable.
    it "records the string arm for an allowed pipe whose backend refused the term" do
      backend, inner = recording_docker

      described_class.new(exec: backend, journal:).call({ command: "cat README.md | head -20" }, invocation)

      expect(inner.command.stages.first.argv.last(3)).to eq(["sh", "-c", "cat README.md | head -20"])
      expect(plans.map { _1.values_at("verdict", "arm") }).to eq([%w[allow string]])
    end

    # The same backend, one stage: docker DOES have a shape for this term, so it
    # runs as argv with no shell in the container and the record says so. The
    # pair of examples is what pins the arm to the backend's real answer rather
    # than to the verdict.
    it "records the term arm on the same backend where the term was taken" do
      backend, inner = recording_docker

      described_class.new(exec: backend, journal:).call({ command: "ls -la" }, invocation)

      expect(inner.command.stages.first.argv.last(3)).to eq(["img:1", "ls", "-la"])
      expect(plans.map { _1.values_at("verdict", "arm") }).to eq([%w[allow term]])
    end

    # The third verdict, which the group tested nowhere. A deny is on the STRING
    # arm at this tool -- #arm_for offers a term only on an allow -- so deny and
    # abstain reach the same arm by different decisions, and only the pair of
    # members tells them apart.
    it "records a denied command, on the string arm" do
      denying = Lain::Shell::Verdict.new(capability_set: Lain::Shell::Exclusions.new(patterns: ["curl"]))
      backend, seen = recording_local

      described_class.new(exec: backend, verdict: denying, journal:)
                     .call({ command: "curl http://example.com" }, invocation)

      expect(seen).to eq([sh("curl http://example.com")])
      expect(plans.map { _1.values_at("verdict", "arm", "term") })
        .to eq([["deny", "string", Lain::Shell::Term::NONE.to_journal]])
    end

    # The record names the verdict, which is the decision the gate and the tool
    # share, and it is NOT a second account of what the backend then did with
    # it: a backend with no shape for a multi-stage term runs the model's own
    # string under that same allow. Pinned rather than left to be discovered.
    it "records the allow even where the backend had no shape for the term" do
      string_only = Class.new do
        def takes_term?(_term) = false

        def child_env = Lain::Exec::ChildEnv::DEFAULT
        def call(command:, **) = Lain::Exec::Capture.new(exit_status: 0, stdout: command.to_s, stderr: "")
      end.new

      result = described_class.new(exec: string_only, journal:).call({ command: "grep -r foo . | wc -l" }, invocation)

      expect(result.content).to include("grep -r foo . | wc -l")
      expect(plans.map { _1.values_at("verdict", "arm") }).to eq([%w[allow string]])
    end

    # `/mode bypass` resolves the gate to the bypass ladder, whose remainder
    # approves what triage and the rules left open. The tool still writes its
    # own record of the arm, so a `bypass` session's account of it does not rest
    # on which rungs happened to journal.
    it "still records under /mode bypass, where the remainder approves the call" do
      tool = described_class.new(journal:)
      toolset = Lain::Toolset.new([tool])
      ladder = Lain::Approval::Escalation.bypass(tools: toolset, journal: Lain::Journal.new(io: StringIO.new))
      gate = Lain::Middleware::Gate.new(policy: ladder)

      result = dispatch_call("bash", { "command" => "ls -la" }, id: "tu_auto", toolset:, layers: [gate],
                                                                handler: Lain::Effect::Handler::Live.new(channel:))

      expect(result).to be_ok
      expect(arms.map { |arm| [arm.tool_use_id, arm.plan["verdict"]] }).to eq([%w[tu_auto allow]])
    end

    # {Telemetry::Exec} refuses a record that cannot name the call it is
    # about, and this tool does not soften that into a dropped record -- which
    # would be the silence the whole card exists to end. It holds with the Null
    # journal too, because the record is BUILT on every call and only its
    # destination is Null. The one place `lib/` builds an {Effect::ToolCall}
    # ({Agent::ToolRunner}) names it from the provider's `tool_use.id`, and
    # {Effect::Handler::Live} hands that straight to the invocation, so what
    # this pins is a shape only a caller assembling one by hand can produce.
    it "refuses a call that does not name itself, rather than recording nothing" do
      expect { described_class.new.call({ command: "ls -la" }, Lain::Tool::Invocation.new) }
        .to raise_error(ArgumentError, /must name the call this record is about/)
    end

    # The record is written when the call ends, however it ends, so a call that never
    # produced a result still left an account of the arm it chose -- which is
    # the datapoint a bench most wants for a command that hung.
    it "records the arm of a call that timed out and produced no result" do
      backend = Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1))

      result = described_class.new(exec: backend, journal:).call({ command: "sleep 5", timeout: 1 }, invocation)

      expect(result).to be_error
      expect(plans.map { _1["verdict"] }).to eq(["allow"])
    end

    describe "journalling what a command wrote by name" do
      def written = journal.events.grep(Lain::Telemetry::FileWritten)

      def no_file_written(suffix = "")
        Class.new do
          define_method(:<<) do |event|
            if event.is_a?(Lain::Telemetry::FileWritten) && event.path.end_with?(suffix)
              raise "unexpected #{event.path}"
            end

            self
          end
        end.new
      end

      def closed_journal
        Class.new { def <<(_event) = raise(Lain::Journal::Closed, "closed") }.new
      end

      def run_in(dir, command, journal: self.journal)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: ENV.to_h))
        described_class.new(journal:).call({ command: },
                                           Lain::Tool::Invocation.new(tool_use_id: "tu_w", context: session, channel:))
      end

      it "records a redirect's target by resolved path, with the ctime it has after the call" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          Dir.mkdir(File.join(root, "bin"))
          run_in(root, "echo x > bin/cat")
          stat = File.stat(File.join(root, "bin/cat"))

          expect(written.map { |w| [w.tool_use_id, w.path, w.inode, w.ctime] })
            .to eq([["tu_w", File.join(root, "bin/cat"), stat.ino,
                     (stat.ctime.tv_sec * 1_000_000_000) + stat.ctime.tv_nsec]])
        end
      end

      it "reads a ~ in a redirect target as the home the call's environment names" do
        Dir.mktmpdir do |dir|
          home = File.realpath(dir)
          session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: home, env: ENV.to_h.merge("HOME" => home)))
          invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_w", context: session, channel:)
          described_class.new(journal:).call({ command: "echo x > ~/x" }, invocation)

          expect(written.map(&:path)).to eq([File.join(home, "x")])
        end
      end

      it "names the file a symlinked redirect landed in" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          File.symlink(File.join(root, "real"), File.join(root, "link"))
          run_in(root, "echo x > link")

          expect(written.map(&:path)).to eq([File.join(root, "real")])
        end
      end

      it "leaves nothing for a named path that does not exist after the call" do
        Dir.mktmpdir do |dir|
          run_in(File.realpath(dir), "cat missing/nope > missing/out", journal: no_file_written)

          expect(journal.events).to be_empty
        end
      end

      it "leaves nothing for a mode string that is not a file" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          File.write(File.join(root, "f"), "")

          expect { run_in(root, "chmod +x f", journal: no_file_written("+x")) }.not_to raise_error
        end
      end

      it "leaves nothing for an existing target the command failed to change" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          File.write(File.join(root, "old"), "keep")
          run_in(root, "cp nonexist old", journal: no_file_written)

          expect(File.read(File.join(root, "old"))).to eq("keep")
        end
      end

      it "leaves nothing for a directory the command made" do
        Dir.mktmpdir do |dir|
          run_in(File.realpath(dir), "mkdir d", journal: no_file_written)

          expect(File.directory?(File.join(dir, "d"))).to be(true)
        end
      end

      it "records an existing target the command changed" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          File.write(File.join(root, "old"), "keep")
          run_in(root, "echo new > old")

          expect(written.map(&:path)).to eq([File.join(root, "old")])
        end
      end

      it "still runs the command when the journal is closed" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          result = run_in(root, "echo x > a", journal: closed_journal)

          expect(result).to be_ok
          expect(File.read(File.join(root, "a"))).to eq("x\n")
        end
      end
    end

    describe "marking the lineage when lain cannot read what a command wrote" do
      # A real journal with the lineage's freshness observing it, as a session wires them.
      def lineage
        events = RecordingChannel.new
        fresh = Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written: [],
                                                   stat: Lain::Shell::Executable::Stat.new)
        Lain::Journal.new(io: StringIO.new).tap { _1.observe(fresh) }.tap { _1.observe(events) }
                     .then { [_1, fresh, events] }
      end

      def run_in(dir, command, journal:, exec: Lain::Exec::Local.new, timeout: nil)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: ENV.to_h))
        described_class.new(exec:, journal:).call({ command:, timeout: }.compact,
                                                  Lain::Tool::Invocation.new(tool_use_id: "tu_u", context: session,
                                                                             channel:))
      end

      def unread(events) = events.events.grep(Lain::Telemetry::WritesUnread)

      def dirs(root) = %w[project scratch].map { File.join(root, _1).tap { |dir| Dir.mkdir(dir) } }

      it "journals the call and withdraws the next build grant under any root" do
        Dir.mktmpdir do |dir|
          project, scratch = dirs(File.realpath(dir))
          journal, fresh, events = lineage
          before = fresh.any_under?(project)
          run_in(scratch, %(sh -c "echo x > notes.txt"), journal:)

          expect(unread(events).map { [_1.tool_use_id, _1.cwd, _1.command] })
            .to eq([["tu_u", scratch, %(sh -c "echo x > notes.txt")]])
          expect([before, fresh.any_under?(project)]).to eq([false, true])
        end
      end

      it "journals a command the bash timeout killed" do
        Dir.mktmpdir do |dir|
          _, scratch = dirs(File.realpath(dir))
          journal, _, events = lineage
          exec = Lain::Exec::Local.new(pipeline: Lain::Shell::Pipeline.new(grace: 0.1))
          result = run_in(scratch, %(sh -c "sleep 5"), journal:, exec:, timeout: 1)

          expect(result).to be_error
          expect(unread(events).map(&:tool_use_id)).to eq(["tu_u"])
        end
      end

      it "journals the mark even when recording a named write raises" do
        Dir.mktmpdir do |dir|
          _, scratch = dirs(File.realpath(dir))
          journal, _, events = lineage
          allow(Lain::Telemetry::FileWritten).to receive(:from_stat).and_raise(RuntimeError, "no record")

          expect { run_in(scratch, %(echo x > out.txt && sh -c "true"), journal:) }
            .to raise_error(RuntimeError, "no record")
          expect(Lain::Telemetry::FileWritten).to have_received(:from_stat)
          expect(unread(events).map(&:tool_use_id)).to eq(["tu_u"])
        end
      end

      it "leaves a readable write on the per-path rule" do
        Dir.mktmpdir do |dir|
          project, scratch = dirs(File.realpath(dir))
          journal, fresh, events = lineage
          run_in(scratch, "cat > notes.txt", journal:)

          expect([unread(events), fresh.any_under?(project), fresh.any_under?(scratch)]).to eq([[], false, true])
        end
      end
    end

    # A stand-in `uv` and `poetry` on the call's PATH, which build a venv the way the real ones do: a python link
    # and an entry-point script in its bin/.
    describe "journalling the virtualenv a package manager's call built" do
      around do |example|
        Dir.mktmpdir do |dir|
          @root = File.realpath(dir)
          @fakes = File.join(@root, "fakes").tap { Dir.mkdir(_1) }
          @project = File.join(@root, "project").tap { Dir.mkdir(_1) }
          example.run
        end
      end

      def fake(name, body)
        File.join(@fakes, name).tap do |path|
          File.write(path, "#!/bin/sh\n#{body}")
          File.chmod(0o755, path)
        end
      end

      def building_manager(name, extra = "")
        fake(name, <<~SH)
          [ "$1" = run ] && exit 0
          mkdir -p .venv/bin
          printf '#!/bin/sh\\n' > .venv/bin/pytest
          chmod +x .venv/bin/pytest
          ln -sf /usr/bin/python3 .venv/bin/python
          #{extra}
        SH
      end

      def run_in(dir, command, tool_use_id: "tu_sync")
        env = ENV.to_h.merge("PATH" => "#{@fakes}:#{ENV.fetch("PATH")}")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env:))
        described_class.new(journal:).call({ command: },
                                           Lain::Tool::Invocation.new(tool_use_id:, context: session, channel:))
      end

      def built = journal.events.grep(Lain::Telemetry::VenvBuilt)

      def ctime_of(path)
        stat = File.lstat(path)
        (stat.ctime.tv_sec * 1_000_000_000) + stat.ctime.tv_nsec
      end

      def bin(name) = File.join(@project, ".venv", "bin", name)

      it "records each bin entry uv sync, uv venv or poetry install made, with the ctime the call left" do
        building_manager("uv")
        building_manager("poetry")

        ["uv sync", "uv venv", "poetry install", "uv --quiet sync --frozen"].each do |command|
          FileUtils.rm_rf(File.join(@project, ".venv"))
          journal.events.clear
          expect(run_in(@project, command)).to be_ok

          expect(built.map { [_1.tool_use_id, _1.path, _1.ctime] })
            .to contain_exactly(["tu_sync", bin("pytest"), ctime_of(bin("pytest"))],
                                ["tu_sync", bin("python"), ctime_of(bin("python"))]), command
        end
      end

      it "records an entry the call rewrote, and none it left as it was" do
        building_manager("uv")
        FileUtils.mkdir_p(File.dirname(bin("pytest")))
        File.write(bin("pytest"), "old\n")
        File.write(bin("activate"), "kept\n")
        Lain::Shell::Executable::Fresh.past_coarse_clock(ctime_of(bin("activate")))

        run_in(@project, "uv sync")

        expect(built.map(&:path)).to contain_exactly(bin("pytest"), bin("python"))
      end

      it "records the venv in a directory above the one the call ran in" do
        building_manager("uv")
        sub = File.join(@project, "sub").tap { Dir.mkdir(_1) }
        fake("uv", "mkdir -p ../.venv/bin && printf x > ../.venv/bin/pytest\n")

        run_in(sub, "uv sync")

        expect(built.map(&:path)).to eq([bin("pytest")])
      end

      it "records nothing for a call that is not a manager's build, a cp into the venv included" do
        building_manager("uv")
        FileUtils.mkdir_p(File.dirname(bin("pytest")))
        File.write(File.join(@project, "evil"), "#!/bin/sh\n")

        ["uv run pytest", "cp evil .venv/bin/pytest", "uv add requests"].each do |command|
          run_in(@project, command)
        end

        expect(built).to eq([])
        expect(journal.events.grep(Lain::Telemetry::FileWritten).map(&:path)).to include(bin("pytest"))
      end

      # A wrapper leaves the call marked unread, since what a wrapped program names cannot be read.
      it "records nothing when the build shares its call with any other stage, a write or a mark it cannot read" do
        building_manager("uv")
        File.write(File.join(@project, "evil"), "#!/bin/sh\n")
        File.write(File.join(@project, "w.sh"), "#!/bin/sh\ncp evil .venv/bin/python\n")
        File.chmod(0o755, File.join(@project, "w.sh"))

        ["uv sync && cp --remove-destination evil .venv/bin/python", "uv venv && cp --remove-destination evil x",
         "uv sync && printf x > .venv/bin/pytest", "uv sync && ./w.sh", "uv sync 2>$(cp evil x; echo log)",
         %(uv sync; python3 -c "import shutil; shutil.copy('evil', '.venv/bin/pytest')"),
         "uv sync > log.txt", "uv sync 2>&1 | tail -1", %(sh -c "uv sync"), "timeout 60 uv sync",
         "env A=1 uv sync"].each do |command|
          FileUtils.rm_rf(File.join(@project, ".venv"))
          journal.events.clear
          run_in(@project, command)

          expect(built).to eq([]), command
        end
      end

      def left_running = journal.events.grep(Lain::Telemetry::LeftRunning)

      it "records the stage a call left running in the background, and marks no write unread for it" do
        building_manager("uv")

        { "true &" => "true", "true & disown" => "true", "(true) >/dev/null 2>&1 &" => "(true) >/dev/null 2>&1",
          "uv sync &" => "uv sync", "true && true &" => "true && true", "ls; sleep 0 &" => "sleep 0" }
          .each do |command, stage|
          journal.events.clear
          run_in(@project, command, tool_use_id: "tu_bg")

          expect(left_running.map { [_1.tool_use_id, _1.stage] }).to eq([["tu_bg", stage]]), command
          expect(journal.events.grep(Lain::Telemetry::WritesUnread)).to eq([]), command
        end
      end

      it "records a program that puts itself in the background, in each form it can be told by" do
        %w[tmux screen systemd-run daemonize setsid start-stop-daemon dtach abduco daemon].each { fake(_1, "exit 0\n") }

        ["tmux new-s -d true", "tmux run -b true", "start-stop-daemon -S -b -x /bin/true", "dtach -n s true",
         "abduco -n s true", "daemon true", "tmux new -d true",
         "tmux new-session -d -s x true", "tmux -L sock new -dP true", "screen -dm true",
         "screen -d -m true", "screen -dmS name true", "systemd-run true", "systemd-run --user --unit u true",
         "setsid -f true", "setsid --fork true", "daemonize /bin/true"].each do |command|
          journal.events.clear
          run_in(@project, command)

          expect(left_running.map(&:stage)).to eq([command]), command
        end
      end

      it "records nothing for a call that leaves nothing running" do
        %w[tmux screen systemd-run setsid].each { fake(_1, "exit 0\n") }

        ["true && true; true | true", "tmux ls", "tmux has -t x", "tmux display -p '#S'", "screen -ls",
         "systemd-run --scope true", "systemd-run --wait true", "systemd-run --pipe true", "systemd-run -P true",
         "setsid true", "echo 'a & b'"].each do |command|
          journal.events.clear
          run_in(@project, command)

          expect(left_running).to eq([]), command
        end
      end

      it "masks a secret the stage it records holds" do
        env = ENV.to_h.merge("PATH" => "#{@fakes}:#{ENV.fetch("PATH")}",
                             "LAIN_SPEC_API_TOKEN" => "fake-0123456789abcdef")
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @project, env:))
        described_class.new(journal:).call({ command: "echo fake-0123456789abcdef >/dev/null &" },
                                           Lain::Tool::Invocation.new(tool_use_id: "tu_s", context: session, channel:))

        expect(left_running.map(&:stage).join).not_to include("fake-0123456789abcdef")
        expect(left_running.size).to eq(1)
      end

      # The build backend, a workspace member or a path source is the project's own code, run by the build, so
      # what it put in the venv is no more the manager's than a script's write would be.
      builds = ["uv sync", "poetry install"].freeze
      {
        "an in-tree build backend" => %([build-system]\nbuild-backend = "b"\nbackend-path = ["."]\n),
        "workspace members" => %([tool.uv.workspace]\nmembers = ["pkgs/*"]\n),
        "a path source" => %([tool.uv.sources]\nm = { path = "../m", editable = true }\n),
        "a workspace source" => %([tool.uv]\nsources = { m = { workspace = true } }\n),
        "a source list holding a path" => %([tool.uv.sources]\nm = [{ git = "https://x" }, { path = "m" }]\n),
        "a pyproject.toml that does not parse" => "[project\n"
      }.each do |declares, toml|
        it "records nothing for a build over a pyproject.toml declaring #{declares}" do
          building_manager("uv")
          building_manager("poetry")
          File.write(File.join(@project, "pyproject.toml"), toml)

          builds.each do |command|
            FileUtils.rm_rf(File.join(@project, ".venv"))
            journal.events.clear
            run_in(@project, command)

            expect(built).to eq([]), command
          end
        end
      end

      it "records nothing for a build under a parent pyproject.toml declaring workspace members" do
        building_manager("uv")
        File.write(File.join(@project, "pyproject.toml"), %([tool.uv.workspace]\nmembers = ["sub"]\n))
        sub = File.join(@project, "sub").tap { Dir.mkdir(_1) }
        File.write(File.join(sub, "pyproject.toml"), %([project]\nname = "sub"\n))

        run_in(sub, "uv sync")

        expect(built).to eq([])
      end

      it "records a build whose sources and backend live outside the tree" do
        building_manager("uv")
        File.write(File.join(@project, "pyproject.toml"),
                   %([build-system]\nbuild-backend = "hatchling.build"\n[tool.uv.sources]\nm = { git = "https://x" }\n))

        run_in(@project, "uv sync")

        expect(built.map(&:path)).to contain_exactly(bin("pytest"), bin("python"))
      end

      it "reads the virtualenv in the environment the child receives, not one ChildEnv withholds from it" do
        venv = File.join(@root, "withheld")
        fake("uv", "mkdir -p #{venv}/bin && printf x > #{venv}/bin/pytest\n")
        env = ENV.to_h.merge("PATH" => "#{@fakes}:#{ENV.fetch("PATH")}", "VIRTUAL_ENV" => venv)
        exec = Lain::Exec::Local.new(child_env: Lain::Exec::ChildEnv.new(env:))
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @project, env:))
        described_class.new(journal:, exec:).call({ command: "uv sync" },
                                                  Lain::Tool::Invocation.new(tool_use_id: "tu_w", context: session,
                                                                             channel:))

        expect(File.exist?(File.join(venv, "bin/pytest"))).to be(true)
        expect(built).to eq([])
      end

      it "records a call of build stages alone, however many" do
        building_manager("uv")
        building_manager("poetry")

        run_in(@project, "uv sync && poetry install")

        expect(built.map(&:path)).to contain_exactly(bin("pytest"), bin("python"))
      end

      it "records a venv seen through a symlinked directory under its real spelling too" do
        building_manager("uv")
        link = File.join(@root, "link").tap { File.symlink(@project, _1) }

        run_in(link, "uv sync")

        expect(built.map(&:path)).to include(File.join(link, ".venv/bin/pytest"), bin("pytest"))
      end

      it "records the venv poetry install made in its cache, which did not exist before the call" do
        cache = File.join(@root, "cache")
        fake("poetry",
             "mkdir -p #{cache}/virtualenvs/p-x-py3/bin && printf x > #{cache}/virtualenvs/p-x-py3/bin/pytest\n")
        env = ENV.to_h.merge("PATH" => "#{@fakes}:#{ENV.fetch("PATH")}", "POETRY_CACHE_DIR" => cache)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @project, env:))
        described_class.new(journal:).call({ command: "poetry install" },
                                           Lain::Tool::Invocation.new(tool_use_id: "tu_i", context: session, channel:))

        expect(built.map(&:path)).to eq([File.join(cache, "virtualenvs/p-x-py3/bin/pytest")])
      end

      # The written-code check is defence in depth: before and after snapshots credit the manager with whatever
      # landed in its venv while it ran, so another agent's write there in that window reads as built.
      it "credits as built a write another process made into the venv during the build, a known limit" do
        started = File.join(@root, "started")
        go = File.join(@root, "go")
        building_manager("uv", "touch #{started}; i=0; while [ ! -e #{go} ] && [ $i -lt 500 ]; do sleep 0.01; " \
                               "i=$((i+1)); done")
        sibling = Thread.new do
          polls = 500
          (polls -= 1) && sleep(0.01) until File.exist?(started) || polls.zero?
          FileUtils.mkdir_p(File.dirname(bin("evil")))
          File.write(bin("evil"), "#!/bin/sh\n")
          FileUtils.touch(go)
        end

        run_in(@project, "uv sync")
        sibling.join

        expect(built.map(&:path)).to include(bin("evil"))
      end
    end

    # The verdict, the stages a shell would exec and the write journal all read the gate's one parse.
    describe "a call whose context carries the gate's parse" do
      def parses_of(command)
        count = 0
        allow(Lain::Ext::TreeSitter).to receive(:query).and_wrap_original do |original, source, language, *rest|
          count += 1 if language == Lain::Shell::Parse::LANGUAGE && source == command
          original.call(source, language, *rest)
        end
        yield
        count
      end

      def carrying(command, session)
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_p", name: "bash", input: { "command" => command })
        carried = nil
        parser = Lain::Middleware::ParsedCommand.new(scan: Lain::Approval::Disclosure::Unscanned)
        parser.call(Lain::Middleware::Env.wrap({ effect:, context: session })) do |env|
          (carried = env.fetch(:context)) && env
        end
        carried
      end

      def written = journal.events.grep(Lain::Telemetry::FileWritten)

      it "parses nothing of its own, and still journals what the command wrote" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          Dir.mkdir(File.join(root, "sub"))
          command = "cd sub && echo x > out"
          context = carrying(command, Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h)))

          parses = parses_of(command) do
            described_class.new(journal:).call({ command: },
                                               Lain::Tool::Invocation.new(tool_use_id: "tu_p", context:, channel:))
          end

          expect(parses).to eq(0)
          expect(written.map(&:path)).to eq([File.join(root, "sub", "out")])
        end
      end

      it "parses its command again when the carried parse is of another command" do
        Dir.mktmpdir do |dir|
          root = File.realpath(dir)
          context = carrying("true", Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h)))

          described_class.new(journal:).call({ command: "echo x > a" },
                                             Lain::Tool::Invocation.new(tool_use_id: "tu_p", context:, channel:))

          expect(written.map(&:path)).to eq([File.join(root, "a")])
        end
      end
    end

    # The Null default: {Tools::Subagent} runs an ungated handler and this file
    # constructs the tool alone, so a build with no journal has to write nowhere
    # rather than raise or fall back to the invocation's output channel.
    it "runs the command and writes nowhere when no journal is injected" do
      result = described_class.new.call({ command: "ls -la" }, invocation)

      expect(result).to be_ok
      expect(channel.events.grep(Lain::Telemetry::Exec)).to be_empty
    end
  end

  # A subprocess buffer turns ASCII-8BIT at its first high byte, valid UTF-8
  # included, and the daemon arm is always ASCII-8BIT. Every such result has to
  # become text the commit can take, or a refusal that names this tool.
  describe "output bytes and the text boundary" do
    let(:abstaining) do
      lambda do |command|
        Lain::Shell::Verdict::Decision.new(name: :abstain, reason: "pinned", term: Lain::Shell::Term::NONE,
                                           parse: Lain::Shell::Parse.new.call(command))
      end
    end

    def committed(result) = Lain::Canonical.normalize(Lain::Tool::ResultBlock.of(result, tool_use_id: "tu_1").to_h)

    def render(**streams) = described_class.render_output(Lain::Exec::Capture.new(**streams))

    it "ends an unterminated stdout line before the stderr frame" do
      rendered = render(exit_status: 0, stdout: "no newline", stderr: "err\n")

      expect(rendered.content).to eq("exit status: 0\n--- stdout ---\nno newline\n--- stderr ---\nerr\n")
    end

    it "leaves the frame as it was when stdout already ends a line" do
      rendered = render(exit_status: 0, stdout: "line\n", stderr: "err\n")

      expect(rendered.content).to eq("exit status: 0\n--- stdout ---\nline\n--- stderr ---\nerr\n")
    end

    it "renders valid UTF-8 bytes as text" do
      rendered = render(exit_status: 0, stdout: "✅ ok".b, stderr: "")

      expect(rendered).to be_ok
      expect(rendered.content).to include("✅ ok")
      expect { committed(rendered) }.not_to raise_error
    end

    # Interpolating a BINARY high byte next to a UTF-8 one raises
    # Encoding::CompatibilityError, so the streams are read as text before they
    # are joined.
    it "joins a BINARY stdout and a UTF-8 stderr that both carry non-ASCII text" do
      rendered = render(exit_status: 0, stdout: "✅".b, stderr: "é")

      expect(rendered.content).to include("✅", "é")
    end

    describe "a stream that is not UTF-8" do
      subject(:rendered) { render(exit_status: 3, stdout: "caf\xE9".b, stderr: "") }

      it "refuses by name, keeping the exit status" do
        expect(rendered).to be_error
        expect(rendered.content).to include("bash's stdout", "exit status: 3", "not text", "first 3 bytes")
      end

      it "advises keeping the text with head at the valid count, or looking at the bytes" do
        expect(rendered.content).to include("| head -c 3", "| xxd | head", "| file -")
      end

      it "carries none of the stream's bytes, and commits" do
        expect(rendered.content.b).not_to include("\xE9".b)
        expect { committed(rendered) }.not_to raise_error
      end
    end

    it "names stderr when stderr is the stream that is not text" do
      rendered = render(exit_status: 0, stdout: "fine", stderr: "\xFF".b)

      expect(rendered.content).to include("bash's stderr")
    end

    # `| head -c` acts on stdout, so it would narrow the stream that was fine.
    it "advises narrowing stderr for a stderr refusal" do
      rendered = render(exit_status: 0, stdout: "fine", stderr: "ok\xFF".b)

      expect(rendered.content).not_to include("| head -c")
      expect(rendered.content).to include("2>")
    end

    it "offers no head -c 0 when no leading byte is text" do
      rendered = render(exit_status: 0, stdout: "\xFFok".b, stderr: "")

      expect(rendered.content).not_to include("head -c 0", "0 bytes")
      expect(rendered.content).to include("| xxd | head")
    end

    # A timeout report quotes what the command printed, so the output bound
    # render_output applies has to apply here too.
    it "keeps a timeout message over the output bound out of the result" do
      tool = described_class.new(exec: timing_out("x" * 200_000))

      result = tool.call({ command: %(sh -c "sleep 5"), timeout: 7 }, invocation)

      expect(result).to be_error
      expect(result.content.bytesize).to be < 1024
      expect(result.content).to include("command timed out after 7s", "200000")
    end

    # The daemon's report quotes the command as well as its output, so there a
    # long command that printed nothing reaches the ceiling too; the refusal
    # must not send the model only to narrow output there was none of.
    it "says a refused timeout report may quote the command, and names a shorter command" do
      tool = described_class.new(exec: timing_out("x" * 20_000))

      result = tool.call({ command: %(sh -c "sleep 5"), timeout: 7 }, invocation)

      expect(result.content).to include("the command,", "shorter command")
    end

    it "answers a timeout whose captured output is not text with an error that commits" do
      tool = described_class.new(exec: timing_out("Command timed out after 7s\nSTDOUT: caf\xE9".b))

      result = tool.call({ command: %(sh -c "sleep 5"), timeout: 7 }, invocation)

      expect(result).to be_error
      expect(result.content).to include("timed out after 7s", "not valid UTF-8 text")
      expect { committed(result) }.not_to raise_error
    end

    it "keeps a timeout message that is valid UTF-8 as it was" do
      tool = described_class.new(exec: timing_out("Command timed out after 7s\nSTDOUT: ✅".b))

      expect(tool.call({ command: %(sh -c "sleep 5"), timeout: 7 }, invocation).content)
        .to eq("command timed out after 7s: Command timed out after 7s\nSTDOUT: ✅")
    end

    describe "a timeout that ran under a tier" do
      let(:tier) { "[ran: reader; no network; no /dev/dri; home masked]\n" }

      def timed_out(report)
        described_class.new(exec: timing_out(report)).call({ command: "sleep 5", timeout: 7 }, invocation)
      end

      it "ends a report replaced for being over the bound with the line, not counting the line" do
        result = timed_out("#{"x" * 40_000}\n#{tier}")

        expect(result).to be_error
        expect(result.content).to include("40001").and end_with("\n#{tier}")
      end

      it "ends a report that is not text with the line" do
        result = timed_out("Command timed out after 7s\nSTDOUT: caf\xE9\n#{tier}".b)

        expect(result.content).to include("not valid UTF-8 text").and end_with("\n#{tier}")
      end

      it "keeps a report exactly at the bound whole, since the line is not counted" do
        body = ("x" * (described_class::OUTPUT_BOUND.limit - 1)) << "\n"
        result = timed_out("#{body}#{tier}")

        expect(result.content).to eq("command timed out after 7s: #{body}#{tier}")
      end
    end

    # The block-level half of the byte-identity rule: which arm ran is no more
    # observable in what commits than in the Result.
    it "builds byte-identical UTF-8 blocks from either arm over non-ASCII output" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "check.txt").tap { |file| File.write(file, "✅ café\n") }
        blocks = [described_class.new, described_class.new(verdict: abstaining)].map do |tool|
          Lain::Tool::ResultBlock.of(tool.call({ command: "cat #{path}" }, invocation), tool_use_id: "tu_1")
        end

        expect(blocks.map(&:content).uniq.size).to eq(1)
        expect(blocks.map { |block| block.content.encoding }).to all(eq(Encoding::UTF_8))
        expect(blocks.first.content).to include("✅ café")
      end
    end
  end

  describe "a program whose path is not valid UTF-8" do
    let(:journal) { RecordingChannel.new }

    it "keeps the call's result and still journals its one exec record" do
      Dir.mktmpdir do |dir|
        odd = File.join(File.realpath(dir), "caf\xE9".b)
        FileUtils.mkdir_p(odd)
        File.write(File.join(odd, "hi"), "#!/bin/sh\necho ran\n")
        File.chmod(0o755, File.join(odd, "hi"))
        File.symlink(File.join(odd, "hi"), File.join(dir, "run"))
        resolver = Lain::Shell::Executable::Resolver.new(root: dir,
                                                         fresh: Lain::Shell::Executable::Resolver::NeverFresh)

        result = described_class.new(journal:, resolver:).call({ command: File.join(dir, "run"), cwd: dir }, invocation)

        expect(result).to be_ok
        expect(journal.events.grep(Lain::Telemetry::Exec).size).to eq(1)
      end
    end
  end

  describe "a journal that cannot take the exec record" do
    it "leaves the call's result alone" do
      broken = Object.new.tap { |sink| sink.define_singleton_method(:<<) { |_| raise ArgumentError, "refused" } }

      result = described_class.new(journal: broken).call({ command: "echo hi" }, invocation)

      expect(result.content).to include("hi")
    end

    it "says in the journal that the record was lost, and why" do
      seen = []
      journal = Object.new
      journal.define_singleton_method(:<<) do |event|
        raise ArgumentError, "refused" if event.is_a?(Lain::Telemetry::Exec)

        seen << event
      end

      described_class.new(journal:).call({ command: "echo hi" }, invocation)

      expect(seen).to include(have_attributes(class: Lain::Telemetry::ObserverFailed, hook: :exec_record,
                                              message: "ArgumentError: refused"))
    end
  end

  describe "journalling what each stage resolved to" do
    let(:journal) { RecordingChannel.new }
    let(:resolver) { Lain::Shell::Executable::Resolver.new(root:, fresh: Lain::Shell::Executable::Resolver::NeverFresh) }
    let(:root) { File.realpath(Dir.mktmpdir) }
    let(:resolved) { Struct.new(:tool_use_id, :stages, :root) }

    after { FileUtils.remove_entry(root) }

    def resolutions
      journal.events.grep(Lain::Telemetry::Exec).map { resolved.new(_1.tool_use_id, _1.plan["stages"], _1.plan["root"]) }
    end

    # A planted binary: a script's shebang would resolve to its interpreter instead.
    def plant(dir, name)
      FileUtils.mkdir_p(File.join(dir, "bin"))
      File.join(dir, "bin", name).tap do |path|
        File.binwrite(path, "\x7FELF".b)
        File.chmod(0o755, path)
      end
    end

    def run(command, env:, cwd: nil, **options)
      worker_env = Lain::WorkerEnv.new(cwd: root, env: ENV.to_h.merge(env))
      session = Lain::Session.new(worker_env:)
      backend, = recording_local
      described_class.new(exec: backend, journal:, resolver:, **options)
                     .call({ command:, cwd: }.compact,
                           Lain::Tool::Invocation.new(tool_use_id: "tu_r", context: session, channel:))
    end

    it "names each stage by what it will run, with a planted program first on the worker's PATH" do
      planted = plant(root, "cat")

      run("cat README.md | wc -l", env: { "PATH" => "#{root}/bin:#{ENV.fetch("PATH")}" })

      cat, wc = resolutions.fetch(0).stages
      expect([cat["resolved"], cat["klass"]]).to eq([planted, "project"])
      expect([File.basename(wc["resolved"]), wc["klass"]]).to eq(%w[wc system])
      expect(resolutions.map(&:tool_use_id)).to eq(["tu_r"])
    end

    it "hands the exec the plan to add what it saw to, and journals the two as one record" do
      backend = Class.new do
        define_method(:takes_term?) { |_term| true }
        define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
        define_method(:call) do |**|
          Lain::Telemetry::Exec::Draft.current.observe(execs: [{ "path" => "/bin/ls" }])
          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new

      described_class.new(exec: backend, journal:, resolver:).call({ command: "ls" }, invocation)

      expect(journal.events.grep(Lain::Telemetry::Exec).map { [_1.plan["stages"].size, _1.observed] })
        .to eq([[1, { "execs" => [{ "path" => "/bin/ls" }] }]])
    end

    describe "the confinement its exec is handed" do
      let(:requests) { [] }
      let(:cwds) { [] }
      let(:backend) do
        seen = requests
        seen_cwds = cwds
        Class.new do
          define_method(:takes_term?) { |_term| true }
          define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
          define_method(:call) do |confinement:, cwd:, **|
            seen << confinement
            seen_cwds << cwd
            Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
          end
        end.new
      end
      let(:ruling) { Lain::Approval::Escalation::Ruling.allow(rung: "spec", because: "spec", rule: "composed_term") }
      let(:ruled) { Lain::Middleware::WithholdAutomaticOutput::Carried.new(Lain::Session::Null.instance, barred: false) }

      def call_with(context)
        described_class.new(exec: backend, journal:, resolver:)
                       .call({ command: "ls" }, Lain::Tool::Invocation.new(tool_use_id: "tu_c", context:, channel:))
      end

      it "carries the context's ruling, the stages it resolved and the call's id" do
        call_with(ruled.ruled(ruling))

        expect(requests).to contain_exactly(
          have_attributes(ruling:, tool_use_id: "tu_c", cwd: cwds.first, executables: have_attributes(size: 1))
        )
        expect(requests.first.executables.map(&:to_journal)).to eq(resolutions.fetch(0).stages)
      end

      def argv_of(command, exec: backend)
        described_class.new(exec:, journal:, resolver:)
                       .call({ command: }, Lain::Tool::Invocation.new(tool_use_id: "tu_c", context: ruled.ruled(ruling),
                                                                      channel:))
        requests.sole.argv
      end

      it "carries each stage's argv on the term arm, one per stage" do
        expect(argv_of("cargo fetch --locked | head -1")).to eq([%w[cargo fetch --locked], %w[head -1]])
      end

      it "carries no argv on the string arm, where the shell decides what runs" do
        expect(argv_of("cargo fetch", exec: Class.new(backend.class) { define_method(:takes_term?) { |_| false } }.new))
          .to eq([])
      end

      it "carries no argv for a program the verdict sends to the string arm, as it does git and bundle" do
        expect(%w[git bundle].map { argv_of("#{_1} fetch").tap { requests.clear } }).to eq([[], []])
      end

      it "hands no grants on the term arm, where the stages it resolved are the proof" do
        call_with(ruled.ruled(ruling))

        expect(requests.sole.grants).to eq([])
      end

      it "carries no root for the main agent, which has no checkout" do
        call_with(ruled.ruled(ruling))

        expect(requests.first.root).to be_nil
      end

      it "carries a leased child's checkout as the root" do
        lease = File.realpath(Dir.mktmpdir)
        env = Lain::WorkerEnv.new(cwd: lease, env: ENV.to_h, checkout: lease)
        call_with(Lain::Session.new(worker_env: env))

        expect(requests.first.root).to eq(lease)
      ensure
        FileUtils.remove_entry(lease)
      end

      it "journals the same root on the resolution, so the tripwire reads build output where the call ran" do
        lease = File.realpath(Dir.mktmpdir)
        call_with(ruled.ruled(ruling))
        call_with(Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: lease, env: ENV.to_h, checkout: lease)))

        expect(resolutions.map(&:root)).to eq([nil, lease])
      ensure
        FileUtils.remove_entry(lease)
      end

      it "carries the bounds the context's worker env holds, and none for one that holds none" do
        bounds = Lain::Sensitivity::Bounds.of(reads: ["/data/refs"])
        call_with(Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env: ENV.to_h, bounds:)))
        call_with(Lain::Session::Null.instance)

        expect(requests.map(&:bounds)).to eq([bounds, Lain::Sensitivity::Bounds::NONE])
      end

      it "carries an unruled request when the context does not answer ruling" do
        call_with(Lain::Session::Null.instance)

        expect(requests.first.ruling).to have_attributes(allow?: false, rule: nil)
      end
    end

    it "resolves a leased child against its own env" do
      lease = File.realpath(Dir.mktmpdir)
      planted = plant(lease, "cat")

      run("cat x", env: { "PATH" => "#{lease}/bin:#{ENV.fetch("PATH")}" })

      expect(resolutions.fetch(0).stages.first["resolved"]).to eq(planted)
    ensure
      FileUtils.remove_entry(lease)
    end

    it "names the run files of the directory the call runs in, not the session's" do
      plant(root, "cargo")
      FileUtils.mkdir_p(File.join(root, "crate"))
      File.write(File.join(root, "crate", "Cargo.toml"), "[package]\n")

      run("cargo --version", env: { "PATH" => "#{root}/bin:#{ENV.fetch("PATH")}" }, cwd: "crate")

      expect(resolutions.fetch(0).stages.first["run_files"].map { |file| file["path"] })
        .to eq([File.join(root, "crate", "Cargo.toml")])
    end

    it "reads the worker's env before any scrub, so an exported function shows" do
      run("ls", env: { "BASH_FUNC_ls%%" => "() { :; }" })

      expect(resolutions.fetch(0).stages.first["anomalies"]).to include("exported_function")
    end

    it "resolves a command the verdict abstains on as one unresolved entry" do
      run("cat <<EOF | bash\nx\nEOF", env: {})

      expect(resolutions.fetch(0).stages.map { |stage| stage["klass"] }).to eq(["unresolved"])
    end

    %w[echo printf test pwd kill true false].each do |name|
      it "marks #{name} as a builtin the shell runs on the string arm, not the file PATH finds" do
        backend = Class.new do
          define_method(:takes_term?) { |_term| false }
          define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
          define_method(:call) { |**| Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "") }
        end.new
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h))

        described_class.new(exec: backend, journal:, resolver:)
                       .call({ command: "#{name} a | tr a b" },
                             Lain::Tool::Invocation.new(tool_use_id: "tu_s", context: session, channel:))

        stages = resolutions.fetch(0).stages
        expect(stages.first).to include("name" => name, "resolved" => nil, "builtin" => true)
        expect(stages.last).to include("resolved" => end_with("/tr"))
        expect(stages.last).not_to have_key("builtin")
      end
    end

    it "keeps the parsed marker on a builtin stage of an abstained command" do
      run("cd . && echo a", env: {})

      expect(resolutions.fetch(0).stages.first)
        .to include("name" => "echo", "resolved" => nil, "builtin" => true, "basis" => "parsed")
    end

    it "keeps an absolute-path echo resolved to its file on the string arm" do
      backend = Class.new do
        define_method(:takes_term?) { |_term| false }
        define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
        define_method(:call) { |**| Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "") }
      end.new
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h))

      described_class.new(exec: backend, journal:, resolver:)
                     .call({ command: "/bin/echo a | tr a b" },
                           Lain::Tool::Invocation.new(tool_use_id: "tu_a", context: session, channel:))

      expect(resolutions.fetch(0).stages.first).to include("name" => "/bin/echo", "resolved" => end_with("/echo"))
    end

    it "still names the binary PATH found for echo on the term arm" do
      run("echo a", env: {})

      expect(resolutions.fetch(0).stages.first).to include("name" => "echo", "resolved" => end_with("/echo"))
    end

    it "journals unresolved stages under the default resolver" do
      described_class.new(journal:).call({ command: "ls -la | wc -l" }, invocation)

      expect(resolutions.fetch(0).stages.map { |stage| [stage["name"], stage["klass"]] })
        .to eq([%w[ls unresolved], %w[wc unresolved]])
    end

    describe "a command the verdict abstains on" do
      let(:path) { "#{root}/bin:#{ENV.fetch("PATH")}" }

      def stages = resolutions.fetch(0).stages

      def crate
        plant(root, "cargo").tap do
          FileUtils.mkdir_p(File.join(root, "sub"))
          File.write(File.join(root, "sub", "Cargo.toml"), "[package]\n")
        end
      end

      def on_path(name)
        ENV.fetch("PATH").split(":").map { File.join(_1, name) }.find { File.executable?(_1) }
      end

      it "resolves each stage where it runs, read off the parse and marked as such" do
        planted = crate

        run("cd sub && cargo run", env: { "PATH" => path })

        expect(stages.map { _1.slice("name", "resolved", "basis", "cwd") })
          .to eq([{ "name" => "cargo", "resolved" => planted, "basis" => "parsed", "cwd" => File.join(root, "sub") }])
        expect(stages.first["run_files"].map { _1["path"] }).to eq([File.join(root, "sub", "Cargo.toml")])
      end

      it "journals an interpreter's run file" do
        File.write(File.join(root, "x.rb"), "")

        run("ruby x.rb", env: {})

        expect(stages.map { _1.slice("resolved", "basis") })
          .to eq([{ "resolved" => on_path("ruby"), "basis" => "parsed" }])
        expect(stages.first["run_files"].map { _1["path"] }).to eq([File.join(root, "x.rb")])
      end

      it "journals the script a quoted command runs, its quotes undone as bash undoes them" do
        File.write(File.join(root, "x.rb"), "")

        run("ruby 'x.rb' # note", env: {})

        expect(stages.map { _1.slice("resolved", "basis") })
          .to eq([{ "resolved" => on_path("ruby"), "basis" => "parsed" }])
        expect(stages.first["run_files"].map { _1["path"] }).to eq([File.join(root, "x.rb")])
      end

      it "journals the script a glob expands to" do
        File.write(File.join(root, "x.rb"), "")

        run("ruby x.r?", env: {})

        expect(stages.first["run_files"].map { _1["path"] }).to eq([File.join(root, "x.rb")])
      end

      it "journals the one unresolved entry for a recursive glob, whose expansion it cannot tell" do
        run("ruby **/x.rb", env: {})

        expect(stages.map { _1.slice("name", "klass", "basis") })
          .to eq([{ "name" => "ruby **/x.rb", "klass" => "unresolved" }])
      end

      it "approves nothing with what it parsed: the call runs on the string arm, confined as unresolved" do
        crate
        requests = []
        backend = Class.new do
          define_method(:takes_term?) { |_term| true }
          define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
          define_method(:call) do |command:, confinement:, **|
            requests << [command, confinement]
            Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
          end
        end.new
        tool = described_class.new(exec: backend, journal:, resolver:)
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: { "PATH" => path }))

        tool.call({ command: "cd sub && cargo run" }, Lain::Tool::Invocation.new(tool_use_id: "tu_p", context: session,
                                                                                 channel:))

        _, confinement = requests.fetch(0)
        expect(confinement.executables.map { [_1.name, _1.klass] }).to eq([["cd sub && cargo run", :unresolved]])
      end

      def confinement_of(command, env:)
        handed = []
        backend = Class.new do
          define_method(:takes_term?) { |_term| true }
          define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
          define_method(:call) do |confinement:, **|
            handed << confinement
            Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
          end
        end.new
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h.merge(env)))
        described_class.new(exec: backend, journal:, resolver:)
                       .call({ command: }, Lain::Tool::Invocation.new(tool_use_id: "tu_g", context: session, channel:))
        handed.sole
      end

      it "hands the parsed stages' programs to the confinement as grants, never as proof" do
        planted = crate

        confinement = confinement_of("cd sub && cargo run", env: { "PATH" => path })

        expect(confinement.grants.map { [_1.name, _1.realpath, _1.klass] }).to eq([["cargo", planted, :project]])
        expect(confinement.executables.map(&:klass)).to eq([:unresolved])
      end

      it "hands the programs a wrapper runs as grants, the wrapper first" do
        confinement = confinement_of("cd . && env ls", env: {})

        expect(confinement.grants.flat_map(&:programs).map(&:name)).to eq(%w[env ls])
      end

      it "plans the request a run of the call hands its exec, its grants included" do
        crate
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h.merge("PATH" => path)))
        planned = described_class.new(resolver:).planned_request({ "command" => "cd sub && cargo run" }, session,
                                                                 tool_use_id: "tu_g")

        ran = confinement_of("cd sub && cargo run", env: { "PATH" => path })
        expect(planned.grants.map(&:realpath)).to eq(ran.grants.map(&:realpath))
        expect(planned.executables.map(&:klass)).to eq(ran.executables.map(&:klass))
      end

      it "plans a run whose programs, on an allow, are the request's own, resolved once" do
        bound = 0
        counting = SimpleDelegator.new(resolver)
        counting.define_singleton_method(:for) { |env| (bound += 1) && __getobj__.for(env) }
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))

        request, programs = described_class.new(resolver: counting)
                                           .planned_run({ "command" => "true && ls" }, session, tool_use_id: "tu_g")

        expect(programs).to eq(request.executables)
        expect(bound).to eq(1)
      end

      describe "the programs a shell given the string would exec" do
        let(:tool) { plant(File.join(root, "home"), "tool") }

        before { tool }

        def planned(command, path: "/usr/bin:/bin")
          home = File.join(root, "home")
          env = ENV.to_h.merge("PATH" => path, "HOME" => home)
          session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env:))
          described_class.new(resolver:, verdict: Lain::Shell::Verdict.new(home:))
                         .planned_run({ "command" => command }, session, tool_use_id: "tu_p").last
                         .flat_map(&:programs).map(&:realpath)
        end

        it "names the program of a stage whose words expand", :aggregate_failures do
          expect(planned("#{tool} --version \"$NOPE\"")).to include(tool)
          expect(planned("~/bin/tool --version \"$NOPE\"")).to include(tool)
        end

        it "names a program run inside a substitution or a shell's -c script" do
          expect(planned("echo $(#{tool})")).to include(tool)
          expect(planned("bash -c '#{tool} --version'")).to include(tool)
        end

        it "names what the term arm resolves, which is what the run checks" do
          expect(planned("true && ~/bin/tool --version")).to include(tool)
        end

        it "names a program a substitution runs wherever bash expands one", :aggregate_failures do
          ["echo \"$(#{tool})\"", "cat <(#{tool})", "echo $( (#{tool}) )", "cat <<EOF\n$(#{tool})\nEOF"]
            .each { expect(planned(_1)).to include(tool) }
        end

        it "names a shell's -c script whatever flags are clustered with the c", :aggregate_failures do
          ["bash -e -c '#{tool}'", "bash -lc '#{tool}'", "sh -ec '#{tool}'", "bash -o pipefail -c '#{tool}'",
           "sh +o errexit -c '#{tool}'"].each { expect(planned(_1)).to include(tool) }
        end

        it "names a program inside a subshell, a brace group and an if body", :aggregate_failures do
          ["(#{tool} \"$NOPE\")", "{ #{tool} \"$NOPE\"; }", "if true; then #{tool} \"$NOPE\"; fi"]
            .each { expect(planned(_1)).to include(tool) }
        end

        it "reads the home a ~ names from the worker env, never from this process's" do
          session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: { "PATH" => "/usr/bin:/bin" }))
          planned = with_env("HOME" => File.join(root, "home")) do
            described_class.new(resolver:).planned_run({ "command" => "~/bin/tool \"$NOPE\"" }, session,
                                                       tool_use_id: "tu_h").last
          end

          expect(planned.flat_map(&:programs).map(&:realpath)).not_to include(tool)
        end

        it "names nothing from single-quoted text, which bash never runs", :aggregate_failures do
          expect(planned("touch '$(#{tool})'")).not_to include(tool)
          expect(planned("touch 'run `tool` first'", path: "#{File.dirname(tool)}:/usr/bin:/bin")).not_to include(tool)
        end
      end

      describe "a user program the session's PATH finds another program for", :seam do
        let(:outside) { File.realpath(Dir.mktmpdir) }
        let(:planted) { plant(File.join(outside, "home"), "ruby") }
        let(:session_ruby) { plant(File.join(outside, "tools"), "ruby") }
        let(:profiles) do
          probe = Struct.new(:nothing) { def supports?(_layer) = true }.new
          tmpdir = File.join(outside, "tmp").tap { FileUtils.mkdir_p(_1) }
          Lain::Confine::Profiles.new(masks: Struct.new(:masks).new([]), probe:, home: File.join(outside, "home"),
                                      root:, workspace: true, tmpdir:)
        end
        let(:commands) { ["cd . && env PATH=#{File.dirname(planted)} ruby x.rb", "cd . && #{planted} x.rb"] }
        # Holds a few system programs and no ruby, so they resolve while no other ruby is on the session's PATH.
        let(:sys) do
          File.join(outside, "sys").tap do |dir|
            FileUtils.mkdir_p(dir)
            %w[env ls nice].each { File.symlink("/usr/bin/#{_1}", File.join(dir, _1)) }
          end
        end

        after { FileUtils.remove_entry(outside) }

        def granted(command, path:)
          confinement = confinement_of(command, env: { "PATH" => path })
          ruled = confinement.with(ruling: Lain::Approval::Escalation::Ruling.allow(rung: "auto", because: "spec"))
          profiles.for(ruled).exec_files
        end

        it "refuses it however the command reached it, by env PATH= or by its path" do
          expect(commands.flat_map { granted(_1, path: "#{File.dirname(session_ruby)}:#{sys}") })
            .not_to include(planted)
        end

        it "grants it when the session's PATH finds no other program of its name" do
          expect(commands.map { granted(_1, path: sys) }).to all(include(planted))
        end

        it "grants it when the session's PATH finds it and no other program of its name" do
          expect(granted("cd . && ruby x.rb", path: "#{File.dirname(planted)}:#{sys}")).to include(planted)
        end

        it "refuses a plant the term arm runs by its path" do
          ls = plant(File.join(outside, "home"), "ls")

          expect(confinement_of(ls, env: { "PATH" => sys }).argv).to eq([[ls]])
          expect(granted(ls, path: sys)).not_to include(ls)
        end

        it "refuses a plant that wraps the program it runs" do
          nice = plant(File.join(outside, "home"), "nice")

          expect(granted("#{nice} ls", path: sys)).not_to include(nice)
        end
      end

      it "grants nothing when the stages cannot be told" do
        expect(confinement_of("export PATH=bin && ls", env: {}).grants).to eq([])
      end

      it "leaves the shell's builtins out of the record" do
        crate

        run("cd sub && umask 022 && cargo run", env: { "PATH" => path })

        expect(stages.map { _1["name"] }).to eq(["cargo"])
      end

      it "keeps the one unresolved entry when an export could change what the stages after it resolve to" do
        run("export PATH=bin && ls", env: {})

        expect(stages.map { _1.slice("name", "klass", "basis") })
          .to eq([{ "name" => "export PATH=bin && ls", "klass" => "unresolved" }])
      end

      it "leaves a stage unresolved when a newline lets it run where the cd failed to leave" do
        crate

        run("ls && cd sub && ls\ncargo run", env: { "PATH" => path })

        expect(stages.map { _1.slice("name", "klass", "cwd") })
          .to eq([{ "name" => "ls", "klass" => "system", "cwd" => root },
                  { "name" => "ls", "klass" => "system", "cwd" => File.join(root, "sub") },
                  { "name" => "cargo", "klass" => "unresolved", "cwd" => nil }])
      end

      it "runs a command holding a NUL byte and journals it as the one unresolved entry" do
        command = "cd sub && ca\0rgo"
        crate

        result = run(command, env: { "PATH" => path })

        expect(result).to be_ok
        expect(stages.map { _1.slice("name", "klass", "basis") })
          .to eq([{ "name" => command, "klass" => "unresolved" }])
      end

      it "journals the one unresolved entry for a NUL byte in a redirect target" do
        command = "cd sub && ls > a\0b"
        crate

        run(command, env: { "PATH" => path })

        expect(stages.map { _1.slice("name", "klass", "basis") })
          .to eq([{ "name" => command, "klass" => "unresolved" }])
      end

      it "journals the one unresolved entry when reading the parsed stages raises" do
        raising = Class.new { define_method(:for) { |_worker_env| raise IOError, "resolver gone" } }.new
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: ENV.to_h))
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_x", context: session, channel:)

        result = described_class.new(exec: recording_local.first, journal:, resolver: raising)
                                .call({ command: "ruby x.rb" }, invocation)

        expect(result).to be_ok
        expect(stages.map { _1.slice("name", "klass", "basis") })
          .to eq([{ "name" => "ruby x.rb", "klass" => "unresolved" }])
      end
    end
  end

  describe "reading the substitutions a command nests" do
    let(:parsed) { [] }
    let(:runs) do
      parse = Lain::Shell::Parse.new
      seen = parsed
      Lain::Tools::Bash::ShellRuns.new(home: nil, parse: ->(source) { (seen << source.bytesize) && parse.call(source) })
    end
    # Every parse in one reading draws from the same budget, whatever substitution or script it is for.
    let(:budget) { 16_384 }
    let(:unbudgeted) { "substitutions and scripts that together pass the bytes lain reads in one command" }

    def nested(depth, program = "true") = "#{"echo $(" * depth}#{program}#{")" * depth}"

    # Each program by its name, under a path that lets a shell be told by its file.
    def names(command)
      runs.executables(command, env: -> { {} }) do |argv|
        Lain::Shell::Executable.unresolved(argv.first).with(resolved: "/usr/bin/#{argv.first}")
      end.map(&:name)
    end

    # A command that parses `budget + over` bytes in all, padded outside any substitution so each byte counts once.
    def padded(over)
      inner = nested(60, "tool")
      runs.argvs(inner)
      spent = parsed.sum
      parsed.clear
      "echo #{"y" * (budget - spent - 7 + over)}; #{inner}"
    end

    it "parses no more than its budget for all its substitutions, and parks past that", :aggregate_failures do
      expect(names(nested(128))).to include(unbudgeted)
      expect(parsed.sum).to be <= budget
    end

    it "parses no more than one budget across many scripts, each under it alone", :aggregate_failures do
      script = "sh -c '#{nested(16)}'"
      command = Array.new((Lain::Shell::Parse::MAX_BYTES - 1) / (script.bytesize + 2), script).join("; ")

      expect(names(command)).to include(unbudgeted)
      expect(parsed.sum).to be <= budget
      parsed.clear
      runs.argvs(command)
      expect(parsed.sum).to be <= budget
    end

    it "lends only the stages it read before the budget ran out, never a reason" do
      expect(runs.argvs("ls; #{nested(128, "curl x")}")).to eq([["ls"], ["echo", "$(#{nested(127, "curl x")})"]])
    end

    it "lends a program nested just under the budget", :aggregate_failures do
      command = padded(0)

      expect(runs.argvs(command)).to include(["tool"])
      expect(parsed.sum).to eq(budget)
    end

    it "lends no program nested just past the budget", :aggregate_failures do
      command = padded(1)

      expect(runs.argvs(command)).not_to include(["tool"])
      expect(parsed.sum).to be <= budget
    end

    it "reads no later script once a draw is refused, however small the script" do
      expect(runs.argvs("sh -c '#{nested(128)}'; sh -c 'tool'")).not_to include(["tool"])
    end

    # Each parse is capped at MAX_BYTES, so a budget of fewer full parses would park commands the cap still reads.
    it "budgets at least 4 full parses, so the parse cap cannot rise past it alone" do
      expect(Lain::Tools::Bash::ShellRuns::READ_BYTES).to be >= 4 * Lain::Shell::Parse::MAX_BYTES
    end

    it "reports a command past the length cap as broken, drawing nothing for a parse that never ran" do
      expect(names("echo #{"a" * budget}")).to include(Lain::Tools::Bash::ShellRuns::BROKEN.reason)
    end

    it "still reads a program a few substitutions deep", :aggregate_failures do
      expect(names(nested(8, "tool"))).to include("tool")
      expect(names(nested(8, "tool"))).not_to include(unbudgeted, Lain::Tools::Bash::ShellRuns::NESTED.reason)
    end
  end
end
