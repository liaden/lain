# frozen_string_literal: true

require "open3"

module Lain
  module Sandbox
    # Where a checkout's git dirs are and what its config sends git to, read once for a call and shared by the
    # parts that bind them, and the one table of the names under a git dir that git reads or runs later.
    #
    # The dirs are read from the files, never asked of git: a common dir is believed only where it names this
    # worktree back and lays it out under its `worktrees`, since a call can write the pointer that leads there.
    # The config is the one git process a call spends on the layout. A worktree moved by hand, whose `gitdir` file
    # still names the old place, is not vouched, so its common dir goes unbound until `git worktree repair`.
    class GitLayout
      DOT_GIT = ".git"
      COMMONDIR = "commondir"

      # Each name, by what it is. `shared` ones live in the common dir, `own` ones in a worktree's own git dir; in a
      # main checkout the two dirs are one. `info` is held only by {GitDir}: git writes there in an ordinary
      # sparse checkout, so a seal that refuses a later run's plant need not hold it.
      TABLE = {
        "hooks" => %i[shared hooks],
        "config" => %i[shared config],
        "config.worktree" => %i[own config redirect],
        COMMONDIR => %i[own redirect admin],
        "gitdir" => %i[own admin],
        # Hold a todo list whose `exec` line git runs on the human's next `rebase --continue`, and the audit
        # watches them whole because git rewrites it in place.
        "rebase-merge" => %i[own todo],
        "sequencer" => %i[own todo],
        "info" => %i[shared info],
        "modules" => %i[shared modules],
        "worktrees" => %i[shared worktrees],
        # Where git reads further object stores from: a call that repoints one makes an unsandboxed fetch out of
        # the checkout read objects from wherever it names.
        "objects/info/alternates" => %i[shared objects],
        "objects/info/http-alternates" => %i[shared objects]
      }.freeze
      # Not `info`, which git writes in an ordinary sparse checkout, nor the admin dirs, which {.worktrees} seals by
      # how many worktrees there are.
      RUN_LATER = %i[hooks config redirect modules objects].freeze
      # Every look taken before a call arms, and the build of a unit outside any call, asks where the git dirs are and
      # nothing the config says, so none of them costs a git process.
      UNREAD = GitConfig::Configs.new(globals: [], origins: [], named: [], includes: [], hooks: nil)

      # One read per call, taken at its arm. What the sandbox shows before then is asked of the files alone, since
      # a look ahead of the arm, such as a judge's, can come long before the call runs; every word the config adds
      # binds a path over itself under a directory already shown, so the look sees the same.
      class Reader
        # @param root [String] the checkout, absolute
        # @param config [#read] reads what git's config sends it to, as {GitConfig}
        def initialize(root:, config: GitConfig)
          @root = root
          @config = config
          @kept = {}
          @lock = Mutex.new
          freeze
        end

        # @param call [#call_id]
        # @return [GitLayout] read now, config and all, and kept for the call until it is forgotten
        def arm(call)
          layout = read
          @lock.synchronize { @kept[call.call_id] = layout }
        end

        # @param call [#call_id]
        # @return [GitLayout, nil] what {#arm} read for the call, nil before it
        def kept(call) = @lock.synchronize { @kept[call.call_id] }

        # @param call [#call_id]
        # @return [void]
        def forget(call)
          @lock.synchronize { @kept.delete(call.call_id) }
          nil
        end

        # @return [GitLayout] read now and kept by no call
        def read = GitLayout.new(root: @root, configs:)

        # @return [GitLayout] where the git dirs are, read from the files with no git process
        def located = GitLayout.new(root: @root)

        private

        # A config git did not answer in time is kept as it is, and raised to whoever asks what the config names.
        def configs
          @config.read(@root)
        rescue GitConfig::Unreadable => e
          e
        end
      end

      LS_FILES = ["git", "-c", "core.fsmonitor=false", "ls-files", "-z"].freeze

      # @param tags [Array<Symbol>]
      # @return [Array<String>] the names carrying any of `tags`, relative to the git dir they live in
      def self.tagged(*tags) = TABLE.select { |_, carried| carried.intersect?(tags) }.keys

      # @param root [String] a checkout
      # @return [Array<String>] the gitlink paths in the index, relative to the root
      # @raise [Error] when git cannot list the index, or the checkout holds a name that redirects it
      def self.gitlinks(root)
        Isolation::SealedGit.gitlinks(listing(root, "-s")).map { _1.force_encoding(Encoding::UTF_8) }
      end

      # Git does not descend into a nested repo, so each one is a single directory entry, and an ignored tree is not
      # walked at all.
      #
      # @param root [String] a checkout
      # @return [Array<String>] every tracked path and every untracked, unignored one, relative to the root
      # @raise [Error] as {.gitlinks}
      def self.files(root) = listing(root, "-c", "-o", "--exclude-standard").split("\0")

      # @param gitdir [String] a git dir, absolute
      # @return [String, nil] the common dir git would follow from this git dir, by git's own rule: whatever its
      #   `commondir` names, nil where it has none; a `commondir` that is a link is read through, as git does
      def self.named_common(gitdir)
        file = File.join(gitdir, COMMONDIR)
        File.expand_path(File.read(file, 4096).sub(Isolation::GitPointer::LINE_END, ""), gitdir) if File.file?(file)
      rescue SystemCallError
        nil
      end

      # Git opens the real path, so a link in the name, inside the checkout or out of it, decides which directory it is.
      #
      # @param gitdir [String] a git dir, absolute
      # @return [String, nil] {.named_common} as it really is; nil where there is none, or where it names nothing
      #   git can open, which git reads no config from either
      def self.real_common(gitdir)
        named = named_common(gitdir)
        named && File.realpath(named)
      rescue SystemCallError
        nil
      end

      # The git paths a later run reads and a call could plant under. With no common dir it is the `.git` itself.
      #
      # @param root [String] absolute
      # @param common [String, nil] the common git dir
      # @param gitdir [String, nil] this checkout's git dir; the same as `common` in a main checkout
      # @param hooks [String, nil] the hooks dir git runs, where it is not the common dir's own
      # @return [Array<String>] absolute paths, whether or not they exist
      def self.git_names(root, common = nil, gitdir = nil, hooks = nil)
        dot_git = File.join(root, DOT_GIT)
        return File.exist?(dot_git) || File.symlink?(dot_git) ? [dot_git] : [] unless common

        later = tagged(*RUN_LATER)
        shared = (later & tagged(:shared)).map { File.join(common, _1) }
        [*shared, *(later & tagged(:own)).map { File.join(gitdir, _1) }, hooks, *pointer(dot_git),
         *worktrees(common, gitdir)].compact
      end

      # The main checkout seals every worktree's admin dir whole, as one mount however many there are; a linked one
      # writes its own, so there only the pointers back are sealed.
      def self.worktrees(common, gitdir)
        top = File.join(common, *tagged(:worktrees))
        gitdir == common ? [top] : Dir.glob(tagged(:admin).map { File.join(top, "*", _1) })
      end

      # A `.git` file redirects git, and a `.git` link is refused on the way to the seals under it.
      def self.pointer(dot_git) = File.file?(dot_git) || File.symlink?(dot_git) ? [dot_git] : []

      def self.listing(root, *flags)
        refusal = Isolation::Clone::Guard.refusal(root)
        raise Error, "git ls-files refused in #{root}: #{refusal}" unless refusal.empty?

        out, status = Open3.capture2(GitEnv::SPAWN, *LS_FILES, *flags, chdir: root, err: File::NULL)
        raise Error, "git ls-files failed in #{root} (exit #{status.exitstatus})" unless status.success?

        out
      end

      private_class_method :worktrees, :pointer, :listing

      # @return [String, nil] the git dir `.git` leads to; a lease's is lain's own record of it
      attr_reader :gitdir

      # @return [String, nil] the common dir lain may bind writable for this checkout, nil unless the common dir
      #   names this worktree back and lays it out
      attr_reader :vouched_common

      # @param root [String] the checkout, absolute
      # @param configs [GitConfig::Configs, GitConfig::Unreadable] what git's config sends it to, or why that is
      #   not known
      def initialize(root:, configs: UNREAD)
        @root = root
        @configs = configs
        @leased = Isolation::Clone::Guard.git_dirs(root)
        dot_git = File.join(root, DOT_GIT)
        @gitdir = @leased ? @leased[1] : gitdir_of(dot_git)
        @vouched_common = vouched(@gitdir, dot_git) if @gitdir && File.file?(dot_git)
        freeze
      end

      # @return [String, nil] the dir the shared names are read under: the vouched common dir, or the git dir
      def common = @vouched_common || @gitdir

      # A git dir whose `commondir` lain does not believe is one git would still follow, to config lain never read.
      #
      # @return [Boolean] whether the git dir names a common dir that is not vouched for
      def doubted?
        return false if @vouched_common || @gitdir.nil? || @leased

        named = self.class.named_common(@gitdir)
        !named.nil? && !same?(named, @gitdir)
      end

      # @return [String, nil] the hooks dir git runs: a lease's from lain's record, else `core.hooksPath`, else the
      #   common dir's own
      # @raise [GitConfig::Unreadable] when git did not answer the config read in time
      def hooks = @leased ? @leased[2] : read.hooks || common&.then { File.join(_1, *self.class.tagged(:hooks)) }

      # @return [Array<String>] every file the config names in an include, active or not
      # @raise [GitConfig::Unreadable] as {#hooks}
      def includes = read.named

      # @return [Array<String>] the paths under the git dirs a later run reads, as {.git_names} names them
      def run_later = common ? self.class.git_names(@root, common, @gitdir) : []

      private

      # A `.git` that is a link is one git refuses to follow, and one that names nothing leads nowhere.
      def gitdir_of(dot_git)
        return if File.symlink?(dot_git) || !File.exist?(dot_git)
        return dot_git if File.directory?(dot_git)

        Isolation::GitPointer.target(dot_git)&.then { File.realpath(_1) }
      rescue SystemCallError
        nil
      end

      # git lays a worktree's git dir out under the common dir its `commondir` names, and that common dir names the
      # worktree's `.git` back; a call can write either end, so both must hold.
      def vouched(gitdir, dot_git)
        common = Isolation::GitPointer.common_of(gitdir)
        common if common && common != gitdir && named_back?(File.join(gitdir, "gitdir"), dot_git)
      end

      # Relative to the file that holds it, as `git worktree add --relative-paths` writes it.
      def named_back?(back, dot_git)
        File.file?(back) && File.realpath(File.expand_path(File.read(back).chomp, File.dirname(back))) ==
          File.realpath(dot_git)
      rescue SystemCallError
        false
      end

      # A `commondir` naming its own git dir, as `git init --separate-git-dir` can be left with, is git reading none.
      def same?(path, other)
        File.realpath(path) == File.realpath(other)
      rescue SystemCallError
        false
      end

      # @raise [GitConfig::Unreadable] the read this layout was given in its place
      def read
        raise @configs if @configs.is_a?(Exception)

        @configs
      end
    end
  end
end
