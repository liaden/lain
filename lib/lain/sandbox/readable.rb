# frozen_string_literal: true

module Lain
  module Sandbox
    # Which paths a call's sandbox shows, for the tools that read in lain's own process and so would otherwise see
    # the host's home. A path no bind shows is told as absent, in the words a sandboxed `cat` would use.
    class Readable
      ABSENT = "No such file or directory"

      # Reads every path, which is what the ladder arm does.
      class All
        # @param _path [String]
        # @return [Boolean] false
        def absent?(_path) = false

        # @param _path [String]
        # @return [Boolean] false
        def absent_link?(_path) = false

        # @return [Boolean] true: nothing need be asked of a listing's rows
        def reads_all? = true

        # @return [All] itself
        def settled = self

        # @param _dirs [Array<String, nil>]
        # @return [All] itself
        def including(*_dirs) = self
      end

      ALL = All.new.freeze

      # @param masks [Hidden, Object] what the board was given of the sandbox; only a {Hidden} is one the file tools
      #   are held to, so this cannot disagree with whether bash is sandboxed
      # @return [Readable, All]
      def self.over(masks) = masks.respond_to?(:hides?) ? new(hidden: masks) : ALL

      # What a settled reader holds when the parts could not be read: nothing is shown.
      module Shut
        # @param _path [String]
        # @return [Boolean] true
        def self.hides?(_path) = true
      end

      # @param hidden [Hidden, Hidden::View] the unit's, built over the same parts bwrap folds
      # @param also [Array<String>] absolute directories only lain's own tools read, such as the answers and epic
      #   homes, which no bind shows
      # @param settled [Boolean] whether `hidden` is a view already read
      def initialize(hidden:, also: [], settled: false)
        @hidden = hidden
        @also = also.freeze
        @settled = settled
        freeze
      end

      # The sandbox's binds read once for the call this fiber is inside, so a pass over a listing asks the parts once.
      #
      # @return [Readable] one that answers from them; it shows nothing if they cannot be read
      def settled
        return self if @settled

        self.class.new(hidden: @hidden.view(quiet: true), also: @also, settled: true)
      rescue Error
        # Fails closed: with no `also` either, so the answers and epic homes are refused too until the parts read.
        self.class.new(hidden: Shut, settled: true)
      end

      # @param path [String] absolute
      # @return [Boolean] whether the sandbox shows nothing there
      def absent?(path)
        return false if @also.any? { Landing.under?(path.b, _1.b) }

        @settled ? @hidden.hides?(path) : settled.absent?(path)
      end

      # @param path [String] absolute
      # @return [Boolean] whether it is a link whose target the sandbox does not show
      def absent_link?(path) = File.symlink?(path) && absent?(path)

      # @return [Boolean] false
      def reads_all? = false

      # @param dirs [Array<String, nil>] absolute; a worker's checkout, which a lease's sandbox binds and the chat's
      #   does not
      # @return [Readable] one that reads under them too
      def including(*dirs) = self.class.new(hidden: @hidden, also: [*@also, *dirs.compact], settled: @settled)

      # @param path [String]
      # @return [String]
      def sentence(path) = "#{path}: #{ABSENT}"
    end
  end
end
