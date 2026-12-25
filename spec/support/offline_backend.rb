# frozen_string_literal: true

# A {Lain::CLI::Backend} whose provider is one the example holds, so no tier is built and nothing reaches a network.
module OfflineBackend
  # root: has no default, because a Dir.pwd default reads the real checkout.
  #
  # @param provider [Lain::Provider] answered for every `provider` call
  # @param root [String] the project root the backend reads config and skills under
  # @param options [Hash] merged over the chat defaults
  # @param backend [Hash] the Backend's own keywords, such as `middleware:` and `paths:`
  # @return [Lain::CLI::Backend]
  def self.over(provider, root:, options: {}, **backend)
    Class.new(Lain::CLI::Backend) { define_method(:provider) { |**| provider } }
         .new({ provider: "ollama", model: nil, max_tokens: 64, **options }, root:, **backend)
  end
end
