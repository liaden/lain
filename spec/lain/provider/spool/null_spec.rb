# frozen_string_literal: true

RSpec.describe Lain::Provider::Spool::Null do
  subject(:spool) { described_class.new }

  it "closes and retires with nothing to do" do
    expect([spool.close, spool.retire]).to all(be_nil)
  end
end
