# frozen_string_literal: true

RSpec.describe Lain::Frontend::Ingress do
  describe "the self-pipe byte protocol" do
    it "maps every accepted input to a distinct, frozen, single byte that round-trips" do
      bytes = described_class::BYTES

      expect(bytes.keys).to match_array(%i[sigint sigterm sigquit cancel extend wait_responses promote stop])
      expect(bytes.values).to all(satisfy { |byte| byte.bytesize == 1 && byte.frozen? })
      expect(bytes.values.uniq.size).to eq(bytes.size)
      expect(described_class::DECODE).to eq(bytes.invert)
    end

    it "signal writes without blocking or raising on a writable pipe (trap-safe)" do
      ingress = described_class.new

      expect { 100.times { ingress.signal(:sigint) } }.not_to raise_error
      ingress.dispose
    end
  end
end
