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

  describe "the words network and secrets" do
    it "are no member of a verdict, so a record of one carries a grant id instead" do
      expect(described_class::Approve.members).to eq(%i[note scope])
      expect { described_class::Approve.new(network: true) }.to raise_error(ArgumentError)
      expect { described_class::Approve.new(secrets: true) }.to raise_error(ArgumentError)
    end
  end

  describe "a grant id" do
    it "names a kind and a subject, as a label for the human" do
      expect(described_class.grant(:unconfined, "bash(ls)")).to eq("unconfined:bash(ls)")
    end

    it "refuses a kind it does not know" do
      expect { described_class.grant(:network, "x") }.to raise_error(ArgumentError, /unconfined, unmask/)
    end

    it "has no parser, since the kind of a row comes from the queue and never from the id's text" do
      expect(described_class).not_to respond_to(:grant_kind, :grant_subject)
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

    it "keeps a once approval shareable across ractors" do
      expect(Ractor.shareable?(described_class::Approve.new(note: +"n", scope: :once))).to be(true)
    end
  end
end
