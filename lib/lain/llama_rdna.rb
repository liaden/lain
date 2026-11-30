# frozen_string_literal: true

module Lain
  # Box tooling that launches the patched llama-server container on this GPU,
  # beside ollama. Nothing under it is a {Provider}: it builds and names the
  # container, and the provider that talks to it lives elsewhere.
  module LlamaRdna
  end
end
