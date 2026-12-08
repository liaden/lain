# frozen_string_literal: true

require "open3"
require "tmpdir"

module Lain
  module Sandbox
    # What git reads for a checkout, asked of git itself rather than parsed: the config files it reads with every
    # file an include names, where its git dirs are, and the paths in them that steer a later run.
    module GitConfig
      # Git did not answer a config read in time, so what it would read is unknown and a call must not start on it.
      class Unreadable < Error; end

      DEADLINE = 5
      CONFIG_ASKS = %w[config --list --show-origin -z].freeze
      INCLUDE = /\Ainclude(?:if\..*)?\.path\z/i
      INCLUDE_KEYS = '^include(if\\..*)?\\.path$'
      # Where git reads further object stores from: a call that repoints one makes an unsandboxed fetch out
      # of the checkout read objects from wherever it names.
      ALTERNATES = %w[alternates http-alternates].freeze
      # The hooks dir is asked first, before the absolute format, which would resolve a link on its way.
      GIT_ASKS = %w[rev-parse --git-path hooks --path-format=absolute --git-common-dir --absolute-git-dir].freeze

      # `globals` are where git looks for its global and system files; `origins` every file it read config
      # from. `named` adds each path an include names, active or not, which only a seal or a stamp needs.
      Configs = Data.define(:globals, :origins, :named, :includes, :hooks) do
        def all = [*globals, *origins, *named].uniq

        # @param file [String] an origin
        # @param dir [String] absolute
        # @return [Boolean] whether an include chain that reaches `file` starts in a config file under `dir`
        def reached_from?(file, dir) = starts(file, []).any? { Landing.under?(_1, dir) }

        # The files no other one includes, from which `file` is reached; a file met again around a cycle
        # counts as one.
        def starts(file, seen)
          parents = includes.filter_map { |from, to| from if to == file && !seen.include?(from) }
          parents.empty? ? [file] : parents.flat_map { starts(_1, [*seen, file]) }
        end
      end

      # The config files git reads for `root` and every file they name in an include, active or not: one git
      # process, not kept.
      #
      # @param root [String] absolute
      # @return [Configs] `named` are absolute paths that may not exist yet; `hooks` is `core.hooksPath` as git
      #   resolves it, nil where none is set
      # @raise [Unreadable] when git does not answer in time
      def self.read(root) = files(root, globals)

      # @param root [String] absolute
      # @param globals [Array<String>] as {.globals} answers them
      # @return [Configs] every file git read config from, every file an include names, and git's own global and
      #   system files, since one that is missing or empty contributes no entry of its own
      # @raise [Unreadable]
      def self.files(root, globals)
        raw = read_configs(root)
        entries = raw.filter_map { |origin, entry| origin_entry(root, origin.to_s, entry.to_s) }
        Configs.new(globals:, origins: entries.map(&:first).uniq, named: entries.filter_map(&:last).uniq,
                    includes: entries.select(&:last).uniq, hooks: hooks_path(root, raw))
      end

      # @return [Array<String>] where git looks for its global and system config, read from the env git is run with
      def self.globals
        env = ENV.to_h.merge(GitEnv::SCRUB)
        system = GitEnv.set?(env["GIT_CONFIG_NOSYSTEM"]) ? [] : [env.fetch("GIT_CONFIG_SYSTEM", "/etc/gitconfig")]
        [*global_configs(env), *system].map { File.expand_path(_1) }
      end

      # What one config file names in include and includeIf lines, whatever their condition says and without
      # following any of them.
      #
      # @param file [String] absolute
      # @return [Array<String>] absolute paths, `~` and relative ones resolved as git resolves them; none where git
      #   cannot read the file
      # @raise [Unreadable] when git does not answer in time
      def self.named_by(file)
        out = ask("config", "--file", file, "--no-includes", "-z", "--get-regexp", INCLUDE_KEYS)
        out.split("\0").filter_map do |entry|
          _key, value = entry.split("\n", 2)
          included_path(value, File.dirname(file))
        end
      end

      # @param value [String, nil] what an include line names, as git printed it
      # @param dir [String] the including file's directory
      # @return [String, nil] where it lands; nil for a line with no value and for one relative to a prefix git
      #   resolves from its own install
      def self.included_path(value, dir)
        File.expand_path(value, dir) unless value.nil? || value.start_with?("%(prefix)/")
      end

      # @param words [Array<String>] git's argv
      # @return [String] stdout; empty where git exits non-zero or cannot be run
      # @raise [Unreadable] when git outlives {DEADLINE}, as a fifo named for a config would make it
      def self.ask(*words)
        out = Shell::Out.new("git", *words, environment: GitEnv::SPAWN, timeout: DEADLINE).run_command
        Shell::Out.ok?(out) ? out.stdout : ""
      rescue Shell::Out::Timeout
        raise Unreadable, "git did not read its config within #{DEADLINE} seconds"
      rescue SystemCallError
        ""
      end

      # git answers core.hooksPath and a worktree's pointer itself, includes
      # and all, so this asks it once rather than parsing its config.
      #
      # @param root [String]
      # @param tmpdir [String] where the call writes its own dir
      # @return [Array<String>] common dir, git dir and hooks dir, the hooks dir as git spells it under `root`;
      #   none where git cannot answer
      def self.dirs(root, tmpdir: Dir.tmpdir)
        laid_out = Isolation::Clone::Guard.git_dirs(root)
        return laid_out if laid_out
        return [] if forged_layout?(root, tmpdir)

        out, status = Open3.capture2(GitEnv::SPAWN, "git", "-C", root, *GIT_ASKS, err: File::NULL)
        hooks, *found = out.lines(chomp: true)
        status.success? && found.size == 2 && one_repository?(*found) ? [*found, spelled_under(root, hooks)] : []
      rescue SystemCallError
        []
      end

      # The git paths a later run reads and a call could plant under. With no common dir it is the `.git` itself.
      #
      # @param root [String] absolute
      # @param common [String, nil] the common git dir
      # @param gitdir [String, nil] this checkout's git dir; the same as `common` in a main checkout
      # @param hooks [String, nil] the hooks dir git runs, where it is not the common dir's own
      # @return [Array<String>] absolute paths, whether or not they exist
      def self.git_names(root, common = nil, gitdir = nil, hooks = nil)
        dot_git = File.join(root, ".git")
        return File.exist?(dot_git) || File.symlink?(dot_git) ? [dot_git] : [] unless common

        [File.join(common, "hooks"), File.join(common, "config"), File.join(gitdir, "config.worktree"), hooks,
         File.join(gitdir, "commondir"), *pointer(dot_git), File.join(common, "modules"),
         *worktrees(common, gitdir), *ALTERNATES.map { File.join(common, "objects", "info", _1) }].compact
      end

      # A clone lain cut whose git dir was tampered with is one lain runs no git in, this read included.
      def self.read_configs(root)
        return [] unless Isolation::Clone::Guard.refusal(root).empty?

        ask("-C", root, *CONFIG_ASKS).split("\0").each_slice(2).to_a
      end

      # The last value wins, as git reads it; a relative one is the top of the checkout's, where git runs a hook.
      def self.hooks_path(root, raw)
        pairs = raw.map { |_, entry| entry.to_s.split("\n", 2) }
        value = pairs.reverse.find { |key, _| key == "core.hookspath" }&.last
        File.expand_path(value, root) if value && !value.empty?
      end

      # An empty GIT_CONFIG_GLOBAL is no file, not the cwd that expand_path would make of it.
      def self.global_configs(env)
        global = env["GIT_CONFIG_GLOBAL"]
        global.nil? ? user_configs(env) : [global].reject(&:empty?)
      end

      def self.user_configs(env)
        home = env["HOME"]
        return [] if home.to_s.empty?

        xdg = env["XDG_CONFIG_HOME"].to_s.empty? ? File.join(home, ".config") : env["XDG_CONFIG_HOME"]
        [File.join(home, ".gitconfig"), File.join(xdg, "git", "config")]
      end

      # @return [Array(String, String), nil] the file an entry came from, and the path it includes, if any
      def self.origin_entry(root, origin, entry)
        return unless origin.start_with?("file:")

        file = File.expand_path(origin.delete_prefix("file:"), root)
        key, value = entry.split("\n", 2)
        [file, (included_path(value, File.dirname(file)) if key.match?(INCLUDE))]
      end

      # Not expanded: a `..` after a link climbs from where the link lands, which only a seal's walk can see.
      def self.spelled_under(root, path) = path.start_with?(File::SEPARATOR) ? path : File.join(root, path)

      # A call can write a `.git` file in a plain project, so git is asked only through a pointer its git dir owns.
      def self.forged_layout?(root, tmpdir)
        File.file?(File.join(root, ".git")) && !Isolation::GitPointer.linked_admin(root, tmpdir:)
      end

      # git follows a `commondir` in any git dir, a parent's included, so its answer stands only where that file
      # is absent or the git dir is laid out as that common dir's worktree.
      def self.one_repository?(common, gitdir)
        Isolation::GitPointer.common_of(Confine::Profile.landing(gitdir)) == Confine::Profile.landing(common)
      end

      # The main checkout seals every worktree's admin dir whole, as one mount however many there are; a
      # linked one writes its own, so there only the pointers back are sealed.
      def self.worktrees(common, gitdir)
        return [File.join(common, "worktrees")] if gitdir == common

        Dir.glob(%w[commondir gitdir].map { File.join(common, "worktrees", "*", _1) })
      end

      # A `.git` file redirects git, and a `.git` link is refused on the way to the seals under it.
      def self.pointer(dot_git) = File.file?(dot_git) || File.symlink?(dot_git) ? [dot_git] : []

      private_class_method :included_path, :ask, :read_configs, :hooks_path, :global_configs, :user_configs,
                           :origin_entry, :spelled_under, :forged_layout?, :one_repository?, :worktrees, :pointer
    end
  end
end
