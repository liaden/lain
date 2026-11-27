# frozen_string_literal: true

RSpec.describe Lain::CallContext::Origin do
  describe "MAIN" do
    it "is the chat's own agent, with no spawn" do
      expect(described_class::MAIN).to have_attributes(requester: Lain::Requester.main, task: nil,
                                                       spawn: nil, main?: true)
    end
  end

  describe ".child" do
    subject(:origin) { described_class.child(requester: "test_engineer", task: +"write it", spawn: +"blake3:s1") }

    it "names the requester from a bare word" do
      expect(origin).to have_attributes(requester: Lain::Requester.new(name: "test_engineer"), name: "test_engineer")
    end

    it "is not main" do
      expect(origin.main?).to be(false)
    end

    it "is not main when its spawn was never recorded" do
      expect(described_class.child(requester: "test_engineer", spawn: nil).main?).to be(false)
    end

    it "is deeply frozen" do
      expect(Ractor.shareable?(origin)).to be(true)
    end

    it "keeps a Requester it is handed" do
      requester = Lain::Requester.new(name: "reviewer", role: "critic")

      expect(described_class.child(requester:, spawn: "blake3:s1").requester).to equal(requester)
    end

    it "is frozen when built directly from unfrozen strings" do
      origin = described_class.new(requester: Lain::Requester.main, task: +"t", spawn: +"s")

      expect(Ractor.shareable?(origin)).to be(true)
    end

    it "is frozen when updated with unfrozen strings" do
      expect(Ractor.shareable?(described_class::MAIN.with(task: +"t", spawn: +"s"))).to be(true)
    end

    it "defaults task to nil" do
      expect(described_class.child(requester: "a", spawn: "blake3:s1").task).to be_nil
    end
  end
end
