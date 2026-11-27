# frozen_string_literal: true

require "fileutils"

module Lain
  module CLI
    # The one line a launch says when the harness improver has left suggestions the user has not
    # seen. It names only notes it has not announced before, so a launch that follows an unchanged
    # queue stays quiet; a seen mark per project holds the announced ids, beside `ImproveSchedule`'s.
    # It sits in the notice block and the cockpit's warnings, never in the HUD's inbox counter,
    # which counts asks a human must answer.
    class ImproveNotice
      # What a launch gets when its directory resolves to no project to key a mark on.
      NONE = Class.new { def call = nil }.new.freeze

      # @param root [String] the project whose notes are counted
      # @param paths [Paths] the improvements file and the state dir
      def initialize(root:, paths: Paths.new)
        @root = root
        @paths = paths
      end

      # Keyed on the project a directory resolves to, as `ImproveSchedule.for` is.
      # @param cwd [String] where the launch will run
      # @param paths [Paths]
      # @param home [String, nil] the user's home directory, where resolution stops
      # @return [ImproveNotice, NONE]
      def self.for(cwd:, paths: Paths.new, home: paths.home_or_nil)
        new(root: Project::Resolver.new(home:, paths:).call(cwd:).project.root, paths:)
      rescue Error
        NONE
      end

      # A queue that cannot be read is the improvements command's refusal to give, never the launch's.
      # @return [String, nil] the line, or nil when nothing is new
      def call
        waiting = unsettled
        return nil if waiting.empty?

        seen = announced
        fresh = waiting - seen
        return nil if fresh.empty?

        # Marked before the line is shown: a repeat on every launch is worse than one missed after a crash.
        FileUtils.mkdir_p(File.dirname(mark_path))
        File.write(mark_path, "#{((seen & waiting) + fresh).join("\n")}\n")
        "improve: #{fresh.size} new #{fresh.size == 1 ? "suggestion" : "suggestions"} " \
          "for your lain setup (lain improvements)"
      rescue Error, SystemCallError
        nil
      end

      private

      def unsettled
        Improvements.new(root: @root, paths: @paths).unsettled_ids(project_hash: @paths.project_hash(@root))
      end

      def announced
        File.readlines(mark_path, chomp: true)
      rescue Errno::ENOENT
        []
      end

      def mark_path
        ProjectDir.new(root: @root, paths: @paths).container("gc", key: "improve-#{@paths.project_hash(@root)}.noticed")
      end
    end
  end
end
