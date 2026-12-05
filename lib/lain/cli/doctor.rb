# frozen_string_literal: true

module Lain
  module CLI
    # What this box can sandbox, what it lacks and how to fix it. It only reads: probes run under their own bound,
    # and the private caches are listed from disk, never started.
    class Doctor
      LAYERS = %i[bwrap landlock trace reap private_net unix_sockets overlay].freeze
      CACHE_DIR = "sandbox-cache"

      # @param paths [Paths]
      # @param probe_factory [#call] takes the journal array the probe reports into, returns a probe
      # @param box [#call] returns what the verifier runs in: a box that answers `confined?`
      def initialize(paths:, box: Isolation::HostBox.method(:detect),
                     probe_factory: ->(journal) { Confine::Probe.new(fence: Confine::Bwrap.fence_binary, journal:) })
        @paths = paths
        @probe_factory = probe_factory
        @box = box
      end

      # @return [String]
      def report
        journal = []
        probe = @probe_factory.call(journal)
        [*layers(probe, journal), *gap(probe), *verifier, *caches].join("\n")
      end

      private

      def layers(probe, journal)
        states = LAYERS.to_h { [_1, probe.supports?(_1)] }
        reasons = journal.to_h { [_1.capability, _1.provider] }
        ["sandbox layers:", *states.map { |layer, ok| layer_row(layer, ok ? "ok" : "missing: #{reasons[layer]}") }, ""]
      end

      def layer_row(layer, state) = format("  %-13<layer>s %<state>s", layer:, state:)

      def gap(probe)
        missing = Sandbox::Gap.of(probe) or return []

        ["bash is refused: #{missing.reason}.", "Fix it with either of:", *missing.fixes.map { "  - #{_1}" }, ""]
      end

      def verifier
        return ["verifier: sandboxed in bwrap", ""] if @box.call.confined?

        ["verifier: #{Isolation::HostBox::EnvOnly::NOTICE.provider}", ""]
      end

      def caches
        found = cache_dirs
        return ["private caches: no private caches yet"] if found.empty?

        ["private caches (safe to drop: each is seeded again at the next start):",
         *found.map do |dir|
           format("  %-18<name>s %<bytes>d bytes  %<dir>s", name: File.basename(dir), bytes: size(dir), dir:)
         end]
      end

      def cache_dirs
        root = File.dirname(@paths.container(CACHE_DIR, key: "x"))
        Dir.children(root).sort.map { File.join(root, _1) }
      rescue SystemCallError
        []
      end

      def size(path)
        stat = File.lstat(path)
        return stat.size unless stat.directory?

        Dir.children(path).sum { size(File.join(path, _1)) }
      rescue SystemCallError
        0
      end
    end
  end
end
