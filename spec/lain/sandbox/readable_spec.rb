# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Readable do
  around do |example|
    Dir.mktmpdir("sandbox-readable", "/tmp") do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p([checkout, File.join(@home, ".config", "other"), File.join(@home, "state", "answers")])
      example.run
    end
  end

  def checkout = File.join(@home, "dev", "app")

  def hidden(*parts)
    Lain::Sandbox::Hidden.new(parts: [Lain::Sandbox::Home.new(root: checkout), *parts], roots: [@home])
  end

  def readable(*parts, also: []) = described_class.new(hidden: hidden(*parts), also:)

  it "reads as absent a path in the home that no bind shows" do
    expect(readable.absent?(File.join(@home, ".config", "other", "x"))).to be(true)
  end

  it "reads a path in the checkout, which the sandbox binds back" do
    expect(readable.absent?(File.join(checkout, "lib", "a.rb"))).to be(false)
  end

  it "reads a path a part binds beside the checkout" do
    tools = File.join(@home, ".config", "other")
    part = Class.new { include Lain::Sandbox::Part }.new
    part.define_singleton_method(:binds) { |_call| ["--ro-bind", tools, tools] }

    expect(readable(part).absent?(File.join(tools, "x"))).to be(false)
  end

  it "reads a path outside every emptied directory, which the sandbox shows as the host does" do
    expect(readable.absent?("/usr/bin/env")).to be(false)
  end

  it "reads a path under a directory it was told only lain's own tools read" do
    answers = File.join(@home, "state", "answers")

    expect(readable(also: [answers]).absent?(File.join(answers, "spill.txt"))).to be(false)
  end

  it "keeps the rest of the home absent beside that directory" do
    expect(readable(also: [File.join(@home, "state", "answers")]).absent?(File.join(@home, ".config", "x"))).to be(true)
  end

  it "refuses even lain's own directories once settled over parts that cannot be read" do
    answers = File.join(@home, "state", "answers")
    unreadable = Object.new.tap { |view| view.define_singleton_method(:view) { |**| raise Lain::Error, "relative" } }
    settled = described_class.new(hidden: unreadable, also: [answers]).settled

    expect(settled.absent?(File.join(answers, "a"))).to be(true)
  end

  it "reads as absent a path it cannot tell the sandbox shows, rather than showing it" do
    odd = Class.new { include Lain::Sandbox::Part }.new
    odd.define_singleton_method(:binds) { |_call| ["--bind-fd", "3", "/x"] }

    expect(readable(odd).absent?(File.join(@home, "y"))).to be(true)
  end

  it "reads every path with ALL, the ladder's answer" do
    expect(described_class::ALL.absent?(File.join(@home, ".config", "other", "x"))).to be(false)
  end

  it "sentences an absent path as a sandboxed cat does" do
    expect(readable.sentence("#{@home}/a")).to eq("#{@home}/a: No such file or directory")
  end

  it "reads under a directory added for one agent, and not under the first reader's" do
    lease = File.join(@home, "lease")
    wider = readable.including(lease)

    expect([wider.absent?(File.join(lease, "b")), readable.absent?(File.join(lease, "b"))]).to eq([false, true])
  end

  it "adds no directory for a worker with no checkout" do
    expect(readable.including(nil).absent?(File.join(@home, "lease"))).to be(true)
  end

  it "has ALL leave every path readable whatever is added" do
    expect(described_class::ALL.including("/x")).to be(described_class::ALL)
  end

  it "asks the sandbox's binds without a call's per-call state" do
    asked = []
    part = Class.new { include Lain::Sandbox::Part }.new
    part.define_singleton_method(:binds) { |call| (asked << call.none?) && [] }
    call = Lain::CallContext.new(call_id: "c1", tool_use_id: "tu1")

    Lain::CallContext.within(call) { readable(part).absent?(File.join(@home, ".config", "x")) }

    expect(asked).to eq([true])
  end

  it "is built over masks only when they are a sandbox's, so it cannot disagree with whether bash is sandboxed" do
    expect([described_class.over(hidden), described_class.over(Lain::Approval::Judgement::Unmasked)])
      .to match([be_a(described_class), be(described_class::ALL)])
  end

  it "asks the parts once for every path of a settled reader" do
    asked = []
    part = Class.new { include Lain::Sandbox::Part }.new
    part.define_singleton_method(:binds) { |_call| (asked << 1) && [] }
    settled = readable(part).settled

    answers = [File.join(@home, "a"), File.join(@home, "b"), File.join(checkout, "c")].map { settled.absent?(_1) }

    expect([answers, asked.size]).to eq([[true, true, false], 1])
  end

  it "keeps what lain's own tools read readable in a settled reader" do
    answers = File.join(@home, "state", "answers")

    expect(readable(also: [answers]).settled.absent?(File.join(answers, "x"))).to be(false)
  end

  it "reads as absent, in a settled reader, what it cannot tell the sandbox shows" do
    odd = Class.new { include Lain::Sandbox::Part }.new
    odd.define_singleton_method(:binds) { |_call| ["--bind-fd", "3", "/x"] }

    expect(readable(odd).settled.absent?(File.join(@home, "y"))).to be(true)
  end

  it "settles ALL to itself" do
    expect(described_class::ALL.settled).to be(described_class::ALL)
  end

  describe "over a view already read" do
    let(:view) do
      Class.new do
        attr_reader :asked

        def initialize = @asked = []

        def hides?(path) = (@asked << path) && true
      end.new
    end
    let(:settled) { described_class.new(hidden: view, settled: true) }

    it "asks the view only for a link, not for every row" do
      plain = File.join(@home, "a.rb")
      File.write(plain, "a\n")
      link = File.join(@home, "l")
      File.symlink(plain, link)

      expect([settled.absent_link?(plain), settled.absent_link?(link), view.asked]).to eq([false, true, [link]])
    end

    it "stays settled when a directory is added, so it never reads the parts again" do
      wider = settled.including(File.join(@home, "lease"))

      expect([wider.settled, wider.absent?(File.join(@home, "x"))]).to eq([wider, true])
    end
  end

  describe "over a started unit's hidden view" do
    include_context "with a part under a real unit"

    it "reads a decoyed secret of the checkout as present, as read_file asks about it" do
      FileUtils.mkdir_p(checkout)
      File.write(File.join(checkout, ".env.local"), "env bytes\n")
      started = unit_for(limits: Lain::Limits::None).tap(&:start)

      expect(described_class.over(started.hidden).absent?(File.join(checkout, ".env.local"))).to be(false)
    end
  end
end
