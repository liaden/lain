# frozen_string_literal: true

module Lain
  module Sandbox
    # Whether a call fits the sandbox's one profile or needs a grant to leave it. It reads the effect and the
    # CallContext only, never the session, and the parse expands a glob word against the directory it runs in,
    # so the answer depends on the filesystem through that expansion and nothing else.
    #
    # Inside means no leave was predicted, not that the call is allowed: the box still refuses what it does
    # not mount, so a caller must never read Inside as an allow. A command whose paths cannot be named is
    # Inside for that reason, and parking on it is the cost the ladder had.
    module Decision
      Inside = Data.define(:checkout, :grants)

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

      BASH = "bash"

      # @param effect [Effect::ToolCall]
      # @param call [CallContext] read for its root, checkout mode and grants
      # @param home [String] where the home-relative cache and install dirs sit
      # @return [Inside, Leave]
      # @raise [Error] when the call has no root
      def self.for(effect, call, home: Dir.home)
        root = call.root
        leaves = effect.name == BASH ? leaves_of(effect, root:, home:) : []
        leave = leaves.find { |candidate| unheld?(candidate, call.grants) }
        leave || Inside.new(checkout: call.checkout, grants: call.grants)
      end

      def self.leaves_of(effect, root:, home:)
        command = Shell::Named.field_of(effect.input, "command")
        return [] unless command.is_a?(String)

        parsed = Shell::Parse.new.call(command)
        [*danger(parsed, root:, home:), *paths(parsed, root:, home:)]
      end

      def self.danger(parsed, root:, home:)
        placed = Shell::Named.stages(parsed, cwd: root, home:) || []
        stages = placed.map { |argv, directory| Shell::Stages::Stage.new(argv:, directory:, executable: nil) }
        found = Sandbox::Danger.of(stages)
        found.named? ? [Leave.new(kind: :danger, subject: "danger:#{found.name}", scope: :once)] : []
      end

      def self.paths(parsed, root:, home:)
        named = Shell::Named.from(parsed, cwd: root, home:)
        resolved = named.paths.map { |path| [path.resolved, path.written] }
        [*devices(resolved), *installs(resolved, home), *writes(resolved, root:, home:)]
      end

      def self.devices(resolved)
        resolved.filter_map { |path, _| device_root(path) }.uniq.map do |family|
          Leave.new(kind: :device, subject: "device:#{family}", scope: :session)
        end
      end

      def self.installs(resolved, home)
        roots = INSTALLS.map { File.join(home, _1) }
        resolved.select(&:last).filter_map { |path, _| roots.find { under?(path, _1) } }.uniq.map do |root|
          Leave.new(kind: :install, subject: "install:#{root}", scope: :session)
        end
      end

      def self.writes(resolved, root:, home:)
        inside = [root, *Argv::WRITABLE, *CACHES.map { File.join(home, _1) }]
        resolved.select(&:last).map(&:first).reject { |path| inside.any? { under?(path, _1) } }.uniq.map do |path|
          Leave.new(kind: :write, subject: "write:#{path}", scope: :session)
        end
      end

      def self.device_root(path)
        DEVICES.find { |device| path == device || path.start_with?("#{device}/") || bare_match?(device, path) }
      end

      def self.bare_match?(device, path) = device == BARE_PREFIX && path.start_with?(device)

      def self.under?(path, dir) = path == dir || path.start_with?("#{dir.chomp("/")}/")

      def self.unheld?(leave, grants) = leave.scope == :once || !grants.include?(leave.subject)

      private_class_method :leaves_of, :danger, :paths, :devices, :installs, :writes, :device_root, :bare_match?,
                           :under?, :unheld?
    end
  end
end
