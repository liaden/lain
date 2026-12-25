# frozen_string_literal: true

RSpec.describe Lain::CLI::Improvements::Change do
  def call_for(line, target: :project) = Lain::Config::VerbLine.check(line, target:).call

  def change(line, current: "", file: "/x/config.rb", call: call_for(line))
    described_class.new(call:, line:, current:, file:)
  end

  let(:refused) { Lain::CLI::Improvements::Refused }

  describe "#loosens?" do
    it "treats a block of only deny rows as unchanged access" do
      expect(change('approval do deny "bash", command: "rm" end')).not_to be_loosens
    end

    it "treats an allow row as loosening" do
      expect(change('approval do allow "bash", command: "ls" end')).to be_loosens
    end

    it "treats a deny row beside a timeout keyword as loosening" do
      expect(change('approval timeout: 5 do deny "a" end')).to be_loosens
    end

    it "treats an approval block with no rows as loosening, since nothing in it tightens" do
      expect(change("approval do end")).to be_loosens
    end

    it "treats an approval timeout or a deny row beside a timeout as loosening, since a limit is access" do
      expect(change("approval judge_timeout: 60")).to be_loosens
    end

    where(:verb) do
      [
        [:theme],
        [:attention],
        [:keys],
        [:roles],
        [:review],
        [:budget],
        [:sensitivity],
        [:env],
        [:isolation],
        [:shell],
        [:todos],
        [:think],
        [:middleware]
      ]
    end
    with_them do
      it "treats that verb, which can reach approval, prompts, models or limits, as loosening" do
        call = Lain::Config::VerbLine::Call.new(verb:, args: [], kwargs: {}, block: nil)

        expect(change("#{verb} x: 1", call:)).to be_loosens
      end
    end
  end

  describe "#diff" do
    it "shows a new file against the null device" do
      diff = change('keys a: "b"', file: "/x/c.rb").diff

      expect(diff).to eq("--- #{File::NULL}\n+++ /x/c.rb\n@@ -0,0 +1 @@\n+keys a: \"b\"")
    end

    it "shows the last 3 lines of the file as context" do
      diff = change('keys a: "b"', current: "one\ntwo\nthree\nfour\n").diff

      expect(diff).to eq("--- /x/config.rb\n+++ /x/config.rb\n@@ -2,3 +2,4 @@\n two\n three\n four\n+keys a: \"b\"")
    end

    it "counts a file with no final newline as ending in one" do
      expect(change('keys a: "b"', current: "one").updated).to eq("one\nkeys a: \"b\"\n")
    end
  end

  describe "#check!" do
    it "passes a line that lands as the file's last top-level call" do
      expect { change('keys a: "b"', current: "theme x: 1\n").check! }.not_to raise_error
    end

    it "refuses a verb the file already declares, naming the file" do
      expect do
        change('keys a: "b"', current: "keys c: 1\n").check!
      end.to raise_error(refused, %r{/x/config.rb already declares keys})
    end

    it "refuses a file that does not parse, such as an unclosed block, since the line would be swallowed" do
      expect { change('keys a: "b"', current: "approval do\n").check! }.to raise_error(refused, /does not parse/)
    end

    it "refuses a file holding __END__, after which the line would be data" do
      expect { change('keys a: "b"', current: "theme x: 1\n__END__\n").check! }.to raise_error(refused)
    end

    it "refuses a file that is only __END__, which leaves no statement to end in the line" do
      expect { change('keys a: "b"', current: "__END__\n").check! }.to raise_error(refused, /__END__/)
    end

    it "refuses a trailing backslash, which would join the line to the one before it" do
      expect { change('keys a: "b"', current: "theme x: \\\n").check! }.to raise_error(refused)
    end

    it "refuses a file ending in a method call dot, which would make the line a call on its result" do
      expect { change('keys a: "b"', current: "foo.\n").check! }.to raise_error(refused)
    end

    it "refuses a file ending in the same verb and a backslash, whose call would start a line early" do
      expect { change('keys a: "b"', current: "keys \\\n").check! }.to raise_error(refused, /would not end/)
    end

    it "refuses a file ending in another verb and a backslash, which would take the line as its argument" do
      expect { change('keys a: "b"', current: "approval \\\n").check! }.to raise_error(refused, /would not end/)
    end

    it "refuses a file ending in a comment continuation that would hide the line" do
      expect { change('keys a: "b"', current: "=begin\n").check! }.to raise_error(refused)
    end
  end
end
