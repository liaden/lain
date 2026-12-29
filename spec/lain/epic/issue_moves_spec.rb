# frozen_string_literal: true

RSpec.describe Lain::Epic::IssueMoves do
  it "holds exactly the 4 edges an issue's writers make" do
    expect(described_class::TABLE.edges).to contain_exactly(
      %i[pending start in_flight],
      %i[in_flight land done],
      %i[pending release done],
      %i[done reopen pending]
    )
  end
end
