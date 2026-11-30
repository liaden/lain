# frozen_string_literal: true

module Lain
  class Provider
    # The OpenAI-compatible `/v1/chat/completions` arm for one patched
    # llama-server, one model per server.
    class LlamaServer < Provider
      def complete(_request)
        raise NotImplementedError, "Provider::LlamaServer#complete is not built yet"
      end
    end
  end
end
