# frozen_string_literal: true

RSpec.describe Lain::Config::JudgeSection do
  def section(judge = {}, others: {}, rules: false) = described_class.new(judge, others, rules)

  let(:at) { "/u/config.rb:3" }

  describe "#checked" do
    it "returns every key, nil where absent" do
      expect(section.checked(at)).to eq(judge_model: nil, judge_think: nil, judge_max_tokens: nil)
    end

    it "returns the values given, strings stripped" do
      checked = section({ judge_model: " qwen3:4b ", judge_think: "low", judge_max_tokens: 8192 }).checked(at)

      expect(checked).to eq(judge_model: "qwen3:4b", judge_think: "low", judge_max_tokens: 8192)
    end

    it "refuses a rule block, saying rules belong in a project's config" do
      expect { section(rules: true).checked(at) }
        .to raise_error(Lain::Config::Refusal, /rules belong in a project's/)
    end

    it "refuses a project key, naming it" do
      expect { section(others: { timeout: 5 }).checked(at) }
        .to raise_error(Lain::Config::Refusal, /timeout belongs in a project's/)
    end

    { judge_max_tokens: [0, 1.5, "8"], judge_think: ["", 3], judge_model: [5, " "] }.each do |key, bad|
      bad.each do |value|
        it "refuses #{key} #{value.inspect}, naming the key" do
          expect { section({ key => value }).checked(at) }.to raise_error(Lain::Config::Refusal, /#{key}/)
        end
      end
    end
  end

  describe "#timeout" do
    it "returns the current value when none is given" do
      expect(section.timeout(:judge_timeout, at, 30)).to eq(30)
    end

    it "returns seconds given" do
      expect(section(others: { judge_timeout: 90 }).timeout(:judge_timeout, at, 30)).to eq(90)
    end

    where(:bad) { [[0], [-1], ["soon"], [Float::INFINITY]] }
    with_them do
      it "refuses that value, naming the key" do
        expect { section(others: { timeout: bad }).timeout(:timeout, at, 300) }
          .to raise_error(Lain::Config::Refusal, /timeout must be above 0 seconds/)
      end
    end
  end

  describe "#silence" do
    it "returns the current value when none is given" do
      expect(section.silence(at, :hold)).to eq(:hold)
    end

    it "returns a named silence" do
      expect(section(others: { silence: :deny }).silence(at, :hold)).to eq(:deny)
    end

    it "refuses any other word, naming the key" do
      expect { section(others: { silence: :later }).silence(at, :hold) }
        .to raise_error(Lain::Config::Refusal, /silence must be :hold or :deny, got :later/)
    end
  end

  describe "#memo" do
    it "returns the current value when none is given" do
      expect(section.memo(at, true)).to be(true)
    end

    it "returns a boolean given" do
      expect(section(others: { judge_memo: false }).memo(at, true)).to be(false)
    end

    it "refuses anything else, naming the key" do
      expect { section(others: { judge_memo: "yes" }).memo(at, true) }
        .to raise_error(Lain::Config::Refusal, /judge_memo must be true or false, got "yes"/)
    end
  end

  describe "#refuse_in_project" do
    it "refuses a given key, saying where it belongs" do
      expect { section({ judge_model: "x" }).refuse_in_project(at, "the user's config.rb") }
        .to raise_error(Lain::Config::Refusal, /judge_model belongs in the user's config\.rb/)
    end

    it "accepts a section with no key" do
      expect(section.refuse_in_project(at, "the user's config.rb")).to be_nil
    end
  end
end
