# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Isolation::Baseline do
  around do |example|
    Dir.mktmpdir("lain-baseline") do |dir|
      @path = File.join(File.realpath(dir), "lease").tap { Dir.mkdir(_1) }
      File.write(File.join(@path, "f"), "REAL\n")
      example.run
    end
  end

  let(:blob) { "1" * 40 }
  let(:line) { "1 .M N... 100644 100644 100644 #{blob} #{blob} f\0" }
  let(:asked) { [] }

  # The stat git records for a file it wrote, as `ls-files --debug` prints it.
  def recorded(name, stat = File.lstat(File.join(@path, name)), flags: "0")
    times = "  ctime: #{stat.ctime.to_i}:#{stat.ctime.nsec}\n  mtime: #{stat.mtime.to_i}:#{stat.mtime.nsec}\n"
    "#{name}\0#{times}  dev: #{stat.dev}\tino: #{stat.ino}\n  uid: 0\tgid: 0\n  size: #{stat.size}\tflags: #{flags}\n"
  end

  # A lease's checkout, scripted: the subject is what is recorded, not git.
  def tree(drivers: true, exitstatus: 0, listed: line, rebased: "", written: nil)
    done = ->(stdout) { Lain::Isolation::Checkout::Done.new(exitstatus:, stdout:, stderr: "") }
    answers = { "read-tree" => -> { "" }, "status" => -> { listed }, "diff-tree" => -> { rebased },
                "ls-files" => -> { written || recorded("f") } }
    asked = self.asked
    Class.new do
      define_method(:drivers?) { drivers }
      define_method(:driven) { |names| names }
      define_method(:run) { |command, *, **| (asked << command) && done.call(answers.fetch(command).call) }
    end.new
  end

  def entries = described_class.at(@path).entries.keys

  it "records nothing from a status that failed" do
    described_class.take(@path, tree(exitstatus: 128))

    expect([entries, asked]).to eq([[], ["status"]])
  end

  it "asks nothing where no driver is configured" do
    described_class.take(@path, tree(drivers: false))
    described_class.retake(@path, tree(drivers: false), from: "x")

    expect(asked).to eq([])
  end

  it "records what is filtered, readable by its owner alone" do
    described_class.take(@path, tree)

    expect([entries, File.stat(described_class.record(@path)).mode & 0o777]).to eq([["f"], 0o600])
  end

  it "takes in, after a rebase, only what the rebase changed" do
    described_class.retake(@path, tree(rebased: "other\0"), from: "x")
    left = entries
    described_class.retake(@path, tree(rebased: "f\0"), from: "x")

    expect([left, entries]).to eq([[], ["f"]])
  end

  it "takes in every path a rebase wrote, not the first alone" do
    names = %w[f g h]
    (names - ["f"]).each { File.write(File.join(@path, _1), "REAL #{_1}\n") }
    listed = names.map { line.sub(/ f\0\z/, " #{_1}\0") }.join
    described_class.retake(@path, tree(listed:, rebased: names.map { "#{_1}\0" }.join,
                                       written: names.map { recorded(_1) }.join), from: "x")

    expect(entries.sort).to eq(names)
  end

  it "takes in no path, after a rebase, whose stat is not the one git recorded as it wrote it" do
    stale = recorded("f")
    File.write(File.join(@path, "f"), "REAL edited\n")
    described_class.retake(@path, tree(rebased: "f\0", written: stale), from: "x")

    expect(entries).to eq([])
  end

  { "skip-worktree" => "40000000", "assume-valid" => "8000" }.each do |what, flags|
    it "takes in no path whose entry is flagged #{what}, which a rebase does not write" do
      described_class.retake(@path, tree(rebased: "f\0", written: recorded("f", flags:)), from: "x")

      expect(entries).to eq([])
    end
  end

  it "takes in a path git zeroed the recorded size of, when the rest of its stat stands" do
    zeroed = recorded("f").sub(/size: \d+/, "size: 0")
    described_class.retake(@path, tree(rebased: "f\0", written: zeroed), from: "x")

    expect(entries).to eq(["f"])
  end

  # @return [Proc] the stat with the number `field` names moved on by 1
  def self.moved(field)
    ->(stat) { stat.sub(/(#{field})(\d+)/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).to_i + 1}" } }
  end

  {
    "change time" => moved("ctime: "), "modification time" => moved("mtime: "),
    "change time's nanoseconds" => moved("ctime: \\d+:"), "modification time's nanoseconds" => moved("mtime: \\d+:"),
    "inode" => moved("ino: ")
  }.each do |what, changed|
    it "takes in no path whose #{what} alone is not the one git recorded" do
      described_class.retake(@path, tree(rebased: "f\0", written: changed.call(recorded("f"))), from: "x")

      expect(entries).to eq([])
    end
  end

  it "asks git for the stat of each path as written, never as a pattern" do
    seen = []
    scripted = tree(rebased: "f\0")
    scripted.define_singleton_method(:run) do |command, *args, **|
      seen << args if command == "ls-files"
      Lain::Isolation::Checkout::Done.new(exitstatus: 0, stderr: "",
                                          stdout: { "status" => "1 .M N... 100644 100644 100644 #{"1" * 40} " \
                                                                "#{"1" * 40} f\0", "diff-tree" => "f\0" }
                                                    .fetch(command, ""))
    end
    described_class.retake(@path, scripted, from: "x")

    expect(seen).to eq([["--debug", "-z", "--", ":(literal)f"]])
  end

  it "takes nothing in, and raises nothing, when git raises as it is asked" do
    listed = Lain::Isolation::Checkout::Done.new(exitstatus: 0, stdout: line, stderr: "")
    raising = tree(rebased: "f\0")
    raising.define_singleton_method(:run) { |command, *, **| command == "status" ? listed : raise(Lain::Error) }

    expect { described_class.retake(@path, raising, from: "x") }.not_to raise_error
    expect(entries).to eq([])
  end

  it "records no path that is not a regular file, whose content no hash of its bytes speaks for" do
    File.delete(File.join(@path, "f"))
    File.symlink("elsewhere", File.join(@path, "f"))
    described_class.take(@path, tree(listed: line.gsub("100644", "120000")))
    link = Lain::Isolation::Changes::Entry.new(name: "f", mode: "120000", blob:)

    expect([entries, described_class.at(@path).accounts_for?(link)]).to eq([[], false])
  end

  it "takes in no path whose size alone changed" do
    sized = recorded("f").sub(/size: \d+/, "size: 99")
    described_class.retake(@path, tree(rebased: "f\0", written: sized), from: "x")

    expect(entries).to eq([])
  end

  it "takes in no path when git cannot say what it wrote" do
    described_class.retake(@path, tree(rebased: "f\0", written: "junk"), from: "x")

    expect(entries).to eq([])
  end

  it "keeps, after a rebase, what it held for a path the rebase left alone" do
    described_class.take(@path, tree)
    held = described_class.at(@path).entries
    File.write(File.join(@path, "f"), "REAL edited\n")
    described_class.retake(@path, tree(rebased: "other\0"), from: "x")

    expect(described_class.at(@path).entries).to eq(held)
  end

  it "does not ask what a rebase changed or wrote where nothing is filtered" do
    described_class.retake(@path, tree(listed: ""), from: "x")

    expect(asked).to eq(%w[read-tree status])
  end

  it "reads what a rebase wrote against an index read from HEAD, which holds no stat for git to trust" do
    envs = []
    scripted = tree(rebased: "f\0")
    scripted.define_singleton_method(:run) do |command, *, env: {}, **|
      envs << [command, env.key?("GIT_INDEX_FILE")] if %w[read-tree status].include?(command)
      Lain::Isolation::Checkout::Done.new(exitstatus: 0, stderr: "",
                                          stdout: { "status" => "1 .M N... 100644 100644 100644 #{"1" * 40} " \
                                                                "#{"1" * 40} f\0", "diff-tree" => "f\0" }
                                                    .fetch(command, ""))
    end
    described_class.retake(@path, scripted, from: "x")

    expect(envs).to eq([["read-tree", true], ["status", true]])
  end

  it "takes nothing in from a rebase git cannot name the paths of" do
    done = Lain::Isolation::Checkout::Done
    answers = { "read-tree" => done.new(exitstatus: 0, stdout: "", stderr: ""),
                "status" => done.new(exitstatus: 0, stdout: line, stderr: ""),
                "diff-tree" => done.new(exitstatus: 128, stdout: "f\0", stderr: ""),
                "ls-files" => done.new(exitstatus: 0, stdout: recorded("f"), stderr: "") }
    failing = tree
    failing.define_singleton_method(:run) { |command, *, **| answers.fetch(command) }
    described_class.retake(@path, failing, from: "x")

    expect(entries).to eq([])
  end

  it "reads no record another user owns" do
    described_class.take(@path, tree)
    record = described_class.record(@path)
    allow(File).to receive(:lstat).and_call_original
    allow(File).to receive(:lstat).with(record).and_return(instance_double(File::Stat, file?: true, owned?: false))

    expect(entries).to eq([])
  end

  it "accounts for no path that holds another mode or blob at HEAD" do
    described_class.take(@path, tree)
    at = described_class.at(@path)
    entry = Lain::Isolation::Changes::Entry.new(name: "f", mode: "100644", blob:)

    expect([entry, entry.with(mode: "100755"), entry.with(blob: "2" * 40), entry.with(name: "g")]
             .map { at.accounts_for?(_1) }).to eq([true, false, false, false])
  end
end
