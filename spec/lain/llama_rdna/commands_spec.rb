# frozen_string_literal: true

require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe Lain::LlamaRdna::Commands do
  subject(:commands) { build_commands }

  let(:container) { Lain::LlamaRdna::Container.new(models_dir: "/m", blob: "/m/blobs/sha256-abc", extra_flags: []) }
  let(:image_id) { Lain::LlamaRdna::Container::IMAGE_ID }
  let(:label) { Lain::LlamaRdna::Container::LABEL_VALUE }
  let(:id) { "a" * 64 }
  let(:sysfs) { Dir.mktmpdir("llama-rdna-commands") }
  let(:gate) { Lain::LlamaRdna::VramGate.new(sysfs:) }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:time) { [0.0] }
  let(:slept) { [] }
  let(:sleeper) { ->(seconds) { slept << seconds and time[0] += seconds } }
  let(:host) { host_class.new(container) }
  let(:probe) { probe_class.new([:down], 32_768) }
  let(:probe_class) do
    Struct.new(:sequence, :window) do
      def health = sequence.length > 1 ? sequence.shift : sequence.first
    end
  end
  let(:host_class) do
    Class.new do
      attr_reader :calls
      attr_accessor :existing, :dies_after, :logs, :run_result, :inspect_failure, :missing, :logs_fail, :stop_fail,
                    :run_trouble, :run_leaves
      attr_writer :overrides

      def initialize(container)
        @container = container
        @calls = []
        @polls = 0
        @logs = []
      end

      def capture(argv, **)
        @calls << argv
        raise Errno::ENOENT, "podman" if missing

        overrides.fetch(argv[1]) { answer(argv) }
      end

      def answer(argv)
        case argv[1]
        when "container" then inspected(argv.last)
        when "run" then run_trouble ? troubled_run : run_result || started
        when "logs" then slow_or(logs_fail, logs.join("\n"))
        when "stop" then slow_or(stop_fail, "")
        else slow_or(false, "")
        end
      end

      def verbs = calls.map { |argv| argv[1] }

      def running = existing&.fetch(:running)

      def overrides = @overrides ||= {}

      private

      # podman may have created the container before the client died, hung or failed.
      def troubled_run
        @existing = run_leaves
        case run_trouble
        when :interrupt then raise Interrupt
        when :timeout then raise Lain::Shell::Out::Timeout, "slow"
        else Lain::LlamaRdna::Runner::Result.new("", "boom", 125)
        end
      end

      def slow_or(slow, text)
        raise Lain::Shell::Out::Timeout, "slow" if slow

        Lain::LlamaRdna::Runner::Result.new(text, "", 0)
      end

      def started
        @existing = { id: "a" * 64, running: true, image: Lain::LlamaRdna::Container::IMAGE_ID, label: "llama-rdna" }
        Lain::LlamaRdna::Runner::Result.new("#{existing[:id]}\n", "", 0)
      end

      def inspected(ref)
        return Lain::LlamaRdna::Runner::Result.new("", inspect_failure, 125) if inspect_failure
        return Lain::LlamaRdna::Runner::Result.new("", "Error: no such container #{ref}\n", 125) unless existing

        age_by_one if ref == existing[:id]
        Lain::LlamaRdna::Runner::Result.new(
          "#{existing[:id]} #{existing[:running]} #{existing[:image]} #{existing[:label]}\n", "", 0
        )
      end

      def age_by_one
        @polls += 1
        existing[:running] = false if dies_after && @polls > dies_after
      end
    end
  end

  def build_commands(build: -> { container }, probe: self.probe, runner: host)
    described_class.new(container:, build:, runner:, gate:, probe:, out:, err:,
                        clock: -> { time.first }, sleeper:)
  end

  def add_card(used:, total: 24_560)
    dir = File.join(sysfs, "card1", "device")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "mem_info_vram_used"), "#{used * 1024 * 1024}\n")
    File.write(File.join(dir, "mem_info_vram_total"), "#{total * 1024 * 1024}\n")
  end

  def ours(running: true, **) = { id:, running:, image: image_id, label: }.merge(**)

  after { FileUtils.remove_entry(sysfs) }

  describe "#start" do
    before { add_card(used: 300) }

    it "refuses a held GPU before it runs podman, naming the numbers and the way out" do
      add_card(used: 21_000)

      expect(commands.start).to eq(1)
      expect(host.verbs).not_to include("run")
      expect(err.string).to match(/21000 MiB used.*limit 4096 MiB.*stop/m)
    end

    it "runs the detached argv and returns once health turns ready on the third poll, leaving the container up" do
      probe.sequence.replace(%i[down loading ready])

      expect(commands.start).to eq(0)
      expect(host.calls).to include(container.run_argv)
      expect(out.string).to include("http://127.0.0.1:8099").and include("2.0s")
      expect(slept.length).to eq(2)
      expect(host.running).to be(true)
      expect(host.verbs).not_to include("stop")
    end

    it "fails fast with the last 5 log lines, escaped and cut, when the container dies in the load" do
      host.dies_after = 1
      host.logs = ["one", "two", "three", "\e[31mfour\e[0m", "five", "six", "seven‮#{"x" * 400}"]

      expect(commands.start).to eq(1)
      lines = err.string.lines.map(&:chomp)
      expect(lines).to include("three", "\\e[31mfour\\e[0m", "five", "six")
      expect(lines).not_to include("two")
      expect(lines.map(&:length).max).to be <= 200
      expect(err.string).not_to include("\e")
      expect(slept.sum).to be < described_class::LOAD_LIMIT
      expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
    end

    it "says so when a dead container has no log" do
      host.dies_after = 0

      expect(commands.start).to eq(1)
      expect(err.string).to include("no log lines")
    end

    it "gives up after the load limit and stops and removes what it started" do
      expect(commands.start).to eq(1)

      expect(err.string).to include("did not become ready")
      expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
      expect(slept.sum).to be_between(described_class::LOAD_LIMIT, described_class::LOAD_LIMIT + described_class::POLL)
    end

    it "stops what it started on Ctrl-C, and says so" do
      interrupted = described_class.new(
        container:, build: -> { container }, runner: host, gate:, probe:, out:, err:,
        clock: -> { 0.0 }, sleeper: ->(_seconds) { raise Interrupt }
      )

      expect(interrupted.start).to eq(130)
      expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
      expect(err.string).to include("interrupted")
    end

    where(:name, :status) { [["TERM", 143], ["HUP", 129]] }
    with_them do
      it "stops what it started on that signal, and puts the previous handler back" do
        sentinel = proc {}
        before = Signal.trap(name, sentinel)
        signalling = described_class.new(
          container:, build: -> { container }, runner: host, gate:, probe:, out:, err:, clock: -> { 0.0 },
          sleeper: ->(_seconds) { Process.kill(name, Process.pid) }
        )

        result = signalling.start
        restored = Signal.trap(name, before)

        expect(result).to eq(status)
        expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
        expect(restored).to equal(sentinel)
      end
    end

    where(:trouble, :status) { [[:interrupt, 130], [:timeout, 1], [:fail, 1]] }
    with_them do
      it "cleans up a container of its own that exists when the run ends in that trouble, by the ID it inspects" do
        host.run_trouble = trouble
        host.run_leaves = ours

        expect(commands.start).to eq(status)
        expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
        expect(host.calls).not_to include(container.stop_argv("rdnaboost"))
      end

      it "leaves a foreign container that took the name alone when the run ends in that trouble" do
        host.run_trouble = trouble
        host.run_leaves = ours(image: "sha256:#{"f" * 64}")

        expect(commands.start).to eq(status)
        expect(host.verbs).not_to include("stop", "rm")
      end

      it "has nothing to clean up when the run ends in that trouble and no container exists" do
        host.run_trouble = trouble

        expect(commands.start).to eq(status)
        expect(host.verbs).not_to include("stop", "rm")
      end
    end

    it "treats a podman killed by a signal as a failed run, with no traceback" do
      host.overrides = { "run" => Lain::LlamaRdna::Runner::Result.new("#{id}\n", "", nil) }

      expect(commands.start).to eq(1)
      expect(err.string).to include("podman run failed")
    end

    it "treats an inspect killed by a signal as a failure" do
      host.overrides = { "container" => Lain::LlamaRdna::Runner::Result.new("", "", nil) }

      expect(commands.start).to eq(1)
      expect(err.string).to include("podman inspect failed")
    end

    it "says so when the log of a dead container cannot be read" do
      host.dies_after = 0
      host.logs_fail = true

      expect(commands.start).to eq(1)
      expect(err.string).to include("the log could not be read")
    end

    it "still reports a failed start when podman is too slow to stop what it started" do
      host.stop_fail = true

      expect(commands.start).to eq(1)
      expect(err.string.lines.length).to eq(1)
      expect(err.string).to include("did not become ready")
    end

    it "says a running container that is not its own is not its own, not that it is already running" do
      host.existing = ours(image: "sha256:#{"f" * 64}")

      expect(commands.start).to eq(1)
      expect(err.string).to include("not the one this script starts")
      expect(err.string).not_to include("already running")
    end

    it "starts nothing beside a running container, and says so" do
      host.existing = ours

      expect(commands.start).to eq(1)
      expect(err.string).to include("already running")
      expect(host.verbs).not_to include("run")
    end

    it "removes a dead container of its own before it starts a new one" do
      host.existing = ours(running: false)

      commands.start

      expect(host.calls).to include(container.remove_argv(id))
      expect(host.calls.index(container.remove_argv(id))).to be < host.calls.index(container.run_argv)
    end

    it "leaves a dead container of another image alone and starts nothing" do
      host.existing = ours(running: false, image: "sha256:#{"f" * 64}")

      expect(commands.start).to eq(1)
      expect(host.verbs).not_to include("rm", "run")
      expect(err.string).to include("f" * 64)
    end

    it "reports a model it cannot build a container for" do
      failing = build_commands(build: -> { raise Lain::LlamaRdna::Blob::Missing, "model blob is absent: /x" })

      expect(failing.start).to eq(1)
      expect(host.verbs).not_to include("run")
      expect(err.string).to include("model blob is absent")
    end

    it "reports a models dir the mount cannot carry" do
      refusing = build_commands(build: -> { Lain::LlamaRdna::Container.for(model: "qwen3.8:27b", models_dir: "/a:b") })

      expect(refusing.start).to eq(1)
      expect(err.string).to include("colon or a comma")
      expect(host.verbs).not_to include("run")
    end

    it "reports a box with no GPU counters" do
      FileUtils.rm_rf(File.join(sysfs, "card1"))

      expect([commands.start, host.verbs]).to eq([1, %w[container]])
      expect(err.string).to include("no card")
    end

    it "reports a missing podman" do
      host.missing = true

      expect(commands.start).to eq(1)
      expect(err.string).to include("podman")
    end

    it "reports a run that podman refused, escaped and cut, and retires nothing" do
      host.run_result = Lain::LlamaRdna::Runner::Result.new("", "boom \e]0;x\a#{"y" * 400}\n", 125)

      expect(commands.start).to eq(1)
      expect(err.string.chomp.length).to be <= 220
      expect(err.string).not_to include("\e")
      expect(host.verbs).not_to include("stop")
    end

    it "refuses a run that prints something other than a container ID" do
      host.run_result = Lain::LlamaRdna::Runner::Result.new("not an id\n", "", 0)

      expect(commands.start).to eq(1)
      expect(err.string).to include("podman run failed")
    end
  end

  describe "#container_state" do
    it "is :absent when podman knows no such container" do
      expect(commands.container_state).to eq(:absent)
      expect(host.calls).to eq([container.inspect_argv])
    end

    it "is :running for our running container" do
      host.existing = ours

      expect(commands.container_state).to eq(:running)
    end

    it "is :dead for our stopped container, which start removes" do
      host.existing = ours(running: false)

      expect(commands.container_state).to eq(:dead)
    end

    it "raises Failed naming the image when another container holds the name" do
      host.existing = ours(image: "sha256:other")

      expect { commands.container_state }.to raise_error(described_class::Failed, /not the one.*sha256:other/)
    end

    it "raises Failed when podman fails some other way" do
      host.inspect_failure = "boom"

      expect { commands.container_state }.to raise_error(described_class::Failed, /podman inspect failed: boom/)
    end
  end

  describe "#stop" do
    it "exits 0 and says nothing was running when no container answers" do
      expect(commands.stop).to eq(0)
      expect(out.string).to include("nothing was running")
      expect(host.verbs).not_to include("stop")
    end

    it "stops a container of its own by ID, not by name, and removes it" do
      host.existing = ours

      expect(commands.stop).to eq(0)
      expect(host.calls).to include(container.stop_argv(id), container.remove_argv(id))
      expect(host.calls.select { |argv| argv[1] == "stop" }.flatten).not_to include("rdnaboost")
      expect(out.string).to include("stopped")
    end

    it "refuses to stop or remove by an ID podman reported that is not a container ID" do
      host.existing = ours(id: "--force")

      expect(commands.stop).to eq(1)
      expect(host.verbs).not_to include("stop", "rm")
      expect(err.string).to include("not a container ID")
    end

    it "reports a stop that podman lost to a signal as a failure" do
      host.existing = ours
      host.overrides = { "stop" => Lain::LlamaRdna::Runner::Result.new("", "", nil) }

      expect(commands.stop).to eq(1)
      expect(err.string).to include("podman stop failed")
    end

    it "accepts an image ID without the sha256 prefix" do
      host.existing = ours(image: image_id.delete_prefix("sha256:"))

      expect(commands.stop).to eq(0)
      expect(host.calls).to include(container.stop_argv(id))
    end

    it "refuses by name a container of another image, saying what it found" do
      host.existing = ours(image: "sha256:#{"f" * 64}")

      expect(commands.stop).to eq(1)
      expect(host.verbs).not_to include("stop", "rm")
      expect(err.string).to include("f" * 64).and include(image_id)
    end

    it "refuses by name a container with the right image and no label" do
      host.existing = ours(label: "")

      expect(commands.stop).to eq(1)
      expect(host.verbs).not_to include("stop", "rm")
    end

    it "removes a dead container of its own and says so" do
      host.existing = ours(running: false)

      expect(commands.stop).to eq(0)
      expect(host.calls).to include(container.remove_argv(id))
      expect(host.verbs).not_to include("stop")
    end

    it "reports a podman failure that is not an absent container, escaped and cut" do
      host.inspect_failure = "boom \e]0;x\a#{"z" * 400}\n"

      expect(commands.stop).to eq(1)
      expect(err.string).not_to include("\e")
      expect(err.string.chomp.length).to be <= 260
    end

    it "reports a stop that podman refused" do
      host.existing = ours
      allow(host).to receive(:capture).and_wrap_original do |original, argv, **opts|
        argv[1] == "stop" ? Lain::LlamaRdna::Runner::Result.new("", "cannot stop\n", 125) : original.call(argv, **opts)
      end

      expect(commands.stop).to eq(1)
      expect(err.string).to include("cannot stop")
    end

    it "stops a container left running by a script that was killed outright" do
      host.existing = ours

      expect(build_commands.stop).to eq(0)
      expect(host.calls).to include(container.stop_argv(id))
    end
  end

  describe "#status" do
    before { add_card(used: 18_800) }

    def status_with(found, answers, window: 32_768)
      host.existing = found
      build_commands(probe: probe_class.new(answers, window)).status
    end

    it "prints one line: running, the image comparison, the window and the VRAM used" do
      expect(status_with(ours, [:ready])).to eq(0)
      expect(out.string.lines.length).to eq(1)
      expect(out.string).to match(/running.*image matches IMAGE_ID.*window 32768.*vram 18800 MiB/)
    end

    it "says when the image is not the pinned one" do
      status_with(ours(image: "sha256:#{"e" * 64}"), [:ready])

      expect(out.string).to include("image differs from IMAGE_ID").and include("e" * 64)
    end

    it "says unknown for a window the server did not state" do
      status_with(ours, [:ready], window: nil)

      expect(out.string).to include("window unknown")
    end

    it "prints loading while the server answers 503" do
      status_with(ours, [:loading], window: nil)

      expect(out.string).to match(/\Aloading/)
    end

    it "prints stopped when nothing answers and nothing runs" do
      expect(status_with(nil, [:down], window: nil)).to eq(0)
      expect(out.string).to eq("stopped\n")
    end

    it "prints only stopped for a dead container of its own while nothing answers" do
      status_with(ours(running: false), [:down], window: nil)

      expect(out.string).to eq("stopped\n")
    end

    it "shows a running container whose server does not answer yet, as a killed script leaves it" do
      status_with(ours, [:down], window: nil)

      expect(out.string).to match(/\Astarting \(the container is up, the server does not answer yet\)/)
    end

    it "still reports a running server when the GPU counters are unreadable" do
      FileUtils.rm_rf(File.join(sysfs, "card1"))

      status_with(ours, [:ready])

      expect(out.string).to match(/running.*vram unknown/)
    end

    it "escapes and cuts an image name it did not choose" do
      status_with(ours(image: "x\e]0;pwn\a#{"w" * 400}"), [:ready])

      expect(out.string).not_to include("\e")
      expect(out.string.length).to be < 300
    end
  end

  describe "bin/llama-rdna" do
    let(:script) { File.expand_path("../../../bin/llama-rdna", __dir__) }
    let(:home) { Dir.mktmpdir("llama-rdna-home") }
    let(:fake_bin) { Dir.mktmpdir("llama-rdna-path") }
    let(:calls) { File.join(fake_bin, "podman-calls") }

    before do
      File.write(File.join(fake_bin, "podman"),
                 "#!/bin/sh\necho \"$@\" >> #{calls}\necho 'Error: no such container' >&2\nexit 125\n")
      File.chmod(0o755, File.join(fake_bin, "podman"))
    end

    after { [home, fake_bin].each { |dir| FileUtils.remove_entry(dir) } }

    def run_script(*args)
      env = { "HOME" => home, "PATH" => "#{fake_bin}:#{ENV.fetch("PATH")}", "OLLAMA_MODELS" => File.join(home, "none"),
              "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_BIN_PATH" => nil, "BUNDLER_SETUP" => nil,
              "BUNDLE_GEMFILE" => nil }
      Open3.capture3(env, RbConfig.ruby, script, *args, chdir: home)
    end

    it "boots lain and prints usage and the pinned image on --help, without invoking podman" do
      out, _err, status = run_script("--help")

      expect(status.exitstatus).to eq(0)
      expect(out).to include("usage: bin/llama-rdna start|stop|status").and include(Lain::LlamaRdna::Container::IMAGE)
      expect(File.exist?(calls)).to be(false)
    end

    it "refuses an unknown command with usage and exit 2, without invoking podman" do
      _out, err, status = run_script("bogus")

      expect([status.exitstatus, err]).to match([2, %r{usage: bin/llama-rdna}])
      expect(File.exist?(calls)).to be(false)
    end

    it "reports a podman that kills itself on stop as a failed stop, not a traceback" do
      File.write(File.join(fake_bin, "podman"), <<~SH)
        #!/bin/sh
        echo "$@" >> #{calls}
        case "$1" in
          container) echo "#{"c" * 64} true #{Lain::LlamaRdna::Container::IMAGE_ID} llama-rdna" ;;
          stop) kill -9 $$ ;;
        esac
      SH
      _out, err, status = run_script("stop")

      expect(status.exitstatus).to eq(1)
      expect(err).to include("podman stop failed: no message; killed by a signal")
      expect(err).not_to include("NoMethodError")
      expect(err).not_to include("from ")
    end

    it "stops nothing when podman finds no container, asking only to inspect it by name" do
      out, _err, status = run_script("stop")

      expect([status.exitstatus, out]).to eq([0, "nothing was running\n"])
      expect(File.readlines(calls, chomp: true).length).to eq(1)
      expect(File.read(calls)).to start_with("container inspect --format").and end_with("rdnaboost\n")
    end
  end
end
