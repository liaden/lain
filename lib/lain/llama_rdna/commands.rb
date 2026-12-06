# frozen_string_literal: true

module Lain
  module LlamaRdna
    # start, stop and status as exit codes, with the clock, the wait and every
    # host call injected. Whatever podman or the server wrote reaches a
    # terminal here, so each such string is escaped and cut first.
    class Commands
      LOAD_LIMIT = 1200
      POLL = 1
      LOG_LINES = 5
      SHOWN = 200
      ABSENT = /no such (container|object)/i
      GUARDED = %w[INT TERM HUP].freeze

      # podman answered, but with neither a state nor an absence.
      class Failed < Lain::Error; end

      # What `podman container inspect` said about one container.
      Found = Struct.new(:id, :running, :image, :label) do
        def pinned? = Commands.bare(image) == Commands.bare(Container::IMAGE_ID)

        def ours? = pinned? && label == Container::LABEL_VALUE
      end
      private_constant :Found

      def self.bare(id) = id.to_s.delete_prefix("sha256:")

      # @param container [Container] names the container; its run argv is read only by start
      # @param build [#call] the Container to start, raising what Container.for raises
      # @param runner [Runner]
      # @param gate [VramGate]
      # @param probe [Probe]
      # @param out [#puts]
      # @param err [#puts]
      # @param clock [#call] monotonic seconds
      # @param sleeper [#call] waits the given seconds
      def initialize(container:, build:, runner:, gate:, probe:, out:, err:,
                     clock: RunClock::MONOTONIC, sleeper: ->(seconds) { sleep(seconds) })
        @container = container
        @build = build
        @runner = runner
        @gate = gate
        @probe = probe
        @out = out
        @err = err
        @clock = clock
        @sleeper = sleeper
      end

      # @return [Integer] the exit status
      def start = guarded { begin_start }

      # @return [Symbol] :absent, :dead (ours, stopped) or :running (ours)
      # @raise [Failed] another container holds the name, or podman could not say
      def container_state
        found = inspect_named
        return :absent unless found
        raise Failed, foreign(found) unless found.ours?

        found.running ? :running : :dead
      end

      # @return [Integer] the exit status
      def stop = guarded { end_stop }

      # @return [Integer] the exit status
      def status = guarded { report }

      private

      def guarded
        yield
      rescue Errno::ENOENT => e
        refuse("podman could not be run: #{shown(e.message)}")
      rescue Shell::Out::Timeout, Container::Unsupported, Blob::Missing, VramGate::NoGpu, Failed => e
        refuse(shown(e.message))
      end

      def begin_start
        beside = inspect_named
        refusal = beside && beside_refusal(beside)
        return refuse(refusal) if refusal

        held = gpu_held
        return refuse(held) if held

        container = built
        return 1 unless container

        remove(beside.id) if beside
        launch(container)
      end

      # A dead container of ours keeps the name, and its log, until the next start or a stop.
      def beside_refusal(found)
        return foreign(found) unless found.ours?

        "#{Container::NAME} is already running; stop it first" if found.running
      end

      def built
        @build.call
      rescue Container::Unsupported, Blob::Missing, ArgumentError => e
        refuse(shown(e.message))
        nil
      end

      def end_stop
        found = inspect_named
        return say("nothing was running") unless found
        return refuse(foreign(found)) unless found.ours?
        return halt(found.id) if found.running

        remove(found.id)
        say("removed the dead #{Container::NAME}")
      end

      def report
        state = @probe.health
        found = inspect_named
        return say("stopped") if state == :down && !found&.running

        say(status_line(state, found))
      end

      def gpu_held
        @gate.check!
        nil
      rescue VramGate::VramHeld => e
        "#{e.message}; stop whatever holds the GPU first"
      end

      # The container is started detached, so it outlives this script: whatever
      # ends the script before it is ready must stop it, and only a success
      # leaves it running.
      def launch(container)
        began = @clock.call
        id = nil
        status = guarding_signals do
          id = start_detached(container)
          settle(id, container, began)
        end
        settled = status.zero?
        status
      rescue SignalException => e
        refuse("interrupted: stopped #{Container::NAME}", 128 + e.signo)
      ensure
        # The traps are back to their defaults here, so a second Ctrl-C during the stop leaves the
        # container up; `status` and `stop` find it and take it down.
        retire(id) unless settled
      end

      def start_detached(container)
        done = @runner.capture(container.run_argv, timeout: Runner::START_TIMEOUT)
        id = done.stdout.strip
        return id if done.success? && Container::ID.match?(id)

        raise Failed, "podman run failed: #{why(done)}"
      end

      def guarding_signals
        previous = GUARDED.to_h { |name| [name, Signal.trap(name) { raise SignalException, name }] }
        yield
      ensure
        previous&.each { |name, handler| Signal.trap(name, handler) }
      end

      def settle(id, container, began)
        outcome = await(id, began)
        return ready(container, began) if outcome == :ready
        return refuse("#{Container::NAME} did not become ready within #{LOAD_LIMIT}s; stopped it") if outcome == :late

        refuse(["#{Container::NAME} exited while loading; last log lines:", *log_tail(id)].join("\n"))
      end

      def await(id, began)
        loop do
          return :late if @clock.call - began >= LOAD_LIMIT
          return :died unless inspect_id(id)&.running
          return :ready if @probe.health == :ready

          @sleeper.call(POLL)
        end
      end

      def ready(container, began)
        say("#{container.api_base} ready after #{format("%.1f", @clock.call - began)}s")
      end

      def log_tail(id)
        done = @runner.capture(@container.logs_argv(id))
        lines = (done.stdout + done.stderr).lines(chomp: true).last(LOG_LINES)
        lines.empty? ? ["(no log lines)"] : lines.map { |line| shown(line) }
      rescue Shell::Out::Timeout, SystemCallError
        ["(the log could not be read)"]
      end

      def halt(id)
        done = @runner.capture(@container.stop_argv(id))
        return refuse("podman stop failed: #{why(done)}") unless done.success?

        remove(id)
        say("stopped #{Container::NAME}")
      end

      # With no ID yet, the run may still have created the container before it failed or was
      # cut short; only a container found under the name that is verifiably ours is touched.
      def retire(id)
        id ||= inspect_named.then { |found| found.id if found&.ours? }
        return unless id

        @runner.capture(@container.stop_argv(id))
        remove(id)
      rescue Shell::Out::Timeout, SystemCallError, Failed
        nil
      end

      def remove(id) = @runner.capture(@container.remove_argv(id))

      def inspect_named = inspect_ref(Container::NAME)

      def inspect_id(id) = inspect_ref(id)

      def inspect_ref(ref)
        done = @runner.capture(@container.inspect_argv(ref))
        return parse(done.stdout) if done.success?
        return nil if ABSENT.match?(done.stderr)

        raise Failed, "podman inspect failed: #{why(done)}"
      end

      def parse(text)
        id, running, image, *label = text.split
        raise Failed, "podman reported #{shown(id)}, which is not a container ID" unless Container::ID.match?(id.to_s)

        Found.new(id, running == "true", image, label.join(" "))
      end

      def foreign(found)
        "#{Container::NAME} is not the one this script starts (image #{shown(found.image)}, " \
          "label #{shown(found.label)}; expected #{Container::IMAGE_ID} and #{Container::LABEL_VALUE}); left it alone"
      end

      def status_line(state, found)
        words = [state_word(state, found)]
        words << image_words(found) if found
        words += ["window #{@probe.window || "unknown"}", "vram #{vram}"] if state == :ready
        words.join(", ")
      end

      def state_word(state, found)
        return "running" if state == :ready
        return "loading" if state == :loading

        found&.running ? "starting (the container is up, the server does not answer yet)" : "stopped"
      end

      def image_words(found)
        found.pinned? ? "image matches IMAGE_ID" : "image differs from IMAGE_ID (#{shown(found.image)})"
      end

      def vram
        "#{@gate.used_mib} MiB"
      rescue VramGate::NoGpu
        "unknown"
      end

      def shown(text)
        Utf8.escaped(text.to_s.strip).slice(0, SHOWN)
      end

      def why(done)
        said = shown(done.stderr)
        return said unless said.empty?

        done.exitstatus ? "no message; exit status #{done.exitstatus}" : "no message; killed by a signal"
      end

      def say(text)
        @out.puts(text)
        0
      end

      def refuse(text, status = 1)
        @err.puts(text)
        status
      end
    end
  end
end
