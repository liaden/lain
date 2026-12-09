# frozen_string_literal: true

module Lain
  class Sensitivity
    # What a tool-call line is masked with: the literals the session knows, and the directories and
    # project root it shows whole rather than reads as a key.
    #
    # @!attribute [r] secrets
    #   @return [Secrets::Source] the values masked wherever they appear
    # @!attribute [r] known_paths
    #   @return [KnownPaths] the paths a line may name
    LineMask = Data.define(:secrets, :known_paths) do
      # @param secrets [Secrets::Source]
      # @param known_paths [KnownPaths]
      def initialize(secrets: Secrets::Source::DEFAULT, known_paths: KnownPaths::NONE) = super

      # @param text [String] one line a call is announced by
      # @param context [#worker_env, nil] the call whose worker's own environment is added
      # @return [String] the line with every detected or given secret masked
      def text(text, context) = TextMask.text(text, secrets: secrets.for(context), known_paths:)
    end
  end
end
