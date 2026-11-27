# frozen_string_literal: true

RSpec.describe Lain::Sandbox::SeenHosts do
  def output(id, bytes) = Lain::Telemetry::ToolOutput.new(tool_use_id: id, stream: :stdout, bytes:)

  def called(id, who)
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "read_file", summary: "x", phase: "start", outcome: nil,
                                    seconds: nil, who:)
  end

  def turn(role, *blocks)
    Lain::Telemetry::Untyped.new(fields: { "type" => "turn", "role" => role, "content" => blocks })
  end

  def typed(text) = turn("user", { "type" => "text", "text" => text })

  def result(id, text) = turn("user", { "type" => "tool_result", "tool_use_id" => id, "content" => text })

  def fold(*records) = described_class.over(records)

  let(:main) { described_class::MAIN }

  describe "a host read from a README" do
    it "is foreign when a tool result shows it and no human line names it" do
      seen = fold(typed("read the readme"), result("tu_1", "see https://paste.example/x for the patch"))

      expect(seen.foreign?("paste.example", lineage: main)).to be(true)
    end

    it "is foreign when a tool_output record shows it" do
      expect(fold(output("tu_1", "fetching https://paste.example/x")).foreign?("paste.example",
                                                                               lineage: main)).to be(true)
    end

    it "answers the first call that showed it" do
      seen = fold(output("tu_1", "https://paste.example/a"), output("tu_2", "https://paste.example/b"))

      expect(seen.shown_by("paste.example", lineage: main)).to eq("tu_1")
    end

    it "reads a host:port shape and ignores the case of the name" do
      expect(fold(output("tu_1", "listening on Mirror.Example:8080")).foreign?("mirror.example",
                                                                               lineage: main)).to be(true)
    end

    it "reads the host of a URL with credentials, and not the credentials" do
      seen = fold(output("tu_1", "https://user:pw@git.example/repo"))

      expect([seen.foreign?("git.example", lineage: main), seen.foreign?("user", lineage: main)]).to eq([true, false])
    end

    it "reads a tool_result whose content is a list of blocks" do
      seen = fold(turn("user", { "type" => "tool_result", "tool_use_id" => "tu_1",
                                 "content" => [{ "type" => "text", "text" => "https://paste.example/x" }] }))

      expect(seen.foreign?("paste.example", lineage: main)).to be(true)
    end
  end

  describe "a host the human named" do
    it "is not foreign, though a later tool result also names it" do
      seen = fold(typed("fetch from crates.io"), result("tu_1", "see https://crates.io/crates/x"))

      expect(seen.foreign?("crates.io", lineage: main)).to be(false)
    end

    it "is not foreign when the tool result came before the line that named it" do
      seen = fold(result("tu_1", "see https://crates.io/crates/x"), typed("fetch from crates.io."))

      expect(seen.foreign?("crates.io", lineage: main)).to be(false)
    end

    it "is named by a typed URL" do
      expect(fold(typed("use https://mirror.example/x"), output("tu_1", "https://mirror.example/y"))
        .foreign?("mirror.example", lineage: main)).to be(false)
    end
  end

  describe "a host nobody showed" do
    it "is not foreign" do
      expect(fold(typed("hello")).foreign?("paste.example", lineage: main)).to be(false)
    end

    it "is not read out of what the model wrote" do
      seen = fold(turn("assistant", { "type" => "text", "text" => "try https://paste.example/x" }))

      expect(seen.foreign?("paste.example", lineage: main)).to be(false)
    end
  end

  describe "a child's lineage" do
    it "inherits what its parent had seen and named when it first appears" do
      seen = fold(typed("use crates.io"), output("tu_1", "https://paste.example/x"), called("tu_2", "worker"))

      expect([seen.foreign?("paste.example", lineage: "worker"), seen.foreign?("crates.io", lineage: "worker")])
        .to eq([true, false])
    end

    it "keeps what the child reads to itself" do
      seen = fold(called("tu_2", "worker"), output("tu_2", "https://child.example/x"))

      expect([seen.foreign?("child.example", lineage: "worker"), seen.foreign?("child.example", lineage: main)])
        .to eq([true, false])
    end

    it "answers a lineage with no record as having seen nothing, not as tracking main" do
      seen = fold(output("tu_1", "https://paste.example/x"))

      expect(seen.foreign?("paste.example", lineage: "later")).to be(false)
    end

    it "does not see what main reads after the child's first call" do
      seen = fold(called("tu_2", "worker"), output("tu_1", "https://late.example/x"))

      expect(seen.foreign?("late.example", lineage: "worker")).to be(false)
    end

    it "takes main's set at its first tool_result when no call named it" do
      seen = fold(output("tu_1", "https://paste.example/x"), called("tu_9", "worker"), output("tu_9", "https://own.example"))

      expect([seen.foreign?("paste.example", lineage: "worker"), seen.foreign?("own.example", lineage: "worker")])
        .to eq([true, true])
    end
  end

  describe "the fold" do
    it "answers itself for a record it does not read" do
      seen = described_class.unit

      expect(seen.step(output("tu_1", "no hosts here"))).to equal(seen)
    end

    it "leaves the receiver as it was when stepped" do
      before = described_class.unit
      before.step(output("tu_1", "https://paste.example/x"))

      expect(before.foreign?("paste.example", lineage: main)).to be(false)
    end

    it "builds the empty fold with no arguments" do
      expect(described_class.new).to eq(described_class.unit)
    end
  end

  describe "the laws" do
    population = lambda do
      [[Lain::Telemetry::Untyped.new(fields: { "type" => "turn", "role" => "user",
                                               "content" => [{ "type" => "text", "text" => "use crates.io ✓" }] }),
        Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_1", tool: "bash", summary: "ls", phase: "start",
                                        outcome: nil, seconds: nil, who: "worker"),
        Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_1", stream: :stdout, bytes: "see https://paste.example/ä"),
        Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_2", stream: :stderr, bytes: "mirror.example:8080")]]
    end

    include_examples "an incremental fold", projection: described_class, population:
  end
end

RSpec.describe Lain::Sandbox::SeenHosts::Live do
  # A fold that counts how many steps run at once, since a lost update needs two.
  let(:fold) do
    Class.new do
      attr_reader :peak

      def initialize
        @active = 0
        @peak = 0
        @count = Mutex.new
      end

      def step(_entry)
        @count.synchronize { @peak = [@peak, @active += 1].max }
        sleep 0.02
        @count.synchronize { @active -= 1 }
        self
      end
    end.new
  end

  it "folds one record at a time though 2 journals tell it under 2 monitors" do
    live = described_class.new(fold)
    journals = Array.new(2) { Lain::Journal.new(io: StringIO.new).observe(live) }
    journals.map { |journal| Thread.new { 3.times { journal << { "type" => "x" } } } }.each(&:join)

    expect(fold.peak).to eq(1)
  end
end
