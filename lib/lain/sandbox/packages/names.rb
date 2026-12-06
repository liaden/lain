# frozen_string_literal: true

module Lain
  module Sandbox
    class Packages
      # What a package name or version may be, per ecosystem, checked before either is put in a URL or a prompt. Both
      # come from a lockfile a model can write, so a name that is not what its registry allows is never looked up and
      # never shown to a judge.
      module Names
        PATTERNS = {
          bundler: /\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\z/,
          cargo: /\A[A-Za-z_][A-Za-z0-9_-]{0,63}\z/,
          npm: %r{\A(?:@[A-Za-z0-9][A-Za-z0-9._~-]{0,213}/)?[A-Za-z0-9][A-Za-z0-9._~-]{0,213}\z}
        }.freeze
        VERSION = /\A[0-9A-Za-z][0-9A-Za-z.+_~-]{0,63}\z/

        # @param ecosystem [Symbol]
        # @param name [String]
        # @return [Boolean]
        def self.name?(ecosystem, name) = PATTERNS.fetch(ecosystem).match?(name.to_s)

        # @param version [String]
        # @return [Boolean]
        def self.version?(version) = VERSION.match?(version.to_s)
      end
    end
  end
end
