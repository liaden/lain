# frozen_string_literal: true

module Lain
  module CLI
    module Command
      # `/egress`: the flags journaled on model requests since the last `/egress`, one line each, then
      # the HUD's `flagged` count back to nothing. A line names where a flag was and the built-in
      # shapes it found, never a value.
      class Egress
        NONE = "no egress flags"
        NO_SHAPE = "a known value"
        ENTROPY = "high-entropy token"

        def initialize = freeze

        def name = "egress"

        def usage = "/egress -- list the egress flags since the last /egress, and clear the HUD's flagged count"

        # The flags are why a human looks, so it opens now rather than behind the run.
        def disposition = :control

        def call(args, env)
          raise Error, "/egress takes no argument" unless args.to_s.strip.empty?

          flags = env.status.take_egress_flags
          return NONE if flags.empty?

          ["egress flags since the last /egress:", *flags.map { "  #{line(_1)}" }].join("\n")
        end

        private

        def line(flag)
          place = flag.turn ? "message #{flag.turn}" : flag.part
          "#{flag.host}: #{[place, *named(flag)].join(", ")}"
        end

        def named(flag)
          return flag.shapes unless flag.shapes.empty?

          flag.arms.include?("entropy") ? ENTROPY : NO_SHAPE
        end
      end
    end
  end
end
