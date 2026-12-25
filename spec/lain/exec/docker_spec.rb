# frozen_string_literal: true

require "fileutils"
require "socket"

# Why a real container run may not happen here, in the operator's own words.
# Three separate preconditions with three different fixes, so the skip names
# WHICH one is missing rather than saying "no docker" for all of them --
# spec/support/tags.rb's :core block is the shape.
#
# The image is required to be PRESENT LOCALLY on purpose: a :seam spec touches
# no network, and letting `docker run` pull would make the first run of this
# file a download.
#
# ⚠️ ASKED ONCE, FROM A `before(:context)`, and never at file load. tags.rb's
# :nvim and :core gates read a CHEAP LOCAL fact (a binary on PATH, a built
# artifact); `docker info` asks a DAEMON, which on a box with a remote
# `DOCKER_HOST` can hang. At load that cost is paid by every parallel_rspec
# worker before any example is selected -- including under `--tag '~seam'`,
# which selects none of them. RSpec's own once-per-group hook runs only when
# the group has an example to run, which is exactly the condition wanted, and
# it needs no memo of its own: measured at 0 probes under `--tag '~seam'` and
# 1 for the whole group otherwise.
#
# A top-level module, not a constant inside `RSpec.describe do ... end` -- one
# of those lands on Object, where another spec file spelling the same name
# silently clobbers it.
module DockerBackendAvailability
  IMAGE = Lain::Exec::Docker::DEFAULT_IMAGE

  # `system`'s own tri-state, kept rather than collapsed: `true` (ran, exit 0),
  # `false` (ran, exited nonzero) and `nil` (could not be executed at all --
  # `Errno::ENOENT` under the hood) are three different findings, and only the
  # last one is "nothing on PATH". Collapsing `false` into `nil` is exactly how
  # "no `docker` client on PATH" used to read on a `podman-docker` box where a
  # client plainly IS on PATH and merely failed to answer -- the reason named
  # what was looked for, not what running the probe actually found.
  def self.probe(*argv) = system(*argv, out: File::NULL, err: File::NULL)

  # @param prober [#call] answers each probe argv with {.probe}'s own
  #   true/false/nil vocabulary. Defaults to the real probe, so production
  #   behaviour is unchanged; a unit example injects a canned one so the three
  #   reasons below are each driven directly, with no client to remove.
  # @return [String, nil] why a real container will not run here, naming the
  #   probe that answered and what it found -- or nil once every probe is
  #   satisfied
  def self.unavailability(prober: method(:probe))
    version = prober.call("docker", "--version")
    return "`docker --version` found nothing to run -- no docker or podman-docker client on PATH" if version.nil?
    return "`docker --version` ran but exited nonzero -- a `docker` on PATH that will not answer" unless version

    info = prober.call("docker", "info")
    return "found a client on PATH, but its daemon is not answering `docker info`" unless info

    return nil if prober.call("docker", "image", "inspect", IMAGE)

    "found a client and a daemon, but the image #{IMAGE} is not present locally -- " \
      "run `docker pull #{IMAGE}`; a :seam spec must not pull it"
  end
end

# The SKIP REASON's own quality, exercised without touching a real client.
# `.unavailability` takes an injected `prober:` for exactly this -- a unit
# example hands it a canned true/false/nil answer per probe, the same
# vocabulary `system` itself returns, and reads the sentence that comes back.
# No `:seam` tag: nothing here spawns a subprocess.
RSpec.describe DockerBackendAvailability do
  # @return [Array(#call, Array<Array<String>>)] a prober that answers each
  #   call from `results`, in order, and a log of the argv it was asked --
  #   so an example can assert BOTH the sentence produced and which probes it
  #   took to produce it.
  def canned_prober(*results)
    calls = []
    prober = lambda do |*argv|
      calls << argv
      results.shift
    end
    [prober, calls]
  end

  describe ".unavailability" do
    it "names docker --version and that nothing on PATH could even run it" do
      prober, calls = canned_prober(nil)

      reason = described_class.unavailability(prober:)

      expect(reason).to include("docker --version")
      expect(reason).to include("PATH")
      expect(calls).to eq([%w[docker --version]])
    end

    it "names docker info and that its daemon did not answer, once a client is found" do
      prober, calls = canned_prober(true, false)

      reason = described_class.unavailability(prober:)

      expect(reason).to include("docker info")
      expect(reason).to include("daemon")
      expect(calls).to eq([%w[docker --version], %w[docker info]])
    end

    it "names the image and that it is not present locally, once a daemon answers" do
      prober, calls = canned_prober(true, true, false)

      reason = described_class.unavailability(prober:)

      expect(reason).to include(described_class::IMAGE)
      expect(reason).to include("not present locally")
      expect(calls.last).to eq(["docker", "image", "inspect", described_class::IMAGE])
    end

    it "is nil once a client, a daemon and the image all answer" do
      prober, = canned_prober(true, true, true)

      expect(described_class.unavailability(prober:)).to be_nil
    end
  end
end

# The container arm of the exec seam. Split in two on purpose, because the two
# halves answer different questions and only one of them needs a docker daemon:
#
# * The ARGV this backend builds is asserted against a recording inner backend.
#   That is where the mount set, the workdir, the scrub and the refusal live,
#   and every one of them is decided before a container exists.
# * What a real container actually does is asserted in the :seam block below,
#   which skips -- loudly, naming the missing precondition -- without docker.
RSpec.describe Lain::Exec::Docker do
  subject(:backend) { described_class.new(image: "img:1", project:, exec: inner, user: "1000:1000") }

  # Stands in for the inner {Lain::Exec} backend the docker argv is run
  # through, recording the whole call rather than only the command: the cwd and
  # env this backend hands the DOCKER CLIENT are decisions of its own.
  #
  # `calls` because the client is asked what it IS through this same backend,
  # so a run is now TWO invocations of it and both the order between them and
  # the DEADLINE each is given are decisions of this backend's. The singular
  # readers stay the LAST call, which is the run -- every example below that
  # asserts an argv means that one.
  let(:inner) do
    Class.new do
      attr_reader :command, :cwd, :env, :timeout, :sinks, :calls

      def initialize = @calls = []

      def call(command:, cwd:, env:, timeout:, **sinks)
        @calls << { command:, cwd:, env:, timeout: }
        @command = command
        @cwd = cwd
        @env = env
        @timeout = timeout
        @sinks = sinks
        Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
      end
    end.new
  end

  let(:project) { "/srv/project" }

  def run(command: "echo hi", cwd: project, env: {}, timeout: 30, **)
    backend.call(command:, cwd:, env:, timeout:, **)
  end

  # One argv Array inside a one-stage TERM: the docker client is exec'd
  # directly, never through a shell of ours.
  def argv
    expect(inner.command.stages.size).to eq(1)
    inner.command.stages.first.argv
  end

  def flag_values(name) = argv.each_cons(2).select { |flag, _| flag == name }.map(&:last)

  def name_flag(one_argv) = one_argv.each_cons(2).find { |flag, _| flag == "--name" }&.last

  def running_containers = `docker ps --format '{{.ID}} {{.Names}}'`.split("\n").map(&:split)

  # A container another spec process named `lain-<its pid>-...` is not this
  # example's to answer for; one with any other name still counts, so a defect
  # that loses the name is not filtered away.
  def leaked_since(before)
    (running_containers - before).reject do |_id, name|
      (pid = name.to_s[/\Alain-(\d+)-/, 1]) && pid.to_i != Process.pid
    end
  end

  # A second recording double, independent of the `let(:inner)` above --
  # for the examples asking about TWO backends rather than about the one
  # `subject(:backend)` is built from.
  def recording_inner
    Class.new do
      attr_reader :command

      def call(command:, **)
        @command = command
        Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
      end
    end.new
  end

  # A container is not a sandbox, and a confinement asked of one is ignored rather than half-applied.
  describe "a confinement it is handed" do
    it "is accepted, and changes neither the argv nor what reaches the inner exec" do
      seen = lambda do
        [argv.reject { _1 == name_flag(argv) }, inner.env, inner.sinks.keys]
      end
      run
      plain = seen.call
      run(confinement: Lain::Confine::Request::NONE)

      expect(seen.call).to eq(plain)
    end
  end

  describe "the docker invocation it builds" do
    # STRUCTURE, not the first four elements: what follows `--rm` depends on
    # which client is answering (see "how the calling user reaches the
    # container" below), and a positional assertion on the head would pin an
    # argv this backend deliberately does not always build.
    it "runs one throwaway container per command" do
      run

      expect(argv.first(3)).to eq(%w[docker run --rm])
    end

    # THE PREFIX THE CLEANUP DEPENDS ON: an init as pid 1 relays ordinary
    # signals the image's own entrypoint might not, and a name is the only
    # handle a timeout's rescue has to find this ONE container again.
    it "runs an init process and names the container it starts" do
      run

      expect(argv).to include("--init")
      expect(flag_values("--name").first).to match(/\Alain-#{Process.pid}-[0-9a-f]+-\d+\z/)
    end

    it "names each container uniquely, so two calls never collide" do
      run
      first = flag_values("--name").first

      run
      second = flag_values("--name").first

      expect(second).not_to eq(first)
    end

    # A pid ALONE would not have survived a crash: the OS reuses one, and a
    # process that crashed before its own cleanup ran (or whose cleanup could
    # not confirm a container stopped) can leave a `lain-<pid>-...` container
    # behind for a LATER process that is handed the same pid. Two backends
    # here genuinely share Process.pid -- there is only one process running
    # this example -- which is exactly that scenario: what makes their first
    # names differ is each backend's own entropy, not anything about pid.
    it "does not repeat a name across two backends sharing a pid, standing in for pid reuse after a crash" do
      one_inner = recording_inner
      two_inner = recording_inner
      one = described_class.new(image: "img:1", project:, exec: one_inner, user: "1000:1000")
      two = described_class.new(image: "img:1", project:, exec: two_inner, user: "1000:1000")

      one.call(command: "echo hi", cwd: project, env: {}, timeout: 5)
      two.call(command: "echo hi", cwd: project, env: {}, timeout: 5)

      name_one = name_flag(one_inner.command.stages.first.argv)
      name_two = name_flag(two_inner.command.stages.first.argv)

      expect([name_one, name_two]).to all(be_a(String))
      expect(name_one).not_to eq(name_two)
    end

    it "puts the image immediately before what the container is asked to run" do
      run(command: "echo hi")

      expect(argv.last(4)).to eq(["img:1", "sh", "-c", "echo hi"])
    end

    # With the image absent, the client narrates its own pull progress
    # into the same stderr the command's own output rides, so a tool result
    # carries transfer noise the model then reads as if it were the command's
    # own. `--quiet` asks the client not to.
    it "asks the client not to narrate its own image-pull progress" do
      run(command: "echo hi")

      expect(argv).to include("--quiet")
      expect(argv.last(4)).to eq(["img:1", "sh", "-c", "echo hi"])
    end

    it "hands the command to `sh -c` inside the container, exactly as the local arm does" do
      run(command: "echo one && echo two")

      expect(argv.last(3)).to eq(["sh", "-c", "echo one && echo two"])
    end

    it "passes the caller's timeout through to whatever runs the client" do
      run(timeout: 7)

      expect(inner.timeout).to eq(7)
    end

    it "streams the caller's live sinks, because the client's own stdout is the command's" do
      out = []
      run(stdout_sink: out)

      expect(inner.sinks).to include(stdout_sink: out)
    end
  end

  describe "which image it runs" do
    let(:id_a) { "a" * 64 }
    let(:id_b) { "b" * 64 }

    it "holds the Image it pins, which answers the tag it was given" do
      expect(backend.image).to be_a(Lain::Exec::Docker::Image).and have_attributes(tag: "img:1")
      expect(backend.tag).to eq("img:1")
    end

    def inner_answering_inspects_in_turn(*inspections)
      Class.new do
        attr_reader :argvs

        define_method(:initialize) { @argvs = [] }

        define_method(:call) do |command:, **|
          @argvs << command.stages.first.argv
          return inspections.shift if command.words[1] == "image"

          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new
    end

    def inspected(id) = Lain::Exec::Capture.new(exit_status: 0, stdout: "#{id}\nnull\nnull\n", stderr: "")

    def missing = Lain::Exec::Capture.new(exit_status: 125, stdout: "", stderr: "Error: image not known")

    def runs(inner) = inner.argvs.select { _1[1] == "run" }

    def run_on(inner, times: 1)
      backend = described_class.new(project:, exec: inner, prober: ->(_timeout) {})
      times.times { backend.call(command: "true", cwd: project, env: {}, timeout: 30) }
    end

    it "runs the ID the client's inspect names, in place of the tag" do
      inner = inner_answering_inspects_in_turn(inspected(id_a))
      run_on(inner)

      expect(runs(inner).first.last(4)).to eq([id_a, "sh", "-c", "true"])
      expect(runs(inner).first).not_to include(described_class::DEFAULT_IMAGE)
    end

    it "inspects again for every command, so a rebuilt tag takes effect on the next one" do
      inner = inner_answering_inspects_in_turn(inspected(id_a), inspected(id_b))
      run_on(inner, times: 2)

      expect(runs(inner).map { _1[-4] }).to eq([id_a, id_b])
    end

    # The approved `docker run` pulls by tag as it always has; asking which
    # image a tag names must not download one.
    it "runs a missing image by its tag and asks for no pull" do
      inner = inner_answering_inspects_in_turn(missing)
      run_on(inner)

      expect(runs(inner).first[-4]).to eq(described_class::DEFAULT_IMAGE)
      expect(inner.argvs.flatten).not_to include("pull")
    end

    it "does not trust an ID that is not one" do
      inner = inner_answering_inspects_in_turn(inspected("not-an-id"))
      run_on(inner)

      expect(runs(inner).first[-4]).to eq(described_class::DEFAULT_IMAGE)
    end

    # Through the production construction path: a resolver that builds a
    # backend at launch must not shell out to the client to do it.
    it "spawns nothing while the exec backend builds it, and inspects on the first command" do
      Dir.mktmpdir("lain-docker-image") do |dir|
        bin = File.realpath(dir)
        log = File.join(bin, "invocations")
        File.write(File.join(bin, "docker"), "#!/bin/sh\nfor last; do :; done\necho \"$1 $2 $last\" >> #{log}\n")
        File.chmod(0o755, File.join(bin, "docker"))

        with_env("PATH" => "#{bin}:#{ENV.fetch("PATH")}") do
          backend = Lain::CLI::ExecBackend.resolve("docker", path: bin, root: bin)
          expect(File.exist?(log)).to be(false)

          backend.call(command: "true", cwd: bin, env: {}, timeout: 10)
        end

        expect(File.readlines(log, chomp: true)).to include("image inspect #{described_class::DEFAULT_IMAGE}")
      end
    end
  end

  describe "what the container can see" do
    it "mounts the project at its own path, so the paths in a command mean the same thing" do
      run

      expect(flag_values("--volume")).to eq(["/srv/project:/srv/project"])
    end

    it "works in the cwd the caller resolved" do
      run(cwd: "/srv/project/lib")

      expect(flag_values("--workdir")).to eq(["/srv/project/lib"])
    end

    it "mounts nothing extra for a cwd inside the project" do
      run(cwd: "/srv/project/lib")

      expect(flag_values("--volume")).to eq(["/srv/project:/srv/project"])
    end

    # The mount set is exactly {project} plus {cwd}, and never more. That is
    # STRICTLY narrower than the local backend, which hands the command the
    # whole host filesystem -- it is not confinement, and the class doc says so.
    it "mounts a cwd that lies outside the project as well, rather than working in an empty directory" do
      run(cwd: "/tmp/elsewhere")

      expect(flag_values("--volume")).to eq(["/srv/project:/srv/project", "/tmp/elsewhere:/tmp/elsewhere"])
    end

    it "mounts the project once when the cwd IS the project" do
      run(cwd: project)

      expect(flag_values("--volume")).to eq(["/srv/project:/srv/project"])
    end

    # A sibling whose name merely STARTS with the project's is not inside it.
    it "does not take a lexical prefix for containment" do
      run(cwd: "/srv/project-notes")

      expect(flag_values("--volume").size).to eq(2)
    end

    # ONE OF THE TWO MECHANISMS, named as one. Files a command writes end up
    # owned the way the local backend owns them either by this flag or by a
    # client that already runs the container as the host user -- so the name
    # says which of the two is being pinned here, and "how the calling user
    # reaches the container" below owns the choice between them.
    it "names the calling user for a client that needs telling" do
      run

      expect(flag_values("--user")).to eq(["1000:1000"])
    end

    # The container cannot follow a host link to a directory it was never given, so it works where the link lands.
    it "mounts and works in the realpath of a symlinked cwd outside the project" do
      in_tmpdir(prefix: "lain-docker-linked-cwd") do |dir|
        real = File.join(File.realpath(dir), "elsewhere")
        FileUtils.mkdir_p(real)
        File.symlink(real, File.join(dir, "link"))

        run(cwd: File.join(dir, "link"))

        expect(flag_values("--volume")).to eq(["/srv/project:/srv/project", "#{real}:#{real}"])
        expect(flag_values("--workdir")).to eq([real])
        expect(backend.mount_points(File.join(dir, "link"))).to eq(["/srv/project", real])
      end
    end

    it "answers the paths it mounts for a cwd, so a resolver can read them as the host's" do
      expect([backend.mount_points("/srv/project/lib"), backend.mount_points("/tmp/elsewhere")])
        .to eq([["/srv/project"], ["/srv/project", "/tmp/elsewhere"]])
    end
  end

  # The reason this backend only ever worked on one client: `--user`
  # is not the same INSTRUCTION to every client. Measured on one bind mount:
  #
  #   docker run --rm --user 1000 ... alpine sh -c 'cat seed.txt; touch made'
  #     -> uid=1000(tara)  cat: Permission denied   touch: Permission denied
  #   docker run --rm             ... alpine sh -c 'cat seed.txt; touch made2'
  #     -> uid=0(root)     seed                     made2 owned by tara on the host
  #
  # Under rootless podman the host user is ALREADY the container's root, so
  # naming the host uid maps it to an id that owns nothing; under docker the
  # flag is exactly right. So the question asked is what the CLIENT is, not
  # whether it is rootless -- a ROOTFUL podman behaves like docker, and a fix
  # keyed on "is podman" would break that host instead.
  describe "how the calling user reaches the container" do
    # No `user:` override: these examples are about the CALLING process, which
    # is what the backend defaults to and what the seam below checks for real.
    def backend_asking(prober) = described_class.new(project:, image: "img:1", exec: inner, prober:)

    def run_through(backend) = backend.call(command: "echo hi", cwd: project, env: {}, timeout: 5)

    it "names no user for a client that maps the host user to container root" do
      run_through(backend_asking(->(_timeout) { "podman version 6.1.0\n" }))

      expect(argv).not_to include("--user")
    end

    it "still hands a docker client the calling user, whose files the operator would otherwise not own" do
      run_through(backend_asking(->(_timeout) { "Docker version 27.3.1, build ce12230\n" }))

      expect(flag_values("--user")).to eq(["#{Process.uid}:#{Process.gid}"])
    end

    # Conservative on purpose: a client that will not say what it is keeps the
    # flag this backend has always passed, which is right for every client but
    # the one that names itself.
    it "keeps today's behaviour for a client that answers nothing usable" do
      expect { run_through(backend_asking(->(_timeout) {})) }.not_to raise_error

      expect(flag_values("--user")).to eq(["#{Process.uid}:#{Process.gid}"])
    end

    # SEQUENTIALLY once, which is the property this pins. Sibling subagent
    # fibers share ONE backend and can each reach the question before the memo
    # is written -- measured, benign, and accounted for on {UserMapping}
    # itself: the question is idempotent and every racer computes the same
    # Array.
    it "asks the client once, then answers every later command from the memo" do
      asked = 0
      prober = lambda do |_timeout|
        asked += 1
        "podman version 6.1.0\n"
      end
      backend = backend_asking(prober)

      run_through(backend)
      run_through(backend)

      expect(asked).to eq(1)
    end

    # The prober is not a second transport. The client is asked what it is
    # through the very backend the client itself runs through, which is why
    # every unit example in this file spawns nothing, and why the operator's
    # DOCKER_HOST reaches the question exactly as it reaches the run.
    it "asks the client through the same backend it runs the client through" do
      run

      expect(inner.calls.first[:command]).to eq(Lain::Shell::Term.of(%w[docker --version]))
    end

    # THE QUESTION IS SPENT FROM THE CALLER'S BUDGET. A command asking for one
    # second must not wait ten for a client that will not answer -- and it did:
    # a client that slept on `--version` returned a caller's `timeout: 1` after
    # 10.4 seconds, reporting SUCCESS, because the probe carried a deadline of
    # its own that nothing capped.
    it "asks the client within the deadline the command was given, not one of its own" do
      run(timeout: 1)

      expect(inner.calls.first[:timeout]).to eq(1)
    end

    # The other half of the same `min`: a generous caller does not license an
    # unbounded wait on a client that never answers.
    it "does not spend a generous caller's whole deadline on the question" do
      run(timeout: 600)

      expect(inner.calls.first[:timeout]).to eq(10)
    end

    # `@param prober [#call]` is a documented injection seam, and a seam
    # promises nothing about what comes back through it. The conservative
    # answer therefore belongs to the object that ASKS, not to the one default
    # prober that happens to rescue for itself -- an injected prober that
    # raised used to kill the command it was asked on behalf of.
    it "keeps today's behaviour when the prober itself raises" do
      expect { run_through(backend_asking(->(_timeout) { raise "boom" })) }.not_to raise_error

      expect(flag_values("--user")).to eq(["#{Process.uid}:#{Process.gid}"])
    end

    # Matching a Regexp against a String tagged UTF-8 that is not valid UTF-8
    # RAISES. Not reachable through the default prober -- `Shell::Pipeline`
    # hands back ASCII-8BIT -- but reachable the moment `exec:` is something
    # that decodes. Named `podman` on purpose: the fallback is what protects the
    # command, not a lucky non-match.
    it "keeps today's behaviour when the client answers bytes that are not valid UTF-8" do
      broken = (+"podman \xC3(").force_encoding(Encoding::UTF_8)

      expect { run_through(backend_asking(->(_timeout) { broken })) }.not_to raise_error

      expect(flag_values("--user")).to eq(["#{Process.uid}:#{Process.gid}"])
    end

    # The client NAMES ITSELF in its first word, so that is where the question
    # is asked. A docker client that merely mentions podman further along --
    # a shim, a compat note -- is a docker client, and mapping it to root
    # would hand the operator the root-owned files `--user` exists to prevent.
    it "reads the client's first word, not any mention of podman further along" do
      run_through(backend_asking(->(_timeout) { "Docker version 27.3.1, build ce12230 (podman-compat shim)\n" }))

      expect(flag_values("--user")).to eq(["#{Process.uid}:#{Process.gid}"])
    end

    # `docker --version` contacts no daemon, but a client can still be absent,
    # or hang until the deadline. A failed probe is not a failed command.
    it "keeps today's behaviour when asking the client fails outright" do
      refusing = Class.new do
        attr_reader :command

        def call(command:, **)
          raise Lain::Exec::Timeout, "the client never answered" if command.words.include?("--version")

          @command = command
          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new
      backend = described_class.new(project:, image: "img:1", exec: refusing)

      expect { run_through(backend) }.not_to raise_error

      expect(refusing.command.words).to include("--user")
    end
  end

  # THE BLOCKER THIS ROUND FIXED. `/proc/<pid>/cmdline` is world-readable and
  # `/proc/<pid>/environ` is owner-only, so a value on the docker client's
  # command line is a disclosure `Exec::Local` -- which passes the same values
  # by fork inheritance -- does not make. Measured against a real
  # `WorkerEnv.default`: 62 `--env NAME=value` flags, carrying
  # CLAUDE_CODE_MESSAGING_TOKEN, STARSHIP_SESSION_KEY and, in any real chat,
  # ANTHROPIC_API_KEY. The argv now carries NAMES; the values ride the client's
  # own environment, which is where Local already keeps them.
  describe "what reaches the command line" do
    it "puts no value on the command line, whatever the session is carrying" do
      secret = "sk-ant-do-not-disclose"

      run(env: { "LAIN_TOKEN" => secret, "LANG" => "en_GB.UTF-8" })

      expect(argv.grep(/#{Regexp.escape(secret)}/)).to be_empty
      expect(argv.join(" ")).to withhold(secret)
    end

    it "names the variable instead, so docker forwards it from the client's own environment" do
      run(env: { "LAIN_TOKEN" => "sk-ant-do-not-disclose" })

      expect(flag_values("--env")).to eq(["LAIN_TOKEN"])
    end

    # The client is a host process and keeps the host's environment, so the
    # value has to reach it as an override -- that is the whole mechanism by
    # which a bare `--env NAME` forwards anything.
    it "hands the client the values it will forward, where only its owner can read them" do
      run(env: { "LAIN_TOKEN" => "sk-ant-do-not-disclose" })

      expect(inner.env).to eq({ "LAIN_TOKEN" => "sk-ant-do-not-disclose" })
    end

    # DOCKER_HOST / DOCKER_CONTEXT select which daemon the client addresses and
    # are the operator's to set. An additive override map leaves them in place;
    # the inner backend still applies the framework scrub over the top.
    it "overrides only what crosses, so the operator's daemon selection survives" do
      run(env: { "LAIN_TOKEN" => "x", "DOCKER_HOST" => "ssh://box" })

      expect(inner.env.keys).to eq(["LAIN_TOKEN"])
    end
  end

  # The environment arm, and the SHOULD-FIX that closed with it. The container
  # starts from the image's environment, so a variable crosses only by being
  # named -- which makes the question "what crosses?" an allowlist, not a
  # denylist over an unbounded set.
  describe "what crosses into the container" do
    it "never names a framework variable" do
      capture = backend.call(command: "env", cwd: project, timeout: 5,
                             env: { "BUNDLE_GEMFILE" => "/lain/Gemfile", "RUBYOPT" => "-rbundler/setup" })

      expect(capture.exit_status).to eq(0)
      expect(flag_values("--env")).to be_empty
    end

    it "scrubs a framework variable inherited from the live process, not only one the caller passed" do
      with_env("BUNDLE_GEMFILE" => "/lain/Gemfile") do
        run(env: { "LAIN_LENT" => "on loan" })
      end

      expect(flag_values("--env")).to eq(["LAIN_LENT"])
    end

    it "crosses no secret-shaped name the process holds, even in lain's own namespace" do
      with_env("LAIN_SPEC_SNEAKY_TOKEN" => "sk-host") do
        run(env: ENV.to_h.merge("LAIN_LENT" => "on loan"))
      end

      expect(flag_values("--env")).not_to include("LAIN_SPEC_SNEAKY_TOKEN")
      expect(inner.env.keys).not_to include("LAIN_SPEC_SNEAKY_TOKEN")
    end

    it "crosses what the shared child environment keeps, filtered to the names a container shares" do
      host = { "LANG" => "en_GB.UTF-8", "LAIN_SPEC_HOST" => "h", "LAIN_SPEC_HOST_TOKEN" => "t" }

      with_env(host) { run(env: host.merge("LAIN_LENT" => "on loan", "PATH" => "/lent/bin")) }

      expect(inner.env).to eq("LANG" => "en_GB.UTF-8", "LAIN_SPEC_HOST" => "h", "LAIN_LENT" => "on loan")
    end

    # The client is a host process talking to a daemon the operator chose; a
    # remote or rootless daemon is named only by these.
    it "leaves the client its daemon connection, which never crosses into the container" do
      connection = { "DOCKER_HOST" => "ssh://box", "DOCKER_CONTEXT" => "remote", "DOCKER_CONFIG" => "/home/u/.docker",
                     "CONTAINER_HOST" => "unix:///run/user/1000/podman.sock" }
      envs = []
      pipeline = lambda do |term, env:, capture:, **|
        envs << [term, env]
        capture.finish(0)
      end
      backend = described_class.new(image: "img:1", project:, exec: Lain::Exec::Local.new(pipeline:), user: "1:1")

      with_env(connection) { backend.call(command: "echo hi", cwd: project, env: ENV.to_h, timeout: 30) }

      term, env = envs.last
      expect(env.slice(*connection.keys).values).not_to include(nil)
      crossing = term.stages.first.argv.each_cons(2).filter_map { |flag, name| name if flag == "--env" }
      expect(crossing).not_to include(*connection.keys)
    end

    it "crosses a variable in lain's own namespace, which is how a session lends one" do
      run(env: { "LAIN_LENT" => "on loan" })

      expect(flag_values("--env")).to include("LAIN_LENT")
    end

    it "crosses locale, which means the same thing on both sides" do
      run(env: { "LANG" => "en_GB.UTF-8", "LC_ALL" => "C", "TZ" => "Europe/London" })

      expect(flag_values("--env")).to eq(%w[LANG LC_ALL TZ])
    end

    # The image describes the machine it is: its own PATH, its own HOME.
    it "leaves the variables that describe the machine to the image" do
      run(env: { "PATH" => "/home/linuxbrew/bin", "HOME" => "/home/tara", "LAIN_LENT" => "1" })

      expect(flag_values("--env")).to eq(["LAIN_LENT"])
    end

    # The measured list from the panel's probe. Every one names a HOST path
    # that does not exist inside the container, and a ten-name denylist had
    # none of them. LD_LIBRARY_PATH is this repo's OWN required export.
    it "crosses none of the host paths a denylist missed" do
      run(env: { "LD_LIBRARY_PATH" => "/home/linuxbrew/.linuxbrew/lib", "GEM_HOME" => "/home/tara/.gem",
                 "RUBYLIB" => "/home/tara/lib", "TMPDIR" => "/home/tara/tmp/lain",
                 "XDG_RUNTIME_DIR" => "/run/user/1000", "SSH_AUTH_SOCK" => "/run/user/1000/ssh-agent" })

      expect(flag_values("--env")).to be_empty
    end

    # THE INVERSION, stated as an example because a comment cannot fail.
    # {Exec.child_env} keeps GEM_* deliberately -- "the child still has to find
    # its gems" -- and that is a HOST fact. A container's gems are the image's,
    # so the same name must NOT cross here.
    it "does not carry GEM_HOME across, though the local arm deliberately keeps it" do
      expect(Lain::Exec.child_env({ "GEM_HOME" => "/host/gems" })).to include("GEM_HOME" => "/host/gems")

      run(env: { "GEM_HOME" => "/host/gems" })

      expect(flag_values("--env")).to be_empty
    end

    it "runs the client from the project, a directory that certainly exists" do
      run(cwd: "/tmp/elsewhere")

      expect(inner.cwd).to eq(project)
    end

    it "answers what crosses for an env, the same map a run hands the client" do
      lent = { "LAIN_LENT" => "on loan", "PATH" => "/lent/bin", "HOME" => "/home/tara" }
      crossing = backend.crossing(lent)
      run(env: lent)

      expect(crossing).to include("LAIN_LENT" => "on loan").and(eq(inner.env))
      expect(crossing.keys).not_to include("PATH", "HOME")
    end
  end

  describe "a shape it cannot run" do
    it "runs a single-stage term as argv, with no shell inside the container either" do
      run(command: Lain::Shell::Term.of(%w[grep -r foo .]))

      expect(argv.last(5)).to eq(["img:1", "grep", "-r", "foo", "."])
    end

    # A container takes ONE argv and a pipe needs a shell. Joining the stages
    # back into a string is the one thing this must not do -- it would hand
    # `sh -c` the very command the term path exists to keep away from it
    # (Shell::Verdict's own rule).
    it "refuses a piped term loudly rather than joining it back into a shell string" do
      expect { run(command: Lain::Shell::Term.of(%w[grep -r foo .], %w[wc -l])) }
        .to raise_error(Lain::Exec::Unsupported, /one argv|pipe/i)
    end

    it "says the stages out loud in the refusal, so the caller can see what it handed over" do
      expect { run(command: Lain::Shell::Term.of(%w[grep foo], %w[wc -l])) }
        .to raise_error(Lain::Exec::Unsupported, /grep/)
    end

    # The verdict ALLOWS an ordinary pipeline, so a caller that offered every
    # allowed term here would meet this refusal in ordinary use. That is what
    # the predicate is for: {Tools::Bash} asks first and falls back to the
    # model's own string. The refusal stays, as the answer for a caller that
    # does not ask -- and stays a refusal rather than a rejoin, because a
    # rejoined string is what the term path exists to keep away from a shell.
    it "refuses a term the verdict allows, for any caller that offers one without asking" do
      decision = Lain::Shell::Verdict.new.call("grep -r foo . | wc -l")

      expect(decision).to be_allow
      expect(decision.term.stages.size).to be > 1
      expect { run(command: decision.term) }.to raise_error(Lain::Exec::Unsupported)
    end

    it "does not take a term the verdict allows for a && sequence, and refuses it by name" do
      decision = Lain::Shell::Verdict.new.call("pwd && ls")

      expect(decision.term.pipelines.size).to eq(2)
      expect(backend.takes_term?(decision.term)).to be(false)
      expect { run(command: decision.term) }.to raise_error(Lain::Exec::Unsupported, /&&/)
    end

    # The container's argv has no place for a stage's own descriptors, so a
    # discard goes to the string arm, where the shell honours it as written.
    it "does not take a term with a stage that discards a stream, and refuses it by name" do
      decision = Lain::Shell::Verdict.new.call("ls missing 2>/dev/null")

      expect(decision.term.stages.sole.discards).to eq(%i[stderr])
      expect(backend.takes_term?(decision.term)).to be(false)
      expect { run(command: decision.term) }.to raise_error(Lain::Exec::Unsupported, /discard/)
    end

    # The only row of the seam's truth table with two different answers in it,
    # which is why the predicate is asked WITH a term: one stage runs, a pipe
    # cannot, and no argument-less question could say so.
    def run_term(term) = run(command: term)
    def terms_taken = [Lain::Shell::Term.of(%w[grep -r foo .])]
    def terms_refused = [Lain::Shell::Term.of(%w[grep -r foo .], %w[wc -l])]

    it_behaves_like "an exec backend answering for a term"

    # The wrong answer available here: EVERY command this backend runs reaches
    # its inner backend as one docker argv, so a predicate reading that would
    # call a piped term one-stage. The question is about what the CALLER holds.
    it "answers about the caller's term, never about the docker argv it wraps" do
      run(command: "echo hi")

      expect(inner.command.stages.size).to eq(1)
      expect(backend.takes_term?(Lain::Shell::Term.of(%w[echo hi], %w[cat]))).to be(false)
    end
  end

  # THE RESCUE. {Local} raising once the docker CLIENT's own group has been
  # killed is simulated directly -- what happens next is this backend's own
  # code, never {Shell::Pipeline}'s, so it needs no real client and no real
  # container to exercise. The `:seam` block below covers the real thing this
  # stands in for.
  describe "what a timeout does to its container" do
    # Answers three argv shapes: the run itself (always a timeout, as a
    # killed client's would look from here), and the two cleanup commands the
    # rescue sends afterwards -- each independently `:ok`, `:fails` (a
    # nonzero exit, still an answer) or `:hangs` (raises the way a daemon
    # that never replies would, without actually spending wall-clock time on
    # it -- {Cleanup} trusts its `exec:` to enforce the timeout it was
    # handed, which is `Local`'s job and not this double's to re-prove).
    #
    def cleanup_answer(argv, kill:, remove:)
      mode = { "kill" => kill, "rm" => remove }[argv[1]]
      raise Lain::Exec::Timeout, "sleep never returned" if mode.nil?
      raise Lain::Exec::Timeout, "#{argv.join(" ")} never answered" if mode == :hangs

      Lain::Exec::Capture.new(exit_status: mode == :fails ? 1 : 0, stdout: "", stderr: "")
    end

    # `Class.new`, not a named `class` statement: the latter's constant
    # scoping follows where the block is WRITTEN, not the `describe` it runs
    # inside, and would land on `Object` -- this file's own top comment names
    # exactly that hazard.
    def timing_out_inner(kill: :ok, remove: :ok)
      outer = self
      Class.new do
        attr_reader :commands

        define_method(:initialize) { @commands = [] }

        define_method(:call) do |command:, timeout:, **|
          argv = command.stages.first.argv
          return Lain::Exec::Capture.new(exit_status: 125, stdout: "", stderr: "") if argv[1] == "image"

          @commands << { argv:, timeout: }
          outer.cleanup_answer(argv, kill:, remove:)
        end
      end.new
    end

    # `prober:` is stubbed rather than left to the default: {UserMapping}
    # asks the SAME `exec:` its own `docker --version`, which would otherwise
    # be a fourth command in `inner.commands` ahead of the three this section
    # is about. The image inspect goes unrecorded above for the same reason.
    def backend_with(kill: :ok, remove: :ok)
      inner = timing_out_inner(kill:, remove:)
      [Lain::Exec::Docker.new(project:, exec: inner, prober: ->(_timeout) {}), inner]
    end

    def run_on(backend, timeout: 5) = backend.call(command: "sleep 5", cwd: project, env: {}, timeout:)

    def name_in(argv) = argv.each_cons(2).find { |flag, _| flag == "--name" }&.last

    it "runs docker kill then docker rm -f, naming the container the run itself named" do
      backend, inner = backend_with

      expect { run_on(backend) }.to raise_error(Lain::Exec::Timeout)

      run_argv, kill_argv, rm_argv = inner.commands.map { |call| call[:argv] }
      container_name = name_in(run_argv)

      expect(kill_argv).to eq(%W[docker kill #{container_name}])
      expect(rm_argv).to eq(%W[docker rm -f #{container_name}])
    end

    it "keeps the timeout's own message once cleanup confirms the container is gone" do
      backend, = backend_with

      expect { run_on(backend) }.to raise_error(Lain::Exec::Timeout, "sleep never returned")
    end

    # A nonzero exit still counts as an answer: a daemon that says "no such
    # container" already agrees the container is gone, which is a different
    # fact from never having replied at all.
    it "keeps the timeout's own message when the daemon answers nonzero" do
      backend, = backend_with(kill: :fails, remove: :fails)

      expect { run_on(backend) }.to raise_error(Lain::Exec::Timeout, "sleep never returned")
    end

    it "says the container may still be running when cleanup could not confirm it stopped" do
      backend, inner = backend_with(kill: :hangs)

      expect { run_on(backend) }.to raise_error(Lain::Exec::Timeout) do |error|
        container_name = name_in(inner.commands.first[:argv])
        expect(error.message).to include("sleep never returned", container_name, "may still be running")
      end
    end

    # `docker rm -f` forces a running container to stop too, so it is a
    # second chance at the same outcome rather than a step that only makes
    # sense once `docker kill` already succeeded.
    it "still attempts docker rm -f when docker kill could not be confirmed" do
      backend, inner = backend_with(kill: :hangs)

      expect { run_on(backend) }.to raise_error(Lain::Exec::Timeout)

      expect(inner.commands.map { |call| call[:argv][1] }).to eq(%w[run kill rm])
    end

    it "removes the container and re-raises the stop unchanged when the task is stopped" do
      inner = timing_out_inner
      stop = Async::Stop.new
      inner.define_singleton_method(:call) do |command:, **|
        return Lain::Exec::Capture.new(exit_status: 125, stdout: "", stderr: "") if command.words[1] == "image"

        @commands << { argv: command.stages.first.argv }
        raise stop if command.words[1] == "run"

        Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
      end
      backend = described_class.new(project:, exec: inner, prober: ->(_timeout) {})

      expect { run_on(backend) }.to(raise_error { |error| expect(error).to be(stop) })

      run_argv, kill_argv, rm_argv = inner.commands.map { |call| call[:argv] }
      expect([kill_argv, rm_argv]).to eq([%W[docker kill #{name_in(run_argv)}], %W[docker rm -f #{name_in(run_argv)}]])
    end

    # Bounded by a deadline of cleanup's OWN: a caller's generous timeout must
    # not license an unbounded wait on the way OUT of a call that already
    # timed out.
    it "spends at most its own deadline on cleanup, never the command's" do
      backend, inner = backend_with

      expect { run_on(backend, timeout: 600) }.to raise_error(Lain::Exec::Timeout)

      expect(inner.commands.drop(1).map { |call| call[:timeout] }).to all(be <= 5.0)
    end
  end

  # The real thing. Everything above decides an argv; this is the only place a
  # container actually starts, and it is why the backend is worth having.
  describe "in a real container", :seam do
    # Two hooks, because `skip` is not supported inside a `before(:context)`:
    # that one asks the question once for the group, this one acts on the
    # answer per example.
    #
    # The cop's hazard is state LEAKING between examples, and what this sets is
    # a String that every example reads and none writes -- the probe's answer
    # cannot change mid-run. The alternatives both cost something real: a class
    # instance variable trips ThreadSafety/ClassInstanceVariable, and a `let`
    # re-probes per example, which on the box this hook exists for (a remote
    # DOCKER_HOST where `docker info` hangs) turns one hang into six.
    before(:context) { @unavailable = DockerBackendAvailability.unavailability } # rubocop:disable RSpec/BeforeAfterAll

    before { skip("Lain::Exec::Docker :seam skipped -- #{@unavailable}") if @unavailable }

    around do |example|
      Dir.mktmpdir("lain-exec-docker") do |dir|
        @project = File.realpath(dir)
        example.run
      end
    end

    # The REAL default image, the real user, the real inner backend -- only the
    # project is a throwaway.
    let(:real) { described_class.new(project: @project) }

    def run_real(command, cwd: @project, env: {}, timeout: 60)
      real.call(command:, cwd:, env:, timeout:)
    end

    it "runs the command somewhere that is not this machine" do
      capture = run_real("hostname")

      expect(capture.exit_status).to eq(0)
      expect(capture.stdout.strip).not_to eq(Socket.gethostname)
    end

    # The QA round's own reproduction of the `--user` defect, run as
    # ONE container so a client that still passed a wrong `--user` fails BOTH
    # halves at once rather than just one of them:
    #
    #   docker run --rm --user 1000 ... alpine sh -c 'cat seed.txt; touch made'
    #     -> uid=1000(tara)  cat: Permission denied   touch: Permission denied
    #   docker run --rm             ... alpine sh -c 'cat seed.txt; touch made'
    #     -> uid=0(root)     seed                     made lands on the host, owned by tara
    it "reads a seeded file and writes a new one, whichever client is installed" do
      File.write(File.join(@project, "seed.txt"), "seed\n")

      capture = run_real("cat seed.txt; touch made")

      expect(capture.stdout).to eq("seed\n")
      made = File.join(@project, "made")
      expect(File.exist?(made)).to be(true)
      expect(File.stat(made).uid).to eq(Process.uid)
    end

    it "keeps lain's own Gemfile out of the container, whatever the host is carrying" do
      capture = with_env("BUNDLE_GEMFILE" => "/home/tara/dev/lain/Gemfile") do
        run_real(%(env; echo scanned), env: ENV.to_h)
      end

      expect(capture.stdout).to include("scanned")
      expect(capture.stdout).not_to include("BUNDLE_GEMFILE")
    end

    it "reports a nonzero exit the way the local backend does" do
      expect(run_real("exit 3").exit_status).to eq(3)
    end

    it "raises the seam's one Timeout when the command outlives its deadline" do
      expect { run_real("sleep 30", timeout: 1) }.to raise_error(Lain::Exec::Timeout)
    end

    # THE BLOCKER THIS ROUND FIXED, run for real: killing the docker CLIENT
    # alone never reached this container, because a non-TTY `docker run`
    # relays TERM into it only while the client is still alive to relay it.
    #
    # Compared against the RUNNING SET before and after, rather than filtered
    # to `lain-*`: a name this backend never assigned is exactly what the
    # defect looked like, so a filter keyed on the fix would find nothing
    # leaked and pass for the wrong reason. `leaked_since` drops only another
    # process's own names, for the reason given there.
    it "leaves no container behind for a command that traps and outlives TERM" do
      before = running_containers

      expect { run_real(%(sh -c "trap "" TERM; sleep 600"), timeout: 1) }.to raise_error(Lain::Exec::Timeout)

      expect(leaked_since(before)).to be_empty
    end
  end

  # An unreachable daemon's cleanup, proven for real rather than against a
  # double: this box's `docker` is a shell shim to podman, and while it does
  # NOT honor `DOCKER_HOST` (a raw
  # `DOCKER_HOST=tcp://192.0.2.1:2375 docker kill x` answers in well under a
  # second, from the LOCAL socket, unaffected), podman's own remote client
  # DOES honor `CONTAINER_HOST`, inherited by the shim's `exec podman "$@"` --
  # so a genuinely black-holed daemon is reachable here, just not under the
  # variable's more familiar name.
  #
  # That fact is BOXED, not assumed: a real Docker Engine client reads
  # neither variable as a signal to hang, so trusting the name alone would
  # either hang this suite forever on a box where it has no effect, or -- had
  # the probe below not been bounded -- silently exercise an ordinary local
  # call and pass for the wrong reason. The probe answers the same way
  # {DockerBackendAvailability} does: bounded, once per group, named in the
  # skip.
  describe "an unreachable daemon, for real", :seam do
    def black_hole = "tcp://192.0.2.1:2375"

    # Bounded at 1s (plus the local backend's own TERM->KILL grace): if the
    # client answers within that, CONTAINER_HOST changed nothing for THIS
    # client, and the scenario below cannot be reached honestly.
    def container_host_reaches_a_black_hole?
      ENV["CONTAINER_HOST"] = black_hole
      Lain::Exec::Local.new.call(command: Lain::Shell::Term.of(%w[docker kill lain-t44-container-host-probe]),
                                 cwd: Dir.pwd, env: {}, timeout: 1)
      false
    rescue Lain::Exec::Timeout
      true
    ensure
      ENV.delete("CONTAINER_HOST")
    end

    # Same two-hook split as the block above, for the same reason: `skip` is
    # not usable inside `before(:context)`, and the probes this group needs
    # (a docker client, a daemon, the image, AND a real hang) are each
    # expensive enough that asking twice is the wrong default.
    before(:context) do # rubocop:disable RSpec/BeforeAfterAll
      @unavailable = DockerBackendAvailability.unavailability
      @reaches_black_hole = @unavailable.nil? && container_host_reaches_a_black_hole?
    end

    before do
      skip("Lain::Exec::Docker :seam skipped -- #{@unavailable}") if @unavailable
      skip("CONTAINER_HOST has no effect on this box's docker client") if @unavailable.nil? && !@reaches_black_hole
    end

    around do |example|
      Dir.mktmpdir("lain-exec-docker-blackhole") do |dir|
        @project = File.realpath(dir)
        example.run
      end
    end

    it "raises within the cleanup deadline, names the container, and leaks no container" do
      stub_const("Lain::Exec::Docker::Cleanup::DEADLINE", 0.5)
      before = running_containers
      backend = described_class.new(project: @project)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      error = with_env("CONTAINER_HOST" => black_hole) do
        backend.call(command: "sleep 2", cwd: @project, env: {}, timeout: 1)
        nil
      rescue Lain::Exec::Timeout => e
        e
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(error).to be_a(Lain::Exec::Timeout)
      expect(error.message).to match(/lain-.*may still be running/)
      # The example proves Cleanup's deadline bounds a black-holed host, not the
      # 5s value, so the 0.5s stub proves the same in a tenth of the time. Generous:
      # the run's own timeout+grace, the deadline, then ITS grace -- far under an
      # UNBOUNDED wait on a black hole.
      expect(elapsed).to be < 30

      expect(leaked_since(before)).to be_empty
    end
  end
end
