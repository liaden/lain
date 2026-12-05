# frozen_string_literal: true

require "open3"

# A sandbox seam needs a kernel feature (user namespaces, overlayfs in one). Where LAIN_REQUIRE_SANDBOX or
# LAIN_REQUIRE_BINARIES is 1 (CI, the commit hook) a box without it fails the example by name; elsewhere the
# example skips with the same reason. LAIN_REQUIRE_SANDBOX is the narrow switch: it leaves the other binaries
# the suite can do without (the daemon, systemd, node) skippable.
module SandboxGate
  REQUIRED = ENV["LAIN_REQUIRE_SANDBOX"] == "1"
  REASONS = {
    userns: "bwrap cannot make a user namespace on this host",
    overlay: "bwrap cannot make an overlay on this host"
  }.freeze

  # Asks the kernel with the argv a sandbox builds, nested user namespaces blocked, because a bare
  # --unshare-user passes on hosts that refuse that argv. The overlay is the one an {Lain::Sandbox::Overlay}
  # mounts, built by that class, so the probe cannot drift from production's mount shape.
  class Probe
    TRUE_BIN = "/usr/bin/true"
    OVERLAY_LOWER = "/usr"
    Origin = Struct.new(:path)
    Lease = Struct.new(:origin)
    Call = Struct.new(:checkout, :call_id)
    Always = Struct.new(:unused) { def supports?(_layer) = true }
    private_constant :Origin, :Lease, :Call, :Always

    # @param runner [#call] takes an argv, returns [output, success]
    def initialize(runner: method(:run))
      @runner = runner
      @answers = {}
    end

    # @param feature [Symbol] a key of {REASONS}
    # @return [Boolean]
    def supports?(feature)
      @answers.fetch(feature) { @answers[feature] = ask(feature) }
    end

    private

    def ask(feature)
      case feature
      when :userns then attempt([])
      when :overlay then overlaid { attempt(_1) }
      else raise KeyError, "no probe for #{feature.inspect}"
      end
    end

    def overlaid
      overlay = Lain::Sandbox::Overlay.new(lease: Lease.new(Origin.new(OVERLAY_LOWER)), probe: Always.new)
      overlay.start
      call = Call.new(:rw, "gate-probe")
      overlay.prefix(call)
      yield overlay.binds(call)
    ensure
      overlay&.stop
    end

    def attempt(extra)
      @runner.call([*base, *extra, "--", TRUE_BIN]).last
    rescue SystemCallError
      false
    end

    def base
      argv = Lain::Sandbox::Argv
      [argv::BWRAP, argv::UNSHARE.first, *argv::NESTED_USERNS_BLOCKED, *argv::UNSHARE.drop(1), *argv::LIFETIME,
       *argv::ROOT]
    end

    def run(argv)
      out, status = Open3.capture2e(*argv)
      [out, status.success?]
    end
  end

  PROBE = Probe.new

  # @return [Boolean]
  def self.required? = REQUIRED || BinaryGate::REQUIRED

  # @param feature [Symbol] a key of {REASONS}
  # @param probe [#supports?]
  # @param example [#skip] the running example
  # @return [void]
  # @raise [RuntimeError] when the box lacks the feature and a switch requires it
  def self.require!(feature, probe: PROBE, example: RSpec.current_example.example_group_instance)
    reason = REASONS.fetch(feature)
    return if probe.supports?(feature)

    raise reason if required?

    example.skip(reason)
  end
end
