# frozen_string_literal: true

module Lain
  class Provider
    class LlamaServer < Provider
      # The retry seam and WAL frame opener, shared with the Ollama arm but for
      # the wire label: a frame tagged with another provider's wire would be
      # reassembled by that provider's decoder and recover as an empty turn.
      class RetryTap < Ollama::RetryTap
        def open_frame(request_digest:, stream:)
          wire = stream ? "llama-server-sse" : "llama-server-json"
          Spool::RotatingFrame.new(spool: @spool, request_digest:, wire:)
        end
      end
    end
  end
end
