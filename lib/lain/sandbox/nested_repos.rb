# frozen_string_literal: true

require "fileutils"

module Lain
  module Sandbox
    # The git repositories a call made inside the checkout. The human's own git runs in the checkout later, and a
    # repository it finds there, whether a nested `.git`, the module directory a gitlink leads to, or a git dir a
    # `.git` file or a `commondir` names, is read for the program its config names (`core.fsmonitor` runs on a plain
    # `git status`). A bind cannot stop a call making one, so at the end of the call each config that was not there
    # at its start, or a setting in one that the call added or changed, is taken out; the repository and its files
    # stay. A setting the human had before the call stays and is not reported. A gitlink the call added into the
    # index makes the repository it points at one the human's next `git status` enters, so every setting in it goes.
    # Nothing in a repository's hooks directory is looked at.
    class NestedRepos
      LIMIT = 200_000
      MORE = "more entries than were searched"
      UNINDEXED = "an index that could not be read"
      # File times lag the clock by a few milliseconds, and a call's first write can land inside that lag.
      SKEW = 0.05
      WRITABLE_BINDS = %w[--bind --bind-try --dev-bind].freeze
      POINTING_KEY = "a git dir outside the checkout"
      COMMON_KEY = "a common dir outside the checkout"
      REACHED_KEY = "a repository outside the checkout, reached through a link"
      LINK = "a link"
      DOT_GIT = ".git"
      CONFIGS = GitLayout.tagged(:config).freeze

      # @!attribute [r] config
      #   @return [String] the file, relative to the checkout when it lies in it; "." when no file is meant
      # @!attribute [r] keys
      #   @return [Array<String>] what was found in it
      # @!attribute [r] done
      #   @return [Boolean] whether it was taken out
      # @!attribute [r] outside
      #   @return [String, nil] the git dir outside the checkout that a new `.git` file names, when that is the
      #     finding
      Finding = Data.define(:config, :keys, :done, :outside) do
        def initialize(config:, keys:, done:, outside: nil) = super

        # @return [String] what the human and the model are told
        def told
          return pointing if outside
          return NestedRepos::UNSEARCHED if keys == [NestedRepos::MORE]
          return NestedRepos::UNINDEXED_NOTE if keys == [NestedRepos::UNINDEXED]

          format(done ? NestedRepos::REMOVED : NestedRepos::KEPT, path: Utf8.escaped(config),
                                                                  keys: keys.map { Utf8.escaped(_1) }.join(", "))
        end

        # @return [String] where a new `.git` file, or a gitlink's `commondir`, leads out of the checkout
        def pointing
          gitdir = Utf8.escaped(outside)
          wording = NestedRepos::NAMING_PATH[keys.first]
          return format(wording, path: Utf8.escaped(config), gitdir:) if wording

          format(NestedRepos::POINTING, dir: Utf8.escaped(File.dirname(config)), gitdir:)
        end
      end

      # @!attribute [r] id
      #   @return [Array<Integer>, nil] the device and inode, which a move of the file keeps
      # @!attribute [r] signatures
      #   @return [Array<Array>] the settings in it that name a program
      Reading = Data.define(:id, :signatures)

      # @!attribute [r] readings
      #   @return [Hash{String => Reading}] by absolute path
      # @!attribute [r] gitlinks
      #   @return [Array<String>, nil] relative to the checkout; nil when the index could not be read
      # @!attribute [r] complete
      #   @return [Boolean] whether the search reached every entry
      # @!attribute [r] dot_gits
      #   @return [Array<String>] the `.git` paths known, whose configs are asked again without a search
      # @!attribute [r] listing
      #   @return [Array<String>, nil] what git listed as untracked; nil when it could not be asked
      # @!attribute [r] at
      #   @return [Time] when it was taken, allowing for the lag of file times
      Snapshot = Data.define(:readings, :gitlinks, :complete, :dot_gits, :listing, :at) do
        # @return [Reading, nil] the file as it was, found by its path, or by its inode where it was moved
        def reading_of(path, id) = readings[path] || readings.values.find { _1.id == id }
      end

      # @!attribute [r] findings
      #   @return [Array<Finding>]
      # @!attribute [r] vetted
      #   @return [Hash{String => Integer}] each config as it is now, by path, with its ctime in nanoseconds
      Audited = Data.define(:findings, :vetted)

      # What the two git processes answered.
      Asked = Data.define(:listing, :links)

      REMOVED = "%<path>s is the git config of a repository in this checkout; settings this call added name a " \
                "program git would run as the human (%<keys>s), and they were removed; the repository was left"
      KEPT = "%<path>s is the git config of a repository in this checkout; settings this call added name a " \
             "program git would run as the human (%<keys>s), and lain could not remove them, so delete them " \
             "yourself before running git in this checkout"
      UNSEARCHED = "this checkout holds more entries than lain looked through, so a repository this command made " \
                   "was not checked for a program its config names"
      UNINDEXED_NOTE = "the git index of this checkout could not be read, so a gitlink this command added was not " \
                       "checked for a program its repository names"
      POINTING = "a new .git file in %<dir>s points at %<gitdir>s outside the checkout, so git run there reads a " \
                 "repository lain cannot look after; look at it before running git there"
      REACHED_POINTING = "%<path>s is reached through a link to %<gitdir>s outside the checkout, so git run there " \
                         "reads config lain cannot look after; look at it before running git there"
      COMMON_POINTING = "%<path>s names %<gitdir>s outside the checkout as its common dir, so git run there reads " \
                        "config lain cannot look after; look at it before running git there"
      # The findings whose wording names the config path itself, by what was found.
      NAMING_PATH = { REACHED_KEY => REACHED_POINTING, COMMON_KEY => COMMON_POINTING }.freeze

      # @param root [String] the checkout, absolute
      # @param limit [Integer] how many directory entries one search looks through
      # @param clock [#call] the time the arm is taken at
      # @param birth [Birth] tells when a config was born
      def initialize(root:, limit: LIMIT, clock: -> { Time.now }, birth: Birth.new)
        @root = root
        @limit = limit
        @clock = clock
        @birth = birth
        @real_root = real(root)
      end

      # @return [Snapshot] the config files and gitlinks there now
      def watch
        asked = ask
        dot_gits, complete = asked.listing ? [known(asked.listing, asked.links), true] : search([@root])
        Snapshot.new(readings: existing(resolve(dot_gits).flat_map { configs_of(_1) }).to_h { [_1, reading(_1)] },
                     gitlinks: asked.links, complete:, dot_gits:, listing: asked.listing, at: @clock.call - SKEW)
      end

      # Where git lists what is untracked, only the entries that are new, or that now hold a repository no earlier
      # call knew of, are searched. A repository made deep inside an untracked directory that was there before, and
      # held none, is not found; one already known is asked again through its config alone, wherever it has moved
      # to.
      #
      # @param before [Snapshot] from {#watch}, taken at the start of the call
      # @param binds [Array<String>] the bwrap words the call ran under, whose read-write binds are the places a new
      #   `.git` file may point into and be written
      # @return [Audited] the findings: one for each config that gained a setting naming a program, taken out of it,
      #   one for each new `.git` file that points outside the checkout, and one for a search or an index that could
      #   not be completed; and the vetted configs, by path with the ctime each has in nanoseconds: those of a git
      #   dir that the call changed or made, read after the audit and found to name no program, and not changed while
      #   they were read
      def audit(before, binds: [])
        asked = ask
        dot_gits, complete = located(before, asked)
        configs = existing(resolve(before.dot_gits | dot_gits).flat_map { configs_of(_1) }, own: own?(before))
        vetted = {}
        vet = vetting(vetted, before.at)
        findings = [*checked_all(before, configs, added(before, asked.links), vet, dot_gits),
                    *pointing_out(before, dot_gits, writable(binds), vet), *unfinished(complete, asked.links)]
        Audited.new(findings:, vetted:)
      end

      private

      # A config that has not changed since the call began is judged by the lineage's own rules, so only one that has
      # is named. It is read after the trim and its ctime taken before and after, so a write that lands while it is
      # read is never vouched for; and only the config of a directory git would take for a git dir counts, since
      # any file the call writes can be called `config`.
      def vetting(vetted, at)
        lambda do |path|
          first = File.lstat(path).ctime
          clean = git_dir?(File.dirname(path)) && File.file?(path) && Config.new(File.binread(path)).signatures.empty?
          second = File.lstat(path).ctime
          vetted[path] = Shell::Executable::Fresh.nanoseconds(second) if clean && first == second && first >= at
        rescue SystemCallError
          nil
        end
      end

      # What git takes for a git dir that reads its own config: any file the call writes can be named `config`, so
      # only a directory with the entries git looks for counts. A `.git` file in it would make it a work tree that
      # points at itself, and a `commondir` moves the config git reads to a directory this config is not in, which
      # nothing here checked.
      def git_dir?(dir)
        File.file?(File.join(dir, "HEAD")) && File.directory?(File.join(dir, "objects")) &&
          File.directory?(File.join(dir, "refs")) && !File.file?(File.join(dir, DOT_GIT)) &&
          !File.exist?(File.join(dir, GitLayout::COMMONDIR))
      end

      def checked_all(before, configs, links, vet, dot_gits)
        forced = existing(links.flat_map { configs_of_gitlink(_1) }, own: own?(before))
        [*(configs | forced).filter_map { checked(_1, before, forced.include?(_1), vet) },
         *common_outside(made_git_dirs(before, dot_gits, links))]
      end

      def made_git_dirs(before, dot_gits, links)
        known = resolve(before.dot_gits | dot_gits)
        redirected = known.select { commondir_changed?(_1, before.at) }
        made = (resolve(dot_gits - before.dot_gits) | redirected).select { inside?(_1) }
        made | links.flat_map { git_dir_of(File.join(@root, _1, DOT_GIT)) }
      end

      # A `commondir` that is a link is changed as much by its target being rewritten as by the link itself.
      def commondir_changed?(gitdir, at)
        file = File.join(gitdir, GitLayout::COMMONDIR)
        [File.lstat(file), File.stat(file)].any? { _1.ctime >= at }
      rescue SystemCallError
        false
      end

      # The two git processes do not depend on each other and spawning one costs more than the rest of the audit, so
      # they run together; each answers for its own failure.
      def ask
        listing, links = [-> { Untracked.new(root: @root).entries }, -> { gitlinks }].map do |ask|
          Thread.new do
            Thread.current.report_on_exception = false
            ask.call
          end
        end.map(&:value)
        Asked.new(listing:, links:)
      end

      def located(before, asked)
        return search([@root]) unless asked.listing && before.listing

        walked, complete = search(unsearched(before, asked.listing).map { File.join(@root, _1) })
        [walked | known(asked.listing, asked.links), complete]
      end

      # The entries made since, and those that hold a `.git` the arm did not see.
      def unsearched(before, listing)
        fresh = (listing - before.listing).select { _1.end_with?("/") }
        fresh | holders(listing).reject { before.dot_gits.include?(File.join(@root, _1, DOT_GIT)) }
      end

      def writable(binds) = binds.each_cons(3).filter_map { |flag, _from, to| to if WRITABLE_BINDS.include?(flag) }

      # The `.git` paths found with no search: the checkout's own, those of its gitlinks and of the untracked
      # directories that hold one.
      def known(listing, links)
        places = [*(links || []), *holders(listing).map { _1.delete_suffix("/") }]
        [DOT_GIT, *places.map { File.join(_1, DOT_GIT) }].map { File.join(@root, _1) }.select { exist?(_1) }
      end

      # A new `.git` file naming a git dir outside the checkout: one the call could write is audited as a repository
      # it made, by what was written there since the call began, since what it held before is not known; any other
      # is only told of.
      def pointing_out(before, dot_gits, writable, vet)
        files = (dot_gits - before.dot_gits).select { File.symlink?(_1) || File.file?(_1) }
        files.filter_map { pointed(_1, pointer_target(_1), before.at, writable, vet) }.flatten
      end

      def pointed(file, target, at, writable, vet)
        return if target.nil? || Landing.under?(target, @root)
        return unwritten(file, target) unless writable.any? { Landing.under?(target, _1) }

        configs_of(target).select { written_since?(_1, at) }.filter_map { trimmed(_1, nil, true, vet, bound: false) }
      end

      def unwritten(file, target)
        Finding.new(config: file.delete_prefix("#{@root}/"), keys: [POINTING_KEY], done: false, outside: target)
      end

      def holders(listing)
        listing.select { _1.end_with?("/") && exist?(File.join(@root, _1, DOT_GIT)) }
      end

      def exist?(path) = File.exist?(path) || File.symlink?(path)

      def resolve(dot_gits) = dot_gits.flat_map { git_dir_of(_1) }.flat_map { [_1, *modules(_1)] }.uniq

      def unfinished(complete, gitlinks)
        [(Finding.new(config: ".", keys: [MORE], done: false) unless complete),
         (Finding.new(config: ".", keys: [UNINDEXED], done: false) if gitlinks.nil?)].compact
      end

      def added(before, now) = (now || []) - (before.gitlinks || [])

      # Asked of git, with the settings that would run something pinned off, as the box audit asks it; an index no
      # file stands behind has no gitlink, and one that is there and cannot be read is not guessed at.
      def gitlinks
        return [] unless indexed?

        GitLayout.gitlinks(@root).map { _1.dup.force_encoding(Encoding::UTF_8) }
      rescue ::Lain::Error, SystemCallError, ArgumentError
        nil
      end

      def indexed?
        dot_git = File.join(@root, DOT_GIT)
        git = File.directory?(dot_git) ? dot_git : Isolation::GitPointer.target(dot_git)
        git && File.file?(File.join(git, "index"))
      end

      def configs_of_gitlink(path) = git_dir_of(File.join(@root, path, DOT_GIT)).flat_map { configs_of(_1) }

      # A repository whose `commondir` leads out of the checkout has its config read from there, where nothing is
      # rewritten; the human is told where it points instead.
      def common_outside(gitdirs)
        commons = gitdirs.to_h { [_1, GitLayout.real_common(_1)] }
        commons.reject { |_, common| common.nil? || inside?(common) }.map do |gitdir, common|
          Finding.new(config: File.join(gitdir, GitLayout::COMMONDIR).delete_prefix("#{@root}/"), keys: [COMMON_KEY],
                      done: false, outside: common)
        end
      end

      def existing(paths, own: true) = paths.uniq.select { within?(_1, own:) && exist?(_1) }

      # The checkout's own repository is the human's only if it was there when the call began; one that was not is
      # the call's, like any other it made.
      def own?(before) = before.dot_gits.include?(File.join(@root, DOT_GIT))

      def reading(path)
        return Reading.new(id: id_of(path), signatures: []) unless File.file?(path) && !File.symlink?(path)

        Reading.new(id: id_of(path), signatures: Config.new(File.binread(path)).signatures)
      rescue SystemCallError
        Reading.new(id: nil, signatures: [])
      end

      def id_of(path)
        stat = File.lstat(path)
        [stat.dev, stat.ino]
      rescue SystemCallError
        nil
      end

      def within?(path, own: true) = inside?(path) && !(own && held?(path))

      # Both spellings of the root, since a path read back from the disk by its real name is not the one a call wrote.
      def inside?(path) = Landing.under?(path, @root) || Landing.under?(path, @real_root)

      def real(path)
        File.realpath(path)
      rescue SystemCallError
        path
      end

      # The checkout's own git dir is the human's, apart from the modules in it.
      def held?(path)
        dot_git = File.join(@root, DOT_GIT)
        Landing.under?(path, dot_git) && !Landing.under?(path, File.join(dot_git, "modules"))
      end

      # Every `.git` found below the starts.
      def search(starts)
        seen = 0
        found = []
        pending = starts.select { File.directory?(_1) }
        while seen <= @limit && (dir = pending.shift)
          children = Dir.children(dir)
          seen += children.size
          found.concat(children.select { _1 == DOT_GIT }.map { File.join(dir, _1) })
          pending.concat(children.map { File.join(dir, _1) }.select { real_directory?(_1) })
        end
        [found, seen <= @limit]
      rescue SystemCallError
        [[], false]
      end

      def real_directory?(path)
        File.lstat(path).directory? && File.basename(path) != DOT_GIT
      rescue SystemCallError
        false
      end

      def git_dir_of(path)
        return [path] if File.lstat(path).directory?

        [pointer_target(path)].compact
      rescue SystemCallError
        []
      end

      # A `.git` that is a file names its git dir, and one that is a link leads to it; git reads either, and cannot
      # use a link that leads nowhere.
      def pointer_target(path)
        if File.symlink?(path)
          real = File.realpath(path)
          real if File.directory?(real)
        elsif File.file?(path)
          Isolation::GitPointer.target(path)
        end
      rescue SystemCallError
        nil
      end

      def modules(gitdir)
        top = File.join(gitdir, "modules")
        return [] unless File.directory?(top) && !File.symlink?(top)

        Dir.glob(File.join(top, "**", "config")).map { File.dirname(_1) }
      end

      def configs_of(gitdir)
        own = CONFIGS.map { File.join(gitdir, _1) }
        common = GitLayout.real_common(gitdir)
        common ? own + CONFIGS.map { File.join(common, _1) } : own
      end

      # A config the arm did not know is the call's only if the call touched it: a repository the human had in a
      # directory no listing showed into is found by a search, and is theirs.
      def checked(path, before, forced, vet)
        reading = before.reading_of(path, id_of(path))
        trimmed(path, reading, forced, vet) if reading || forced || written_since?(path, before.at)
      end

      # Born, not changed: touching, chmodding or linking the human's file moves its ctime and none of that makes it
      # the call's, while a file the call wrote, or saved by renaming a new one over it, is born in the call. The skew
      # allows for file times lagging a local clock; a network filesystem's own clock is not allowed for.
      def written_since?(path, at) = exist?(path) && @birth.of(path) >= at

      # `bound` is false only for a git dir the call may write outside the checkout, which is audited as its own.
      def trimmed(path, before, forced, vet, bound: true)
        relative = path.delete_prefix("#{@root}/")
        return escaping(path, relative) if bound && !contained?(path)
        return unlinked(path, relative) if File.symlink?(path)

        config = Config.new(File.binread(path), held: forced ? [] : before&.signatures || [])
        removed = config.removed
        if removed.empty?
          vet.call(path)
          return
        end

        Finding.new(config: relative, keys: removed, done: rewritten(path, config.trimmed)).tap do |finding|
          vet.call(path) if finding.done
        end
      rescue SystemCallError
        Finding.new(config: relative, keys: ["a file that could not be read"], done: false)
      end

      # The write itself is where a file outside the checkout is kept from being rewritten, whoever asks for it.
      def contained?(path) = inside?(File.realpath(File.dirname(path)))

      def escaping(path, relative)
        Finding.new(config: relative, keys: [REACHED_KEY], done: false, outside: real(File.dirname(path)))
      end

      def unlinked(path, relative)
        File.unlink(path)
        Finding.new(config: relative, keys: [LINK], done: true)
      rescue SystemCallError
        Finding.new(config: relative, keys: [LINK], done: false)
      end

      def rewritten(path, text)
        AtomicFile.write(path, text, mode: File.stat(path).mode & 0o7777)
        true
      rescue SystemCallError
        false
      end
    end
  end
end
