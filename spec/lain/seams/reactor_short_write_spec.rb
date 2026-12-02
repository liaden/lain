# frozen_string_literal: true

require "async"
require "tmpdir"

# A write the disk cuts short has to raise inside a reactor, where the URing selector's io_write
# once answered the full length while the file held only the part that fitted. RLIMIT_FSIZE in a
# forked child makes the same cut without filling a filesystem.
RSpec.describe "a write cut short inside a reactor", :seam do
  let(:room) { 8192 }
  let(:body) { "x" * 12_000 }

  around do |example|
    Dir.mktmpdir("lain-short-write") do |dir|
      @dir = dir
      example.run
    end
  end

  def outcome_of(&write)
    report = File.join(@dir, "report")
    pid = ForkedChild.start(File.join(@dir, "errors")) do
      Signal.trap("XFSZ", "IGNORE")
      Process.setrlimit(Process::RLIMIT_FSIZE, room)
      File.write(report, raised_by(&write))
      0
    end
    Process.wait(pid)
    File.read(report)
  end

  def raised_by(&write)
    Sync(&write)
    "no error"
  rescue SystemCallError => e
    e.class.name
  end

  it "refuses a journal record" do
    path = File.join(@dir, "session.ndjson")

    expect(outcome_of { Lain::Journal.open(path) { |journal| journal.record("type" => "note", "body" => body) } })
      .to eq("Errno::EFBIG")
  end

  it "refuses an atomic file" do
    path = File.join(@dir, "atomic.txt")

    expect(outcome_of { Lain::AtomicFile.write(path, body) }).to eq("Errno::EFBIG")
  end

  it "refuses a streamed atomic file" do
    path = File.join(@dir, "stream.txt")

    expect(outcome_of { Lain::AtomicFile.stream(path) { |io| io.write(body) } }).to eq("Errno::EFBIG")
  end

  it "refuses an append through a plain file handle" do
    path = File.join(@dir, "append.log")

    expect(outcome_of { File.open(path, "a") { |io| io.write(body) } }).to eq("Errno::EFBIG")
  end
end
