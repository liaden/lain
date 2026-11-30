# frozen_string_literal: true

require "pathname"
require "rbconfig"

module Lain
  module Sandbox
    # Which filesystem holds a path, and where inside it: the same files can be mounted at several places, so 2
    # paths that share no spelling can be 1 directory. Paths are compared as bytes, since a name need not be text.
    class Mountinfo
      PATH = "/proc/self/mountinfo"
      LINUX = RbConfig::CONFIG["host_os"].include?("linux")
      UNREAD = "cannot read %<path>s, which says where each directory is mounted: %<reason>s"
      MALFORMED = "line %<number>d is not a mount"
      ROOTLESS = "no mount is the root"
      TWICE = "2 mounts have 1 id"
      # id, parent, device, the directory of it that is mounted, where; then options, any optional fields and `-`.
      # What is past that is the filesystem's own to write.
      LINE = %r{\A(\d+) (\d+) (\d+:\d+) ([^ ]+) (/[^ ]*) [^ ]+ (?:[^ ]+ )*?- [^\n]*\n\z}n
      # The kernel writes a space, a tab, a newline, a backslash and a # as these.
      ESCAPE = /\\([0-3][0-7]{2})/n

      Mount = Data.define(:id, :parent, :device, :root, :point)
      Place = Data.define(:device, :inside)

      # A system with no mountinfo: whether 2 paths are 1 directory, by device and inode.
      class Identity
        # @param above [String] absolute
        # @param path [String] absolute
        # @return [Boolean] whether the directory at `above` is the one at `path`, or one that holds it
        def holds?(above, path)
          directory = identity(above)
          !directory.nil? && Pathname.new(path).ascend.any? { identity(_1.to_s) == directory }
        end

        # @param _path [String]
        # @return [Array<String>]
        def shown(_path) = [].freeze

        # @param _path [String]
        # @return [Array<String>]
        def parts(_path) = [].freeze

        # @param _path [String]
        # @return [Array<String>]
        def below(_path) = [].freeze

        private

        def identity(path)
          stat = File.stat(path)
          [stat.dev, stat.ino]
        rescue SystemCallError
          nil
        end
      end

      IDENTITY = Identity.new.freeze

      # @param path [String]
      # @param linux [Boolean]
      # @return [Mountinfo, Identity]
      # @raise [Error] on Linux, when the file cannot be read or parsed
      def self.read(path: PATH, linux: LINUX)
        linux ? new(File.binread(path), path:) : IDENTITY
      rescue SystemCallError => e
        raise Error, format(UNREAD, path:, reason: Error.reason_of(e))
      end

      # @param text [String] a mountinfo's
      # @param path [String] the file it came from, named when it cannot be parsed
      # @raise [Error]
      def initialize(text, path: PATH)
        @path = path
        @mounts = text.b.lines.each_with_index.map { |line, index| mount(line, index + 1) }.freeze
        refuse(TWICE) unless @mounts.uniq(&:id).size == @mounts.size
        @top = top or refuse(ROOTLESS)
        index
        freeze
      end

      # @param above [String] absolute, with no link in it
      # @param path [String] absolute, with no link in it
      # @return [Boolean] whether the directory at `above` is the one at `path`, or one that holds it, in 1 filesystem
      def holds?(above, path) = holding?(place(above), place(path))

      # @param path [String] absolute, with no link in it
      # @return [Array<String>] every path the files there read at, that one among them
      def shown(path)
        at = place(path)
        above = on(at.device).select { holding?(Place.new(_1.device, _1.root), at) }
        readable(above.map { join(_1.point, beneath(at.inside, _1.root)) }) { place(_1) == at }
      end

      # @param path [String] absolute, with no link in it
      # @return [Array<String>] each mount point where only some of the files beneath it read
      def parts(path)
        at = place(path)
        uncovered(on(at.device).select { _1.root != at.inside && holding?(at, Place.new(_1.device, _1.root)) })
      end

      # @param path [String] absolute, with no link in it
      # @return [Array<String>] each mount point below it, whatever filesystem is mounted there
      def below(path)
        clean = clean(path)
        uncovered(@mounts.select { _1.point != clean && Landing.under?(_1.point, clean) })
      end

      private

      def refuse(reason) = raise(Error, format(UNREAD, path: @path, reason:))

      def mount(line, number)
        fields = LINE.match(line) or refuse(format(MALFORMED, number:))
        id, parent, device, *paths = fields.captures
        root, point = paths.map { unescaped(_1, number) }
        Mount.new(id:, parent:, device:, root:, point:)
      end

      def unescaped(field, number)
        refuse(format(MALFORMED, number:)) if field.gsub(ESCAPE, "").include?("\\")

        field.gsub(ESCAPE) { Integer(_1.delete_prefix("\\"), 8).chr }
      end

      def top
        ids = @mounts.map(&:id)
        @mounts.find { _1.point == "/" && (_1.parent == _1.id || !ids.include?(_1.parent)) }
      end

      # A walk asks about every mount point, so each is placed once, and what is mounted is found by its name.
      def index
        @devices = @mounts.group_by(&:device).each_value(&:freeze).freeze
        @children = @mounts.reject { _1 == @top }.group_by(&:parent)
                           .transform_values { |made| made.to_h { [_1.point, _1] }.freeze }.freeze
        @places = @mounts.map(&:point).uniq.to_h { [_1, located(_1)] }.freeze
      end

      def on(device) = @devices.fetch(device, [])

      def clean(path) = Landing.lexical(path.b)

      def place(path)
        clean = clean(path)
        @places.fetch(clean) { located(clean) }
      end

      def located(clean)
        mount = holder(prefixes(clean), @top)
        Place.new(mount.device, join(mount.root, beneath(clean, mount.point)))
      end

      # As the kernel walks it: of the mounts made in this one, the first the path meets, which is the highest, and
      # then the mounts made in that. So what is mounted over a directory hides the mounts below it.
      def holder(prefixes, mount)
        made = @children.fetch(mount.id, {})
        met = prefixes.find { made.key?(_1) }
        met ? holder(prefixes, made.fetch(met)) : mount
      end

      # The root first, and the path itself last.
      def prefixes(clean) = Pathname.new(clean).descend.map(&:to_s)

      def uncovered(mounts)
        mounts.flat_map { |mount| readable([mount.point]) { place(_1) == Place.new(mount.device, mount.root) } }
      end

      def holding?(above, place) = above.device == place.device && Landing.under?(place.inside, above.inside)

      def beneath(path, above) = path.delete_prefix(above).delete_prefix("/")

      def join(above, rest) = rest.empty? ? above : "#{above.delete_suffix("/")}/#{rest}"

      # Answered in the encoding a path from the filesystem has, so a caller can compare the two.
      def readable(paths, &) = paths.select(&).uniq.map { _1.dup.force_encoding(Encoding.find("filesystem")) }
    end
  end
end
