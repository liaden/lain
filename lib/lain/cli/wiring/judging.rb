# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # What a chat asks the `auto` judge with, and what the judge is told of the calls made before: the judge's
      # source and the one history it reads, which the display and the session journal both feed.
      class Judging
        # @param arms [Arms]
        # @param chronicle [#observe] told every record the session journals
        # @param config [Config] whose judge timeout bounds the judge
        # @param paths [Paths] whose user file holds the judge keys
        # @param build [#call] answers the toolset build, whose sandbox unit holds the project's grants, or nil
        def initialize(arms:, chronicle:, config:, paths:, build:)
          @config = config
          @paths = paths
          @history = Approval::Judge::History.for(arms, chronicle, build)
        end

        # @param backend [Backend]
        # @return [JudgeSource]
        def source(backend)
          JudgeSource.for(backend, config: @config, keys: -> { Config.judge(paths: @paths) }, history: @history)
        end

        # @param display [#<<] what the tool runner announces on
        # @return [#<<] the display, which also tells the history each call
        def watching(display) = @history.watching(display)
      end
    end
  end
end
