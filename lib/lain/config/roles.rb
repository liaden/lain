# frozen_string_literal: true

module Lain
  class Config
    Roles = Data.define(:choices)

    # The `roles` table: the model each named role's children run under, when
    # it should not be the run's own. A model is the one thing a role may be
    # given here; its output cap and reasoning level stay the role's.
    class Roles
      TABLE = "`roles`"
      KEYS = %w[model].freeze

      # Roles no spawn reads this table for: the judge, the consolidator and the improver build their
      # own request over the run's model, so a configured model would be accepted and then ignored.
      UNHONOURED = %i[auto_approver court_clerk harness_improver].freeze

      # @param table [Hash{String=>Object}, nil] role name to its own table
      # @param path [String, nil] the config file and line to name, kept in each choice's `declared_by`
      # @return [Roles]
      # @raise [Refusal] for a role outside {Role::Catalog}, a role no spawn honours, a key a role does
      #   not take, or a model that is not a non-blank string
      def self.from(table, path:)
        table = Table.read(table, path:, name: TABLE, keys: nil)
        refuse_roles(table.keys, path)
        new(choices: table.to_h { |role, own| [role.to_sym, choice_of(role, own, path)] }.freeze)
      end

      # @return [Roles] the one that names no model for any role
      def self.empty = new(choices: {}.freeze)

      def self.refuse_roles(names, path)
        unknown = names - Role::Catalog.names.map(&:to_s)
        raise Refusal.new(no_such_role(unknown), path:, table: TABLE, key: unknown) if unknown.any?

        unhonoured = names & UNHONOURED.map(&:to_s)
        return if unhonoured.empty?

        verb = unhonoured.one? ? "does" : "do"
        raise Refusal.new("#{unhonoured.join(", ")} #{verb} not take a configured model: no spawn reads this table " \
                          "for #{unhonoured.one? ? "it" : "them"}", path:, table: TABLE, key: unhonoured)
      end
      private_class_method :refuse_roles

      def self.no_such_role(unknown)
        known = Role::Catalog.names.map(&:to_s)
        hints = unknown.filter_map do |name|
          nearest = DidYouMean::SpellChecker.new(dictionary: known).correct(name).first
          nearest && "did you mean #{nearest.inspect} for #{name.inspect}?"
        end
        ["has no role #{unknown.map(&:inspect).join(", ")}", *hints, "roles: #{known.join(", ")}"].join("; ")
      end
      private_class_method :no_such_role

      def self.choice_of(role, own, path)
        model = Table.read(own, path:, name: "#{TABLE} #{role}", keys: KEYS)["model"]
        unless model.is_a?(String) && !model.strip.empty?
          raise Refusal.new("#{role} model must be a non-blank string, got #{model.inspect}", path:, table: TABLE,
                                                                                              key: role, value: model)
        end

        Tools::Subagent::ModelChoice.of(model.strip, declared_by: "#{path || "config"} roles #{role}")
      end
      private_class_method :choice_of

      # @param role_name [Symbol]
      # @return [#bind] the configured model, or the Null choice so the run's own applies
      def choice_for(role_name) = choices.fetch(role_name, Tools::Subagent::ModelChoice::Null)

      # @param other [Roles] the more specific table
      # @return [Roles] this one's roles, each replaced by `other`'s where it names one
      def merge(other) = self.class.new(choices: choices.merge(other.choices).freeze)
    end
  end
end
