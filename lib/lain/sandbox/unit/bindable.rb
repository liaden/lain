# frozen_string_literal: true

module Lain
  module Sandbox
    class Unit
      # What a unit may bind read-write, and what else it must empty so that nothing it hides reads elsewhere: both
      # compared by spelling and by mount, since the same files can be mounted at 2 places.
      class Bindable
        ELSEWHERE = "Start lain in a project directory, or run it with --boundary ladder"
        SHOWS = "--boundary sandbox cannot run with the root %<root>s, since the sandbox would show %<shown>s, " \
                "which it is there to hide. #{ELSEWHERE}".freeze
        KERNELS = "--boundary sandbox cannot run with the root %<root>s, since it is the kernel's and no project. " \
                  "#{ELSEWHERE}".freeze
        UNCOMPARED = "--boundary sandbox cannot run with the root %<root>s and the home %<home>s, since it cannot " \
                     "tell whether the 1 holds the other. #{ELSEWHERE}".freeze
        UNEMPTIED = "--boundary sandbox cannot run, since files of your home are mounted at %<path>s, which it " \
                    "cannot empty: %<reason>s. Unmount it, or run lain with --boundary ladder"
        NO_DIRECTORY = "it is not a directory"
        # Each holds what the kernel answers, and the sandbox's own stand in for the first 2.
        KERNEL = %w[/proc /dev /sys].freeze
        # No call runs without these, so none is emptied, whatever is mounted there.
        SYSTEM = (KERNEL + %w[/usr /bin /sbin /lib /lib64]).freeze
        # Nor without this, but a directory below it can be the home's. A container's hosts is a file there.
        ETC = "/etc"

        # Files of the home read where nothing can be mounted over them.
        class Unemptied < Error
          # @return [String] the path, escaped, and why
          attr_reader :path, :reason

          # @param path [String]
          # @param reason [String]
          def initialize(path, reason)
            @path = Utf8.escaped(path)
            @reason = reason
            super(format(UNEMPTIED, path: @path, reason:))
          end
        end

        # A root and a home that cannot be told apart.
        class Uncompared < Error
          # @param root [String]
          # @param home [String]
          def initialize(root, home) = super(format(UNCOMPARED, root: root.inspect, home: home.inspect))
        end

        # @param root [String] absolute
        # @param home [String]
        # @param mounts [Mountinfo, Mountinfo::Identity]
        # @raise [Uncompared] when the 2 cannot be compared
        def initialize(root, home, mounts:)
          raise Uncompared.new(root, home) unless root.start_with?(File::SEPARATOR) && [root, home].none? { nul?(_1) }

          @landing = File.expand_path(Landing.real(root))
          @home = Landing.real(home)
          @emptied = Argv.roots(home) + Hidden::OWN
          @names = [*@emptied, home].then { _1 + _1.map { |path| Landing.real(path) } }
          @mounts = mounts
        rescue ArgumentError, EncodingError
          raise Uncompared.new(root, home)
        end

        # @return [String] where the root lands
        # @raise [Error] when that shows what the sandbox hides, or is the kernel's, or a mask cannot be made
        def bound
          shown = @names.find { shows?(_1) } || others.find { beneath?(_1) && !own?(_1) } || held
          raise Error, format(SHOWS, root: text(@landing), shown: text(shown)) if shown
          raise Error, format(KERNELS, root: text(@landing)) if KERNEL.any? { kernels?(_1) }

          masks
          @landing
        end

        # @return [Array<String>] each directory outside the emptied ones where files of the home read
        # @raise [Unemptied] when 1 is no directory, so nothing can be mounted over it
        def masks
          @masks ||= topmost((homes + theirs.reject { system?(_1) }).uniq.reject { |path| spared?(path) })
                     .select { emptiable?(_1) }.freeze
        end

        private

        def text(path) = Utf8.escaped(path)

        # No file can hold a NUL in its path, and Landing.real answers such a path as given rather than refuse it.
        def nul?(path) = path.include?("\0")

        def under?(path, above) = Landing.under?(path.b, above.b)

        # The checkout is bound over what is beneath it, and the rest starts empty already.
        def spared?(path) = beneath?(path) || @emptied.any? { under?(path, _1) }

        def beneath?(path) = under?(path, @landing)

        # A compare that cannot be made answers nil, and is a hit here.
        def shows?(name)
          Approval::Root.new(@landing).holds(name) != false || @mounts.holds?(@landing, name) ||
            @mounts.shown(name).any? { beneath?(_1) }
        end

        def others = homes + theirs

        def homes = @homes ||= @mounts.shown(@home) + @mounts.parts(@home)

        def theirs = @theirs ||= within.flat_map { elsewhere(_1) }.uniq

        # Each mount below the home, but for the checkout's own.
        def within = @within ||= @mounts.below(@home).reject { beneath?(_1) }

        # What is mounted of a disk that holds the system's is not the home's for that disk being mounted there too:
        # a disk at ~/d, 1 directory of it at /usr and 1 at /data, leaves /data shown.
        def elsewhere(path)
          systems = [*SYSTEM, ETC].any? { @mounts.holds?(path, _1) }
          @mounts.shown(path) + (systems ? [] : @mounts.parts(path))
        end

        # A checkout spelled inside the home is the human's choice of those files.
        def held = under?(@landing, @home) ? nil : within.find { own?(_1) }

        # By spelling, since a disk can hold both what is the system's and what is the home's.
        def system?(path)
          SYSTEM.any? { under?(path, _1) || under?(_1, path) } || path == ETC ||
            (under?(path, ETC) && file?(path))
        end

        def file?(path)
          File.lstat(path).file?
        rescue SystemCallError
          false
        end

        # What is below an emptied directory goes with it, a file too.
        def topmost(paths)
          kept = paths.to_set(&:b)
          paths.reject { |path| Pathname.new(path.b).ascend.drop(1).any? { kept.include?(_1.to_s.b) } }
        end

        def own?(path) = @mounts.holds?(@landing, path)

        def kernels?(kernel) = under?(@landing, kernel) || @mounts.holds?(kernel, @landing)

        # What is not there, or is out of this user's reach, reads to no call either.
        def emptiable?(path)
          File.lstat(path).directory? || raise(Unemptied.new(path, NO_DIRECTORY))
        rescue Errno::ENOENT, Errno::EACCES
          false
        rescue SystemCallError => e
          raise Unemptied.new(path, Error.reason_of(e))
        end
      end
    end
  end
end
