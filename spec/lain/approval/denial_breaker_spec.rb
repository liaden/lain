# frozen_string_literal: true

RSpec.describe Lain::Approval::DenialBreaker do
  describe ".for" do
    it "answers off with an arm that applies a judge's deny" do
      expect(described_class.for(:off).maps_deny?).to be(false)
    end

    it "answers escalate_only with an arm that hands a deny down" do
      expect(described_class.for("escalate_only").maps_deny?).to be(true)
    end

    it "refuses breaker, which no longer exists, and any other arm" do
      %i[breaker sometimes].each do |arm|
        expect { described_class.for(arm) }.to raise_error(ArgumentError, /#{arm}/)
      end
    end
  end
end
