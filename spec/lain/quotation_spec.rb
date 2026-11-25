# frozen_string_literal: true

# The one way a prompt quotes text it did not write: bounded, and saying so when it was cut.
RSpec.describe Lain::Quotation do
  describe ".block" do
    it "quotes every line" do
      expect(described_class.block("one\ntwo", limit: 100)).to eq("> one\n> two")
    end

    it "cuts at the limit and says how much there was" do
      expect(described_class.block("abcdef", limit: 3)).to eq("> abc\n\nThe quote is cut at 3 of its 6 characters.")
    end

    it "quotes a text exactly at the limit whole" do
      expect(described_class.block("abc", limit: 3)).to eq("> abc")
    end
  end

  describe ".line" do
    it "folds the text onto one line" do
      expect(described_class.line("one\n\n two ", limit: 100)).to eq("one two")
    end

    it "cuts at the limit and says how much there was" do
      expect(described_class.line("abcdef", limit: 3)).to eq("abc (cut at 3 of its 6 characters)")
    end

    it "keeps a line exactly at the limit whole" do
      expect(described_class.line("abc", limit: 3)).to eq("abc")
    end
  end

  describe ".capped" do
    it "leaves a section within the limit as it is" do
      expect(described_class.capped("short", limit: 10)).to eq("short")
    end

    it "leaves a section exactly at the limit as it is" do
      expect(described_class.capped("abc", limit: 3)).to eq("abc")
    end

    it "cuts a longer section and says so" do
      expect(described_class.capped("abcdef", limit: 3)).to eq("abc\n\nThis section is cut at 3 of its 6 characters.")
    end
  end
end
