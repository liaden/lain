# frozen_string_literal: true

RSpec.describe Lain::Approval::Verdict do
  let(:variants) { [described_class::Approve, described_class::Hold, described_class::Deny] }

  it "answers exactly one of approved?, held? and denied? per variant" do
    answers = variants.map { |v| v.new(note: "x").then { [_1.approved?, _1.held?, _1.denied?] } }

    expect(answers).to eq([[true, false, false], [false, true, false], [false, false, true]])
  end

  it "keeps a note as 1 string" do
    expect(described_class::Approve.new(note: "a; b").note).to eq("a; b")
  end

  it "turns a blank note into nil" do
    expect(variants.map { _1.new(note: "  ").note }).to all(be_nil)
  end

  it "takes a nil note" do
    expect(described_class::Hold.new(note: nil).note).to be_nil
  end

  it "freezes the note" do
    expect(described_class::Deny.new(note: +"no").note).to be_frozen
  end

  it "refuses a note that is neither a string nor nil" do
    [5, :sym, ["a"]].each do |note|
      expect { described_class::Approve.new(note:) }.to raise_error(ArgumentError, /note/)
    end
  end

  it "keeps variants with the same note distinct" do
    expect(described_class::Approve.new(note: "x")).not_to eq(described_class::Hold.new(note: "x"))
  end

  it "is shareable across ractors" do
    expect(variants.map { Ractor.shareable?(_1.new(note: +"n")) }).to all(be(true))
  end

  it "passes a variant through coerce" do
    verdict = described_class::Hold.new(note: "later")

    expect(described_class.coerce(verdict)).to equal(verdict)
  end

  it "refuses anything else, naming the 3 variants" do
    [true, :approve, nil].each do |value|
      expect { described_class.coerce(value) }
        .to raise_error(ArgumentError, /Approve.*Hold.*Deny/)
    end
  end

  describe "an approval with network" do
    it "is not chosen by default" do
      expect(described_class::Approve.new.network?).to be(false)
    end

    it "is chosen only when asked for" do
      expect(described_class::Approve.new(note: "x", network: true).network?).to be(true)
    end

    it "differs from a plain approval with the same note" do
      expect(described_class::Approve.new(network: true)).not_to eq(described_class::Approve.new)
    end

    it "is refused on a hold or a deny" do
      [described_class::Hold, described_class::Deny].each do |kind|
        expect { kind.new(network: true) }.to raise_error(ArgumentError, /network/)
      end
    end
  end

  describe "an approval with secrets" do
    it "is not chosen by default" do
      expect(described_class::Approve.new.secrets?).to be(false)
    end

    it "is chosen only when asked for, and differs from a plain approval" do
      chosen = described_class::Approve.new(note: "x", secrets: true)

      expect(chosen.secrets?).to be(true)
      expect(chosen).not_to eq(described_class::Approve.new(note: "x"))
    end

    it "is refused on a hold or a deny" do
      [described_class::Hold, described_class::Deny].each do |kind|
        expect { kind.new(secrets: true) }.to raise_error(ArgumentError, /secrets/)
      end
    end

    it "cannot be chosen together with network" do
      expect { described_class::Approve.new(secrets: true, network: true) }
        .to raise_error(ArgumentError, /secrets.*network|network.*secrets/)
    end
  end

  describe "the scope of an approval" do
    it "is the project by default, on every variant" do
      expect(variants.map { [_1.new.scope, _1.new.once?] }).to all(eq([:project, false]))
    end

    it "is once only when asked for, and differs from a plain approval" do
      chosen = described_class::Approve.new(note: "x", scope: :once)

      expect([chosen.scope, chosen.once?]).to eq([:once, true])
      expect(chosen).not_to eq(described_class::Approve.new(note: "x"))
    end

    it "is refused as once on a hold or a deny" do
      [described_class::Hold, described_class::Deny].each do |kind|
        expect { kind.new(scope: :once) }.to raise_error(ArgumentError, /only an approval can choose the :once scope/)
      end
    end

    it "refuses a scope that is neither project nor once" do
      [:forever, "once", nil].each do |scope|
        expect { described_class::Approve.new(scope:) }.to raise_error(ArgumentError, /scope/)
      end
    end

    it "cannot be once together with network or secrets" do
      [{ network: true }, { secrets: true }].each do |chosen|
        expect { described_class::Approve.new(**chosen, scope: :once) }
          .to raise_error(ArgumentError, /an approval cannot choose once with network or secrets/)
      end
    end

    it "keeps a once approval shareable across ractors" do
      expect(Ractor.shareable?(described_class::Approve.new(note: +"n", scope: :once))).to be(true)
    end
  end
end
