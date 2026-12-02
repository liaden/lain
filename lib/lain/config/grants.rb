# frozen_string_literal: true

module Lain
  class Config
    Grants = Data.define(:hosts, :devices, :always_ask, :project_grants)

    # The `grants` table: the hosts and devices a sandboxed call may reach without being asked, and the hosts it must
    # always be asked about. They are read, never written into the project's grants file, so a revoke cannot reach
    # them and a human edit of the config is what changes them.
    #
    # The user's file is the only one that grants. A trusted project may add `always_ask` rows, which only tighten,
    # and its hosts and devices count only when the user's file sets `project_grants`, so a project cannot widen what
    # the user chose.
    class Grants
      # One host or device that was declared, and which file declared it.
      Row = Data.define(:kind, :subject, :source)

      USER = "user file"
      PROJECT = "project file"
      TABLE = "`grants`"
      WILDCARD = "names a wildcard, but a host is granted by its whole name and a wildcard would match none"
      PROJECT_SWITCH = "belongs in the user's config.rb, not a project's"
      LISTS = %w[hosts devices always_ask].freeze
      KEYS = [*LISTS, "project_grants"].freeze

      # @param table [Hash{String=>Object}, nil]
      # @param path [String, nil] the config file and line to name
      # @param project [Boolean] whether the table is a project file's, which may not say `project_grants`
      # @return [Grants]
      # @raise [Refusal] for an unknown key, a list that is not an array of non-blank strings, or a
      #   `project_grants` that is not a boolean
      def self.from(table, path:, project: false)
        table = Table.read(table, path:, name: TABLE, keys: KEYS)
        if project && table.key?("project_grants")
          refuse(PROJECT_SWITCH, path, "project_grants",
                 table["project_grants"])
        end
        lists = LISTS.to_h { |key| [key.to_sym, names(table[key], key, path)] }
        new(**lists, project_grants: switch(table["project_grants"], path))
      end

      # @return [Grants] granting nothing, asking about nothing, and refusing a project's grants
      def self.empty = from(nil, path: nil)

      def self.names(value, key, path)
        value = [] if value.nil?
        refuse("must be an array of non-blank strings", path, key, value) unless named?(value)
        wild = key == "hosts" ? value.grep(/\*/) : []
        refuse(WILDCARD, path, key, wild) if wild.any?
        value.map { |name| -name.strip }.uniq.freeze
      end
      private_class_method :names

      def self.named?(value) = value.is_a?(Array) && value.all? { _1.is_a?(String) && !_1.strip.empty? }
      private_class_method :named?

      def self.switch(value, path)
        return false if value.nil?

        refuse("must be true or false", path, "project_grants", value) unless [true, false].include?(value)
        value
      end
      private_class_method :switch

      def self.refuse(message, path, key, value)
        raise Refusal.new("#{key} #{message}, got #{value.inspect}", path:, table: TABLE, key:, value:)
      end
      private_class_method :refuse

      # @param project [Grants] the project file's table
      # @return [Grants] this one, with the project's `always_ask` rows added and, when this one sets
      #   `project_grants`, the project's hosts and devices; `project_grants` is this one's alone
      def meet(project)
        taken = accepted(project)
        with(hosts: (hosts | taken.hosts).freeze, devices: (devices | taken.devices).freeze,
             always_ask: (always_ask | project.always_ask).freeze)
      end

      # @param project [Grants] the project file's table
      # @return [Array<Row>] what {#meet} grants, the user's first, each once
      def declared(project)
        (rows(USER, self) + rows(PROJECT, accepted(project))).uniq { [_1.kind, _1.subject] }
      end

      private

      def accepted(project) = project_grants ? project : self.class.empty

      def rows(source, from)
        from.hosts.map { Row.new(kind: :host, subject: _1, source:) } +
          from.devices.map { Row.new(kind: :device, subject: _1, source:) }
      end
    end
  end
end
