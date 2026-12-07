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

  it_behaves_like "a lawful update", {
    value: -> { a_call },
    updates: { checkout: :ro, grants: ["host:crates.io"], marks: Set[:injection], root: "/work/app" }
  }

  describe "the sandbox inputs" do
    it "default to the null of each: read-write, no grants, no marks, no intent" do
      expect(described_class::NONE).to have_attributes(checkout: :rw, grants: [], marks: Set[], intent: nil)
    end

    it "reaches a minted call with the same defaults" do
      expect(described_class.mint(turn:, index: 0, tool_use_id: "t"))
        .to have_attributes(checkout: :rw, grants: [], marks: Set[], intent: nil)
    end

    it "has no root by default, so a prefix check cannot read every path as inside it" do
      [described_class::NONE, described_class.mint(turn:, index: 0, tool_use_id: "t"),
       described_class.new(call_id: "c", tool_use_id: "t")].each do |call|
        expect { call.root }.to raise_error(Lain::Error, /no root/)
      end
    end

    describe "an unrooted call" do
      let(:call) { a_call(root: described_class::Unrooted.new(cause: "no env")) }

      it "raises from #to_h and from pattern matching on root" do
        expect { call.to_h }.to raise_error(Lain::Error, /no env/)
        expect { call.deconstruct_keys([:root]) }.to raise_error(Lain::Error, /no env/)
      end

      it "still answers the other members to #deconstruct_keys" do
        expect(call.deconstruct_keys([:checkout])).to eq(checkout: :rw)
      end

      it "keeps its cause through #with" do
        expect { call.with(checkout: :ro).root }.to raise_error(Lain::Error, /no env/)
      end

      it "takes a real root back through #with" do
        expect(call.with(root: "/w").root).to eq("/w")
      end
    end

    it "raises, naming the cause, when an unrooted call's root is read" do
      call = a_call(root: described_class::Unrooted.new(cause: "no env"))

      expect { call.root }.to raise_error(Lain::Error, /no env/)
      expect(call.checkout).to eq(:rw)
    end

    it "refuses a checkout that is neither :rw nor :ro" do
      expect { a_call(checkout: :rwx) }.to raise_error(ArgumentError, /rwx/)
    end

    it "freezes what it is given, and takes marks as symbols" do
      call = a_call(grants: [+"host:a"], marks: %w[injection], root: +"/w")

      expect([call.grants, call.grants.first, call.marks, call.root]).to all(be_frozen)
      expect(call.marks).to eq(Set[:injection])
    end

    it "takes marks as a Hash of what set each, naming the marks and keeping what the human is told of them" do
      held = Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/w/.env", at: "t")
      call = a_call(marks: { touched_secret: held })

      expect([call.marks, call.marked, call.marked]).to eq([Set[:touched_secret], { touched_secret: held },
                                                            { touched_secret: held }])
      expect(call.marked).to be_frozen
    end

    it "holds no account of a mark that a later `with` names alone" do
      held = Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/w/.env", at: "t")
      later = a_call(marks: { touched_secret: held }).with(marks: Set[:foreign_target])

      expect([later.marks, later.marked]).to eq([Set[:foreign_target], {}])
    end

    it "holds no account of a mark given as a name alone" do
      expect([a_call(marks: Set[:injection]).marked, described_class::NONE.marked]).to eq([{}, {}])
    end

    it "keeps the intent's text and who wrote it, frozen" do
      intent = Lain::Approval::Judge::Request.new(text: +"fix the build", model_written: false)

      kept = a_call(intent:).intent

      expect(kept).to have_attributes(text: "fix the build", model_written: false)
      expect([kept, kept.text]).to all(be_frozen)
    end
  end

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

    it "holds with every sandbox field set from unfrozen values" do
      intent = Lain::Approval::Judge::Request.new(text: +"build it", model_written: true)
      call = a_call(checkout: :ro, grants: [+"host:crates.io"], marks: Set[:injection], intent:, root: +"/w")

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
