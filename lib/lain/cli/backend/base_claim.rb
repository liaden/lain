# frozen_string_literal: true

module Lain
  module CLI
    class Backend
      # WHICH arm `--api-base` belongs to, as a pure function of two names:
      # {Backend} applies it and hands each tier only the base that survives,
      # and {StartupNotices} reads it so what it tells the operator cannot
      # disagree with what the tiers were handed.
      #
      # The rule is NOT "the tier whose name is the chat's". That answer was too
      # broad, because {Backend::DEFAULT_SUMMARIZER_PROVIDER} is "ollama": under
      # it, `--provider anthropic --api-base http://my-ollama:11434` stopped
      # reaching the summarizer that flag was obviously for, which then ran
      # against loopback. The base reaches a tier when that tier is the ONLY
      # base-owning arm the operator could have meant: it IS what `--provider`
      # names, or `--provider` names no base-owning arm at all. A tier denied the
      # base loses nothing, since the arm `--provider` names receives it.
      module BaseClaim
        # Every arm that owns an `--api-base`: the two ollama arms and llama-server.
        ARMS = [*OllamaTier::NAMES, LlamaServerTier::NAME].freeze

        # @param name [String] the tier's own provider name
        # @param chat_provider [String, nil] whatever `--provider` said
        # @return [Boolean]
        def self.claims?(name, chat_provider) = name == chat_provider || !ARMS.include?(chat_provider)
      end
    end
  end
end
