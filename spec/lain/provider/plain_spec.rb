# frozen_string_literal: true

RSpec.describe Lain::Provider::Plain do
  let(:bad) { (+"ab\xFFcd").force_encoding(Encoding::UTF_8) }

  describe ".plain?" do
    it "accepts finite numbers and valid strings, nested" do
      expect(described_class.plain?({ "a" => [1, 2.5, "x", nil, true, { "b" => false }] })).to be(true)
    end

    [["a NaN", Float::NAN], ["an infinity", Float::INFINITY], ["an invalid string", ->(bad) { bad }],
     ["a symbol key", { a: 1 }], ["an invalid key", ->(bad) { { bad => 1 } }],
     ["a nested defect", ->(_bad) { [{ "a" => [Float::NAN] }] }], ["an object", Object.new]].each do |label, value|
      it "refuses #{label}" do
        value = value.call(bad) if value.is_a?(Proc)

        expect(described_class.plain?(value)).to be(false)
      end
    end
  end

  describe ".scrub" do
    it "replaces invalid bytes in strings, keys and nesting with the replacement character" do
      scrubbed = described_class.scrub({ bad.dup => [bad.dup, { "k" => bad.dup }] })

      expect(scrubbed).to eq({ "ab�cd" => ["ab�cd", { "k" => "ab�cd" }] })
    end

    it "turns a non-finite float into nil and leaves finite values alone" do
      expect(described_class.scrub({ "a" => Float::NAN, "b" => [Float::INFINITY, 1.5, 2, true] }))
        .to eq({ "a" => nil, "b" => [nil, 1.5, 2, true] })
    end

    it "does not mutate its argument" do
      original = bad.dup

      described_class.scrub([original])

      expect(original.valid_encoding?).to be(false)
    end
  end
end
