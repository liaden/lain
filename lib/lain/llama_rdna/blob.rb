# frozen_string_literal: true

require "json"

module Lain
  module LlamaRdna
    # Finds the weights file for an ollama model by reading ollama's manifest,
    # so the container mounts the very blob ollama already holds.
    class Blob
      MODEL_LAYER = "application/vnd.ollama.image.model"

      # The manifest or the blob it names is absent.
      class Missing < Lain::Error; end

      # @param model [String] "name:tag"
      # @param models_dir [String] ollama's models directory
      # @return [String] the blob path, checked to exist
      def self.resolve(model, models_dir:) = new(model, models_dir).resolve

      def initialize(model, models_dir)
        @name, @tag = model.split(":", 2)
        @models_dir = models_dir
      end

      def resolve
        path = File.join(@models_dir, "blobs", digest.tr(":", "-"))
        raise Missing, "model blob is absent: #{path}" unless File.file?(path)

        path
      end

      private

      def digest
        layer = layers.find { |l| l.is_a?(Hash) && l["mediaType"] == MODEL_LAYER }
        layer&.fetch("digest", nil) || unreadable("has no model layer")
      end

      def layers
        parsed = JSON.parse(File.read(manifest_path))
        parsed.is_a?(Hash) && parsed["layers"].is_a?(Array) ? parsed["layers"] : unreadable("has no layers")
      rescue JSON::ParserError
        unreadable("is not JSON")
      end

      def unreadable(why) = raise(Missing, "model manifest #{why}: #{manifest_path}")

      def manifest_path
        path = File.join(@models_dir, "manifests", "registry.ollama.ai", "library", @name, @tag.to_s)
        raise Missing, "model manifest is absent: #{path}" unless File.file?(path)

        path
      end
    end
  end
end
