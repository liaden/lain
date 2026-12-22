# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

module Lain
  module Confine
    # Asks this kernel which sandbox layers work, once, and journals each one that does not. A layer
    # that cannot be shown to work reads as absent, never as granted.
    class Probe
      PTRACE_SCOPE = "/proc/sys/kernel/yama/ptrace_scope"
      START_FAILED = "\0start-failed:"
      # A bare `true` is looked up by bwrap and strace, which take an empty PATH entry as the cwd.
      NO_TRUE = "true is not on PATH"
      # A lower of / itself is refused with EINVAL where mounts lie beneath it, so /usr stands in.
      OVERLAY_LOWER = "/usr"
      # The probe of a unit built without one, which offers nothing, so a lease runs with no overlay.
      class None
        # @param _layer [Symbol]
        # @return [Boolean] false
        def supports?(_layer) = false
      end

      # Seconds a probe child may run. A start costs about 15 ms (bwrap) and the fence's status less, so 10 s is some
      # 600 times that on a box with 12 spec workers going, and a child still alive then is wedged, not slow.
      BOUND = 10

      FenceReport = Data.define(:abi, :gap, :unstartable, :reaps, :private_net)
      private_constant :FenceReport

      # Runs a probe child in its own process group and kills the whole group when the bound passes, so a wedged
      # bwrap leaves nothing behind. A timeout answers a failed run, which every caller reads as "not supported".
      # The bound covers the output too: a descendant that outlives its parent holds the pipe open. A child that calls
      # setsid leaves the group, so the kill cannot reach it, and the verdict still fails closed.
      #
      # @param argv [Array<String>]
      # @param bound [Numeric] seconds
      # @return [Array(String, Boolean)] the output and whether the child succeeded
      # @raise [SystemCallError] when the program cannot be started
      def self.capture(argv, bound: BOUND)
        reader, writer = IO.pipe
        pid = Process.spawn(Exec::SecretNames.unset, *argv, %i[out err] => writer, pgroup: true)
        writer.close
        text = Thread.new { reader.read }
        waiter = Process.detach(pid)
        status = finished(waiter, text, bound)
        return [text.value, status.success? == true] if status

        expire(pid, waiter, text)
        ["#{START_FAILED}timed out after #{bound} s", false]
      ensure
        [reader, writer].each { _1&.close unless _1&.closed? }
      end

      # @return [Process::Status, nil] nil when the child or its output outlived the bound
      def self.finished(waiter, text, bound)
        deadline = RunClock::MONOTONIC.call + bound
        status = waiter.join(bound)&.value
        left = [deadline - RunClock::MONOTONIC.call, 0].max
        status if status && text.join(left)
      end

      def self.expire(pid, waiter, text)
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH
          nil
        end
        waiter.join
        text.join(1) || text.kill
      end
      private_class_method :finished, :expire

      # @param fence [String] path to the lain-fence binary
      # @param env [Hash] where PATH is read from
      # @param bwrap [Bwrap] the launcher a Sandbox on this box would build
      # @param runner [#call] takes an argv, returns [output, success]
      # @param ptrace_scope [#call] returns the yama file's text, or nil when the file is absent
      # @param journal [#<<] receives a Telemetry::CapabilityDegraded per missing layer
      def initialize(fence:, journal:, env: ENV, bwrap: Bwrap.on_path(fence:, env:), runner: method(:run),
                     ptrace_scope: method(:read_ptrace_scope))
        @fence = fence
        @bwrap = bwrap
        @true = Shell::Path.find("true", path: env.fetch("PATH", ""))
        @getfattr = Shell::Path.find("getfattr", path: env.fetch("PATH", ""))
        @journal = journal
        @runner = runner
        @ptrace_scope = ptrace_scope
        @private_net_lock = Mutex.new
        @fence_report_lock = Mutex.new
        @unix_sockets_lock = Mutex.new
        @overlay_lock = Mutex.new
      end

      # @return [Integer] the Landlock ABI the fence reported, 0 when none
      def abi
        fence_report.abi
      end

      # @return [String, nil] why the lain-fence binary gives no Landlock, nil when it does
      def fence_gap
        fence_report.gap
      end

      # @return [Boolean] whether the lain-fence binary could not be started at all
      def fence_unstartable?
        fence_report.unstartable
      end

      # `:reap`, `:private_net`, `:unix_sockets` and `:overlay` are asked apart from the layers, because a fence
      # lacking any of them still confines.
      #
      # @param layer [Symbol] one of :bwrap, :landlock, :trace, :reap, :private_net, :unix_sockets, :overlay
      # @return [Boolean]
      def supports?(layer)
        case layer
        when :reap then reaps?
        when :private_net then private_net?
        when :unix_sockets then unix_sockets?
        when :overlay then overlay?
        else layers.fetch(layer)
        end
      end

      private

      # Memoized so the journal holds one record per missing layer however often it is asked.
      def layers
        @layers ||= verdicts.each_with_object({}) do |(layer, reason), found|
          found[layer] = reason.nil?
          degrade(layer, reason) if reason
        end.freeze
      end

      # An older fence rejects `--reap-only` and exits 125, so its status must say it reaps.
      def reaps?
        return @reaps unless @reaps.nil?

        @reaps = fence_report.reaps
        degrade(:reap, "#{@fence} cannot reap: rebuild it with bundle exec rake compile") unless @reaps
        @reaps
      end

      # A fence built before the flag rejects it and exits 125. Its status names the key whenever the build knows
      # the flag, false outside a private network, so the key's presence is the answer. bwrap must make the
      # namespace too, or every workspace call would abort.
      # Locked because a contained approval and the first workspace profile can ask at once, and a second
      # answer would spawn bwrap again and journal a second record.
      def private_net?
        @private_net_lock.synchronize do
          return @private_net unless @private_net.nil?

          reason = private_net_gap
          degrade(:private_net, reason) if reason
          @private_net = reason.nil?
        end
      end

      # A fence built before the flag rejects it and exits 125, and one whose filter did not load reports the row
      # dropped, so only an enforced row is an answer. Locked for the same reason as the private network.
      def unix_sockets?
        @unix_sockets_lock.synchronize do
          return @unix_sockets unless @unix_sockets.nil?

          reason = unix_sockets_gap
          degrade(:unix_sockets, reason) if reason
          @unix_sockets = reason.nil?
        end
      end

      # Only a lease undoes a call by an overlay, so a box without one still runs; the lease falls back to the
      # snapshot. Locked for the same reason as the private network.
      def overlay?
        @overlay_lock.synchronize do
          return @overlay unless @overlay.nil?

          reason = overlay_gap
          degrade(:overlay, reason) if reason
          @overlay = reason.nil?
        end
      end

      # Keeping a call's writes reads which directories the call replaced from the upper's attributes.
      def overlay_gap
        return "getfattr is not on PATH" unless @getfattr

        # The upper lives where a lease's overlay makes its own, since a tmpdir some filesystems refuse an upper on
        # is a refusal a call would meet.
        Dir.mktmpdir("lain-overlay-probe") do |dir|
          upper, work = %w[upper work].map { File.join(dir, _1) }.each { FileUtils.mkdir(_1) }
          namespace_gap(private_net: false, reason: "bwrap cannot mount an overlay",
                        extra: ["--overlay-src", OVERLAY_LOWER, "--overlay", upper, work, "/mnt"])
        ensure
          release(work)
        end
      end

      # The kernel leaves a directory in the work one that nobody may enter, which the tmpdir's removal cannot pass.
      def release(work)
        FileUtils.chmod_R(0o700, work) if work
      rescue SystemCallError
        nil
      end

      def unix_sockets_gap
        out, ok = attempt([@fence, "--status", "--no-unix-sockets"])
        return "#{@fence} cannot refuse a new Unix socket: rebuild it with bundle exec rake compile" unless ok

        rights = parse(out)["rights"]
        "#{@fence} did not load its socket filter" unless rights.is_a?(Hash) && rights["unix_sockets"] == "enforced"
      end

      def private_net_gap
        return "#{@fence} cannot give a call a private network: rebuild it with bundle exec rake compile" unless
          fence_report.private_net

        namespace_gap(private_net: true, reason: "bwrap cannot build a private-network namespace")
      end

      # Each check spawns a process and waits on it, so the 3 run at once; the journal is written after the joins.
      def verdicts
        checks = { bwrap: :bwrap_gap, landlock: :fence_gap, trace: :trace_gap }
        checks.transform_values { |check| check_thread(check) }.transform_values(&:value)
      end

      # The error reaches the caller through the join, so the thread must not also print it.
      def check_thread(check)
        Thread.new { send(check) }.tap { _1.report_on_exception = false }
      end

      def bwrap_gap = namespace_gap(private_net: false, reason: "bwrap cannot build the sandbox namespace")

      # bwrap's first line names what the kernel refused, which the journal keeps beside the reason.
      def namespace_gap(private_net:, reason:, extra: [])
        return "bwrap is not on PATH" unless @bwrap.bwrap
        return NO_TRUE unless @true

        out, ok = attempt([*options_before_separator(@bwrap.namespace_argv(private_net:), extra), @true])
        return if ok

        detail = out.delete_prefix(START_FAILED).lines.first.to_s.strip.delete_prefix("bwrap: ")
        detail.empty? ? reason : "#{reason}: #{detail}"
      end

      # The namespace's argv closes with the `--` that ends bwrap's own options, so a word for bwrap goes before it.
      def options_before_separator(argv, words) = [*argv.first(argv.size - 1), *words, argv.last]

      def trace_gap
        return "strace is not on PATH" unless @bwrap.strace
        return NO_TRUE unless @true

        _, ok = attempt([@bwrap.strace, "-f", "-o", "/dev/null", @true])
        return "strace cannot trace a child here" unless ok

        "ptrace_scope forbids tracing a child" unless ptrace_allowed?
      end

      def ptrace_allowed?
        text = @ptrace_scope.call
        return true if text.nil?

        scope = Integer(text.strip, exception: false)
        !scope.nil? && scope <= 1
      end

      # Memoized: the ABI, the gap reason or nil, and whether the binary failed to start.
      # Locked because the landlock check and a private-network ask can both want it first.
      def fence_report
        @fence_report_lock.synchronize { @fence_report ||= build_fence_report }
      end

      def build_fence_report
        out, ok = attempt([@fence, "--status"])
        report = ok ? parse(out) : {}
        level = report["abi"].is_a?(Integer) ? report["abi"] : 0
        FenceReport.new(abi: level, gap: gap_for(out, ok, level), unstartable: out.start_with?(START_FAILED),
                        reaps: report["reap"] == true, private_net: report.key?("private_net"))
      end

      def gap_for(out, started, level)
        return if level.positive?
        return "cannot start #{@fence}: #{out.delete_prefix(START_FAILED)}" if out.start_with?(START_FAILED)

        started ? "#{@fence} reports ABI 0" : "#{@fence} exited with failure"
      end

      def parse(text)
        report = JSON.parse(text)
        report.is_a?(Hash) ? report : {}
      rescue JSON::ParserError
        {}
      end

      def attempt(argv)
        @runner.call(argv)
      rescue SystemCallError => e
        ["#{START_FAILED}#{e.message}", false]
      end

      def degrade(layer, reason)
        @journal << Telemetry::CapabilityDegraded.new(capability: layer, requirer: self.class.name, provider: reason)
      end

      def run(argv) = self.class.capture(argv)

      def read_ptrace_scope
        File.read(PTRACE_SCOPE)
      rescue Errno::ENOENT
        nil
      rescue SystemCallError
        ""
      end
    end
  end
end
