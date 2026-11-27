# frozen_string_literal: true

RSpec.describe Lain::DigestPrefix do
  let(:digest) { "blake3:989b401d#{"0" * 56}" }

  describe ".hex" do
    it "takes hex with or without the full scheme" do
      expect(%w[989b blake3:989b].map { described_class.hex(_1) }).to eq(%w[989b 989b])
    end

    it "is nil for a bare scheme, an empty string, a partial scheme, an uppercase scheme or non-hex" do
      expect(["blake3:", "", "bla", "BLAKE3:989b", "989B", "zz", "blake3:zz"].map { described_class.hex(_1) })
        .to all(be_nil)
    end
  end

  describe ".match?" do
    it "matches hex with or without the scheme, short or long" do
      expect(%w[989b blake3:989b blake3:989b401d].map { described_class.match?(digest, _1) }).to all(be(true))
    end

    it "refuses a wrong prefix, a wrong-case scheme and a bare scheme" do
      expect(%w[98a BLAKE3:989b blake3:].map { described_class.match?(digest, _1) }).to all(be(false))
    end

    it "matches a digest recorded without its scheme" do
      expect(described_class.match?("989b401d", "blake3:989b")).to be(true)
    end
  end

  describe ".bare" do
    it "removes the scheme when present" do
      expect([described_class.bare(digest), described_class.bare("989b")]).to eq(["989b401d#{"0" * 56}", "989b"])
    end
  end
end
