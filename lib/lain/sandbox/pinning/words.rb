# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # The mounts a bwrap argv names. A flag it does not know could mount anything, so it is refused, and so is one
      # that takes what it mounts from a descriptor.
      class Words
        # Each flag that puts something at a path, its last word, by how many words it takes and what is put there.
        PUTS = {
          "--bind" => [2, :writable], "--bind-try" => [2, :writable], "--dev-bind" => [2, :writable],
          "--dev-bind-try" => [2, :writable], "--overlay" => [3, :writable], "--ro-bind" => [2, :readonly],
          "--ro-bind-try" => [2, :readonly], "--ro-overlay" => [1, :own], "--tmp-overlay" => [1, :own],
          "--tmpfs" => [1, :own], "--dev" => [1, :own], "--proc" => [1, :own], "--mqueue" => [1, :own],
          "--bind-data" => [2, :own], "--ro-bind-data" => [2, :own], "--dir" => [1, :entry], "--file" => [2, :entry],
          "--symlink" => [2, :entry]
        }.freeze
        # Those whose first word is the host's directory they show.
        HOSTED = %i[writable readonly].freeze
        REMOUNT = "--remount-ro"
        # Each other flag, by how many words it takes.
        PASSED = {
          **%w[--unshare-all --unshare-user --unshare-user-try --unshare-ipc --unshare-pid --unshare-net --unshare-uts
               --unshare-cgroup --unshare-cgroup-try --share-net --disable-userns --assert-userns-disabled --clearenv
               --new-session --die-with-parent --as-pid-1 --level-prefix].to_h { [_1, 0] },
          **%w[--argv0 --userns --userns2 --pidns --uid --gid --hostname --chdir --unsetenv --lock-file --sync-fd
               --perms --size --overlay-src --seccomp --add-seccomp-fd --exec-label --file-label --block-fd
               --userns-block-fd --info-fd --json-status-fd --cap-add --cap-drop].to_h { [_1, 1] },
          "--setenv" => 2, "--chmod" => 2
        }.freeze
        LOWER = "--overlay-src"
        OVERLAY = "--overlay"
        LAYERED = [OVERLAY, "--tmp-overlay", "--ro-overlay"].freeze
        BWRAP = "bwrap"

        # @param words [Array<String>] a part's words, which hold no bwrap and no command
        # @param facts [#exist?]
        # @return [Words]
        def self.bare(words, facts:) = new([BWRAP, *words], facts:)

        # @param argv [Array<String>]
        # @param facts [#exist?]
        # @raise [Unreadable] when no word is bwrap
        def initialize(argv, facts:)
          at = argv.index { File.basename(_1) == BWRAP }
          raise Unreadable, "no bwrap in #{argv.first(3).join(" ")}" unless at

          @words = argv.drop(at + 1)
          @facts = facts
        end

        # @return [Array<Mount>] none, and nothing asked of the disk, where no word binds a directory writable
        # @raise [Unreadable]
        def mounts
          named = flags
          named.none? { |flag, _| PUTS[flag]&.last == :writable } ? [] : placed(named)
        end

        # @return [Array<Mount>] every mount, whether or not any is writable
        # @raise [Unreadable]
        def all = placed(flags)

        private

        def placed(named)
          lowers = []
          named.each_with_object([]) do |(flag, args), found|
            if flag == REMOUNT then remount(found, rooted(args.first))
            elsif flag == LOWER then lowers << bytes(args.first)
            else found << mount(flag, args, (lowers.slice!(0..) if flag == OVERLAY))
            end
          end
        end

        # Only what is mounted is kept: most words of a call that masks much are not.
        def flags
          at = 0
          found = []
          while (flag = @words[at])&.start_with?("--") && flag != "--"
            size = size(flag)
            raise Unreadable, "bwrap's #{flag} has too few words after it" if at + size >= @words.size

            found << [flag, @words[at + 1, size]] if !PASSED.key?(flag) || flag == LOWER
            at += size + 1
          end
          found
        end

        def size(flag)
          PUTS[flag]&.first || PASSED.fetch(flag) do
            flag == REMOUNT ? 1 : raise(Unreadable, "bwrap's #{flag} cannot be placed")
          end
        end

        def mount(flag, args, lowers)
          _, kind = PUTS.fetch(flag)
          dest = rooted(args.last)
          layered = LAYERED.include?(flag)
          return Mount.new(dest, kind, nil, false, false, nil, layered) unless HOSTED.include?(kind)

          source = hosted(flag, args.first)
          lost = !@facts.exist?(source)
          Mount.new(dest, kind, source, lost, lost && flag.end_with?("-try"), lowers&.freeze, layered)
        end

        def hosted(flag, source)
          raise Unreadable, "bwrap's #{flag} has a relative source" unless source.start_with?(File::SEPARATOR)

          bytes(source)
        end

        # bwrap reads a relative target from the root it is building.
        def rooted(path) = bytes(path.start_with?(File::SEPARATOR) ? path : "#{File::SEPARATOR}#{path}")

        def bytes(path) = path.ascii_only? ? path : path.b

        # Judged as the command will find it, so the mount is read-only from the start.
        def remount(found, path)
          named = Steps.clean(path)
          at = found.rindex { !_1.entry? && Steps.clean(_1.dest) == named }
          found[at].kind = :readonly if at && found[at].writable?
        end
      end
    end
  end
end
