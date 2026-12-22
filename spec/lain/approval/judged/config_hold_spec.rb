# frozen_string_literal: true

RSpec.describe Lain::Approval::Judged::ConfigHold do
  def admits?(program, *arguments) = described_class::READERS.fetch(program).admits?(arguments)

  describe "the flag tables" do
    [%w[sort -o out x], %w[sort -ro/x x], %w[sort --compress-program=sh x], %w[sort --compress=sh x],
     %w[wc --files0-from=x], %w[wc --f=x], %w[grep --exclude-from=x y z], %w[grep -hr y z], %w[tail -f x]]
      .each do |program, *arguments|
      it "refuses #{program} #{arguments.join(" ")}" do
        expect(admits?(program, *arguments)).to be(false)
      end
    end

    [%w[sort x], %w[sort -n x], %w[wc -l x], %w[grep -n y z], %w[tail -n 5 x], %w[cat x]].each do |program, *arguments|
      it "admits #{program} #{arguments.join(" ")}" do
        expect(admits?(program, *arguments)).to be(true)
      end
    end
  end

  describe "the sed reader" do
    [%w[-n 1p x], %w[-n 1,3p x], ["-n", "/a/p", "x"], %w[-n -e 1p x]].each do |arguments|
      it "admits #{arguments.join(" ")}, which only prints lines" do
        expect(admits?("sed", *arguments)).to be(true)
      end
    end

    [["-n", "w out", "x"], ["r x", "x"], ["-n", "r x", "x"], %w[1e x], ["-n", "1e", "x"], %w[-i s/a/b/ x],
     ["-n", "s/a/b/p", "x"], %w[-f script x], %w[1p x]].each do |arguments|
      it "refuses #{arguments.join(" ")}, which writes, reads elsewhere, runs or is not quiet" do
        expect(admits?("sed", *arguments)).to be(false)
      end
    end
  end
end
