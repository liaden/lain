# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox keeps from a call: the entries under its tmpfs roots that no part binds back for the
    # call this fiber is inside, in the shape the judge reads its masks, and whether one directory is among them.
    # The 2 questions lean opposite ways where a bind is unclear. The judge's list counts every absolute word as
    # shown, a source as well as a target, since an entry wrongly left out only keeps the judge's walk; {#hides?}
    # counts only targets, since a directory wrongly taken as shown would run a command somewhere else.
    class Hidden
      # Each bwrap word that shows the host's directory, when the 1 word after it lands at the 2nd.
      BINDS = %w[--bind --bind-try --ro-bind --ro-bind-try --dev-bind --dev-bind-try].freeze
      # Each that shows the host's files under a layer of its own, by how many words after it the directory stands.
      LAYERS = { "--overlay" => 3, "--tmp-overlay" => 1, "--ro-overlay" => 1 }.freeze
      # Each that puts an empty directory of the sandbox's own there.
      COVERS = %w[--tmpfs --dev --proc --mqueue].freeze
      # The sandbox's own, whatever the parts bind: a write there vanishes with the call.
      OWN = %w[/dev /proc].freeze
      NUMBER = /\A\d+\z/
      # Each that mounts what a descriptor names, which no word says.
      DESCRIPTORS = %w[--bind-fd --ro-bind-fd].freeze
      UNNAMED = "the sandbox part words %<words>s mount what a descriptor names, so what they show is unknown"
      RELATIVE = "the sandbox part words %<words>s hold a path that is not absolute, so what they show is unknown"

      # Lists what is absent under the roots. Only the ancestors of a shown path are opened, and each entry there is
      # placed by set lookups, because the directory a checkout or a TMPDIR sits in can hold hundreds of thousands.
      class Walk
        # @param shown [Array<String>] absolute
        def initialize(shown)
          @shown = shown.to_set { key(_1) }
          @above = shown.flat_map { ancestors(key(_1)) }.to_set
          @opened = Set.new
        end

        # @param roots [Array<String>]
        # @return [Array<String>] in no order, each once
        def absent(roots)
          opened, whole = split(roots)
          @whole = whole.to_set
          opened.each_with_object(whole) { |root, found| list(root, found) }
        end

        # What {#absent} would name, answered from the path's own ancestors, so no directory is listed.
        #
        # @param roots [Array<String>]
        # @param path [String] absolute
        # @return [Boolean] whether the path is an absent entry or lies under one
        def covers?(roots, path)
          @roots = roots.to_set { key(_1) }
          @whole = split(roots).last.to_set { key(_1) }
          [key(path), *ancestors(key(path))].any? { absent?(_1) }
        end

        private

        def split(roots) = roots.uniq.reject { shown?(key(_1)) }.partition { @above.include?(key(_1)) }

        def absent?(entry)
          return @whole.include?(entry) if @roots.include?(entry) && !@above.include?(entry)

          !@above.include?(entry) && !@shown.include?(entry) && !@whole.include?(entry) &&
            entry != File::SEPARATOR && opened?(File.dirname(entry))
        end

        def opened?(dir)
          @above.include?(dir) && !@shown.include?(dir) && listable?(dir) &&
            ((@roots.include?(dir) && !shown?(dir)) || (dir != File::SEPARATOR && opened?(File.dirname(dir))))
        end

        def listable?(dir)
          Dir.open(dir, &:itself)
          true
        rescue SystemCallError
          false
        end

        # A trailing slash is only a spelling, as it is to {Landing.under?}.
        def key(path) = path == File::SEPARATOR ? path : path.delete_suffix(File::SEPARATOR)

        def ancestors(path)
          found = []
          found << (path = File.dirname(path)) until path == File::SEPARATOR
          found
        end

        def shown?(path) = [path, *ancestors(path)].any? { @shown.include?(_1) }

        def list(dir, found)
          return unless @opened.add?(key(dir))

          each_child(dir) { |path| place(path, found) }
        end

        def place(path, found)
          if @above.include?(path)
            list(path, found) unless @shown.include?(path)
          elsif !@shown.include?(path) && !@whole.include?(path)
            found << path
          end
        end

        # A directory that cannot be listed names nothing hidden, so what is in it is walked as if it showed.
        def each_child(dir)
          Dir.each_child(dir) { yield File.join(dir, _1) }
        rescue SystemCallError
          nil
        end
      end

      # @param parts [Array<Part>]
      # @param roots [Array<String>] each directory the sandbox starts from an empty tmpfs at, the home among them
      def initialize(parts:, roots: Argv.roots(Dir.home))
        @parts = parts
        @roots = roots
        freeze
      end

      # @return [Boolean] false: the sandbox masks nothing a command prints
      def on? = false

      # @return [Array<String>] absolute; each the top of what is absent in the sandbox
      # @raise [Error] as {#hides?}
      def hidden
        Walk.new(shown_in(words)).absent(@roots)
      end

      # A missing entry under a directory the sandbox starts empty answers true where {#hidden} would not name it, the
      # strict side for the judge.
      #
      # @param path [String] absolute, where a file lands
      # @return [Boolean] whether the path is one {#hidden} names or lies under one
      # @raise [Error] as {#hides?}
      def covers?(path) = Walk.new(shown_in(words)).covers?(@roots, path)

      # @return [Hidden] itself: what it answers is read afresh for the call this fiber is inside
      def listing = self

      # What the sandbox shows at one moment, asked of the parts once, for a caller that asks about many paths.
      class View
        # @param mounts [Array(String, Boolean)] each directory a part or root mounts at, in order, and whether it
        #   shows the host's
        # @param land [#call] where a path lands
        def initialize(mounts:, land:)
          @mounts = mounts.freeze
          @land = land
          freeze
        end

        # A directory under an overlay is shown, a `--tmp-overlay` too: a command runs there over the host's files, and
        # what it writes is in the layer, which a `--tmp-overlay` drops when the call ends.
        #
        # @param path [String] absolute
        # @return [Boolean] whether the sandbox shows something other than the host's directory there
        def hides?(path)
          landing = @land.call(path)
          _, shown = @mounts.reverse.find { |target, _| Landing.under?(landing, target) }
          shown == false
        end
      end

      # @param quiet [Boolean] ask the parts as for no call, so a part's socket or stub for a call is never made; the
      #   call's checkout and grants still count
      # @return [View] over the call this fiber is inside
      # @raise [Error] on a part whose words hold a relative path, or mount a descriptor
      def view(quiet: false)
        View.new(mounts: [*@roots, *OWN].map { [land(_1), false] } + mounted(words(quiet:)), land: method(:land))
      end

      # @param path [String] absolute
      # @param quiet [Boolean] as {#view}
      # @return [Boolean] whether the sandbox shows something other than the host's directory there
      # @raise [Error] as {#view}
      def hides?(path, quiet: false) = view(quiet:).hides?(path)

      private

      def words(quiet: false)
        call = CallContext.current
        call = call.with(call_id: CallContext::NONE_ID) if quiet
        @parts.flat_map { absolute(_1.binds(call)) }
      end

      def absolute(words)
        raise Error, format(UNNAMED, words: words.join(" ")) if words.intersect?(DESCRIPTORS)

        paths = words.reject { _1.start_with?("--") || NUMBER.match?(_1) }
        raise Error, format(RELATIVE, words: words.join(" ")) unless paths.all? { _1.start_with?("/") }

        words
      end

      # @return [Array(String, Boolean)] each directory a word mounts at, in order, and whether it shows the host's
      def mounted(words)
        words.each_with_index.flat_map do |word, index|
          if BINDS.include?(word) then bound(*words.slice(index + 1, 2))
          elsif LAYERS.key?(word) then at(words.fetch(index + LAYERS.fetch(word)), true)
          elsif COVERS.include?(word) then [[land(words.fetch(index + 1)), false]]
          else []
          end
        end
      end

      # A private directory bound over a place of the host's, as a cache is, shows something else there.
      def bound(source, target) = at(target, land(source) == land(target))

      # Where a link leads out of a directory the sandbox starts empty, the link is gone and the mount is made at
      # the link's own name, so it shows the host's directory at neither.
      def at(target, shown)
        name = Landing.lexical(target)
        landing = land(target)
        name == landing ? [[landing, shown]] : [[name, false], [landing, false]]
      end

      def land(path) = Landing.lexical(Confine::Profile.landing(path))

      # A bind target may be spelled through a link, and the judge compares where a file lands.
      def shown_in(words)
        named = words.select { _1.start_with?("/") }
        (named + named.filter_map { landed(_1) }).uniq
      end

      def landed(path)
        File.realpath(path)
      rescue SystemCallError
        nil
      end
    end
  end
end
