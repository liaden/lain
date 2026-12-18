# frozen_string_literal: true

require "json"
require "tmpdir"

RSpec.describe Lain::Bench::Replay::Journals do
  let(:fixtures) { LadderSessionFixtures::DIR }
  let(:ask) { File.join(fixtures, "ask.ndjson") }
  let(:auto) { File.join(fixtures, "auto.ndjson") }

  # A decision's latency and a wait's deadline are read off the clock as the fixture was written,
  # the fields that differ between two writes of the same session. The committed deadlines are
  # synthetic, 5 minutes past the fixed epoch the records are stamped at, because Switchboard.for
  # hands its queue no wall clock and a write here reads the real one.
  def unclocked(path) = File.foreach(path).map { pinned(JSON.parse(_1).except("latency", "deadline")) }

  # The fixtures keep the shape the attempt 3 and 4 journals hold for an approval, while the builder
  # writes today's park and answer; every other record is compared whole.
  def approval_pair?(record) = %w[awaiting_human approval_decision park answer].include?(record["type"])

  def pinned(record) = record.merge(record.slice("latency_ms", "waited_ms").transform_values { 0 })

  describe "the committed fixtures" do
    it "are what the record writers produce today" do
      Dir.mktmpdir("lain-replay-fixtures") do |dir|
        FileUtils.cp(File.join(fixtures, "rules_a.rb"), dir)
        LadderSessionFixtures.write(dir)

        %w[ask.ndjson auto.ndjson].each do |name|
          expect(unclocked(File.join(dir, name)).reject { approval_pair?(_1) })
            .to eq(unclocked(File.join(fixtures, name)).reject { approval_pair?(_1) }),
                "#{name} is stale; regenerate it as the builder's header says"
        end
      end
    end
  end

  describe ".replayable" do
    it "yields the joined calls of each session, one session after another, naming their session" do
      calls = described_class.replayable([ask, auto])

      expect(calls.map(&:tool_use_id)).to eq(%w[tu_1 tu_2 tu_3 tu_4 tu_5 tu_1 tu_2 tu_3 tu_4])
      expect(calls.map(&:session).uniq).to eq([ask, auto])
    end

    it "leaves out a call whose block did not survive" do
      expect(described_class.replayable([ask]).map(&:tool_use_id)).not_to include("tu_6")
    end

    it "leaves out a call of a tool the replay holds none for" do
      Dir.mktmpdir("lain-replay-journals") do |dir|
        other = File.join(dir, "other.ndjson")
        File.write(other, File.read(ask).gsub('"name":"bash"', '"name":"mystery"'))

        expect(described_class.replayable([other]).map(&:tool)).not_to include("mystery")
      end
    end

    it "refuses a session recording another format, with the other-format reason and the path" do
      Dir.mktmpdir("lain-replay-journals-old") do |dir|
        old = File.join(dir, "old.ndjson")
        lines = File.readlines(ask)
        header = JSON.parse(lines.first).except("provenance").merge("format" => 2)
        File.write(old, ["#{JSON.generate(header)}\n", *lines.drop(1)].join)

        expect { described_class.replayable([old]) }
          .to raise_error(Lain::Bench::CLI::Refusal,
                          /#{Regexp.escape(old)}.*#{Regexp.escape(Lain::CLI::Resume::Selector::OTHER_FORMAT)}/)
      end
    end
  end
end
