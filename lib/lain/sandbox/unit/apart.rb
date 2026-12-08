# frozen_string_literal: true

module Lain
  module Sandbox
    class Unit
      # Where lain keeps what a call must not write (every project's grants, a checkout's link census), compared
      # with the root by spelling and by mount.
      class Apart
        TOGETHER = "--boundary sandbox cannot run with the root %<root>s and lain's %<held>s in %<dir>s, since " \
                   "a command could write its own %<held>s. Keep lain's state outside the project (XDG_STATE_HOME), " \
                   "or run lain with --boundary ladder"
        UNKNOWN = "--boundary sandbox cannot run with lain's %<held>s in %<dir>s, since it cannot tell where " \
                  "that is: %<reason>s"

        # @param root [String] where it lands
        # @param mounts [Mountinfo, Mountinfo::Identity]
        def initialize(root, mounts:)
          @root = root
          @mounts = mounts
        end

        # @param dir [String] absolute, there yet or not
        # @param held [String] what lain keeps there, as the refusal names it
        # @return [void]
        # @raise [Error] when either holds the other, or it cannot be told
        def check(dir, held: "grants")
          landing = Landing.eventual(dir, cwd: File::SEPARATOR).first
          return unless [[@root, landing], [landing, @root]].any? { |above, path| holds?(above, path) }

          raise Error, format(TOGETHER, root: Utf8.escaped(@root), dir: Utf8.escaped(landing), held:)
        rescue SystemCallError => e
          raise Error, format(UNKNOWN, dir: Utf8.escaped(dir), reason: Error.reason_of(e), held:)
        rescue Landing::Dangling => e
          raise Error, format(UNKNOWN, dir: Utf8.escaped(dir), reason: e.message, held:)
        end

        private

        def holds?(above, path) = Landing.under?(path.b, above.b) || @mounts.holds?(above, path)
      end
    end
  end
end
