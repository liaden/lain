# frozen_string_literal: true

module Lain
  module Sandbox
    # Every grant a bash call needs to leave the sandbox's one profile, none held back for a grant already held:
    # which of them a held grant answers is the caller's to ask. It reads the parsed command, the root and the
    # home only, and the parse expands a glob word against the directory it runs in, so the answer depends on the
    # filesystem through that expansion and nothing else.
    #
    # No leave does not mean the call is allowed: the box still refuses what it does not mount, so a caller must
    # never read an empty answer as an allow. A command whose paths cannot be named needs no leave for that reason,
    # and parking on it is the cost the ladder had.
    module Decision
      # Nvidia's nodes are siblings (`nvidia0`, `nvidiactl`), so that family matches by bare prefix.
      DEVICES = %w[/dev/dri /dev/kfd /dev/nvidia].freeze
      BARE_PREFIX = "/dev/nvidia"

      # No part mounts it, yet a write there has always been inside; dropping it would make each one ask for a
      # grant, which is the user's call to make.
      BUNDLE_CACHE = ".bundle/cache"

      # Relative to a home: each dir where the part that mounts it puts it, read at a home of `/` once, so none is
      # listed twice and no bash call lands a path. A bash path resolves without landing, so neither does the home.
      ROOTED = Toolchains::Host.new({}, File::SEPARATOR)
      private_constant :ROOTED
      INSTALLS = [File.join(ROOTED.rustup, "toolchains"), ROOTED.installs, File.join(ROOTED.cargo, "bin")]
                 .map { _1.delete_prefix(File::SEPARATOR) }.freeze
      CACHES = [*Caches::CARGO.map { File.join(ROOTED.cargo, _1.at).delete_prefix(File::SEPARATOR) },
                BUNDLE_CACHE].freeze

      # @param parsed [Shell::Parse::Result] the command, parsed once by the caller
      # @param root [String] absolute; where the call is placed, whatever directory it runs in
      # @param home [String] where the home-relative cache and install dirs sit
      # @return [Array<Leave>] every leave, in order, none filtered by a held grant
      def self.leaves(parsed, root:, home: Dir.home) = [*danger(parsed, root:, home:), *paths(parsed, root:, home:)]

      # A command 1 word of which cannot be placed has no placed stages, so its stages are read as written.
      def self.danger(parsed, root:, home:)
        found = Sandbox::Danger.of(stages(parsed, root:, home:) || parsed.stages)
        found = Sandbox::Danger.mentioned(parsed.source) if !found.named? && parsed.broken?
        found.named? ? [leave(:danger, found.name, :once)] : []
      end

      def self.stages(parsed, root:, home:)
        Shell::Named.stages(parsed, cwd: root, home:)&.map do |argv, directory|
          Shell::Stages::Stage.new(argv:, directory:, executable: nil)
        end
      end

      def self.paths(parsed, root:, home:)
        named = Shell::Named.from(parsed, cwd: root, home:)
        resolved = named.paths.map { |path| [path.resolved, path.written] }
        [*devices(resolved), *installs(resolved, home), *writes(resolved, root:, home:)]
      end

      def self.devices(resolved)
        resolved.filter_map { |path, _| device_root(path) }.uniq.map { leave(:device, _1, :session) }
      end

      def self.installs(resolved, home)
        roots = INSTALLS.map { File.join(home, _1) }
        resolved.select(&:last).filter_map { |path, _| roots.find { under?(path, _1) } }.uniq
                .map { leave(:install, _1, :session) }
      end

      def self.writes(resolved, root:, home:)
        inside = [root, *Argv::WRITABLE, *CACHES.map { File.join(home, _1) }]
        resolved.select(&:last).map(&:first).reject { |path| inside.any? { under?(path, _1) } }.uniq
                .map { leave(:write, _1, :session) }
      end

      def self.device_root(path)
        DEVICES.find { |device| path == device || path.start_with?("#{device}/") || bare_match?(device, path) }
      end

      def self.bare_match?(device, path) = device == BARE_PREFIX && path.start_with?(device)

      def self.under?(path, dir) = path == dir || path.start_with?("#{dir.chomp("/")}/")

      def self.leave(kind, name, scope) = Leave.new(subject: Grants::Subject.new(kind:, name:), scope:)

      private_class_method :danger, :stages, :paths, :devices, :installs, :writes, :device_root, :bare_match?, :under?,
                           :leave
    end
  end
end
