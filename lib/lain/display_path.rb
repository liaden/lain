# frozen_string_literal: true

module Lain
  # Paths as the human reads them: relative to the agent's checkout, else to
  # the home, and spelled with the real account name rather than the alias.
  module DisplayPath
    # Run on text before any mask, so a shortened path never cuts a placeholder.
    #
    # @param text [String]
    # @param checkout [String] the agent's checkout root, in its real spelling
    # @param identity [Sensitivity::Secrets::Identity]
    # @return [String] text with every path under the checkout or the home shortened
    def self.in(text, checkout:, identity:)
      shown = identity.restore(text)
      shown = shown.gsub(under(checkout)) { relative(Regexp.last_match(1).to_s) } if real_directory?(checkout)
      shown.gsub(under(identity.restore(Sensitivity::Secrets::Identity::HOME))) { "~#{Regexp.last_match(1)}" }
    end

    # Both edges are path boundaries, so a longer name or a mid-token match is left whole,
    # while sentence punctuation after the root still counts as its end.
    def self.under(root)
      %r{(?<![\w.~/-])#{Regexp.escape(root.sub(%r{/+\z}, ""))}(/[^\s"'`]*)?(?![\w-])(?!\.[\w-])}
    end

    def self.real_directory?(path) = !path.to_s.match?(%r{\A/*\z})

    def self.relative(rest) = rest.delete_prefix("/").then { _1.empty? ? "./" : _1 }
    private_class_method :under, :relative, :real_directory?
  end
end
