# frozen_string_literal: true

require "find"

module Lain
  module Tools
    class GitShow < Tool
      # The objects dir git_show vetted, held open from the check on. Every git after the check is pointed at
      # the open dir through /proc, so swapping the path for a link afterwards changes nothing git reads; a
      # box with no /proc names the path, and a swap there lands. A link anywhere under the dir is refused,
      # since a pack, a pack dir, a loose object or the info dir linked in lends git another store.
      #
      # 2 races stay open to a concurrent writer, and only confinement closes them: a link swapped in under
      # the dir between the scan and git's own open of that entry, and an `info/alternates` written after the
      # check. The second is narrowed by {#unborrowed!}, asked once more after the last git.
      class Objects
        PROC = "/proc/%<pid>d/fd/%<fd>d"

        # @param dir [String] real; the checkout's own objects dir, already vetted as such
        # @return [Objects]
        # @raise [Refusal] when the dir moved before it was opened, holds a link, or names an alternate
        def self.pinned(dir)
          held = Dir.open(dir)
          new(dir, held).tap(&:check!)
        rescue Refusal
          held&.close
          raise
        rescue SystemCallError => e
          held&.close
          raise Refusal, "git_show could not hold the objects dir open (#{e.message}), so it reads none of it"
        end

        def initialize(dir, held)
          @dir = dir
          @held = held
          @path = File.directory?("/proc/self/fd") ? format(PROC, pid: Process.pid, fd: held.fileno) : dir
        end

        # @return [Hash{String=>String}] what points git at the dir that was checked
        def env = { "GIT_OBJECT_DIRECTORY" => @path }

        def close = @held.close

        # @raise [Refusal]
        def check!
          raise Refusal, moved unless File.realpath(@path) == @dir

          linked = Find.find("#{@path}/").find { File.symlink?(_1) }
          raise Refusal, link(linked) if linked

          unborrowed!
        end

        # @raise [Refusal] when the held dir names an alternate store
        def unborrowed!
          return unless File.size?(File.join(@path, "info", "alternates"))

          raise Refusal, "this repository borrows objects from an alternate store, so a ref could name another " \
                         "repository's objects; git_show reads none while one is configured"
        end

        private

        def moved = "#{@dir} moved while git_show opened it, so git_show reads none of it"

        def link(entry)
          "#{entry.delete_prefix("#{@path}/")} is a link under its objects dir, which could lend git another " \
            "repository's objects; git_show reads none of it"
        end
      end
    end
  end
end
