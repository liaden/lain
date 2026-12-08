# frozen_string_literal: true

module Lain
  module Sandbox
    class Grants
      Subject = Data.define(:kind, :name)

      # What a grant is of: its kind and the name it gives, written `host:crates.io` wherever a grant is said or
      # journaled. Its kind is any the grants file holds, so the gh shim's and a package's are kinds as a leave's are.
      class Subject
        SEPARATOR = ":"
        UNNAMED = "a grant subject needs a kind and a name, got %s"

        # The one way a subject comes in as text: a config grant line, or a grant a CallContext holds.
        #
        # @param text [String] `<kind>:<name>`, split at its first colon
        # @return [Subject] whose name keeps its bytes as they came, text or not
        # @raise [ArgumentError] for text with no kind
        def self.parse(text)
          kind, name = text.b.split(SEPARATOR, 2)
          raise ArgumentError, format(UNNAMED, text.inspect) unless name

          new(kind: kind.force_encoding(Encoding::UTF_8), name: name.force_encoding(Encoding::UTF_8))
        end

        # @param kind [Symbol, String] shaped as the grants file's {Entry::KIND}
        # @param name [String]
        # @raise [ArgumentError] for a kind of another shape, or a name that is no text
        def initialize(kind:, name:)
          shown = "#{kind}#{SEPARATOR}#{name.inspect}"
          raise ArgumentError, format(UNNAMED, shown) unless Entry::KIND.match?(kind.to_s) && name.is_a?(String)

          super(kind: kind.to_sym, name: -name)
        end

        # @return [String] as the grants file and the journal have always written it
        def to_s = "#{kind}#{SEPARATOR}#{name}"
      end
    end
  end
end
