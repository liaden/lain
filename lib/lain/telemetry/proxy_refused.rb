# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The host stays untyped, because a request that names none journals nil.
      class ProxyRefused < Declarative::Carrier
        attribute :host
        attribute :klass
        attribute :call, :lain_interned
        validates :klass, presence: { message: "must name the class of the refusal" }
        validates :call, presence: { message: "must name the call that was refused" }
      end
    end

    # A connection the sandbox refused, whether the proxy turned a command's away or web_fetch was refused a hop: the
    # host it asked for, nil where the request named none that could be read, why, and the id of the call it came from.
    # Never the rest of the request, which may hold a token.
    ProxyRefused = Data.define(:host, :klass, :call) do
      include Journalable

      def initialize(host:, klass:, call:)
        settled = Carriers::ProxyRefused.settle!(host:, klass:, call:)
        super(**settled, host: host && -host.to_s, klass: settled.fetch(:klass).to_sym)
      end
    end
  end
end
