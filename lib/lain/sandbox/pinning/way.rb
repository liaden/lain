# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # The way down to each destination, each step of it looked at with no link followed.
      class Way
        MISSING = [Errno::ENOENT::Errno, Errno::ENOTDIR::Errno].freeze
        LINK = "is a link"
        DANGLING = "is a link to what is not there"
        ABSENT = "is not there"

        # @param facts [Seen]
        def initialize(facts)
          @facts = facts
          @walked = {}.compare_by_identity
        end

        # @param breach [Breach]
        # @param linked [#call] whether a destination may itself be a link, to something that is there
        # @return [void]
        # @raise [Moved]
        def check(breach, linked:)
          path, found = strayed(breach.steps) || ended(breach, linked)
          return if found.nil? || (breach.lost && found == ABSENT)

          raise Moved.new(dest: breach.dest, path:, found:)
        end

        # bwrap would make the file a link names, wherever that is on the host.
        #
        # @param dest [String]
        # @return [void]
        # @raise [Moved]
        def refuse_dangling(dest)
          raise Moved.new(dest:, path: dest, found: DANGLING) if @facts.symlink?(dest) && !@facts.exist?(dest)
        end

        # A new directory is never made through a link: mkdir follows none at its own name, and each name above has
        # been looked at.
        #
        # @param steps [Array<String>] each directory to be there, from the top
        # @return [void]
        # @raise [Moved]
        # @raise [SystemCallError]
        def make(steps)
          steps.each do |step|
            found = unlike_directory(step)
            raise Moved.new(dest: steps.last, path: step, found:) unless found.nil? || found == ABSENT

            Dir.mkdir(step, 0o700) if found
          end
        end

        private

        # Every mask in a directory has the same way down, which is the same Array.
        def strayed(steps)
          @walked.fetch(steps) do
            step = steps.find { unlike_directory(_1) }
            @walked[steps] = step && [step, unlike_directory(step)]
          end
        end

        def unlike_directory(step)
          stat = @facts.at(step)
          return unreadable(stat) unless stat.is_a?(File::Stat)
          return if stat.directory?

          stat.symlink? ? LINK : "is not a directory"
        end

        def ended(breach, linked)
          return unless breach.last

          stat = @facts.at(breach.last)
          found = stat.is_a?(File::Stat) ? (LINK if stat.symlink? && !linked.call(breach.dest)) : unreadable(stat)
          [breach.last, found] if found
        end

        def unreadable(errno) = MISSING.include?(errno) ? ABSENT : "cannot be read"
      end
    end
  end
end
