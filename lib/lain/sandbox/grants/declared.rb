# frozen_string_literal: true

module Lain
  module Sandbox
    class Grants
      Declared = Data.define(:kind, :subject, :source)

      # What the config grants, read and never written to the project's file. It covers every requester, since the
      # human wrote it for the project, and a revoke does not reach it: the config is what changes it. A host is
      # compared as the file's own entries are, so 1 spelling of it covers every spelling.
      class Declared
        # @param row [Config::Grants::Row]
        # @return [Declared]
        def self.of(row) = new(kind: row.kind, subject: spelled(row.kind, row.subject), source: row.source)

        # @return [String]
        def self.spelled(kind, subject) = kind == Entry::HOSTED ? SeenHosts.normalize(subject.b) : subject

        # @param kind [Symbol, String]
        # @param subject [String] anything else is covered by none
        # @return [Boolean]
        def covers?(kind, subject)
          self.kind == kind.to_sym && subject.is_a?(String) && self.subject == self.class.spelled(self.kind, subject)
        end
      end
    end
  end
end
