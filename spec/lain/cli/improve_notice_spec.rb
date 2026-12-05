# frozen_string_literal: true

RSpec.describe Lain::CLI::ImproveNotice do
  subject(:notice) { described_class.new(root:, paths:) }

  let(:tmp) { Dir.mktmpdir }
  let(:root) { File.join(tmp, "project") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => "/home/nobody", "XDG_STATE_HOME" => File.join(tmp, "state") }) }
  let(:hash) { paths.project_hash(root) }

  before { FileUtils.mkdir_p(root) }

  after { FileUtils.remove_entry(tmp) }

  def note(project_hash: hash, **fields)
    Lain::Improvement::Sink.new(paths:, session: "s1", project_hash:)
                           .append(note: "a note", kind: "config", target: "project", signal: "rephrase_loop:bash",
                                   evidence_digests: %w[d-t1], change: "approval judge_timeout: 60", **fields)
  end

  it "says nothing when no note is waiting" do
    expect(notice.call).to be_nil
  end

  it "names the count of new notes once, and then says nothing at the next launch" do
    3.times { |index| note(change: "approval judge_timeout: #{60 + index}") }

    first = notice.call
    second = described_class.new(root:, paths:).call

    expect([first, second]).to eq(["improve: 3 new suggestions for your lain setup (lain improvements)", nil])
  end

  it "gives its line without marking it, until it is marked shown" do
    note
    line = notice.line

    expect([line, notice.line, (notice.mark
                                notice.line)]).to eq([line, line, nil])
  end

  it "marks only the notes its line counted, so one that lands before the screen opens is still announced" do
    note
    notice.line
    note(change: "approval judge_timeout: 90")
    notice.mark

    expect(described_class.new(root:, paths:).line).to include("1 new suggestion ")
  end

  it "writes no mark and makes no directory when nothing was counted" do
    notice.line
    before = Dir.glob(File.join(tmp, "state", "**", "*"))
    notice.mark

    expect(Dir.glob(File.join(tmp, "state", "**", "*"))).to eq(before)
  end

  it "speaks again for a later batch, counting only what it has not announced" do
    note
    notice.call
    note(change: "approval judge_timeout: 90")

    expect(notice.call).to eq("improve: 1 new suggestion for your lain setup (lain improvements)")
  end

  it "forgets announced ids that are no longer waiting, so the mark does not grow without bound" do
    gone = note
    notice.call
    Lain::CLI::Improvements.new(paths:, root:).dismiss(gone.id)
    kept = note(change: "approval judge_timeout: 90")
    notice.call

    mark = Dir.glob(File.join(tmp, "state", "**", "*.noticed")).first
    expect(File.read(mark).split).to eq([kept.id])
  end

  it "ignores another project's notes and settled ones" do
    note(project_hash: "aaaaaaaaaaaa")
    settled = note(change: "approval judge_timeout: 70")
    Lain::CLI::Improvements.new(paths:, root:).dismiss(settled.id)

    expect(notice.call).to be_nil
  end

  it "is the null notice when the directory resolves to no project" do
    expect(described_class::NONE.call).to be_nil
  end
end
