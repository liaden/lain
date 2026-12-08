# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      Mount = Struct.new(:dest, :kind, :source, :lost, :absent, :lowers, :layered)

      # One thing bwrap puts at a path: a bind of the host's, `:writable` or `:readonly`, an `:own` mount that holds
      # nothing of the host's, or an `:entry`, which is a name in whatever holds it and no mount. A bind is `lost`
      # where its source is not there, and `absent` where bwrap then leaves it out. An overlay's `lowers` are the
      # directories it shows beneath its writes. A mount is `layered` where it shows the host's files
      # at its dest beneath a layer of its own, as every overlay does.
      class Mount
        # @return [Boolean]
        def writable? = kind == :writable

        # @return [Boolean]
        def entry? = kind == :entry

        # @return [Boolean] whether anything is mounted: one that may yet appear counts only where it is writable
        def mounts? = !entry? && (!absent || writable?)

        # @param path [String]
        # @return [Boolean] whether the path is where this is, or beneath it
        def covers?(path) = Steps.beneath?(path, dest) || path == dest

        # @param host [String, nil] nil holds nowhere
        # @return [Boolean] whether the host's path is strictly beneath what this shows
        def holds?(host) = !host.nil? && Steps.beneath?(host, source)

        # @param path [String] at or beneath where this is
        # @return [String, nil] the host's path that shows there
        def host(path) = source && moved(path, dest, source)

        # @param host [String] at or beneath what this shows
        # @return [String] where it shows
        def place(host) = moved(host, source, dest)

        # @return [Mount] its paths as they are spelled; itself where they are clean
        def spelled
          return self unless Steps.unclean?(dest) || (source && Steps.unclean?(source))

          at(Steps.clean(dest), source && Steps.clean(source))
        end

        # @param dest [String]
        # @param source [String, nil]
        # @return [Mount] this one, at other paths
        def at(dest, source) = Mount.new(dest, kind, source, lost, absent, lowers, layered)

        # @param bind [Mount]
        # @return [Boolean] whether the bind is a read-only one of a path this overlay shows from its lower: the
        #   bind is of what is there, and a rename in the overlay's upper moves no part of the lower
        def lower_of?(bind)
          return false unless bind.kind == :readonly && bind.source

          Array(lowers).any? { bind.source == _1 || Steps.beneath?(bind.source, _1) }
        end

        # @param path [String]
        # @return [Boolean] whether the path is beneath where this is, or beneath what it shows
        def near?(path) = Steps.beneath?(path, dest) || Steps.beneath?(path, source)

        private

        def moved(path, from, to)
          return path if from == to

          path == from ? to : Steps.clean(File.join(to, path.delete_prefix(from)))
        end
      end
    end
  end
end
