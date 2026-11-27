# frozen_string_literal: true

require "json"
require "fileutils"

module Lain
  class StatusFeed
    # Where the state struct actually lands on disk. Deriving is an EVENT
    # concern (which record moves which field); publishing is a FILE concern
    # (where the path is, how the bytes replace, what a half-written one would
    # do to a reader), and the two change for different reasons.
    #
    # Atomic replace: the new bytes land in a sibling file in the SAME
    # directory (so the rename is a same-filesystem, single-inode-swap
    # operation), and only `File.rename` -- never a partial `File.write` --
    # ever lands on the published path. A reader polling that path
    # (tmux's `#(...)` status job) therefore only ever observes a WHOLE, valid
    # struct, never a half-written one; a failed write (ENOSPC, permissions) leaves
    # the prior good state in place instead of corrupting it, and raises,
    # because a state feed that cannot write is not a state feed that should
    # pretend it did.
    #
    # There are TWO files, each landed by that rename: state.json first, then
    # hud.txt (the same `hud` string, for tmux to read without a JSON parser).
    # A refusal on the second leaves a new state.json beside the old hud.txt
    # and does not remember the token, so the next call republishes both.
    #
    # The change token is the caller's, not this object's: {StatusFeed} knows
    # which of its fields are events and which are clock readings, and this
    # object only has to remember the last token it was given and compare.
    class Publication
      # The state feed could not be written. Distinct from {Paths::Unwritable}
      # rather than reusing it: that one answers "a directory could not be
      # created", which is one of the three ways this fails, and the sentence
      # an operator needs here is about the state feed and the variable that
      # moves it. The kernel's own error stays reachable as `#cause`.
      class Unpublishable < Error
        def initialize(path, cause)
          super("lain cannot publish the state feed to #{path}: #{cause.message}. " \
                "This is machine state, rewritten every turn and kept out of your project " \
                "on purpose; XDG_STATE_HOME chooses where it lives.")
        end
      end

      # Plain text for tmux to read with no JSON parser in the way.
      HUD_FILE = "hud.txt"

      # @param path [String] the state file; hud.txt is written beside it
      def initialize(path)
        @path = path
        @published = nil
      end

      # Publish, unless this exact token was the last one published -- a
      # duplicate delivery must not cost a write+rename it did not earn.
      #
      # The full struct is built by the BLOCK rather than passed in, so a
      # caller composing it out of something expensive (or from a running
      # clock, which must be stamped at write time and not before) pays only
      # on a publish that actually happens.
      #
      # @param token [Object] compared with `==` against the last published
      # @yieldparam token [Object] the same token, for composing the struct
      # @yieldreturn [Hash] the JSON-shaped struct to write; must hold "hud" (a String)
      # @return [Object, nil] the struct written, nil when nothing was
      def call(token)
        return if token == @published

        struct = yield(token)
        write(struct)
        @published = token
        struct
      end

      private

      # Every kernel refusal on this path becomes ONE named error, because the
      # move to `$XDG_STATE_HOME` changed which refusals are reachable. Under
      # `<project>/.lain/` the destination was essentially always writable, so a
      # bare `Errno` escaping here was a disk-full curiosity. Under
      # `$XDG_STATE_HOME` it can be read-only, owned by someone else, or have a
      # plain file where the per-project directory belongs, and the raw errno
      # names a path the operator never typed, with no mention of lain. That
      # reads as a crash; it is a misconfiguration, and it has a lever.
      #
      # state.json lands before hud.txt, so a failure between them leaves the
      # two out of step until the retry the unremembered token earns.
      def write(struct)
        AtomicFile.write(@path, JSON.generate(struct))
        AtomicFile.write(File.join(File.dirname(@path), HUD_FILE), struct.fetch("hud"))
      rescue SystemCallError => e
        raise Unpublishable.new(@path, e)
      end
    end
  end
end
