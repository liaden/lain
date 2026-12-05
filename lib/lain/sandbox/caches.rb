# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "shellwords"

module Lain
  module Sandbox
    # The package caches of 1 project, lain's own and writable inside at the paths the tools expect. Each is seeded by
    # a copy from the human's, which is never bound: an overlay over it would show everything the human builds.
    #
    # A command can write what is in a private cache, so a seed is built beside it and renamed into place, and lain
    # reaches what a command may have written by descriptor alone. Nothing is mounted beneath what is bound writable:
    # a command that swaps a directory there for a link would have bwrap make the next call's mountpoint on the host.
    class Caches
      include Part

      # What {Environment} must not let a passed name replace, so it reads these rather than a list of its own.
      PRE_COMMIT_HOME = "PRE_COMMIT_HOME"
      ENV_NAMES = ["CARGO_HOME", PRE_COMMIT_HOME, "MISE_CACHE_DIR", "TMPDIR"].freeze

      # @!attribute [r] most
      #   @return [Integer] the bytes the private caches may hold
      # @!attribute [r] free
      #   @return [Integer] the bytes their disk must have free
      Budget = Data.define(:most, :free)

      BUDGET = Budget.new(most: 8 << 30, free: 2 << 30)

      # A private cache over its budget, or a disk with no room for one.
      class Full < Error; end

      # Another chat held the seed lock for longer than a launch waits.
      class Late < Error; end

      REMEDY = "close the project's other chats and run `chmod -R u+rwX %<dir>s && rm -rf %<dir>s`; " \
               "it is seeded again at the next start"
      OVER = "the private package cache %<dir>s holds %<bytes>d bytes, over its budget of %<most>d: "
      SHUT = "the private package cache %<dir>s holds a directory lain cannot enter, which counts as over its budget " \
             "of %<most>d: "
      NO_ROOM = "the private package cache %<dir>s cannot grow: its disk has %<bytes>d bytes free, under %<free>d"
      UNMADE = "cannot make the private package cache %<dir>s: %<reason>s; "
      UNASKED = "cannot tell how many bytes the disk of the private package cache %<dir>s has free"
      LATE = "another launch has held the lock of the private package cache %<dir>s for %<wait>d s, so this " \
             "one seeded nothing and uses what is there, or no private cache where there is none; start again to seed"
      DF = "/usr/bin/df"
      # Seconds a launch waits for another chat's seed, and before it says so.
      LONGEST_WAIT = 30
      PATIENCE = 2

      # What is bound: a private path by its name, and where under a place's target it goes.
      Leaf = Data.define(:name, :at, :file)

      # One cache home: where the sandbox shows it, what is bound there, and the variable that names it inside.
      Place = Data.define(:name, :targets, :env, :leaves)

      WHOLE = ->(name) { [Leaf.new(name:, at: nil, file: false)] }
      # The lock files are bound as files, so 2 calls share each and neither can replace it.
      CARGO = [Leaf.new(name: "registry", at: "registry", file: false), Leaf.new(name: "git", at: "git", file: false),
               Leaf.new(name: "package-cache", at: ".package-cache", file: true),
               Leaf.new(name: "package-cache-mutate", at: ".package-cache-mutate", file: true)].freeze

      # A file of the checkout's that says what to seed. A model writes it, so whatever reading it raises seeds nothing
      # and says why: a lock a merge left broken must not keep a chat from starting to mend it.
      class Source
        NOT = "%<name>s is not seeded from: %<reason>s"
        ODD = "it is not a text file of at most %<most>d bytes that lain can read"

        # @return [String, nil]
        attr_reader :text

        # @param root [String] the checkout
        # @param name [String]
        # @param most [Integer] bytes
        def initialize(root, name, most)
          @root = root
          @name = name
          @most = most
        end

        # @yieldparam text [String]
        # @return [Array(Object, String)] the block's value and nil, or nil and why; nil and nil where there is no file
        def read
          @text = Tree.text(@root, @name, @most)
          return [nil, (reason(format(ODD, most: @most)) if there?)] unless @text

          value = yield @text
          value ? [value, nil] : [nil, reason("what it holds is not what it should")]
        rescue StandardError, SystemStackError => e
          [nil, reason(e.message)]
        end

        private

        def there? = File.symlink?(File.join(@root, @name)) || File.exist?(File.join(@root, @name))

        def reason(text) = format(NOT, name: @name, reason: Utf8.escaped(Utf8.legible(text.b.lines.first.to_s.strip)))
      end

      # A directory a command may have written, worked on by descriptor: a command could swap a directory for a link
      # between a look by name and the use.
      class Tree
        # Opens a name for itself, whatever its mode, and opens nothing of it.
        O_PATH = 0o10000000
        FLAGS = File::RDONLY | File::NOFOLLOW | File::NONBLOCK
        ABSENT = [Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES, Errno::ENXIO, Errno::ENAMETOOLONG].freeze
        # Each level down holds a descriptor.
        DEEPEST = 128

        # What a copy takes when nothing is left out of it: regular files, and no directory.
        class Files
          def initialize = freeze

          # @return [Boolean]
          def links?(_trail) = false

          # @return [Boolean]
          def enter?(_held, _trail) = false

          # @return [Boolean]
          def take?(_trail, _stat) = true

          # @return [Boolean]
          def keep?(_path, _trail) = true

          # @return [void]
          def miss(_trail) = nil
        end

        FILES = Files.new

        # @param path [String] resolved already; a link there opens nothing
        # @yieldparam tree [Tree]
        # @return [Object, nil] the block's value; nil where no directory can be opened
        def self.open(path)
          io = descriptor(path) or return
          begin
            yield new(io) if io.stat.directory?
          ensure
            io.close
          end
        end

        # @param path [String]
        # @param flags [Integer]
        # @return [File, nil] nil for a link, a socket and what is gone or closed to the user
        def self.descriptor(path, flags = FLAGS)
          File.for_fd(IO.sysopen(path, flags), "rb")
        rescue *ABSENT
          nil
        end

        # @param dir [String]
        # @param name [String]
        # @param most [Integer] bytes
        # @return [String, nil] the text of a regular file there; nil for anything else, or more
        def self.text(dir, name, most) = self.open(Toolchains.landed(dir) || dir) { _1.text(name, most) }

        # @param io [File] the open directory
        def initialize(io)
          @io = io
        end

        # @return [Array<String>]
        def names = Dir.children(at)

        # @param name [String]
        # @return [Boolean]
        def link?(name) = File.symlink?(at(name))

        # @param name [String]
        # @param most [Integer]
        # @return [String, nil]
        def text(name, most)
          io = self.class.descriptor(at(name)) or return
          read = +io.read(most + 1).to_s if io.stat.file?
          read = read&.force_encoding(Encoding::UTF_8)
          read if read&.valid_encoding? && read.bytesize <= most
        ensure
          io&.close
        end

        # @param names [Array<String>] each a directory in the one before
        # @yieldparam tree [Tree] the last
        # @return [Object, nil] as {.open}
        def under(*names, &)
          return yield(self) if names.empty?

          self.class.open(at(names.first)) { |tree| tree.under(*names.drop(1), &) }
        end

        # A file with a second name is left behind, since its other may be anywhere on the disk.
        #
        # @param name [String] in this directory
        # @param dest [String] absent, in a directory no command can write
        # @param rules [#links?, #enter?, #take?, #keep?, #miss] what is left behind; told of each path from `name` down
        # @param trail [Array<String>] that path
        # @return [void]
        def copy(name, dest, rules = FILES, trail = [name])
          io = self.class.descriptor(at(name))
          return link(name, dest, rules, trail) unless io

          stat = io.stat
          if stat.directory? then directory(self.class.new(io), stat, dest, rules, trail)
          elsif stat.file? && rules.take?(trail, stat) then file(io, stat, dest, rules, trail)
          end
        ensure
          io&.close
        end

        # @param name [String] made the user's own to enter, with no link followed
        # @return [Boolean] false where it is no directory
        def entered(name) = named(name) { |stat| 0o700 if stat.directory? }

        # @param name [String] made the user's own to open, with no link followed
        # @return [Boolean] false where it is no regular file, or has a second name
        def ours?(name) = named(name) { |stat| 0o600 if stat.file? && stat.nlink == 1 }

        # @param name [String] a lock file
        # @return [void]
        def create(name)
          File.open(at(name), File::RDWR | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600, &:close)
        rescue Errno::EEXIST
          nil
        end

        # Deletes what is in the named directory, or the name. Each directory found is first moved to the top, so no
        # depth is out of reach and 2 descriptors are enough.
        #
        # @param names [Array<String>]
        # @return [void]
        def delete(*names)
          names.each { |name| names.concat(flattened(name)) }
        end

        # @param budget [Integer]
        # @param skipped [Array<String>] names here that are not counted
        # @param deep [Integer] how many levels down this is
        # @return [Integer] the bytes beneath, at least a block for each name; what is past the budget is not counted
        # @raise [Errno::EACCES] at a directory too deep, or that is not the user's to enter
        def used(budget, skipped: [], deep: 0)
          (names - skipped).inject(0) do |sum, name|
            sum > budget ? sum : sum + size(name, budget - sum, deep)
          end
        end

        private

        def at(name = nil) = [File.join("/proc/self/fd/#{@io.fileno}".b, *name&.b)].first

        # Opens nothing of what it names, so a mode that closes it to its owner is no matter.
        def named(name)
          io = self.class.descriptor(at(name), O_PATH | File::NOFOLLOW) or return false
          mode = yield io.stat
          File.chmod(mode, "/proc/self/fd/#{io.fileno}") if mode
          !mode.nil?
        ensure
          io&.close
        end

        def link(name, dest, rules, trail)
          target = begin
            File.readlink(at(name))
          rescue Errno::EINVAL, *ABSENT
            nil
          end
          return shut(name, rules, trail) unless target

          File.symlink(target, dest) if rules.links?(trail)
        end

        # A socket is nothing to copy, and what is closed to the user is.
        def shut(name, rules, trail)
          stat = File.lstat(at(name))
          rules.miss(trail) if stat.directory? || (stat.file? && rules.take?(trail, stat))
        rescue *ABSENT
          nil
        end

        def directory(tree, stat, dest, rules, trail)
          names = tree.names
          return unless rules.enter?(names, trail)

          Dir.mkdir(dest, 0o700)
          names.each { tree.copy(_1, File.join(dest, _1), rules, [*trail, _1]) }
          File.chmod(0o700 | (stat.mode & 0o777), dest)
        end

        # The time is kept because a build script's rerun rule and a compiled python file compare it.
        def file(source, stat, dest, rules, trail)
          return rules.miss(trail) if stat.nlink > 1

          File.open(dest, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600) do |out|
            IO.copy_stream(source, out)
            out.chmod(stat.mode & 0o777)
          end
          File.utime(stat.mtime, stat.mtime, dest)
          File.unlink(dest) unless rules.keep?(dest, trail)
        end

        # A name that another process took first is gone, which is what was wanted of it.
        def flattened(name)
          return [] unless entered(name)

          raised = under(name) { |tree| tree.names.filter_map { raise_up(tree, _1) } }.to_a
          Dir.rmdir(at(name))
          raised
        rescue SystemCallError
          raised.to_a
        end

        def raise_up(tree, name)
          return File.unlink(tree.at(name)) && nil unless tree.entered(name)

          "deleting-#{SecureRandom.hex(8)}".tap { File.rename(tree.at(name), at(_1)) }
        end

        # Another chat's command may delete a name meanwhile.
        def size(name, budget, deep)
          stat = File.lstat(at(name))
          block = [stat.blocks * 512, 4096].max
          stat.directory? ? block + beneath(name, budget - block, deep) : block
        rescue Errno::ENOENT
          0
        end

        def beneath(name, budget, deep)
          raise Errno::EACCES if deep == DEEPEST

          count = ->(tree) { tree.used(budget, deep: deep + 1) }
          under(name, &count) || (reopened(name) && under(name, &count)) || unopened(name)
        end

        # A directory of another chat's keeps the bits it has.
        def reopened(name) = named(name) { |stat| 0o700 | (stat.mode & 0o777) if stat.directory? }

        def unopened(name) = File.lstat(at(name)).directory? ? raise(Errno::EACCES) : 0

        protected :at
      end

      # Where the host keeps each cache, and so where a tool inside looks for it.
      class Places
        # What the sandbox shows read-only and a mount over would hide. `/` is what holds each.
        SYSTEM = %w[/usr /etc /proc /dev /sys /boot /bin /sbin /lib /lib64].freeze
        SHARED = "it and the place of %s are 1 under the other"
        DEFAULTS = %w[.cargo .cache/pre-commit .cache/mise].freeze

        # @param path [String]
        # @param home [String]
        # @return [Boolean] whether the sandbox starts empty there
        def self.hidden?(path, home) = [*Argv::TMPFS_ROOTS, home].any? { Landing.under?(path.b, _1.b) }

        # @return [Hash{String => String}] why each place that was left out was, by its name
        attr_reader :left

        # @param host [Toolchains::Host]
        # @param apart [Array<String>] what no place may be, hold or be under
        # @param held [Array<String>] what no place may be or hold
        def initialize(host, apart:, held:)
          @host = host
          @bin = both(File.join(cargo, "bin"))
          @apart = [*apart, *SYSTEM].flat_map { both(_1) }.uniq
          @held = held.flat_map { both(_1) }.uniq
          @left = {}
        end

        # @return [String] absolute
        def cargo = @host.cargo

        # @return [String] absolute
        def pre_commit = absolute(PRE_COMMIT_HOME) || File.join(cache, "pre-commit")

        # @return [Array<Place>] those that can be mounted over, none under another
        def to_a
          alone = kept(all) { reason(_1) }
          kept(alone) { |place| alone.find { _1 != place && touch?(place, _1) }&.then { format(SHARED, _1.name) } }
        end

        private

        def all
          [place("cargo", cargo, "CARGO_HOME", CARGO),
           place("pre-commit", pre_commit, PRE_COMMIT_HOME),
           place("mise", absolute("MISE_CACHE_DIR") || File.join(cache, "mise"), "MISE_CACHE_DIR"),
           place("tmp", absolute("TMPDIR") || "/tmp", "TMPDIR")]
        end

        def absolute(name) = @host.value(name)&.then { _1 if _1.start_with?(File::SEPARATOR) }

        def cache = absolute("XDG_CACHE_HOME") || File.join(@host.home, ".cache")

        def both(path)
          walk = Landing.walk(path, facts: FileFacts::LIVE)
          [Landing.lexical(path), File.join(walk.path, *walk.tail)].uniq
        end

        # A link is mounted at too only where it is gone, since bwrap cannot mount over one.
        def place(name, path, variable, leaves = WHOLE.call(name))
          spelled, landing = both(path).values_at(0, -1)
          targets = [landing, *(spelled if hidden?(spelled))].uniq
          Place.new(name:, targets:, leaves:, env: named?(name, path) ? { variable => path } : {})
        end

        # TMPDIR is always named, because nothing inside has a default that is this one.
        def named?(name, path) = name == "tmp" || DEFAULTS.none? { path == File.join(@host.home, _1) }

        def kept(places)
          places.reject do |place|
            reason = yield place
            @left[place.name] = "#{place.targets.first}: #{reason}" if reason
          end
        end

        def reason(place)
          apart = @apart.find { |path| place.targets.any? { under?(_1, path) || holds?(_1, path, place) } }
          return "it is, holds or is under #{apart}" if apart

          held = @held.find { |path| place.targets.any? { under?(path, _1) } }
          return "it is or holds #{held}" if held

          absent = place.targets.find { !hidden?(_1) && !File.directory?(_1) }
          "there is no directory to mount over" if absent
        end

        def holds?(target, path, place) = under?(path, target) && !bin?(place, path)

        # Cargo's own bin is shown in its emptied home, but not where a link of it lands in what is bound writable.
        def bin?(place, path)
          written = place.targets.product(place.leaves).map { |target, leaf| File.join(target, *leaf.at) }
          @bin.include?(path) && written.none? { under?(path, _1) }
        end

        def touch?(place, other)
          place.targets.product(other.targets).any? { |target, its| under?(target, its) || under?(its, target) }
        end

        def under?(path, above) = Landing.under?(path.b, above.b)

        def hidden?(path) = self.class.hidden?(path, @host.home)
      end

      # @param root [String] the checkout, absolute
      # @param paths [Paths] whose state home holds the caches
      # @param home [String] the user's home, which the sandbox hides
      # @param budget [Budget]
      # @param env [#to_h] the host env, where the host's caches are looked for
      # @param journal [#<<] told of what the sandbox goes without
      # @param shown [Array<String>] what other parts mount
      # @return [Caches]
      def self.for(root:, paths:, home: paths.home, budget: BUDGET, env: ENV, journal: [], shown: [])
        host = Toolchains::Host.new(env, home).checked
        tools = [host.rustup, host.installs, host.uv_tools, Toolchains::LINUXBREW]
        places = Places.new(host, apart: [*tools, *shown, root, paths.state_home], held: [home, host.home])
        # The host's TMPDIR is not among what a command can write: the sandbox shows a private one over it, or none.
        guard = Toolchains::Guard.new(home: host.home, root:, tmpdir: nil, held: [host.cargo, *tools])
        seeds = { "registry" => CargoSeed.new(root:, home: places.cargo),
                  "pre-commit" => PreCommitSeed.new(root:, home: places.pre_commit) }
        new(dir: paths.container("sandbox-cache", key: paths.project_hash(root)), home: host.home,
            places:, seeds:, guard:, budget:, journal:)
      end

      # @param dir [String] the private directory; a command is shown only what is in it
      # @param home [String]
      # @param places [Places]
      # @param seeds [Hash{String => #stamp, #fill}] by the leaf's name
      # @param guard [Toolchains::Guard]
      # @param budget [Budget]
      # @param journal [#<<]
      def initialize(dir:, home:, places:, seeds:, guard:, budget:, journal:)
        @dir = dir
        @home = home
        @places = places.to_a
        @left = places.left
        @seeds = seeds
        @guard = guard
        @budget = budget
        @journal = journal
        @admitted = {}
      end

      # @param _call [#checkout]
      # @return [Array<String>] none before the start
      def binds(_call)
        @admitted.empty? ? [] : @places.flat_map { |place| place.targets.flat_map { mounts(place, _1) } }
      end

      # @param _call [#checkout]
      # @return [Hash{String => String}]
      def env(_call) = @admitted.empty? ? {} : @places.map(&:env).reduce({}, :merge)

      # @return [Array<String>] each private directory
      def dirs = leaves.reject(&:file).filter_map { @admitted[_1.name] }

      # What a command can write is read, counted, copied and deleted outside the lock, so no launch waits on it.
      #
      # @return [void]
      # @raise [Full] naming the directory and the bytes
      # @raise [Error] when it cannot be made, or the guard refuses it
      def start
        @left.each { |name, reason| degrade("sandbox_cache_#{name}", reason) }
        make
        old = locked(-> { as_they_are }) { prepare } or return
        Tree.open(@dir) { |tree| tree.delete(*old) }
        check
        leaves.each { seed(_1.name) }
        @admitted = admitted
      rescue SystemCallError => e
        raise Error, unmade(@dir, Error.reason_of(e))
      ensure
        stop if @admitted.empty?
      end

      # @return [void]
      def stop
        @held&.close
        @held = nil
        @admitted = {}
      end

      private

      def leaves = @places.flat_map(&:leaves)

      # An emptied home cannot be moved or replaced by a command, and neither can a leaf in it.
      def mounts(place, target)
        emptied = place.leaves.first.at || !Places.hidden?(target, @home)
        [*(["--tmpfs", target] if emptied),
         *place.leaves.flat_map { ["--bind", @admitted.fetch(_1.name), File.join(target, *_1.at)] }]
      end

      def within(name) = File.join(@dir, name)

      def degrade(capability, reason)
        @journal << Telemetry::CapabilityDegraded.new(capability: capability.to_sym, requirer: self.class.name,
                                                      provider: reason)
      end

      def make
        @guard.unwritten(@dir)
        FileUtils.mkdir_p(@dir, mode: 0o700)
        File.chmod(0o700, @dir)
      end

      def locked(late, &block)
        deadline = RunClock::MONOTONIC.call + LONGEST_WAIT
        sleeper = ->(seconds) { RunClock::MONOTONIC.call > deadline ? raise(Late) : sleep(seconds) }
        FileLock.new(within("seed.lock"), label: "the private package cache", patience: PATIENCE, sleeper:)
                .hold(notice: ->(text) { degrade("sandbox_cache_wait", text) }, &block)
      rescue Late
        degrade("sandbox_cache_seed", format(LATE, dir: @dir, wait: LONGEST_WAIT))
        late.call
      end

      # @return [nil]
      def as_they_are
        @admitted = admitted if leaves.all? { File.exist?(within(_1.name)) } && shared?
        nil
      end

      def admitted = leaves.to_h { |leaf| [leaf.name, @guard.admit(within(leaf.name))] }

      # @return [Array<String>] the names in the directory that no one holds, to delete
      def prepare
        hold
        alone = @held.flock(File::LOCK_EX | File::LOCK_NB)
        old = alone ? set_aside : []
        leaves.each { made(_1) }
        @judged = alone ? [] : ["tmp"]
        @held.flock(File::LOCK_SH)
        old
      end

      # Held for the unit's life. A cache another chat has mounted can still be written while it is deleted, so what
      # was replaced goes only when no one else holds this.
      def hold = @held = File.open(within("held.lock"), File::RDWR | File::CREAT, 0o600)

      # The other chat may be emptying it, and then there is nothing to share yet.
      def shared? = hold.flock(File::LOCK_SH | File::LOCK_NB)

      def set_aside
        Tree.open(@dir) do |tree|
          File.rename(within("tmp"), within("stale-#{SecureRandom.hex(4)}")) if tree.entered("tmp")
          tree.names.grep(/\A(?:stale|seeding|deleting)-/n)
        end
      end

      def made(leaf)
        path = within(leaf.name)
        ours = Tree.open(@dir) { |tree| leaf.file ? lock_file?(tree, leaf.name) : directory?(tree, leaf.name) }
        raise Error, unmade(path, "it is not a #{leaf.file ? "file" : "directory"} of its own") unless ours
      end

      def lock_file?(tree, name)
        tree.create(name)
        tree.ours?(name)
      end

      def directory?(tree, name)
        begin
          Dir.mkdir(within(name), 0o700)
        rescue Errno::EEXIST
          nil
        end
        tree.entered(name)
      end

      def unmade(dir, reason) = format(UNMADE, dir:, reason:) + remedy

      def check
        bytes = used
        raise Full, over(OVER, bytes) if bytes > @budget.most

        bytes = free
        raise Full, format(NO_ROOM, dir: @dir, bytes:, free: @budget.free) if bytes < @budget.free
      end

      # What another chat is using as its TMPDIR is emptied once it stops, so it is no launch's to judge.
      def used
        Tree.open(@dir) { |tree| tree.used(@budget.most, skipped: @judged) }
      rescue Errno::EACCES
        raise Full, over(SHUT, 0)
      end

      def over(message, bytes) = format(message, dir: @dir, bytes:, most: @budget.most) + remedy

      def remedy = format(REMEDY, dir: Shellwords.escape(@dir))

      def free
        out = Shell::Out.new(DF, "-Pk", @dir, environment: ENV.to_h.transform_values { nil }).run_command
        blocks = out.stdout.b.lines.last.to_s[/\s\d+\s+\d+\s+(\d+)\s+\d+%/n, 1]
        raise Error, format(UNASKED, dir: @dir) unless blocks

        Integer(blocks, 10) * 1024
      end

      def seed(name)
        source = @seeds[name] or return
        stamp = source.stamp
        fill(name, source, stamp) if stamp && stamp != stamped(name)
        [source.note, *source.left].compact.each { degrade("sandbox_cache_seed_#{name}", _1) }
      rescue PreCommitSeed::Unread => e
        degrade("sandbox_cache_seed_#{name}", e.message)
      end

      def stamped(name) = File.exist?(within("#{name}.stamp")) && File.read(within("#{name}.stamp"))

      def fill(name, source, stamp)
        staged = within("seeding-#{SecureRandom.hex(4)}")
        Dir.mkdir(staged, 0o700)
        source.fill(staged)
        locked(-> {}) { swap(name, staged, stamp) unless stamp == stamped(name) }
      ensure
        FileUtils.rm_rf(staged)
      end

      # The stamp goes first and comes back last, so a start that died between is seeded again.
      def swap(name, staged, stamp)
        FileUtils.rm_f(within("#{name}.stamp"))
        drop(within(name))
        File.rename(staged, within(name))
        AtomicFile.write(within("#{name}.stamp"), stamp, mode: 0o600)
      end

      def drop(path)
        Dir.rmdir(path)
      rescue SystemCallError
        File.rename(path, within("stale-#{SecureRandom.hex(4)}"))
      end
    end
  end
end
