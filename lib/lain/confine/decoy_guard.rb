# frozen_string_literal: true

require "digest"
require "pathname"
require "shellwords"

module Lain
  module Confine
    # Keeps a masked file's stand-in out of the repo. Inside a sandbox a mask
    # reads as an empty file or a `Decoys` decoy, and `git commit -a` or
    # `git add -f` would stage those bytes, where an unreadable mask once
    # failed the command. Two layers: the run's git gets a clean filter that
    # maps each tracked mask back to the blob it held, and after the run an
    # index entry holding a stand-in is put back or taken out, and a new
    # commit holding one is named. A `.gitattributes` the run writes can turn
    # the filter off, which is why the check after it exists. A stand-in holds
    # no secret, so this guards the repo's integrity, not a secret.
    #
    # Git names a path in bytes, so every path here is compared as binary.
    class DecoyGuard
      ATTRIBUTES = "/tmp/.lain-decoy-attributes"
      PAD = "\n"
      FILTER = "laindecoy"
      TIMEOUT = 10
      KEPT = 64
      # An attributes line splits on whitespace and reads glob characters, so any other path is written quoted.
      PLAIN = %r{\A[\w./@+-]+\z}n
      GLOB = /[*?\[\\]/n
      QUOTED = { '"' => '\\"', "\\" => "\\\\" }.freeze
      # The masks' own paths, never a glob that could reach further. A run can write the repository's config and
      # attributes, and the user's own config may name a filter that keeps what it cleans under .git, so the host's
      # git reads neither the user's nor the system's config, runs no hook a run may have written, and reads no
      # attributes but those of an empty tree.
      HOST = { "GIT_LITERAL_PATHSPECS" => "1", "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_NOSYSTEM" => "1" }.freeze
      PINS = [*Isolation::Checkout::FSMONITOR_OFF, *Isolation::SealedGit::HOOKS_OFF,
              "core.attributesFile=#{File::NULL}"].freeze
      # Given only to a git that writes the index, the one that reads files. A git older than 2.42 takes none and
      # is asked again without it: a filter the run's attributes name is then one the blanked drivers and the
      # missing user and system config leave undefined, so it runs nothing.
      EMPTY_TREE = { "sha1" => "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
                     "sha256" => "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321" }.freeze
      # The repository's own config is still read, so each filter it defines is blanked for a command that reads a file.
      DRIVER_KEYS = { "clean" => "", "smudge" => "", "process" => "", "required" => "false" }.freeze
      # The bytes an ANSI-C quoted word holds as themselves; every other is written `\xNN`.
      ANSI_C_PLAIN = ((32..126).to_a - ["'", "\\"].map(&:ord)).freeze
      # What moves when the index or HEAD does: git writes each by rename, so a new inode marks every write.
      STAMPED = %w[index HEAD logs/HEAD packed-refs].freeze
      ASKED = ["--show-toplevel", "--git-common-dir", "--show-object-format",
               *STAMPED.flat_map { ["--git-path", _1] }].freeze

      RESTORED = "lain put git's index entry for %<path>s back: an empty file or a decoy was staged there in " \
                 "place of the masked file."
      UNSTAGED = "lain took %<path>s back out of git's index: an empty file or a decoy was staged there in place " \
                 "of the masked file, which git did not track."
      UNDONE = "lain could not undo it when an empty file or a decoy was staged at %<path>s, so git's index " \
               "still holds it in place of the masked file; `%<command>s` undoes it."
      DECOY_COMMIT = "Commit %<commit>s holds the empty file or decoy this call read for %<path>s, not the masked " \
                     "file. Once git's index is put back, `git commit --amend --no-edit` repairs the commit when " \
                     "it is the last one; an earlier one needs a rebase."
      SWITCHED = "The switch from %<from>s to %<to>s changed %<path>s, which the sandbox shows as a decoy, so the " \
                 "file on disk still holds %<from>s's bytes; to finish it on the host, run: %<command>s"
      SWITCHED_HELD = "The switch from %<from>s to %<to>s changed %<path>s, which the sandbox shows as a decoy, so " \
                      "the file on disk still holds changes of its own that git never saw; lain offers no command, " \
                      "since checking it out would discard them."
      NO_ATTR_SOURCE = "its git takes no --attr-source, so the host's git read the run's attributes as it put the " \
                       "index back, with every filter blanked; git 2.42 or later takes it"
      FILLED = ->(template, **values) { format(template, **values) }
      private_constant :FILLED

      Settled = Data.define(:restored, :unstaged, :failed, :commits, :switched, :held, :unshielded) do
        def initialize(restored: [], unstaged: [], failed: [], commits: [], switched: [], held: [], unshielded: false)
          super
        end

        # @param phrase [#call] `(template, **values)`, how a sentence is filled
        # @return [Array<String>] a sentence for each repair, each path escaped
        def notes(phrase = FILLED) = [*repairs(phrase), *switches(phrase)]

        private

        def repairs(phrase)
          [*restored.map { phrase.call(RESTORED, path: Utf8.escaped(_1)) },
           *unstaged.map { phrase.call(UNSTAGED, path: Utf8.escaped(_1)) },
           *failed.map { |path, command| phrase.call(UNDONE, path: Utf8.escaped(path), command:) },
           *commits.map { |commit, path| phrase.call(DECOY_COMMIT, commit:, path: Utf8.escaped(path)) }]
        end

        def switches(phrase)
          finished = switched.map { |path, from, to, command| [SWITCHED, path, { from:, to:, command: }] }
          [*finished, *held.map { |path, from, to| [SWITCHED_HELD, path, { from:, to: }] }]
            .map { |template, path, values| phrase.call(template, path: Utf8.escaped(path), **values) }
        end
      end
      Entry = Data.define(:path, :mode, :blob, :bytes) do
        # @return [Boolean] whether git tracked the path before the run
        def tracked? = !blob.nil?
      end

      # What git says of a repository once: where its top is, which files move with its index and HEAD,
      # how it names an object, and the user's own attributes, which the run's attributes file replaces.
      Repo = Data.define(:top, :stamped, :common, :format, :attributes) do
        # @return [Array] a stamp per file that moves with the index or HEAD, the branch HEAD names included
        def stamps = [*stamped, branch].map { DecoyGuard.stamp(_1) }

        # @param bytes [String]
        # @return [String] the id git gives a blob of these bytes
        def blob_id(bytes)
          digest = format == "sha256" ? Digest::SHA256 : Digest::SHA1
          digest.hexdigest("blob #{bytes.bytesize}\0".b + bytes.b)
        end

        # @return [String, nil] the branch HEAD names, read off the file rather than asked of git
        def branch_name = branch&.delete_prefix(File.join(common, "refs/heads/"))

        private

        def branch
          head = stamped.fetch(STAMPED.index("HEAD"))
          ref = (File.binread(head) if File.file?(head)).to_s[/\Aref: (\S+)/, 1]
          File.join(common, ref) if ref
        end
      end

      # A lookup kept while a stamp holds: a repo's facts by root, and a listing by its index's stamps.
      class Memo
        def initialize
          @kept = {}
          @lock = Mutex.new
        end

        # @param key [Object]
        # @param stamp [Object] what must still hold for a kept value to answer
        # @yieldreturn [Object, nil] the value, kept unless nil
        # @return [Object, nil]
        def kept(key, stamp)
          held = @lock.synchronize { @kept[key] }
          return held.last if held&.first == stamp

          yield.tap { |value| store(key, stamp, value) unless value.nil? }
        end

        private

        def store(key, stamp, value)
          @lock.synchronize do
            @kept.clear if @kept.size >= KEPT
            @kept[key] = [stamp, value]
          end
        end
      end

      NO_REPO = :no_repo
      REPOS = Memo.new
      LISTINGS = Memo.new
      private_constant :NO_REPO, :REPOS, :LISTINGS

      # A decoy the size of its index entry sends git past the size check to the content, which the clean filter maps
      # back to the blob, so a tracked mask reads as unchanged. No byte of the blob is used; the length shows.
      #
      # @param root [String, nil] the project the call runs in
      # @param masks [Hash{String => String}] each masked path and the bytes the call reads there
      # @param sized [Boolean] whether each tracked mask's decoy is padded to its blob's size, which {#sized} answers
      # @return [DecoyGuard] holding HEAD, the index blobs of the masks git tracks, and the rest by path
      def self.before(root:, masks:, sized: false)
        under = inside(root, masks)
        return NONE if under.empty?

        repo = repo_at(root)
        return Absent.new(root, under) if repo == NO_REPO
        return NONE if repo.nil?

        stamps = repo.stamps
        entries, head = LISTINGS.kept([repo.top, under, sized], stamps) { listed(repo, under, sized:) }
        entries ? new(repo, entries, head:, stamps:) : NONE
      end

      # @param root [String]
      # @return [Array, Symbol] what moves with the index and HEAD of the repository holding the root, :none outside one
      def self.stamps(root) = repo_at(root).then { _1.is_a?(Repo) ? _1.stamps : :none }

      def self.repo_at(root)
        gits = dot_gits(root.b)
        REPOS.kept(root.b, gits) { located(Isolation::WalkedCheckout.of(root)) || (NO_REPO if gits.none?) }
      end

      # A guard over masks a run made a repository around: each is listed as git did not track it, and the
      # stand-in a commit took in is named.
      #
      # @param root [String]
      # @param masks [Hash{String => String}] as {.before} was given them
      # @return [DecoyGuard] NONE when no repository holds the root
      def self.made(root:, masks:)
        repo = located(Isolation::WalkedCheckout.of(root)) or return NONE
        entries = inside(root, masks).sort.map do |path, bytes|
          Entry.new(path: path.delete_prefix("#{repo.top}/"), mode: nil, blob: nil, bytes:)
        end
        new(repo, entries, head: nil)
      end

      # Every blob the index holds under the root now, which {#pristine} later judges a file's bytes against.
      # Every path is taken, since which are secret is not known yet.
      #
      # @param root [String]
      # @return [Hash{String => String}] each tracked file's absolute path, binary, and its blob; none outside a repo
      def self.recorded(root:)
        repo = located(checkout = Isolation::WalkedCheckout.of(root)) or return {}
        listing = git(checkout, "ls-files", "-s", "-z", "--full-name").to_s
        listing.split("\0").each_with_object({}) do |line, blobs|
          _mode, blob, stage, path = line.split(/[ \t]/, 4)
          blobs[File.join(repo.top, path).b] = blob if stage == "0"
        end
      end

      # A root with no `.git` at it or above it stays no repository until one appears. A failure while one
      # stands is never kept, since it would leave the root unguarded for the life of the process.
      #
      # @param root [String] binary
      # @return [Array<Integer, nil>] the inode of each `.git` from the root up, nil where there is none
      def self.dot_gits(root) = Pathname(root).ascend.map { DecoyGuard.stamp(File.join(_1, ".git"))&.first }

      # A file's identity and times, nil when it is not there.
      #
      # @param path [String, nil]
      # @return [Array, nil]
      def self.stamp(path)
        stat = File.stat(path) if path
        stat && [stat.ino, stat.size, stat.mtime.to_r, stat.ctime.to_r]
      rescue SystemCallError
        nil
      end

      # One git command over a checkout. The run may have written the repository's config, so no fsmonitor
      # it names runs.
      #
      # @param checkout [Isolation::Checkout]
      # @param args [Array<String>] the subcommand and its own arguments
      # @param input [String, nil] stdin
      # @param object_format [String, nil] the repository's, which names the empty tree its attributes come from
      # @param env [Hash{String => String, nil}] laid over {HOST}
      # @param without [#call, nil] told when git took no `--attr-source` and was asked again without it
      # @return [String, nil] stdout as binary, nil when git failed
      def self.git(checkout, *args, input: nil, object_format: nil, env: {}, without: nil)
        argv = object_format ? ["--attr-source=#{EMPTY_TREE.fetch(object_format)}", *args] : args
        shell = checkout.run(*argv, env: HOST.merge(env), timeout: TIMEOUT, input:, pins: PINS)
        return shell.stdout.b if Shell::Out.ok?(shell)

        git(checkout, *args, input:, env:).tap { without&.call } if object_format && unsupported?(shell)
      rescue Shell::Out::Timeout, SystemCallError
        nil
      end

      def self.unsupported?(shell) = shell.stderr.to_s.match?(/unknown option.*--attr-source/)

      def self.inside(root, masks)
        return {} unless root

        masks.to_h { |path, bytes| [path.b, bytes] }.select { |path, _| path != root.b && Landing.under?(path, root.b) }
      end

      def self.located(checkout)
        lines = git(checkout, "rev-parse", *ASKED)&.split("\n") or return
        top, common, format, *stamped = lines
        expand = ->(path) { File.expand_path(path, checkout.dir.b) }
        Repo.new(top: expand.call(top), common: expand.call(common), format:, stamped: stamped.map(&expand),
                 attributes: user_attributes(checkout))
      end

      # Only the user's own config is asked, since the run can write the repository's to name any file on the host.
      def self.user_attributes(checkout)
        global = { "GIT_CONFIG_GLOBAL" => ENV.fetch("GIT_CONFIG_GLOBAL", nil) }
        named = git(checkout, "config", "--global", "--includes", "--path", "--get", "core.attributesFile",
                    env: global).to_s.chomp
        path = named.empty? ? xdg_attributes : named
        File.file?(path) ? File.binread(path) : ""
      rescue SystemCallError
        ""
      end

      def self.xdg_attributes
        config = ENV.fetch("XDG_CONFIG_HOME", "")
        File.join(config.empty? ? File.join(Dir.home, ".config") : config, "git", "attributes")
      end

      def self.listed(repo, masks, sized: false)
        checkout = Isolation::WalkedCheckout.of(repo.top)
        listing = git(checkout, "ls-files", "-s", "-z", "--", *masks.keys) or return
        tracked = listing.split("\0").to_h { |line| line.split(/[ \t]/, 4).then { [_1.last, _1] } }
        sizes = sized ? sizes(checkout, masks.keys) : {}
        entries = masks.sort.filter_map { |path, bytes| entry(repo, tracked, sizes, path, bytes) }
        [entries, git(checkout, "rev-parse", "-q", "--verify", "HEAD")&.chomp]
      end

      def self.entry(repo, tracked, sizes, path, bytes)
        relative = path.delete_prefix("#{repo.top}/")
        mode, blob, stage = tracked[relative]
        return if stage && stage != "0"

        Entry.new(path: relative, mode:, blob:, bytes: blob ? padded(path, bytes, sizes[relative]) : bytes)
      end

      def self.sizes(checkout, paths)
        listing = git(checkout, "ls-files", "-z", "--format=%(objectsize)%x09%(path)", "--", *paths).to_s
        listing.split("\0").to_h { |line| line.split("\t", 2).then { [_1.last, Integer(_1.first, exception: false)] } }
      end

      # A sealed credentials decoy is left as it is, since padding would break the seal that lets an app boot.
      def self.padded(path, bytes, size)
        return bytes if size.nil? || bytes.bytesize >= size || Decoys::CREDENTIALS.match?(path)

        (bytes.b + (PAD * (size - bytes.bytesize))).freeze
      end
      private_class_method :repo_at, :unsupported?, :inside, :located, :user_attributes, :xdg_attributes, :listed,
                           :entry, :sizes, :padded

      # @param repo [Repo, nil]
      # @param entries [Array<Entry>]
      # @param head [String, nil]
      # @param stamps [Array, nil] the repo's stamps when the entries were listed
      def initialize(repo, entries, head:, stamps: nil)
        @repo = repo
        @entries = entries
        @head = head
        @stamps = stamps
        @checkout = Isolation::WalkedCheckout.of(repo.top) if repo
        @from = repo&.branch_name
      end

      NONE = new(nil, [], head: nil)

      # Masks under a root no repository held as the run was armed. Nothing is handed the run, and a repository
      # that appeared while it ran is guarded at the settle, as though git had tracked none of them.
      class Absent
        # @param root [String]
        # @param masks [Hash{String => String}] the masks under the root
        def initialize(root, masks)
          @root = root
          @masks = masks
        end

        # @return [Hash] nothing, as {DecoyGuard#binds} for a guard with no tracked mask
        def binds = {}

        # @return [Hash] nothing, as {DecoyGuard#env} for a guard with no tracked mask
        def env = {}

        # @param masks [Hash{String => String}]
        # @return [Hash{String => String}] the masks as given, since nothing was tracked to pad them to
        def sized(masks) = masks

        # @param _recorded [Hash]
        # @return [Array] none, since nothing was tracked
        def pristine(_recorded) = []

        # @param _paths [Array<String>]
        # @return [Absent] itself
        def without(_paths) = self

        # @return [Settled] what {DecoyGuard#settle} repaired in a repository the run made, or nothing
        def settle
          return Settled.new if DecoyGuard.dot_gits(@root.b).none?

          DecoyGuard.made(root: @root, masks: @masks).settle
        end
      end

      # @return [Hash{String => String}] the attributes file to bind into the run, at {ATTRIBUTES}
      def binds
        return {} if filterable.empty?

        lines = filterable.map { |entry, index| "#{pattern(entry.path)} filter=#{FILTER}#{index} -diff\n".b }
        { ATTRIBUTES => [@repo.attributes, *lines].join }
      end

      # @param masks [Hash{String => String}] as {.before} was given them
      # @return [Hash{String => String}] each path's bytes as the call reads them, a tracked one's padded when sized
      def sized(masks)
        held = @entries.to_h { [File.join(@repo.top, _1.path).b, _1.bytes] }
        masks.to_h { |path, bytes| [path, held.fetch(path.b, bytes)] }
      end

      # A tracked mask the work tree holds as the blob recorded for it hides nothing `git show` does not print, and a
      # project's committed test keys have to read as themselves, so a caller leaves these undecoyed. The blob is the
      # one {.recorded} saw before any run, since a run that stages a guess would otherwise learn it was right.
      #
      # @param recorded [Hash{String => String}] as {.recorded} answers
      # @return [Array<String>] each such mask's absolute path
      def pristine(recorded)
        @entries.map { File.join(@repo.top, _1.path) }
                .select { |path| (blob = recorded[path.b]) && @repo.blob_id(read(path)) == blob }
      end

      # @param paths [Array<String>] absolute, as {#pristine} names them
      # @return [DecoyGuard] guarding every mask but those
      def without(paths)
        left = paths.to_set(&:b)
        kept = @entries.reject { left.include?(File.join(@repo.top, _1.path).b) }
        kept.size == @entries.size ? self : self.class.new(@repo, kept, head: @head, stamps: @stamps)
      end

      # @return [Hash{String => String}] git config for the run, through the environment
      def env
        return {} if filterable.empty?

        cleans = tracked.each_with_index.map { |entry, index| clean(entry, index) }
        config_env([["core.attributesFile", ATTRIBUTES], *cleans])
      end

      # Nothing runs unless the index or HEAD moved. When one did, every tracked mask git still holds whole
      # is written back too, which clears the size and times the run's git recorded off the stand-in: left,
      # they make the host's `git status` call the file changed and refuse a rebase.
      #
      # @return [Settled] what was put back, what was taken out, what git refused with the command that
      #   undoes it, and each new commit holding a stand-in with its path
      def settle
        return Settled.new if @entries.empty? || @repo.stamps == @stamps

        staged = blobs
        decoys = @entries.map { @repo.blob_id(_1.bytes) }
        back, out = stand_ins(staged, decoys).partition(&:tracked?)
        whole = tracked.select { staged[_1.path] == [_1.mode, _1.blob] }
        settled(back:, out:, decoys:, restored: back_in_index?(back + whole) ? back : [],
                unstaged: out_of_index?(out) ? out : [])
      end

      private

      def stand_ins(staged, decoys)
        @entries.select { |entry| staged[entry.path]&.last.then { _1 != entry.blob && decoys.include?(_1) } }
      end

      def settled(back:, out:, decoys:, restored:, unstaged:)
        failed = undos(back - restored, "update-index", "--cacheinfo") { cacheinfo(_1) } +
                 undos(out - unstaged, "rm", "--cached", "-f", "--", &:path)
        now = head
        Settled.new(restored: names(restored), unstaged: names(unstaged), failed:, unshielded: @unshielded == true,
                    **(now == @head ? {} : moved(now, decoys)))
      end

      def names(entries) = entries.map { shown(_1.path) }

      # A file whose bytes were not the blob before the call held changes of its own, which a checkout of it
      # on the host would discard, so it is named with no command.
      def moved(now, decoys)
        to = @repo.branch_name || now
        commits = commits(decoys)
        switched, held = left_behind(now, decoys, commits.map(&:last)).partition do |entry|
          @repo.blob_id(host_bytes(entry)) == entry.blob
        end
        { commits:, switched: switched.map { [shown(_1.path), from, to, finish(_1, to)] },
          held: held.map { [shown(_1.path), from, to] } }
      end

      # Each tracked mask whose blob the move changed while the file kept other bytes, since a decoy stood
      # over it; a commit leaves the blob as it was, so only a switch, reset or rebase is named.
      def left_behind(now, decoys, committed)
        tracked.select do |entry|
          blob = git("rev-parse", "-q", "--verify", "#{now}:#{entry.path}")&.chomp
          blob && blob != entry.blob && !decoys.include?(blob) && !committed.include?(shown(entry.path)) &&
            @repo.blob_id(host_bytes(entry)) != blob
        end
      end

      def from = @from || @head.to_s

      def host_bytes(entry) = read(File.join(@repo.top, entry.path))

      def read(path) = File.file?(path) ? File.binread(path) : ""

      def finish(entry, to) = "git -C #{[@repo.top, "checkout", to, "--", entry.path].map { pasteable(_1) }.join(" ")}"

      # Pasted into a shell from wherever the human stands, so it names the repo and quotes every word.
      def undos(entries, *argv)
        entries.map do |entry|
          words = [@repo.top, *argv, yield(entry)].map { pasteable(_1) }
          [shown(entry.path), "git -C #{words.join(" ")}"]
        end
      end

      # A control byte would reach the human's terminal raw, and invalid UTF-8 cannot sit in a note, so such a
      # word becomes an ANSI-C `$'...'` word, which bash and zsh both read.
      def pasteable(word)
        text = shown(word)
        return Shellwords.escape(text) if text.valid_encoding? && !text.match?(/[[:cntrl:]]/)

        "$'#{word.b.each_byte.map { ansi_c(_1) }.join}'"
      end

      def ansi_c(byte) = ANSI_C_PLAIN.include?(byte) ? byte.chr : format("\\x%02x", byte)

      def shown(path) = path.dup.force_encoding(Encoding::UTF_8)

      def tracked = @entries.select(&:tracked?)

      def clean(entry, index) = ["filter.#{FILTER}#{index}.clean", "git cat-file blob #{entry.blob}"]

      def filterable = tracked.each_with_index.to_a

      # Quoted in C's style, as git reads a pattern that starts with a quote, each glob character escaped first.
      def pattern(path)
        return "/#{path}" if PLAIN.match?(path)

        literal = "/#{path}".b.gsub(GLOB) { "\\#{_1}" }
        quoted = literal.each_byte.map { |byte| quoted_byte(byte) }.join
        "\"#{quoted}\""
      end

      def quoted_byte(byte)
        char = byte.chr
        return QUOTED.fetch(char, char) if byte.between?(32, 126)

        format("\\%03o", byte)
      end

      def git(*, input: nil) = self.class.git(@checkout, *, input:, env: unfiltered, **shield)
      def shield = { object_format: (@repo.format unless @unshielded), without: -> { @unshielded = true } }

      def head = git("rev-parse", "-q", "--verify", "HEAD")&.chomp

      # @return [Hash{String => Array(String, String)}] each staged path's mode and blob
      def blobs
        git("ls-files", "-s", "-z", "--", *@entries.map(&:path)).to_s.split("\0").to_h do |line|
          mode, blob, _stage, path = line.split(/[ \t]/, 4)
          [path, [mode, blob]]
        end
      end

      def cacheinfo(entry) = "#{entry.mode},#{entry.blob},#{entry.path}"

      # An entry written by `--cacheinfo` has no size or times, so plumbing such as `diff-files` calls it
      # changed until the refresh reads them back off the file.
      def back_in_index?(entries)
        return true if entries.empty?
        return false unless git("update-index", *entries.flat_map { ["--cacheinfo", cacheinfo(_1)] })

        git("add", "--refresh", "--", *entries.map(&:path))
        true
      end

      # A write of the index reads back any entry it finds racily clean, so every filter the repository's config
      # defines is blanked for each git here. Its first is asked after the run, when the config stands as it left it.
      def unfiltered
        @unfiltered ||= begin
          listed = self.class.git(@checkout, "config", "-z", "--name-only", "--get-regexp", "^filter\\.",
                                  **shield)
          drivers = listed.to_s.split("\0").map { _1.sub(/\.[^.]*\z/, "") }.uniq
          config_env(drivers.product(DRIVER_KEYS.to_a).map { |driver, (key, value)| ["#{driver}.#{key}", value] })
        end
      end

      def config_env(config)
        pairs = config.each_with_index.flat_map do |(key, value), index|
          [["GIT_CONFIG_KEY_#{index}", key], ["GIT_CONFIG_VALUE_#{index}", value]]
        end
        { "GIT_CONFIG_COUNT" => config.size.to_s, **pairs.to_h }
      end

      # `-f`, since the stand-in staged differs from both the file and HEAD, which git's own check refuses.
      def out_of_index?(entries) = entries.empty? || !git("rm", "--cached", "-f", "-q", "--", *entries.map(&:path)).nil?

      # Each commit since HEAD that changed a mask's path to a stand-in, newest first.
      def commits(decoys)
        range = @head ? "#{@head}..HEAD" : "HEAD"
        paths = @entries.map(&:path)
        logged = git("log", "-z", "--format=%H", "--raw", "--no-renames", "--no-abbrev", range, "--", *paths).to_s
        recorded = @entries.to_h { [_1.path, _1.blob] }
        logged.scan(/(\h{40,64})\0\n?((?::[^\0]*\0[^\0]*\0)*)/n).flat_map do |commit, raw|
          raw.scan(/:\S+ \S+ \h+ (\h+) \S+\0([^\0]*)\0/n)
             .select { |blob, path| decoys.include?(blob) && blob != recorded[path] }
             .map { |_, path| [commit, shown(path)] }
        end
      end
    end
  end
end
