# frozen_string_literal: true

RSpec.describe Lain::CallContext::Sources do
  let(:origin) { Lain::CallContext::Origin.child(requester: "reviewer_code", spawn: "blake3:s1") }

  describe "NULL" do
    it "answers no grants and no marks for any origin" do
      expect([described_class::NULL.grants_for(origin), described_class::NULL.marks_for(origin)])
        .to eq([[], Set[]])
    end

    it "answers values that are frozen" do
      expect([described_class::NULL.grants_for(origin), described_class::NULL.marks_for(origin)])
        .to all(be_frozen)
    end
  end

  it "asks each reader about the origin it is given" do
    asked = []
    sources = described_class.new(grants: ->(who) { asked << who and ["host:crates.io"] },
                                  marks: ->(who) { asked << who and Set[:injection] })

    expect([sources.grants_for(origin), sources.marks_for(origin)]).to eq([["host:crates.io"], Set[:injection]])
    expect(asked).to eq([origin, origin])
  end
end
