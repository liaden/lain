# frozen_string_literal: true

require "digest"

module Lain
  class Sensitivity
    # The values a project's sensitive paths hold where no file read sees
    # them: in git history and in ignored files. A command can print either
    # (`git show HEAD~1:.env`), and a value no detector shapes would reach the
    # model whole. Held in memory only, because a value written down is the
    # leak this masks. Which blobs were sensitive is kept across launches by
    # {Pointers}, as ids only.
    #
    # Read once per ref set, fingerprinted off the disk so an unmoved one costs
    # no git child. A failed listing waits for the next ref move rather than
    # costing every read its timeout. Files on disk are listed with the
    # history, so one created after the last ref move is not seen until the
    # next; one already listed is re-read on every ask.
    class HistoryLiterals
      # Seconds each of ls-files, rev-list and the public search may take: the
      # same bound MaskList gives the same listing.
      TIMEOUT = 10
      # A sensitive directory can hold a dump; a credential file is small.
      LARGEST = 64 * 1024
      ASSIGNED = /^[ \t]*(?:export[ \t]+)?["']?([\w.-]+)["']?[ \t]*[=:][ \t]*(.*?)[ \t]*,?[ \t\r]*$/
      QUOTED = /\A(["'])(.*)\1\z/m
      # The patterns arrive on stdin, so no value is written to disk. `-w`
      # frees a value only where it stands whole, never inside a longer token.
      # `-I` skips binary files and `:/` searches the whole tree from any root.
      PUBLIC = %w[grep -F -w -I -z -o --full-name -f -].freeze
      # Each change's path and new blob, with no rename pairing and no signature a config may turn on.
      LOG = %w[log --raw --no-abbrev -m --root --no-renames --no-show-signature -z --format= --stdin].freeze
      CHANGE = /:\d+ \d+ \h+ (\h+) [A-Z]\d*\0([^\0]*)\0/n
      ABSENT = /\A0+\z/
      PROMISOR = '^(extensions\.partialclone|remote\..*\.promisor)$'

      # Both sets from one read, for a caller that needs the two together.
      #
      # @!attribute [r] known
      #   @return [Array<String>] as {HistoryLiterals#to_a}
      # @!attribute [r] refusable
      #   @return [Array<String>] as {HistoryLiterals#refusable}
      Split = Data.define(:known, :refusable) do
        def initialize(known:, refusable:)
          super(known: Ractor.make_shareable(known.map(&:-@)), refusable: Ractor.make_shareable(refusable.map(&:-@)))
        end
      end

      # What the values are read from, for a caller that keeps a set built
      # from them. The leaves stand in as a digest, so no value is handed out.
      #
      # @!attribute [r] files
      #   @return [Fingerprint] the refs and the sensitive files on disk
      # @!attribute [r] credentials
      #   @return [String] a digest of what the credentials decrypt to
      Stamps = Data.define(:files, :credentials) do
        # @param leaves [Array<String>] binary
        # @return [String]
        def self.digest(leaves) = Digest::SHA256.digest(leaves.map { [_1.bytesize].pack("N") + _1 }.join)

        # @param earlier [Stamps, nil]
        # @return [Boolean] whether nothing moved since the earlier take, and it could tell
        def unchanged_since?(earlier)
          !earlier.nil? && credentials == earlier.credentials && files.unchanged_since?(earlier.files)
        end
      end

      # The history of a run with no project behind it.
      module Null
        # @return [self]
        def self.prime = self

        # @return [Stamps] the same value on every take
        def self.stamps = Stamps.new(files: Fingerprint::NONE, credentials: Stamps.digest([]))

        # @return [Array<String>] none
        def self.to_a = [].freeze

        # @return [Array<String>] none
        def self.refusable = [].freeze

        # @return [Split] empty
        def self.split = Split.new(known: [], refusable: [])
      end

      # @param root [String] the project root
      # @param policy [Sensitivity::Policy] what decides a path is sensitive
      # @param shell [#call] `(*argv, **opts) -> Shell::Out`
      # @param clock [#call] the monotonic source each git child's timeout reads
      # @param wall [#call] the wall time a ref fingerprint is taken at, for its racy window
      # @param report [#call] receives why an encrypted credentials file added nothing
      # @param paths [Paths, nil] whose state home keeps which blobs a scan found sensitive; nil keeps none
      def initialize(root:, policy:, shell: Shell::Out.public_method(:new), clock: RunClock::MONOTONIC,
                     wall: Time.method(:now), report: ->(_reason) {}, paths: nil)
        # Bytes, as git lists a name, so a name and the root always join.
        @root = root.b
        @policy = policy
        @shell_out = ->(*argv, **opts) { shell.call(*argv, clock:, **opts) }
        @git = Isolation::WalkedCheckout.of(root, shell_out_factory: @shell_out)
        @lock = Mutex.new
        @wall = wall
        @fingerprint = Fingerprint::NONE
        @taken = Fingerprint::NONE
        @sensitive = {}
        @blobs = {}
        @start = UNREAD
        @state = State.new(history: {}.freeze, on_disk: [].freeze, public: Set[].freeze)
        @priming = nil
        @credentials = RailsCredentials.new(root:, report:)
        @pointers = paths ? Pointers.at(paths, root) : Pointers::None
      end

      # Starts the first enumeration off the caller's thread; {#to_a} joins it.
      #
      # @return [self]
      def prime
        @priming ||= Thread.new { @lock.synchronize { refresh } }.tap { _1.report_on_exception = false }
        self
      end

      # @return [Array<String>] frozen, each at least {Literals::FLOOR} bytes
      def to_a = split.known

      # The narrower set a value is refused from leaving the machine on: one
      # assigned to a secret-named key, or one the region detector or the
      # entropy test accepts. The rest is ordinary config as often as not.
      #
      # @return [Array<String>] frozen, a subset of {#to_a}
      def refusable = split.refusable

      # @return [Split] {#to_a} and {#refusable} from one read
      def split
        values = known
        Split.new(known: values.keys, refusable: values.select { |_, refusable| refusable }.keys)
      end

      # Taken after a refresh, so they cover the files a read now lists.
      #
      # @return [Stamps]
      def stamps
        join_priming
        @lock.synchronize do
          disk = refresh.on_disk
          Stamps.new(files: @taken.including(disk), credentials: Stamps.digest(@credentials.leaves))
        end
      end

      private

      State = Data.define(:history, :on_disk, :public)
      private_constant :State

      # Where a history walk starts: nil commits when they are unknown, and then nothing is kept.
      Tips = Data.define(:commits, :shallow) do
        # @param sensitive [Hash{String => Array<String>}]
        # @return [Pointers::History]
        def history(sensitive) = Pointers::History.new(tips: commits, shallow:, sensitive:)
      end
      UNKNOWN_TIPS = Tips.new(commits: nil, shallow: nil)
      private_constant :Tips, :UNKNOWN_TIPS

      UNREAD = Object.new.freeze
      private_constant :UNREAD

      def known
        join_priming
        state, decrypted = @lock.synchronize { [refresh, @credentials.leaves.to_h { [_1, true] }] }
        Values.merged(state.history, Values.in_files(state.on_disk), decrypted).except(*state.public)
      end

      def join_priming
        priming = @priming
        @priming = nil
        priming&.value
      end

      # The starting commit is read first, so a refresh that raises cannot
      # leave it to be read after a commit the session made.
      def refresh
        start = starting_commit
        repository = (@repository ||= Repository.at(@git, @root))
        fingerprint = @taken = repository.fingerprint(now: @wall.call)
        return @state if fingerprint.unchanged_since?(@fingerprint)

        held, disk = scanned(repository)
        public = tracked_publicly(repository, held.keys + Values.in_files(disk).keys, start)
        @state = State.new(history: held, on_disk: disk, public:)
        # Last, so a read that raised is retried rather than answered from a stale state.
        @fingerprint = fingerprint
        @state
      end

      # A value a non-sensitive file tracked at the session's starting commit
      # also holds is public, and masking it hides nothing. Only that commit
      # counts, so a commit made in the session cannot launder a history
      # secret. A failed search leaves every value masked.
      def tracked_publicly(repository, values, start)
        return Set[].freeze if values.empty? || start.nil?

        shell = @git.run(*PUBLIC, start, "--", ":/", timeout: TIMEOUT, input: "#{values.uniq.join("\n")}\n")
        Shell::Out.ok?(shell) ? published(repository, shell.stdout.b, start) : Set[].freeze
      rescue Shell::Out::Timeout, SystemCallError
        Set[].freeze
      end

      # Read once, at the top of the first refresh, which {#prime} runs as the board is built.
      def starting_commit
        return @start unless @start.equal?(UNREAD)

        @start = run("rev-parse", "--verify", "--quiet", "HEAD^{commit}")&.strip&.then { _1.empty? ? nil : _1 }
      end

      def published(repository, matches, start)
        matches.split("\n").filter_map do |match|
          path, value = match.split("\0", 2)
          value unless sensitive?(File.join(repository.top, path.delete_prefix("#{start}:")))
        end.to_set.freeze
      end

      # A half git did not answer keeps what the last refresh found.
      def scanned(repository)
        kept = @pointers.read(@policy)
        found = history(repository, kept.history)
        on_disk_answer = on_disk(kept.disk)
        remember(kept, found, on_disk_answer)
        [found ? values_of(found.blobs).freeze : @state.history,
         on_disk_answer ? on_disk_answer.sensitive.map { File.join(@root, _1) }.freeze : @state.on_disk]
      end

      # A walk whose tips are unknown is not kept, since the next launch could not tell what it covered.
      def remember(kept, found, on_disk_answer)
        now = Pointers::Kept.new(history: found&.tips ? found : kept.history, disk: on_disk_answer || kept.disk)
        @pointers.write(@policy, now) unless now.history.equal?(kept.history) && now.disk.equal?(kept.disk)
      end

      # The tips are read before the walk, so a commit landing between them is walked again next time
      # rather than missed.
      def history(repository, kept_history)
        tips = tips_now(repository)
        since(repository, tips && kept_history, tips) || everything(repository, tips)
      end

      # nil when the history can grow where no tip shows it, or git did not answer: a ref naming a
      # tree, whose paths no commit walk reaches, and a promisor remote, which fetches old blobs later.
      def tips_now(repository)
        refs = run("for-each-ref", "--format=%(objecttype) %(*objecttype)")
        commits = run("log", "--no-walk=unsorted", "--format=%H", "--all", "--reflog")
        shallow = repository.shallow
        return if refs.nil? || commits.nil? || shallow.nil? || refs.split.include?("tree") || promisor?

        Tips.new(commits: commits.split.uniq.sort, shallow:)
      end

      # Only a clean "no such key" vouches for a whole repository; any other answer is taken as a promisor.
      def promisor?
        shell = @git.run("config", "--get-regexp", PROMISOR, timeout: TIMEOUT)
        !(shell.exitstatus.eql?(1) && shell.stderr.empty?)
      rescue Shell::Out::Timeout, SystemCallError
        true
      end

      # Every path and blob the new commits change, not the objects they reach: a blob an old tip
      # already reached, copied or renamed into a sensitive path, keeps its old id. A tip git no
      # longer has fails the log, and the caller then walks everything. A deepened shallow clone
      # grew behind its tips, which only a walk of everything finds.
      def since(repository, kept_history, tips)
        return if kept_history.nil? || kept_history.shallow != tips.shallow
        return kept_history if kept_history.tips == tips.commits

        changes = run(*LOG, input: "#{[*tips.commits, *kept_history.tips.map { "^#{_1}" }].join("\n")}\n")
        changes && tips.history(merged(kept_history.sensitive, changed(repository, changes)))
      end

      def merged(sensitive, found) = sensitive.merge(found) { |_, was, now| was | now }

      # `--reflog`, so a commit amended away still answers for what it held. A partial clone's unfetched
      # blob is skipped rather than failing the listing, since no git lain runs may fetch it.
      def everything(repository, tips)
        objects = run("rev-list", "--objects", "--all", "--reflog", "--missing=allow-any")
        objects && (tips || UNKNOWN_TIPS).history(sensitive_objects(repository, objects))
      end

      def on_disk(kept)
        names = Confine::MaskList::Listing.of(@root, @shell_out)
        names && classified(names, kept || Pointers::Disk.new(sensitive: [], ordinary: []))
      end

      # A name kept from an earlier listing keeps its answer, since classifying is pure in the path and
      # the policy the file was written under.
      def classified(names, kept)
        remembered = kept.ordinary.to_h { [_1, false] }.merge(kept.sensitive.to_h { [_1, true] })
        answers = names.to_h { |name| [name, remembered.fetch(name) { sensitive?(File.join(@root, name)) }] }
        return kept if answers == remembered

        sensitive, ordinary = answers.keys.partition { answers[_1] }
        Pointers::Disk.new(sensitive:, ordinary:)
      end

      def sensitive_objects(repository, objects)
        pairs = objects.each_line.filter_map do |line|
          sha, path = line.chomp.split(" ", 2)
          [path, sha] if path
        end
        sensitive_blobs(repository, pairs)
      end

      def changed(repository, raw)
        pairs = raw.scan(CHANGE).map(&:reverse).reject { |_, sha| ABSENT.match?(sha) }
        sensitive_blobs(repository, pairs)
      end

      def sensitive_blobs(repository, pairs)
        pairs.select { |path, _| sensitive?(File.join(repository.top, path)) }
             .group_by(&:first).transform_values { |found| found.map(&:last).uniq }
      end

      def values_of(shas)
        read(shas.reject { @blobs.key?(_1) })
        Values.merged(*shas.map { @blobs.fetch(_1, {}) })
      end

      def sensitive?(path)
        @sensitive.fetch(path) { @sensitive[path] = !@policy.classify(Policy.text_of(path)).ordinary? }
      end

      def read(shas)
        small = blobs_of(shas)
        return if small.empty?

        Batch.each(run("cat-file", "--batch", input: "#{small.join("\n")}\n").to_s) do |sha, bytes|
          @blobs[sha] = Values.of(bytes)
        end
      end

      def blobs_of(shas)
        return [] if shas.empty?

        checked = run("cat-file", "--batch-check", input: "#{shas.join("\n")}\n").to_s
        checked.each_line.filter_map do |line|
          sha, type, size = line.split
          sha if type == "blob" && size.to_i <= LARGEST
        end
      end

      def run(*, input: nil)
        shell = @git.run(*, timeout: TIMEOUT, input:)
        Shell::Out.ok?(shell) ? shell.stdout.b : nil
      rescue Shell::Out::Timeout, SystemCallError
        nil
      end

      # What one sensitive file's bytes yield to mask.
      module Values
        module_function

        # @param paths [Array<String>] absolute
        # @return [Hash{String=>Boolean}] as {.of}
        def in_files(paths) = merged(*paths.map { of(contents(_1)) })

        # Each assignment's value, or a file's lone line when it assigns
        # nothing, and every region the detector finds, each with whether it
        # is refusable (see {HistoryLiterals#refusable}).
        #
        # @param bytes [String]
        # @return [Hash{String=>Boolean}] binary keys, each at least {Literals::FLOOR} bytes
        def of(bytes)
          bytes = bytes.b
          pairs = assigned(bytes).then { _1.empty? ? lone(bytes).map { |line| [nil, line] } : _1 }
          found = pairs.map { |name, value| [value, refusable?(name, value)] }
          found += Regions.detect(bytes).map { [_1.bytes, true] }
          merged(*found.select { |value, _| value.bytesize >= Literals::FLOOR }.map { |value, flag| { value => flag } })
        end

        # A value seen twice is refusable if either sighting is.
        #
        # @param sets [Array<Hash{String=>Boolean}>]
        # @return [Hash{String=>Boolean}]
        def merged(*sets) = sets.each_with_object({}) { |set, all| all.merge!(set) { |_, was, now| was || now } }

        def refusable?(name, value)
          (!name.nil? && Regions::SECRET_NAMING.match?(name)) || Regions.detect(value).any? ||
            RustShapes.decider.high?(value)
        end

        def lone(bytes) = bytes.lines.map(&:strip).reject(&:empty?).then { _1.one? ? _1 : [] }

        def assigned(bytes) = bytes.scan(ASSIGNED).map { |name, value| [name, value.sub(QUOTED, '\2')] }

        def contents(path)
          File.size(path) <= LARGEST ? File.binread(path) : ""
        rescue SystemCallError
          ""
        end
      end
      private_constant :Values

      # `git cat-file --batch` output: a `<sha> <type> <size>` header, then
      # exactly that many bytes, then a newline.
      module Batch
        # @param output [String] binary
        # @yieldparam sha [String]
        # @yieldparam bytes [String]
        def self.each(output)
          offset = 0
          while (header_end = output.index("\n", offset))
            sha, _type, size = output.byteslice(offset...header_end).split
            yield sha, output.byteslice(header_end + 1, size.to_i)
            offset = header_end + 1 + size.to_i + 1
          end
        end
      end
      private_constant :Batch

      # The stat stamps of a set of paths, taken without reading one. A ref
      # update is a rename over the old file, so its inode moves; an added or
      # removed ref moves its directory. A stamp within a tick of the take
      # cannot tell a change later in the same tick, the racy window of git's
      # index, so a take that close to a change vouches for nothing.
      class Fingerprint
        # A whole-second filesystem stamps no nanoseconds; a kernel without
        # fine-grained timestamps stamps by clock tick, at most 10 ms.
        COARSE_TICK = 2.0
        FINE_TICK = 0.01

        Stamp = Data.define(:mtime, :ctime, :ino, :size)

        # @param paths [Enumerable<String>] absolute, files or directories
        # @param now [Time] taken before any path is stamped
        # @return [Fingerprint]
        def self.take(paths, now: Time.now)
          new(now, paths.to_h { [_1, stamp(_1)] })
        end

        def self.stamp(path)
          found = File.stat(path)
          Stamp.new(found.mtime.dup.freeze, found.ctime.dup.freeze, found.ino, found.size)
        rescue SystemCallError
          nil
        end
        private_class_method :stamp

        # @param taken_at [Time] taken before any path is stamped
        # @param by_path [Hash{String => Stamp, nil}]
        def initialize(taken_at, by_path)
          @taken_at = taken_at.dup.freeze
          @by_path = by_path.freeze
          freeze
        end

        # Stamped after this take's own paths, so its time still comes before every stamp.
        #
        # @param paths [Enumerable<String>] absolute
        # @return [Fingerprint] this take's paths and these, at this take's time
        def including(paths) = self.class.new(@taken_at, @by_path.merge(self.class.take(paths, now: @taken_at).by_path))

        # Only the earlier take's racy window counts, so the argument order matters.
        #
        # @param earlier [Fingerprint, nil]
        # @return [Boolean] whether no path moved since the earlier take, and it could tell
        def unchanged_since?(earlier) = !earlier.nil? && earlier.vouches_for?(@by_path)

        # @param by_path [Hash{String => Stamp, nil}]
        # @return [Boolean]
        def vouches_for?(by_path) = @by_path == by_path && @by_path.each_value.none? { racy?(_1) }

        # The same value a reader that has taken nothing holds, so a directory
        # that is no repository is never enumerated.
        NONE = new(Time.at(0), {})

        protected

        attr_reader :by_path

        private

        def racy?(stamp)
          return false if stamp.nil?

          changed_at = [stamp.mtime, stamp.ctime].max
          @taken_at - changed_at < (changed_at.nsec.zero? ? COARSE_TICK : FINE_TICK)
        end
      end

      # Where a repository keeps its refs, read off the disk so an unmoved ref
      # set costs no git child.
      class Repository
        # @return [Repository, Nowhere]
        def self.at(git, root)
          shell = git.run("rev-parse", "--show-toplevel", "--absolute-git-dir", "--git-common-dir", "--git-path",
                          "shallow", timeout: TIMEOUT)
          top, git_dir, common, shallow = shell.stdout.lines(chomp: true)
          return Nowhere unless Shell::Out.ok?(shell) && shallow

          new(top, git_dir, File.expand_path(common, root), File.expand_path(shallow, root))
        rescue Shell::Out::Timeout, SystemCallError
          Nowhere
        end

        attr_reader :top

        def initialize(top, git_dir, common, shallow)
          @top = top
          @shallow = shallow
          @heads = [File.join(git_dir, "HEAD"), File.join(common, "packed-refs"),
                    File.join(common, "reftable", "tables.list")]
          @refs = File.join(common, "refs")
        end

        # logs/ is not stamped: a reflog grows only beside a ref that moved, and an expire moves
        # no ref but can only shrink what the enumeration reaches, so a stale set over-masks.
        #
        # @param now [Time]
        # @return [Fingerprint]
        def fingerprint(now: Time.now)
          Fingerprint.take(@heads + [@refs] + Dir.glob("**/*", base: @refs).sort.map { File.join(@refs, _1) }, now:)
        end

        # The shallow file names the commits a clone was cut at, and a deepening fetch rewrites it.
        #
        # @return [String, nil] a digest of its bytes, "absent" when there is none; nil when it cannot be read
        def shallow
          Digest::SHA256.file(@shallow).hexdigest
        rescue Errno::ENOENT
          "absent"
        rescue SystemCallError
          nil
        end

        # No repository: one fingerprint forever, which matches the one a
        # fresh reader starts from, so nothing is ever enumerated.
        module Nowhere
          def self.fingerprint(**) = Fingerprint::NONE
        end
      end
      private_constant :Repository
    end
  end
end
