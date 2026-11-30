# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # The rule for a path lain binds, read-only or read-write: no sandboxed command may be able to write any dir
      # or link on the way to it. bwrap resolves a source again at each call, so a command that can swap one of
      # those for a link picks what the next call is shown, anywhere on the host. And a bound dir must not hold a
      # home that is hidden for what else is in it. Any part that binds a path asks {#admit} and binds its answer.
      class Guard
        PRIVATE = %w[.ssh .gnupg .aws .config].freeze
        SHARED = %w[.local/share .local/bin .cargo .rustup].freeze
        DEVICES = "/dev"

        # @param home [String]
        # @param root [String] the checkout
        # @param tmpdir [String, nil] the host's, which the sandbox gets a writable one at
        # @param held [Array<String>] further dirs no bind may hold
        # @param facts [FileFacts::Live] the disk whose links are walked, which is the one the sandbox mounts
        def initialize(home:, root:, tmpdir:, held: [], facts: FileFacts::LIVE)
          @facts = facts
          @root = both(root)
          @writable = [*@root, *(both(tmpdir) if tmpdir), DEVICES]
          @private = PRIVATE.flat_map { both(File.join(home, _1)) }
          @held = [*@private, *[*SHARED.map { File.join(home, _1) }, *held].flat_map { both(_1) }]
        end

        # @param path [String] as it is spelled, so each link on the way is asked about too
        # @return [String] its real path, which is what may be bound
        # @raise [Refused]
        def admit(path)
          real = unwritten(path)
          return real if [*@held, *@root].none? { Landing.under?(_1, real) } &&
                         @private.none? { Landing.under?(real, _1) }

          raise Refused, "#{real} holds more than a toolchain, so the sandbox does not bind it"
        end

        # @param path [String] as it is spelled
        # @return [String] its real path
        # @raise [Refused]
        def unwritten(path)
          walk = Landing.walk(path, facts: @facts)
          return walk.path if [*walk.hops, walk.path].none? { writable?(_1) }

          raise Refused, "#{path} is where a sandboxed command can write, so the sandbox does not bind it"
        end

        # @param path [String] real
        # @return [Boolean]
        def writable?(path) = @writable.any? { Landing.under?(path, _1) }

        private

        def both(path) = [path, Toolchains.landed(path)].compact.uniq
      end
    end
  end
end
