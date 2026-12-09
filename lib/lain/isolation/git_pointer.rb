# frozen_string_literal: true

require "tmpdir"

module Lain
  module Isolation
    # The one reader of a `.git` file that points at a git dir, matching what git accepts.
    # Git strips a trailing CR and LF and wants exactly `gitdir: ` before the path, so
    # `gitdir:P`, a tab or a leading BOM fail there and fail here. Git and this reader both
    # take the rest of the line as the path, so a second space is part of it.
    module GitPointer
      PREFIX = "gitdir: "
      # Git trims only the line ending from a `commondir`, so a trailing space is part of the name.
      LINE_END = /[\r\n]+\z/

      # @param marker [String] path of a `.git` FILE
      # @return [String, nil] the pointed path as written, nil when the file is no pointer in git's grammar
      def self.read(marker)
        return unless File.file?(marker)

        line = File.binread(marker).sub(/[\r\n]+\z/n, "")
        return unless line.start_with?(PREFIX)

        path = line.delete_prefix(PREFIX).force_encoding(Encoding::UTF_8)
        path if path.valid_encoding? && !path.empty?
      end

      # @return [String, nil] read(marker) expanded against the marker's directory
      def self.target(marker) = read(marker)&.then { File.expand_path(_1, File.dirname(marker)) }

      # A call can write the project's `.git` file, so its word is taken only when the git dir it names, which the
      # call cannot write, names this checkout back.
      #
      # @param root [String]
      # @param tmpdir [String] the caller's TMPDIR, where a call writes its own dir
      # @return [String, nil] where the git dir lands, nil when `.git` is no pointer or the git dir disowns it
      def self.linked_admin(root, tmpdir: Dir.tmpdir)
        pointer = target(File.join(root, ".git"))
        admin = pointer && File.realpath(pointer)
        admin if admin && !swappable?(admin, root, tmpdir) && owned_by?(admin, root) && common_of(admin)
      rescue SystemCallError
        nil
      end

      # git lays a worktree's admin dir out at `<common>/worktrees/<name>`, under a common dir that names no other,
      # so a `commondir` naming anywhere else is a plant.
      #
      # @param admin [String] a git dir, landed
      # @return [String, nil] its common dir, nil when its `commondir` does not hold up
      def self.common_of(admin)
        named = read_or_empty(File.join(admin, "commondir")).sub(LINE_END, "")
        return admin if named.empty?

        common = File.realpath(named, admin)
        laid_out = File.basename(File.dirname(admin)) == "worktrees" && File.dirname(admin, 2) == common
        common if laid_out && !redirects?(common)
      rescue SystemCallError
        nil
      end

      # A common dir's own `commondir` that leads back to it is how git would read none at all, so it redirects
      # nothing.
      def self.redirects?(common)
        file = File.join(common, "commondir")
        return false unless File.exist?(file) || File.symlink?(file)

        named = File.file?(file) ? read_or_empty(file).sub(LINE_END, "") : nil
        named.nil? || (!named.empty? && File.realpath(named, common) != common)
      end

      # A call can write the project and its own dir under the TMPDIR, so a git dir there passes the checks and is
      # then swapped for a link before the next call binds it. A project kept under the TMPDIR keeps its git dirs.
      def self.swappable?(admin, root, tmpdir)
        project = File.realpath(root)
        tmp = Landing.real(tmpdir)
        Landing.under?(admin, project) || (Landing.under?(admin, tmp) && !Landing.under?(project, tmp))
      end

      # A worktree's admin dir, which names its common dir, names its `.git` file; a submodule's config names its
      # checkout. A linked worktree can write its own admin `config`, so that arm counts only for a submodule's
      # git dir.
      def self.owned_by?(admin, root)
        back = read_or_empty(File.join(admin, "gitdir")).strip
        checkout = read_or_empty(File.join(admin, "config"))[/^\s*worktree\s*=\s*(.+)$/, 1]
        (!back.empty? && File.exist?(File.join(admin, "commondir")) &&
          File.realpath(back, admin) == File.realpath(File.join(root, ".git"))) ||
          (submodule_admin?(admin) && !checkout.nil? && File.realpath(checkout.strip, admin) == File.realpath(root))
      rescue SystemCallError
        false
      end

      def self.submodule_admin?(admin)
        admin.include?("/.git/modules/") && !File.exist?(File.join(admin, "commondir"))
      end

      def self.read_or_empty(path)
        File.read(path)
      rescue SystemCallError
        ""
      end

      private_class_method :redirects?, :swappable?, :owned_by?, :submodule_admin?, :read_or_empty
    end
  end
end
