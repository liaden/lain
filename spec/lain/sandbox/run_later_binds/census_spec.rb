# frozen_string_literal: true

RSpec.describe Lain::Sandbox::RunLaterBinds.const_get(:Census) do
  around do |example|
    Dir.mktmpdir("census") do |dir|
      @root = File.join(File.realpath(dir), "app")
      @dir = File.join(File.realpath(dir), "state")
      FileUtils.mkdir_p(@root)
      example.run
    end
  end

  let(:one) { described_class.new(dir: @dir, root: @root) }
  let(:other) { described_class.new(dir: @dir, root: @root) }

  def plant_census(dir, path:, debt: nil, killed: false)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "root"), path)
    described_class.new(dir:, root: @root).send(:register, path)
    File.write(File.join(dir, "debt"), "#{debt}\n") if debt
    FileUtils.mkdir_p(File.join(dir, "calls")) if killed
    FileUtils.touch(File.join(dir, "calls", "dead")) if killed
  end

  it "tells the first call it is alone, and a second that it is not" do
    first = second = nil
    one.enter("a") { first = _1 }
    other.enter("b") { second = _1 }

    expect([first, second]).to eq([true, false])
  end

  it "counts two calls of one object, each by its own descriptor" do
    seen = []
    one.enter("a") { seen << _1 }
    one.enter("b") { seen << _1 }

    expect(seen).to eq([true, false])
  end

  it "says a finishing call is alone only once every other has finished, in any object" do
    one.enter("a") { nil }
    other.enter("b") { nil }

    verdicts = [one.leave("a") { _1 }, other.leave("b") { _1 }]

    expect(verdicts).to eq([false, true])
  end

  it "frees the checkout when the block of a leaving call raises" do
    one.enter("a") { nil }

    expect { one.leave("a") { raise ArgumentError } }.to raise_error(ArgumentError)

    expect(other.leave("b") { _1 }).to be(true)
  end

  it "frees the checkout when the block of an entering call raises" do
    expect { one.enter("a") { raise ArgumentError } }.to raise_error(ArgumentError)

    expect(other.leave("b") { _1 }).to be(true)
  end

  it "keeps the links of a checkout for another object, names that are not UTF-8 included" do
    odd = "/r/caf\xE9".b.force_encoding(Encoding.find("filesystem"))
    one.save({ "/r/a" => "x", odd => nil })

    expect(other.load).to eq({ "/r/a" => "x", odd => nil })
  end

  it "reads no links before any are kept" do
    expect(one.load).to eq({})
  end

  it "keeps its census where the paths put it, and takes no paths of its own" do
    paths = Lain::Paths.new(env: { "HOME" => @dir, "XDG_STATE_HOME" => File.join(@dir, "s") })

    described_class.for(@root, paths:).enter("a") { nil }

    expect(Dir.exist?(paths.run_later_dir(@root))).to be(true)
    expect { described_class.for(@root) }.to raise_error(ArgumentError, /paths/)
  end

  it "keeps a target that is not ASCII as the filesystem names it, so it equals what readlink gives" do
    File.symlink("café", File.join(@dir, "l")) if FileUtils.mkdir_p(@dir)
    one.save({ File.join(@dir, "l") => File.readlink(File.join(@dir, "l")) })

    expect(other.load[File.join(@dir, "l")]).to eq(File.readlink(File.join(@dir, "l")))
  end

  it "raises Corrupt for a trail of another version or one that is not whole" do
    FileUtils.mkdir_p(@dir)
    File.write(File.join(@dir, "trail"), "run-later trail 9\n")
    expect { one.load }.to raise_error(described_class::Corrupt)
    File.write(File.join(@dir, "trail"), "run-later trail 1\nnot base64\n")
    expect { one.load }.to raise_error(described_class::Corrupt)
  end

  it "does not tell a call it is alone while the gate is held, once it has waited its bound" do
    FileUtils.mkdir_p(@dir)
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    seen = nil

    File.open(File.join(@dir, "gate"), File::RDWR | File::CREAT) do |held|
      held.flock(File::LOCK_EX)
      one.enter("a") { |alone| seen = alone }
    end

    expect(seen).to be(false)
  end

  it "tells a call that is alone what a call that never left was owed, once" do
    one.enter("a") { nil }
    gone = one.instance_variable_get(:@held).delete("a")
    gone.close
    found = []

    other.enter("c") { |_alone, left| found << left }
    other.leave("c") { nil }
    other.enter("d") { |_alone, left| found << left }

    expect(found).to eq([["killed in place"], []])
  end

  it "does not tell a call that is not alone what a dead one left" do
    one.enter("a") { nil }
    seen = nil
    other.enter("c") { |alone, left| seen = [alone, left] }

    expect(seen).to eq([false, []])
  end

  it "says a leaving call is not alone while the gate is held, and owes what it could not do" do
    FileUtils.mkdir_p(@dir)
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    one.enter("a") { nil }
    seen = nil

    File.open(File.join(@dir, "gate"), File::RDWR | File::CREAT) do |held|
      held.flock(File::LOCK_EX)
      one.leave("a") { |alone| seen = alone }
    end
    found = nil
    other.enter("b") { |_alone, left| found = left }

    expect([seen, found]).to eq([false, ["timed out"]])
  end

  it "keeps a debt until a call that is alone has been told it" do
    one.owe("unreadable")
    found = []

    one.enter("a") { |_alone, left| found << left }
    one.leave("a") { nil }
    one.enter("b") { |_alone, left| found << left }

    expect(found).to eq([["unreadable"], []])
  end

  it "forgets the record of a call that left, and keeps that of one still alive" do
    one.enter("a") { nil }
    other.enter("b") { nil }
    one.leave("a") { nil }

    expect(Dir.children(File.join(@dir, "calls")).size).to eq(1)
  end

  it "keeps what a leave that timed out owed in front of a call that arms between its letting go and its debt" do
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    FileUtils.mkdir_p(@dir)
    one.enter("a") { nil }
    seen = nil
    original = one.method(:owe)

    File.open(File.join(@dir, "gate"), File::RDWR | File::CREAT) do |blocker|
      blocker.flock(File::LOCK_EX)
      allow(one).to receive(:owe) do |reason|
        blocker.flock(File::LOCK_UN)
        other.enter("d") { |alone, left| seen = [alone, left] }
        original.call(reason)
      end

      one.leave("a") { nil }
    end

    expect(seen).to eq([false, []])
  end

  it "forgets its record before it lets go, so a call arming after a timed-out leave sees no dead call" do
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    FileUtils.mkdir_p(@dir)
    one.enter("a") { nil }
    seen = nil
    original = one.method(:forget)

    File.open(File.join(@dir, "gate"), File::RDWR | File::CREAT) do |blocker|
      blocker.flock(File::LOCK_EX)
      allow(one).to receive(:forget) do |name|
        blocker.flock(File::LOCK_UN)
        other.enter("d") { |alone, left| seen = [alone, left] }
        original.call(name)
      end

      one.leave("a") { nil }
    end

    expect(seen).to eq([false, []])
  end

  it "keeps every reason it is owed, whichever was written last" do
    one.owe("unreadable")
    one.owe("timed out")
    found = nil

    one.enter("a") { |_alone, left| found = left }

    expect(found).to contain_exactly("unreadable", "timed out")
  end

  def stale_names = Dir.children(File.dirname(@dir)).grep(/\Astate\.stale-/)

  def entered
    seen = nil
    one.enter("a") { |alone, left, retired| seen = [alone, left, retired] }
    seen
  end

  def enter_over_census_recorded_at(path)
    one.save({ "a" => "x" })
    plant_census(@dir, path:, debt: "timed out")
    found = entered

    [found.first(2), found.last.size, one.load, stale_names.size, found.last.first&.recorded]
  end

  it "sets a census aside, restoring nothing, when its recorded path is gone, and names it to be told" do
    expect(enter_over_census_recorded_at(File.join(@root, "gone")))
      .to eq([[true, []], 1, {}, 1, File.join(@root, "gone")])
  end

  it "sets a census aside, restoring nothing, when its recorded path is another directory" do
    FileUtils.mkdir_p(File.join(File.dirname(@root), "else"))

    expect(enter_over_census_recorded_at(File.join(File.dirname(@root), "else")).first(4))
      .to eq([[true, []], 1, {}, 1])
  end

  it "names the aside path and each link with the human's target in what it sets aside" do
    one.save({ "a" => "x", "b" => nil })
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")

    told = entered.last.first

    expect([told.aside, told.links]).to eq([File.join(File.dirname(@dir), stale_names.first),
                                            { "a" => "x", "b" => nil }])
  end

  it "removes a census that held nothing without a word, rather than setting it aside" do
    plant_census(@dir, path: File.join(@root, "gone"))

    expect([entered.first(3), stale_names.size]).to eq([[true, [], []], 0])
  end

  it "keeps a census whose recorded path is another spelling of this root" do
    alias_root = File.join(File.dirname(@root), "alias")
    File.symlink(@root, alias_root)
    plant_census(@dir, path: alias_root, debt: "timed out")

    expect(entered.first(3)).to eq([true, ["timed out"], []])
  end

  it "takes a census for stale when its recorded path leads to the same inode on another device" do
    alias_root = File.join(File.dirname(@root), "alias")
    File.symlink(@root, alias_root)
    plant_census(@dir, path: alias_root, debt: "timed out")
    real = File.stat(@root)
    allow(File).to receive(:stat).and_call_original
    allow(File).to receive(:stat).with(alias_root).and_return(Struct.new(:dev, :ino).new(real.dev + 1, real.ino))

    expect([entered.first(2), stale_names.size]).to eq([[true, []], 1])
  end

  it "does not retire, restore or adopt from a stale census while a call of it is alive" do
    one.enter("a") { nil }
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")

    other.enter("b") { |alone, left, retired| @seen = [alone, left, retired] }

    expect([@seen, stale_names,
            File.read(File.join(@dir, "root"))]).to eq([[false, [], []], [], File.join(@root, "gone")])
  end

  it "reads a rename that finds the census gone as a call that is not alone" do
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")
    allow(File).to receive(:rename).and_raise(Errno::ENOENT)

    expect(entered.first(3)).to eq([false, [], []])
  end

  it "keeps the newest five asides of its key and removes the older ones, and nothing it did not make" do
    parent = File.dirname(@dir)
    FileUtils.mkdir_p(parent)
    old = Array.new(6) { |n| "#{@dir}.stale-#{format("%019d", n + 1)}-aaaaaaaa" }
    old.each { FileUtils.mkdir_p(_1) }
    foreign = "#{@dir}.stale-mine"
    FileUtils.mkdir_p(foreign)
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")

    entered

    kept = old.map { |dir| File.exist?(dir) }

    expect([kept, File.exist?(foreign), stale_names.size]).to eq([[false, false, true, true, true, true], true, 6])
  end

  it "sets aside, restoring nothing, the census of this path under another key that holds a debt or a killed call" do
    parent = File.dirname(@dir)
    plant_census(File.join(parent, "oldkey"), path: @root, debt: "timed out", killed: true)
    plant_census(File.join(parent, "unrelated"), path: File.join(parent, "else"), debt: "timed out")

    found = entered

    expect([found.first(2), found.last.map(&:recorded), Dir.exist?(File.join(parent, "oldkey")),
            Dir.exist?(File.join(parent, "unrelated"))])
      .to eq([[true, []], [@root], false, true])
    expect(found.last.first.aside).to start_with(File.join(parent, "state.stale-"))
  end

  it "does not take the census of the same path under another key while a call of it is alive" do
    parent = File.dirname(@dir)
    plant_census(File.join(parent, "oldkey"), path: @root, debt: "timed out")
    found = nil
    File.open(File.join(parent, "oldkey", "lock"), File::RDWR | File::CREAT) do |held|
      held.flock(File::LOCK_SH)
      found = entered
    end

    expect([found, Dir.exist?(File.join(parent, "oldkey"))]).to eq([[false, [], []], true])
  end

  it "sets aside, restoring nothing, a census whose device number changed, for the key is not the same" do
    paths = Lain::Paths.new(env: { "HOME" => @dir, "XDG_STATE_HOME" => File.join(@dir, "s") })
    before = described_class.for(@root, paths:)
    before.enter("x") { nil }
    before.owe("timed out")
    before.leave("x") { nil }
    real = File.stat(@root)
    moved = Struct.new(:dev, :ino).new(real.dev + 1, real.ino)
    allow(File).to receive(:stat).and_call_original
    allow(File).to receive(:stat).with(@root).and_return(moved)
    found = nil

    described_class.for(@root, paths:).enter("y") { |alone, left, retired| found = [alone, left, retired.size] }

    expect(found).to eq([true, [], 1])
  end

  it "does not rewrite the root a census records when another call joins it" do
    one.enter("a") { nil }
    File.write(File.join(@dir, "root"), "elsewhere")

    other.enter("b") { nil }

    expect(File.read(File.join(@dir, "root"))).to eq("elsewhere")
  end

  it "removes its own directory when it leaves alone with nothing owed, kept or recorded" do
    one.enter("a") { nil }
    one.leave("a") { nil }

    expect(Dir.exist?(@dir)).to be(false)
  end

  it "keeps its directory when a trail is kept, a debt is owed, or another call is alive" do
    one.enter("a") { nil }
    one.save({ "a" => "x" })
    one.leave("a") { nil }
    expect(Dir.exist?(@dir)).to be(true)

    one.save({})
    one.owe("timed out")
    one.enter("b") { nil }
    other.enter("c") { nil }
    other.leave("c") { nil }
    expect(Dir.exist?(@dir)).to be(true)
  end

  it "keeps its directory when a record of a dead call is left beside it" do
    one.enter("a") { nil }
    FileUtils.mkdir_p(File.join(@dir, "calls"))
    FileUtils.touch(File.join(@dir, "calls", "dead"))
    one.leave("a") { nil }

    expect(File.exist?(File.join(@dir, "root"))).to be(true)
  end

  it "does not unlink its lock under a call that waited past the gate and holds the lock it blocked on" do
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    third = described_class.new(dir: @dir, root: @root)
    one.enter("a") { nil }
    waiting = nil
    thread = nil
    one.leave("a") do |alone|
      thread = Thread.new { other.enter("b") { |al| waiting = al } }
      sleep 0.5
      alone
    end
    thread.join
    seen = nil

    third.enter("c") { |alone, left| seen = [alone, left] }

    expect([waiting, seen]).to eq([false, [false, []]])
  end

  it "holds the lock file that is there when the wait ends, not one that was replaced while it waited" do
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    third = described_class.new(dir: @dir, root: @root)
    one.enter("a") { nil }
    thread = nil
    one.leave("a") do |alone|
      thread = Thread.new { other.enter("b") { nil } }
      sleep 0.5
      one.save({ "a" => "x" })
      File.delete(File.join(@dir, "lock"))
      FileUtils.touch(File.join(@dir, "lock"))
      alone
    end
    thread.join
    seen = nil

    third.enter("c") { |alone| seen = alone }

    expect(seen).to be(false)
  end

  it "does not retire a stale census, nor call itself alone, when the gate of it cannot be had" do
    stub_const("#{described_class}::GATE_WAIT", 0.1)
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")
    found = nil

    File.open(File.join(@dir, "gate"), File::RDWR | File::CREAT) do |held|
      held.flock(File::LOCK_EX)
      found = entered
    end

    expect([found.first(3), stale_names]).to eq([[false, [], []], []])
  end

  it "does not tidy while a lock is held that has no record yet" do
    one.enter("a") { nil }
    File.open(File.join(@dir, "lock"), File::RDWR) do |held|
      held.flock(File::LOCK_SH)
      one.leave("a") { nil }
    end

    expect(File.exist?(File.join(@dir, "lock"))).to be(true)
  end

  it "makes the gate again when the one a leave waited for was removed and not replaced" do
    one.enter("a") { nil }
    one.save({ "a" => "x" })
    gate = File.join(@dir, "gate")
    waiter = nil

    File.open(gate, File::RDWR) do |old|
      old.flock(File::LOCK_EX)
      waiter = Thread.new { one.leave("a") { nil } }
      sleep 0.2
      File.delete(gate)
      old.flock(File::LOCK_UN)
      waiter.join
    end

    expect(File.exist?(gate)).to be(true)
  end

  it "does not take a gate file that was removed while it waited for the one that replaced it" do
    FileUtils.mkdir_p(@dir)
    gate = File.join(@dir, "gate")
    seen = before = nil
    waiter = nil

    File.open(gate, File::RDWR | File::CREAT) do |old|
      old.flock(File::LOCK_EX)
      waiter = Thread.new { one.enter("a") { |alone| seen = alone } }
      sleep 0.2
      File.delete(gate)
      File.open(gate, File::RDWR | File::CREAT) do |replacement|
        replacement.flock(File::LOCK_EX)
        old.flock(File::LOCK_UN)
        sleep 0.3
        before = seen
      end
    end
    waiter.join

    expect([before, seen]).to eq([nil, true])
  end

  it "reads a census whose gate cannot be opened as one that is not alone" do
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")
    gate = File.join(@dir, "gate")
    opened = 0
    allow(File).to receive(:open).and_wrap_original do |original, *args, &block|
      opened += 1 if args.first == gate
      raise Errno::EACCES, gate if args.first == gate && opened == 1

      original.call(*args, &block)
    end

    expect(entered.first(3)).to eq([false, [], []])
  end

  it "removes a census that held nothing to tell at once, and counts only told ones toward the five kept" do
    parent = File.dirname(@dir)
    told = Array.new(5) { |n| "#{@dir}.stale-#{format("%019d", n + 1)}-aaaaaaaa" }
    told.each { FileUtils.mkdir_p(_1) }
    plant_census(@dir, path: File.join(@root, "gone"))

    entered

    expect([told.map { File.exist?(_1) }.all?, stale_names.size]).to eq([true, 5])
    expect(Dir.children(parent).grep(/\.stale-/).size).to eq(5)
  end

  it "keeps a link where a name of an aside is, since only a directory of its own making is removed" do
    outside = File.join(File.dirname(@dir), "outside")
    FileUtils.mkdir_p(outside)
    File.write(File.join(outside, "keep"), "k")
    link = "#{@dir}.stale-0000000000000000000-deadbeef"
    File.symlink(outside, link)
    6.times { |n| FileUtils.mkdir_p("#{@dir}.stale-#{format("%019d", n + 1)}-aaaaaaa#{n}") }
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")

    entered

    expect([File.symlink?(link), File.exist?(File.join(outside, "keep"))]).to eq([true, true])
  end

  it "prunes asides whose state path holds glob characters" do
    @dir = File.join(File.dirname(@dir), "st[a]te")
    old = Array.new(6) { |n| "#{@dir}.stale-#{format("%019d", n + 1)}-aaaaaaaa" }
    old.each { FileUtils.mkdir_p(_1) }
    plant_census(@dir, path: File.join(@root, "gone"), debt: "timed out")

    described_class.new(dir: @dir, root: @root).enter("a") { nil }

    expect(old.first.then { File.exist?(_1) }).to be(false)
  end

  it "finds the census of its path without listing the directory the censuses are in" do
    parent = File.dirname(@dir)
    plant_census(File.join(parent, "oldkey"), path: @root)
    allow(Dir).to receive(:children).and_call_original

    entered

    expect(Dir).not_to have_received(:children).with(parent)
    expect(Dir.exist?(File.join(parent, "oldkey"))).to be(false)
  end

  it "keeps what was recorded as left, one line to a link, until a call that is alone is told" do
    one.plant({ "a" => "y", "b" => nil })
    one.plant({ "a" => "z" })
    found = nil

    one.enter("c") { |_alone, _left, _retired, planted| found = planted }

    expect(found).to eq({ "a" => "z", "b" => nil })
    expect(entered_after_settle).to eq({})
  end

  def entered_after_settle
    one.leave("c") { nil }
    seen = nil
    one.enter("d") { |_alone, _left, _retired, planted| seen = planted }
    seen
  end

  it "forgets what was recorded as left when it is asked to" do
    one.plant({ "a" => "y" })
    one.unplant
    seen = nil

    one.enter("c") { |_alone, _left, _retired, planted| seen = planted }

    expect(seen).to eq({})
  end

  it "keeps its directory while a record of where links were left is kept" do
    one.enter("a") { nil }
    one.plant({ "a" => "y" })
    one.leave("a") { nil }

    expect(File.read(File.join(@dir, "left"))).not_to be_empty
  end

  it "does not take a census of another path that an index names for this one" do
    parent = File.dirname(@dir)
    plant_census(File.join(parent, "oldkey"), path: File.join(parent, "else"), debt: "timed out")
    described_class.new(dir: File.join(parent, "oldkey"), root: @root).send(:register, File.realpath(@root))

    expect([entered.last, Dir.exist?(File.join(parent, "oldkey"))]).to eq([[], true])
  end

  it "tells a call whose record names another directory only that a call was killed" do
    FileUtils.mkdir_p(File.join(@dir, "calls"))
    File.write(File.join(@dir, "calls", "elsewhere"), "0:0")
    found = nil

    one.enter("c") { |_alone, left| found = left }

    expect(found).to eq(["killed"])
  end

  it "tells it only that a call was killed when a record carries no directory at all" do
    plant_census(@dir, path: @root, killed: true)
    found = nil

    one.enter("a") { |_alone, left| found = left }

    expect(found).to eq(["killed"])
  end

  it "tells it only that a call was killed when one record matches and another does not" do
    FileUtils.mkdir_p(File.join(@dir, "calls"))
    here = File.stat(@root)
    File.write(File.join(@dir, "calls", "a"), "#{here.dev}:#{here.ino}")
    File.write(File.join(@dir, "calls", "b"), "0:0")
    found = nil

    one.enter("c") { |_alone, left| found = left }

    expect(found).to eq(["killed"])
  end

  it "does not take a record without a directory for a match when the root is gone too" do
    gone = described_class.new(dir: @dir, root: File.join(@root, "gone"))
    FileUtils.mkdir_p(File.join(@dir, "calls"))
    FileUtils.touch(File.join(@dir, "calls", "dead"))
    found = nil

    gone.enter("c") { |_alone, left| found = left }

    expect(found).to eq(["killed"])
  end
end
