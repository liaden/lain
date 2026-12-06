# frozen_string_literal: true

module Lain
  module Sandbox
    class RunLaterBinds
      # The links above the files git reads or runs as the human, as they were when no call was running: a call can
      # repoint one and use it in the next call, or in a call beside it, so each call's end puts back every one that
      # differs, whether or not that call is the one that changed it.
      class Links
        # @param root [String] the checkout, absolute
        # @param store [#load, #save] where the baseline is kept, so every process on the checkout reads the same one
        def initialize(root:, store:)
          @root = root
          @store = store
        end

        # What a path was and is now, and whether it is as it was.
        Restored = Data.define(:ok, :was, :now)

        # Takes these paths as they are now, which is the human's own state of them. Kept relative to the checkout, so
        # every spelling of it reads the same.
        #
        # @param paths [Array<String>] absolute
        # @return [void]
        def adopt(paths)
          @store.save(paths.select { inside?(_1) }.to_h { [relative(_1), target(_1)] })
          nil
        end

        # Puts back each link that leads elsewhere than it did: one that was a link is made again with its old
        # target, and a link where there was none is taken away. Never follows a link. Only an entry that lies in the
        # checkout and is among `allowed` is used, since what is kept is a file and not a promise.
        #
        # A link is a human's or a call's, and which cannot be read off the link. A call that has just ended asks
        # for no more than that it still leads where it was just seen; one put back on behalf of a call that is not
        # here passes what that call was seen leaving, and a link that leads anywhere else is left alone.
        #
        # @param allowed [Array<String>] the paths this call's own scan found
        # @param planted [Hash{String => String, nil}, nil] relative path to what a call was seen leaving it at
        # @return [Hash{String => Restored}] each path that differed
        def restore(allowed, planted: nil)
          was = baseline(allowed)
          differing(allowed).to_h do |path, now|
            expected = planted ? planted.fetch(relative(path), :unseen) : now
            [path, Restored.new(ok: expected == now && put_back(path, was[path], now), was: was[path], now:)]
          end
        end

        # @param allowed [Array<String>] as {#restore}
        # @return [Hash{String => String, nil}] each link that differs from what was adopted, with where it leads
        def differing(allowed)
          baseline(allowed).reject { |path, was| target(path) == was }.to_h { |path, _| [path, target(path)] }
        end

        # @param path [String] absolute
        # @param allowed [Array<String>] as {#restore}
        # @return [Boolean] whether `path` is a link that was adopted and leads where it did
        def held?(path, allowed)
          File.symlink?(path) && (was = baseline(allowed)).key?(path) && was[path] == target(path)
        end

        # @param allowed [Array<String>] as {#restore}
        # @return [Integer] how many kept entries are not used
        def foreign(allowed)
          @store.load.size - baseline(allowed).size
        rescue Census::Corrupt
          0
        end

        # @return [Boolean] whether what is kept can be read
        def readable?
          @store.load
          true
        rescue Census::Corrupt
          false
        end

        private

        def baseline(allowed)
          @store.load.filter_map do |kept, was|
            path = File.join(@root, kept)
            [path, was] if inside?(path) && allowed.include?(path)
          end.to_h
        rescue Census::Corrupt
          {}
        end

        def relative(path) = path.delete_prefix("#{@root}/")

        def inside?(path) = path.start_with?("#{@root}/") && File.expand_path(path) == path

        def target(path) = File.symlink?(path) ? File.readlink(path) : nil

        def put_back(path, was, expect)
          return false unless target(path) == expect

          File.unlink(path) if File.symlink?(path)
          File.symlink(was, path) if was
          target(path) == was
        rescue SystemCallError
          false
        end
      end
      private_constant :Links
    end
  end
end
