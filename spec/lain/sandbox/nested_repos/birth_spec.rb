# frozen_string_literal: true

RSpec.describe Lain::Sandbox::NestedRepos::Birth do
  let(:file) { File.join(@dir, "config") }
  let(:native_missing) { ->(_stat) { raise NotImplementedError, "birthtime" } }
  let(:never_asked) { ->(_path) { raise "stat was spawned" } }

  around do |example|
    Dir.mktmpdir("birth") do |dir|
      @dir = dir
      File.write(file, "x\n")
      example.run
    end
  end

  it "reads the birth time from the file's stat where Ruby can" do
    born = Time.at(1_700_000_000)

    expect(described_class.new(native: ->(_stat) { born }, stat_output: never_asked).of(file)).to eq(born)
  end

  it "asks stat for it, to the nanosecond, where Ruby cannot" do
    asked = []
    reader = described_class.new(native: native_missing, stat_output: lambda { |path|
      (asked << path) && "1700000000.123456789\n"
    })

    expect([reader.of(file), asked]).to eq([Time.at(Rational("1700000000.123456789")), [file]])
  end

  where(:output) { [["0.000000000\n"], [""], ["garbage"], [nil]] }
  with_them do
    it "falls back to the ctime when stat answers that output" do
      reader = described_class.new(native: native_missing, stat_output: ->(_path) { output })

      expect(reader.of(file)).to eq(File.lstat(file).ctime)
    end
  end

  it "asks the real stat when nothing is injected, and gets a time no later than now" do
    reader = described_class.new(native: native_missing)

    expect(reader.of(file)).to be_between(Time.now - 3600, Time.now)
  end

  it "raises for a path that is not there, as lstat does" do
    reader = described_class.new(native: native_missing)
    gone = File.join(@dir, "gone")

    expect { reader.of(gone) }.to raise_error(SystemCallError)
  end
end
