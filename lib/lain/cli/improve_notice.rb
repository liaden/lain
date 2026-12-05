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
      NONE = Class.new do
        def call = nil
        def line = nil
        def mark = nil
      end.new.freeze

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

      # Says the line and marks it announced, for a launch that shows it at once.
      # @return [String, nil]
      def call
        line.tap { mark if _1 }
      end

      # A queue that cannot be read is the improvements command's refusal to give, never the launch's.
      # Writes nothing, so a launch whose screen may hide the line marks it only once it is shown.
      # @return [String, nil] the line, or nil when nothing is new
      def line
        @counted = unsettled - announced
        return nil if @counted.empty?

        "improve: #{@counted.size} new #{@counted.size == 1 ? "suggestion" : "suggestions"} " \
          "for your lain setup (lain improvements)"
      rescue Error, SystemCallError
        nil
      end

      # Holds the notes {#line} counted as announced, so one that lands after it is still told of.
      # @return [void]
      def mark
        return if @counted.to_a.empty?

        FileUtils.mkdir_p(File.dirname(mark_path))
        File.write(mark_path, "#{((announced & unsettled) + @counted.to_a).join("\n")}\n")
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
