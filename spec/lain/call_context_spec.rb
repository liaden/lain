# frozen_string_literal: true

RSpec.describe Lain::CallContext do
  let(:turn) { "blake3:aa" }

  describe ".mint" do
    it "fixes the call id by the turn and the block position, not the provider's tool_use id" do
      first = described_class.mint(turn:, index: 2, tool_use_id: "toolu_1")
      second = described_class.mint(turn:, index: 2, tool_use_id: "toolu_2")

      expect(first.call_id).to eq(second.call_id)
    end

    it "gives another block position another call id" do
      expect(described_class.mint(turn:, index: 3, tool_use_id: "t").call_id)
        .not_to eq(described_class.mint(turn:, index: 2, tool_use_id: "t").call_id)
    end

    it "keeps the provider's tool_use id" do
      expect(described_class.mint(turn:, index: 0, tool_use_id: "toolu_9").tool_use_id).to eq("toolu_9")
    end

    it "tells two children of the same role apart" do
      calls = %w[blake3:s1 blake3:s2].map do |spawn|
        origin = Lain::CallContext::Origin.child(requester: "test_engineer", spawn:)
        described_class.mint(turn:, index: 2, tool_use_id: "t", origin:)
      end

      expect([calls.first.spawn, calls.first.journal_fields]).not_to eq([calls.last.spawn, calls.last.journal_fields])
    end
  end

  describe ".of" do
    it "coerces nil to NONE" do
      expect(described_class.of(nil)).to equal(described_class::NONE)
    end

    it "returns a CallContext itself" do
      call = a_call(tool_use_id: "x")

      expect(described_class.of(call)).to equal(call)
    end

    it "refuses anything else, naming the class" do
      expect { described_class.of("a string") }.to raise_error(TypeError, /String/)
    end
  end

  describe "NONE" do
    it "is main, with no spawn" do
      expect(described_class::NONE).to have_attributes(origin: Lain::CallContext::Origin::MAIN, spawn: nil, none?: true)
    end

    it "is not a minted call" do
      expect(described_class.mint(turn:, index: 0, tool_use_id: "t").none?).to be(false)
    end
  end

  describe "#journal_fields" do
    it "omits spawn for the main agent" do
      expect(described_class.mint(turn:, index: 0, tool_use_id: "t").journal_fields.keys).to eq(["call_id"])
    end

    it "carries the spawn of a child" do
      call = a_child_call(requester: "worker", spawn: "blake3:s1")

      expect(call.journal_fields).to eq("call_id" => call.call_id, "spawn" => "blake3:s1")
    end
  end

  it_behaves_like "a lawful update", {
    value: -> { a_call },
    updates: { call_id: "call-other", tool_use_id: "toolu_7" }
  }

  describe "shareability" do
    it "holds for a minted call given an unfrozen tool_use id" do
      expect(Ractor.shareable?(described_class.mint(turn: +"blake3:aa", index: 1, tool_use_id: +"toolu_x"))).to be(true)
    end

    it "holds for a value built with unfrozen strings" do
      origin = Lain::CallContext::Origin.new(requester: Lain::Requester.main, task: +"t", spawn: +"s")
      call = described_class.new(call_id: +"id", tool_use_id: +"toolu_x", origin:)

      expect(Ractor.shareable?(call)).to be(true)
    end

    it "holds for a value updated with unfrozen strings" do
      call = a_call.with(call_id: +"id", tool_use_id: +"toolu_y")

      expect(Ractor.shareable?(call)).to be(true)
    end

    it "holds for an updated origin carrying unfrozen strings" do
      origin = Lain::CallContext::Origin::MAIN.with(task: +"t", spawn: +"s")

      expect(Ractor.shareable?(a_call.with(origin:))).to be(true)
    end
  end

  describe ".current and .within" do
    it "is NONE outside any scope" do
      expect(described_class.current).to equal(described_class::NONE)
    end

    it "shows the call inside the block and NONE after" do
      call = a_call(tool_use_id: "x")
      seen = described_class.within(call) { described_class.current }

      expect([seen, described_class.current]).to eq([call, described_class::NONE])
    end

    it "restores the previous call when the block raises" do
      call = a_call(tool_use_id: "x")

      expect { described_class.within(call) { raise "boom" } }.to raise_error("boom")
      expect(described_class.current).to equal(described_class::NONE)
    end

    it "restores an outer call after a nested one" do
      outer = a_call(tool_use_id: "o")
      inner = a_call(tool_use_id: "i")
      seen = described_class.within(outer) do
        described_class.within(inner) { nil }
        described_class.current
      end

      expect(seen).to equal(outer)
    end
  end
end
