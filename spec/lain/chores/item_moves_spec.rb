# frozen_string_literal: true

RSpec.describe Lain::Chores::ItemMoves do
  let(:table) { described_class::TABLE }

  it "has the 4 edges a chore line can take" do
    expect(table.edges).to contain_exactly(
      %i[open claim claimed], %i[abandoned claim claimed], %i[claimed done done], %i[claimed failed failed]
    )
  end

  it "starts a line open" do
    expect(table.initial).to eq(:open)
  end

  it "is shareable" do
    expect(Ractor.shareable?(table)).to be(true)
  end
end
