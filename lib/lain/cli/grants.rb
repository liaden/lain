# frozen_string_literal: true

require "thor"

module Lain
  module CLI
    # `lain grants [list]` and `lain grants revoke ID`: what this project was granted to leave its sandbox for, and the
    # way to take one back. The file is the project's, so a revoke here bites a chat running in another terminal at its
    # next read. `/grants` says the same words through the same two class methods.
    class Grants < ::Thor
      include Exe::Boundary

      namespace "grants"

      NONE = "no grants"
      FIELDS = %i[id kind subject requester by].freeze
      UNNAMED = "-"
      EVERYONE = "everyone"
      private_constant :NONE, :FIELDS, :UNNAMED, :EVERYONE

      def self.exit_on_failure? = true

      # @param grants [Sandbox::Grants, #each]
      # @return [String] a row of tab-separated id, kind, subject, requester and who answered for each live grant,
      #   then one for each the config declares, with a dash for its id, everyone for its requester and its file
      #   where the answerer goes
      # @raise [Lain::Error] when the file cannot be read whole
      def self.listing(grants)
        rows = grants.map { |entry| FIELDS.map { entry.public_send(_1) }.join("\t") }
        rows += grants.declared.map { |row| [UNNAMED, row.kind, row.subject, EVERYONE, row.source].join("\t") }
        rows.empty? ? NONE : rows.join("\n")
      end

      # @param grants [Sandbox::Grants]
      # @param id [String]
      # @return [String] what went: a revoke takes every live twin of the grant with it
      # @raise [Sandbox::Grants::Unknown] for an id that is not live
      def self.revoking(grants, id)
        entry = grants.find { _1.id == id } || raise(::Lain::Sandbox::Grants::Unknown, id)
        grants.revoke(id)
        "revoked #{entry.kind} #{entry.subject} for #{entry.requester}"
      end

      default_command :list

      desc "list", "The grants this project holds: id, kind, subject, requester and who answered"
      def list = render { self.class.listing(grants) }

      desc "revoke ID", "Take a grant back, with every other grant of the same thing to the same requester"
      def revoke(id) = render { self.class.revoking(grants, id) }

      no_commands do
        def grants
          root = ::Lain::Project::Resolver.default_project.root
          ::Lain::Sandbox::Grants.for(root:, paths: ::Lain::Paths.new)
        end
      end
    end
  end
end
