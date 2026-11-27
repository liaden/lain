# frozen_string_literal: true

RSpec.describe Lain::Forge::Gh::Verbs do
  def argv(line) = line.split

  describe ".write?" do
    [
      "pr create", "pr merge", "pr comment", "pr review", "pr close", "issue create", "issue comment",
      "release create", "gist create", "workflow run", "secret set", "repo create", "repo delete"
    ].each do |line|
      it "is true for #{line}" do
        expect(described_class.write?(argv(line))).to be(true)
      end
    end

    ["pr view 1", "pr list", "pr diff 1", "pr checks 1", "issue view 1", "repo view", "run view 1"].each do |line|
      it "is false for #{line}" do
        expect(described_class.write?(argv(line))).to be(false)
      end
    end

    it "skips a leading repo flag before reading the verb" do
      expect(described_class.write?(argv("-R o/r pr view 1"))).to be(false)
      expect(described_class.write?(argv("--repo o/r pr merge 1"))).to be(true)
      expect(described_class.write?(argv("--repo=o/r pr merge 1"))).to be(true)
    end

    it "treats an empty argv as a write rather than a read" do
      expect(described_class.write?([])).to be(true)
    end

    describe "a bare api call" do
      ["api repos/o/r/pulls", "api -X GET repos/o/r/pulls", "api --method GET repos/o/r/pulls"].each do |line|
        it "is a read: #{line}" do
          expect(described_class.write?(argv(line))).to be(false)
        end
      end

      [
        "api -X POST repos/o/r/pulls", "api --method POST repos/o/r/pulls", "api --method=DELETE repos/o/r",
        "api -XPOST repos/o/r", "api -f a=b repos/o/r", "api -fa=b repos/o/r", "api -F a=b repos/o/r",
        "api --field a=b repos/o/r", "api --field=a=b repos/o/r", "api --raw-field a=b repos/o/r",
        "api --input f repos/o/r", "api graphql -f query=x"
      ].each do |line|
        it "is a write: #{line}" do
          expect(described_class.write?(argv(line))).to be(true)
        end
      end
    end
  end

  describe ".forbidden_to_a_model?" do
    ["auth token", "auth status", "alias set x y", "extension install z", "config set a b",
     "-R o/r auth token"].each do |line|
      it "is true for #{line}" do
        expect(described_class.forbidden_to_a_model?(argv(line))).to be(true)
      end
    end

    it "is false for pr view 1" do
      expect(described_class.forbidden_to_a_model?(argv("pr view 1"))).to be(false)
    end
  end
end
