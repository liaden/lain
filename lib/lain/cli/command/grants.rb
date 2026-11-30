# frozen_string_literal: true

module Lain
  module CLI
    module Command
      # `/grants`: what this project was granted to leave its sandbox for, and `/grants revoke ID` to take one back.
      # The chat's own store is the one asked, so the revoke bites its next call.
      class Grants
        USAGE = "/grants [revoke ID]"

        # @param grants [Sandbox::Grants] the chat's own
        def initialize(grants:)
          @grants = grants
          freeze
        end

        def name = "grants"

        def usage = "#{USAGE} -- list what this project was granted to leave its sandbox for, or take a grant back"

        # A revoke is why a human looks, so it acts now rather than behind the run.
        def disposition = :control

        def call(args, _env)
          word, id, *more = args.to_s.split
          return CLI::Grants.listing(@grants) if word.nil?

          raise Error, "usage: #{USAGE}" unless word == "revoke" && id && more.empty?

          CLI::Grants.revoking(@grants, id)
        end
      end
    end
  end
end
