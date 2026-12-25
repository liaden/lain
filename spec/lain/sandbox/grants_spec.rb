# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Grants do
  around do |example|
    Dir.mktmpdir("grants") do |dir|
      @dir = File.realpath(dir)
      example.run
    end
  end

  let(:root) { FileUtils.mkdir_p(File.join(@dir, "app")).first }
  let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@dir, "home") }) }
  let(:file) { File.join(paths.container("grants", key: paths.project_hash(root)), "grants.ndjson") }
  let(:store) { open_store }

  def open_store = described_class.for(root:, paths:)

  def host(store = self.store, subject: "crates.io", requester: "agent")
    grant(store, subject:, requester:)
  end

  def grant(store, kind: :host, subject: "crates.io", requester: "agent", by: "human")
    store.grant(kind:, subject:, requester: who(requester), by:)
  end

  def who(name) = name == "agent" ? Lain::Requester.main : Lain::Requester.of(name)

  def granted?(store = self.store, requester: "agent") = store.granted?(:host, "crates.io", requester:)

  def append(text) = File.write(file, text, mode: "a")

  it "grants nothing, and creates nothing, for a project that has no file" do
    expect([granted?, store.to_a, Dir.exist?(paths.state_home)]).to eq([false, [], false])
  end

  it "answers the entry it appended, which the file then holds" do
    entry = host

    expect(entry).to have_attributes(kind: :host, subject: "crates.io", requester: "agent", by: "human")
    expect(JSON.parse(File.read(file)).keys).to eq(%w[id kind subject requester at by])
    expect([granted?, store.to_a]).to eq([true, [entry]])
  end

  it "is seen by another store of the project, and by none of another project" do
    host
    other = described_class.for(root: FileUtils.mkdir_p(File.join(@dir, "other")).first, paths:)

    expect([granted?(open_store), granted?(other)]).to eq([true, false])
  end

  it "keeps the file and its directory for its user alone" do
    old = File.umask(0o022)
    host

    expect([file, File.dirname(file)].map { File.stat(_1).mode & 0o777 }).to eq([0o600, 0o700])
  ensure
    File.umask(old)
  end

  it "syncs what it appends before it answers" do
    synced = []
    allow_any_instance_of(File).to receive(:fsync) { |io| synced << io.path } # rubocop:disable RSpec/AnyInstance
    host

    expect(synced.size).to eq(2)
    expect(synced.last).to eq(File.dirname(file))
  end

  it "allows a child what the chat's agent was granted, and not the reverse" do
    host
    host(subject: "ghcr.io", requester: "researcher")

    expect(granted?(requester: Lain::Requester.of("researcher"))).to be(true)
    expect(store.granted?(:host, "ghcr.io", requester: Lain::Requester.main)).to be(false)
    expect(store.granted?(:host, "ghcr.io", requester: Lain::Requester.of("reviewer"))).to be(false)
  end

  describe "a revoke" do
    it "bites on the next read of a store that had already read the grant" do
      entry = host
      reader = open_store
      before = granted?(reader)
      store.revoke(entry.id)

      expect([before, granted?(reader), reader.to_a]).to eq([true, false, []])
    end

    it "answers whether an id was revoked, for the id revoked and for no other" do
      entry = host
      kept = host(subject: "ghcr.io")
      store.revoke(entry.id)

      expect([entry, kept].map { open_store.revoked_id?(_1.id) }).to eq([true, false])
    end

    it "keeps the grant's line, since the file is only ever added to" do
      entry = host
      before = File.read(file)
      store.revoke(entry.id)

      expect(File.read(file)).to eq("#{before}#{JSON.generate(revoke: entry.id)}\n")
    end

    it "leaves the other grants live" do
      entry = host
      kept = host(subject: "ghcr.io")
      store.revoke(entry.id)

      expect(store.to_a).to eq([kept])
    end

    it "revokes every grant of the same thing to the same requester, and no other" do
      entry = host
      grant(open_store, by: "judge")
      kept = [host(requester: "researcher"), host(subject: "ghcr.io"),
              grant(store, kind: :gh)]
      store.revoke(entry.id)

      expect([store.to_a, open_store.to_a]).to eq([kept, kept])
    end

    it "adds no line for a grant already revoked" do
      store.revoke(host.id)
      store.revoke(host.id)

      expect(File.readlines(file).size).to eq(4)
    end

    it "is refused, writing nothing, for an id that is not live" do
      entry = host
      store.revoke(entry.id)

      expect { store.revoke(entry.id) }.to raise_error(described_class::Unknown, /#{entry.id}/)
      expect { open_store.revoke("nope") }.to raise_error(described_class::Unknown, /nope/)
      expect(File.readlines(file).size).to eq(2)
    end

    it "is refused where there is no file yet" do
      expect { store.revoke("nope") }.to raise_error(described_class::Unknown, /nope/)
      expect(Dir.exist?(File.dirname(file))).to be(false)
    end
  end

  # A stat whose parts may be told otherwise than the disk has them.
  def stat_with(real, **parts)
    Class.new(SimpleDelegator) { parts.each { |name, value| define_method(name) { value } } }.new(real)
  end

  describe "when it reads the file" do
    def opens
      count = 0
      allow(File).to receive(:open).and_wrap_original do |open, path, *rest, **options, &block|
        count += 1 if path == file
        open.call(path, *rest, **options, &block)
      end
      yield
      count
    end

    it "opens an unchanged 1 once" do
      host
      reader = open_store

      expect(opens { 3.times { granted?(reader) } }).to eq(1)
    end

    { mtime: Time.at(0), ctime: Time.at(0), size: 5, ino: 1, dev: 1 }.each do |part, value|
      it "opens it again when only its #{part} is another" do
        host
        reader = open_store
        granted?(reader)
        stat = File.lstat(file)
        allow(File).to receive(:lstat).and_call_original
        allow(File).to receive(:lstat).with(file).and_return(stat_with(stat, part => value))

        expect(opens { granted?(reader) }).to eq(1)
      end
    end

    it "does not take a newer file's stamp for the 1 it opened" do
      entry = host
      writer = open_store
      reader = open_store
      swapped = false
      allow(File).to receive(:open).and_wrap_original do |open, path, *rest, **options, &block|
        next open.call(path, *rest, **options, &block) if path != file || swapped

        open.call(path, *rest, **options) do |io|
          swapped = true
          writer.revoke(entry.id)
          block.call(io)
        end
      end

      expect([granted?(reader), granted?(reader)]).to eq([true, false])
    end

    it "does not take the stamp of what was written as it read" do
      entry = host
      reader = open_store
      allow(Lain::Journal).to receive(:parse).and_wrap_original do |parse, line|
        File.write(file, "#{JSON.generate(revoke: entry.id)}\n", mode: "a") if File.readlines(file).size == 1
        parse.call(line)
      end

      expect([granted?(reader), granted?(reader)]).to eq([true, false])
    end

    it "answers what it compared when another reader publishes a newer fold as it asks" do
      entry = host
      reader = open_store
      granted?(reader)
      store.revoke(entry.id)
      asked = false
      allow(File).to receive(:lstat).and_wrap_original do |stat, path|
        if path == file && !asked
          asked = true
          granted?(reader)
        end
        stat.call(path)
      end

      expect([granted?(reader), asked]).to eq([false, true])
    end

    # The slow thread has folded the old file and not yet published it when the revoke lands. The other then finds
    # the stamp it holds to be the file's, and the slow 1 publishes before it answers.
    it "never answers from a fold older than the stamp it matched, whatever another thread publishes" do
      entry = host
      reader = open_store
      folded = Queue.new
      publish = Queue.new
      allow(File).to receive(:open).and_wrap_original do |open, path, *rest, **options, &block|
        read = open.call(path, *rest, **options, &block)
        (folded << true) && publish.pop if path == file && Thread.current[:slow]
        read
      end
      slow = Thread.new { (Thread.current[:slow] = true) && granted?(reader) }
      folded.pop
      store.revoke(entry.id)
      matched = granted?(reader)

      time = Class.new(SimpleDelegator) do
        define_method(:==) { |other| ((publish << true) && slow.join if slow.alive?) || __getobj__ == other }
      end
      stat = File.lstat(file)
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(file) { slow.alive? ? stat_with(stat, mtime: time.new(stat.mtime)) : stat }

      expect([matched, granted?(reader), slow.alive?]).to eq([false, false, false])
    end
  end

  describe "a file that is no list of grants" do
    def expect_unreadable(pattern = /#{Regexp.escape(file)}/)
      Timeout.timeout(5) { expect { granted? }.to raise_error(described_class::Unreadable, pattern) }
    end

    before { FileUtils.mkdir_p(File.dirname(file)) }

    it "is refused as a FIFO, without waiting for a writer" do
      File.mkfifo(file)

      expect_unreadable(/regular file/)
    end

    it "is refused as a directory and a socket" do
      Dir.mkdir(file)
      expect_unreadable(/regular file/)
      Dir.rmdir(file)
      Dir.chdir(File.dirname(file)) { UNIXServer.new("grants.ndjson").close }
      expect_unreadable
    end

    it "lets a NoMemoryError stay 1" do
      host
      allow(Lain::Journal).to receive(:parse).and_raise(NoMemoryError)
      error = begin
        granted?(open_store)
      rescue NoMemoryError => e
        e
      end

      expect(error).to be_an_instance_of(NoMemoryError)
    end
  end

  describe "a write that would leave a file too big to read" do
    let(:most) { 1024 * 1024 }

    # Pads the file so that `room` bytes are left, with a line a later lain might write.
    def pad(room)
      line = "{\"x\":\"\"}\n"
      append(line.sub('""', "\"#{"p" * (most - room - File.size(file) - line.bytesize)}\""))
    end

    it "is refused as a grant, and nothing is written" do
      entry = host
      pad(entry.to_journal.to_json.bytesize - 1)
      before = File.binread(file)

      expect { host }.to raise_error(described_class::Unreadable, /1 MB/)
      expect([File.binread(file) == before, granted?]).to eq([true, true])
    end

    it "is refused as a revoke, and the grant stays" do
      entry = host
      pad(5)

      expect { store.revoke(entry.id) }.to raise_error(described_class::Unreadable, /1 MB/)
      expect(granted?).to be(true)
    end

    it "is made when it leaves the file at 1 MB" do
      entry = host
      pad(JSON.generate(revoke: entry.id).bytesize + 1)
      store.revoke(entry.id)

      expect([File.size(file), granted?]).to eq([most, false])
    end

    it "is refused when it leaves the file 1 byte over" do
      entry = host
      pad(JSON.generate(revoke: entry.id).bytesize)

      expect { store.revoke(entry.id) }.to raise_error(described_class::Unreadable, /1 MB/)
    end
  end

  describe "a file of over 1 MB" do
    before { FileUtils.mkdir_p(File.dirname(file)) }

    it "is refused before any of it is read, and 1 of 1 MB is read" do
      parsed = 0
      allow(Lain::Journal).to receive(:parse) { (parsed += 1) && {} }
      File.write(file, "{}")
      File.truncate(file, 1024 * 1024)
      expect([granted?, parsed]).to eq([false, 1])
      File.truncate(file, (1024 * 1024) + 1)

      expect { granted? }.to raise_error(described_class::Unreadable, /1 MB/)
      expect(parsed).to eq(1)
    end
  end

  describe "a link in the file's place" do
    def linked(target) = FileUtils.mkdir_p(File.dirname(file)).then { File.symlink(target, file) }

    it "is unreadable, wherever it leads" do
      held = File.join(@dir, "held")
      File.write(held, "{}\n")
      [held, File.join(@dir, "gone"), File::NULL, file].each do |target|
        linked(target)
        expect { granted? }.to raise_error(described_class::Unreadable)
        File.delete(file)
      end
    end

    it "is unreadable once it takes the place of a file that was read" do
      host
      granted?
      File.rename(file, File.join(@dir, "moved"))
      linked(File.join(@dir, "moved"))

      expect { granted? }.to raise_error(described_class::Unreadable)
    end

    it "is not replaced by a grant, and where it leads is not written" do
      held = File.join(@dir, "held")
      File.write(held, "{}\n")
      linked(held)

      expect { host }.to raise_error(described_class::Unreadable)
      expect([File.symlink?(file), File.read(held)]).to eq([true, "{}\n"])
    end
  end

  it "answers false for a subject that is no String" do
    host
    grant(store, kind: :write, subject: "/a")
    asked = [nil, :"crates.io", 5, ["crates.io"]].map { store.granted?(:host, _1, requester: "agent") }
    other = [nil, :"/a", 5, ["/a"]].map { store.granted?(:write, _1, requester: "agent") }

    expect(asked + other).to eq([false] * 8)
  end

  it "names the directory of every project's grants, and its own" do
    expect(store.dirs).to eq([File.dirname(file, 2), File.dirname(file)])
    expect(described_class::NONE.dirs).to eq([])
  end

  describe "whether a thing was ever revoked" do
    def revoked?(kind = :host, subject = "crates.io", requester = "agent", of: store)
      of.revoked?(kind, subject, requester)
    end

    it "is false for what was never granted, there being no file or 1 of other grants" do
      before = revoked?
      store.revoke(host(subject: "ghcr.io").id)

      expect([before, revoked?]).to eq([false, false])
    end

    it "is false for what is granted" do
      host

      expect(revoked?).to be(false)
    end

    it "is true for what was revoked, in this store and in another" do
      store.revoke(host.id)

      expect([revoked?, revoked?(of: open_store), granted?]).to eq([true, true, false])
    end

    it "stays true when it is granted again" do
      store.revoke(host.id)
      host

      expect([revoked?, granted?]).to eq([true, true])
    end

    it "is of 1 requester alone, the chat's agent standing for no child and no child for another" do
      store.revoke(host.id)
      store.revoke(host(subject: "ghcr.io", requester: "researcher").id)
      asked = %w[agent researcher reviewer].map { [revoked?(:host, "crates.io", _1), revoked?(:host, "ghcr.io", _1)] }

      expect(asked).to eq([[true, false], [false, true], [false, false]])
      expect(revoked?(:host, "crates.io", Lain::Requester.main)).to be(true)
    end

    it "is of 1 kind alone" do
      store.revoke(host.id)
      grant(store, kind: :gh)

      expect([revoked?(:gh), revoked?("host")]).to eq([false, true])
    end

    it "is of a host however it is spelled" do
      store.revoke(host(subject: "Crates.IO.").id)

      expect(%w[crates.io CRATES.io crates.io.].map { revoked?(:host, _1) }).to eq([true, true, true])
    end

    it "is false for a subject that cannot be an entry" do
      store.revoke(host.id)
      asked = [nil, :"crates.io", 5, ["crates.io"], "", "*", "crates.io\n", "crates.io..", "a\xFF",
               "crates.io".encode("UTF-16LE")]

      expect(asked.map { revoked?(:host, _1) }).to all(be(false))
    end

    it "is false where a revoke names an id no grant has had" do
      host
      append("#{JSON.generate(revoke: "gone")}\n")

      expect(revoked?).to be(false)
    end

    it "is refused where the file is unreadable" do
      store.revoke(host.id)
      append("torn\n")

      expect { revoked? }.to raise_error(described_class::Unreadable)
    end

    it "is seen when another chat revokes after a read" do
      entry = host
      before = revoked?
      open_store.revoke(entry.id)

      expect([before, revoked?]).to eq([false, true])
    end

    it "is false of the store that keeps none" do
      expect(revoked?(of: described_class::NONE)).to be(false)
    end
  end

  describe "who it is granted to" do
    it "is a Requester, never a name alone" do
      ["agent", "researcher", nil, :agent].each do |requester|
        expect { store.grant(kind: :host, subject: "crates.io", requester:, by: "human") }
          .to raise_error(ArgumentError, /requester/i)
      end
      expect(File.exist?(file)).to be(false)
    end

    it "is no child that shows or holds the chat's name, since its entry would cover the chat and every child" do
      named = Lain::Requester.new(name: "agent")
      labelled = [Lain::Requester.new(name: "researcher", label: "agent"),
                  Lain::Requester.new(name: "agent", label: "researcher")]

      [named, *labelled].each do |requester|
        expect { store.grant(kind: :host, subject: "crates.io", requester:, by: "human") }
          .to raise_error(ArgumentError, /agent/)
      end
      expect(File.exist?(file)).to be(false)
    end

    it "is a child the model only labelled with the chat's name, by the name it is wired to" do
      labelled = Lain::Requester.new(name: "researcher", label: "agent", role: "researcher")
      entry = store.grant(kind: :host, subject: "crates.io", requester: labelled, by: "human")

      expect([entry.requester, granted?, granted?(requester: "researcher")]).to eq(["researcher", false, true])
    end

    it "is the chat's own agent, and a child by its name" do
      expect([host, host(requester: "researcher")].map(&:requester)).to eq(%w[agent researcher])
    end
  end

  describe "an id" do
    # Of an id's length alone, since a file's scratch name is drawn too.
    def ids(*drawn)
      allow(SecureRandom).to receive(:hex).and_call_original
      allow(SecureRandom).to receive(:hex).with(4).and_return(*drawn)
    end

    it "is never 1 that is live or revoked" do
      ids("aaaa", "aaaa", "bbbb", "aaaa", "bbbb", "cccc")
      first = host
      second = host(subject: "ghcr.io")
      store.revoke(first.id)

      expect([first.id, second.id, host(subject: "quay.io").id]).to eq(%w[aaaa bbbb cccc])
      expect(store.map(&:id)).to eq(%w[bbbb cccc])
    end

    it "is never 1 a revoke names that no grant has had" do
      FileUtils.mkdir_p(File.dirname(file))
      append("#{JSON.generate(revoke: "aaaa")}\n")
      ids("aaaa", "bbbb")

      expect([host.id, granted?]).to eq(["bbbb", true])
    end

    it "is asked under the lock, so 2 chats cannot take 1" do
      other = described_class.for(root:, paths:)
      ids("aaaa", "aaaa", "bbbb")
      between { host(other, subject: "ghcr.io") }

      expect([host.id, other.map(&:id)]).to eq(["bbbb", %w[aaaa bbbb]])
    end
  end

  # What another chat does after a write has begun and before it holds the lock.
  def between
    done = false
    allow(Lain::FileLock).to receive(:new).and_wrap_original do |new, *args, **options|
      unless done
        done = true
        yield
      end
      new.call(*args, **options)
    end
  end

  it "revokes what was granted up to when it held the lock" do
    entry = host
    between { host(open_store) }
    store.revoke(entry.id)

    expect(store.to_a).to eq([])
  end

  it "refuses to revoke what another chat revoked before it held the lock" do
    entry = host
    between { open_store.revoke(entry.id) }

    expect { store.revoke(entry.id) }.to raise_error(described_class::Unknown)
    expect(File.readlines(file).size).to eq(2)
  end

  it "takes a line that has a revoke for that alone, whatever grant it also spells" do
    entry = host
    append("#{JSON.generate(entry.to_journal.merge(id: "z", subject: "ghcr.io", revoke: entry.id))}\n")

    expect(store.to_a).to eq([])
  end

  it "reads a grant that has more in it, as a later lain may write" do
    entry = host
    append("#{JSON.generate(entry.to_journal.merge(id: "z", subject: "ghcr.io", until: "later"))}\n")

    expect(store.map(&:subject)).to eq(%w[crates.io ghcr.io])
  end

  it "keeps its lock beside the file, and nothing else" do
    host

    expect(Dir.children(File.dirname(file))).to contain_exactly("grants.lock", "grants.ndjson")
  end

  it "waits for who holds grants.lock" do
    host
    waiting = Queue.new
    allow(Lain::FileLock).to receive(:new).and_wrap_original do |new, path, **options|
      new.call(path, sleeper: ->(_) { (waiting << path) && raise(IOError, "waited") }, **options)
    end
    lock = File.join(File.dirname(file), "grants.lock")
    File.open(lock) do |held|
      held.flock(File::LOCK_EX)
      expect { host(subject: "ghcr.io") }.to raise_error(IOError, "waited")
    end

    expect(waiting.pop(true)).to eq(lock)
  end

  it "says the directory cannot be made" do
    FileUtils.mkdir_p(File.dirname(paths.state_home))
    File.write(paths.state_home, "")

    expect { host }.to raise_error(Lain::Paths::Unwritable, /grants/)
  end

  it "adds text to a file that holds text, whatever encoding either is tagged with" do
    grant(store, kind: :write, subject: "/caf\u00e9")
    grant(store, kind: :write, subject: "/na\u00efve")

    expect(open_store.map(&:subject)).to eq(["/caf\u00e9", "/na\u00efve"])
  end

  it "says when, in UTC and to the microsecond" do
    dir = File.dirname(file)
    at = Time.new(2026, 11, 30, 23, 30, Rational(1_234_567, 1_000_000), "-05:00")

    expect(host(described_class.new(dir, clock: -> { at })).at).to eq("2026-12-01T04:30:01.234567Z")
  end

  it "answers an Enumerator with no block, and itself with 1" do
    entry = host
    seen = []

    expect(store.each).to be_an(Enumerator)
    expect([store.each.next, store.each { seen << _1 }, seen]).to eq([entry, store, [entry]])
  end

  describe "a host spelled another way" do
    it "is granted, and revoked whole" do
      entry = host(subject: "Crates.IO.")
      host(subject: "crates.io")
      spelled = %w[crates.io CRATES.io crates.io.].map { store.granted?(:host, _1, requester: "agent") }
      store.revoke(entry.id)

      expect([entry.subject, spelled, store.to_a]).to eq(["crates.io", [true, true, true], []])
    end
  end

  it "holds nothing once the file is gone" do
    host
    granted?
    File.delete(file)

    expect(granted?).to be(false)
  end

  it "says so when the file cannot be read, rather than answering from what it last held" do
    host
    granted?
    append("\n")
    File.chmod(0o000, file)

    expect { granted? }.to raise_error(described_class::Unreadable, /#{file}/)
  ensure
    File.chmod(0o600, file)
  end

  describe "a line that may have been a revoke" do
    {
      "is not JSON" => "{\"id\": ", "is not text" => "\xFF\xFE", "is JSON and no object" => "[1]", "is blank" => "",
      "is of zeros" => "\0\0", "revokes nil" => '{"revoke":null}', "revokes a number" => '{"revoke":5}',
      "revokes no word" => '{"revoke":"a b"}', "revokes bytes that are not text" => "{\"revoke\":\"a\xFF\"}",
      "is a grant with no subject" => '{"id":"x","kind":"host"}',
      "is a grant of a number" => '{"id":5,"kind":"host","subject":"s","requester":"agent","at":"now","by":"human"}',
      "nests too deep" => "#{"[" * 200}#{"]" * 200}"
    }.each do |what, line|
      it "is refused by its number, never its text, when it #{what}" do
        host
        append("#{line}\n")
        host_line = File.readlines(file).first
        append(host_line)

        expect { granted? }.to raise_error(described_class::Unreadable, /line 2 /) { |error|
          expect(error.message.lines.size).to eq(1)
          expect(error.message.b).not_to include(line.b) unless line.empty?
          expect(error.cause).to be_nil
        }
        expect { store.to_a }.to raise_error(described_class::Unreadable)
      end
    end

    it "is refused when it is the last and was cut short" do
      host
      append('{"revoke":"tor')

      expect { granted? }.to raise_error(described_class::Unreadable, /line 2 /)
    end

    it "is refused by each write too, which leaves the file as it was" do
      entry = host
      append("torn\n")
      before = File.read(file)

      expect { host(subject: "ghcr.io") }.to raise_error(described_class::Unreadable)
      expect { store.revoke(entry.id) }.to raise_error(described_class::Unreadable)
      expect(File.read(file)).to eq(before)
    end

    it "is refused at every read, and no longer once it is gone" do
      host
      whole = File.read(file)
      append("torn\n")
      2.times { expect { granted? }.to raise_error(described_class::Unreadable) }
      File.write(file, whole)

      expect(granted?).to be(true)
    end
  end

  it "passes over an object that is neither a grant nor a revoke, as a later lain may write" do
    host
    append("{}\n{\"type\":\"turn_usage\"}\n{\"kind\":\"host\"}\n{\"id\":\"a\"}\n")
    host(subject: "ghcr.io")

    expect(store.map(&:subject)).to eq(%w[crates.io ghcr.io])
  end

  it "heeds a revoke whatever else its line says" do
    entry = host
    other = { "type" => "turn_usage", "tool_use_id" => "tu_1", "verdict" => "allow", "reason" => "r" }
    append("#{JSON.generate(other.merge("revoke" => entry.id))}\n")

    expect(granted?).to be(false)
  end

  it "heeds a revoke written by hand with no newline after it" do
    entry = host
    append(JSON.generate(revoke: entry.id))

    expect(granted?).to be(false)
  end

  it "reads text whatever encoding the process reads files in" do
    grant(store, kind: :write, subject: "/caf\u00e9")
    external = Encoding.default_external
    verbose = $VERBOSE
    $VERBOSE = nil
    Encoding.default_external = Encoding::US_ASCII

    expect(open_store.map(&:subject)).to eq(["/caf\u00e9"])
  ensure
    Encoding.default_external = external
    $VERBOSE = verbose
  end

  it "starts its line on its own after one written by hand with no newline" do
    append_to = host
    append(JSON.generate(append_to.to_journal.merge(id: "byhand", subject: "ghcr.io")))
    host(subject: "quay.io")

    expect(store.map(&:subject)).to eq(%w[crates.io ghcr.io quay.io])
  end

  it "refuses a malformed grant and writes nothing" do
    expect { host(subject: "host:crates.io") }.to raise_error(ArgumentError)
    expect(File.exist?(file)).to be(false)
  end

  it "keeps every line when 2 processes append at once" do
    host
    children = Array.new(2) do |child|
      fork do
        20.times { |n| host(open_store, subject: "h#{child}-#{n}.example") }
        exit!(0)
      end
    end
    children.each { Process.wait(_1) }

    expect(File.readlines(file).map { JSON.parse(_1).fetch("subject") }.uniq.size).to eq(41)
  end

  describe "the projection" do
    record = lambda do |fields|
      Lain::Telemetry::Untyped.new(fields: { "type" => "grant", **fields })
    end
    grant = lambda do |id, subject, kind: "host"|
      record.call("id" => id, "kind" => kind, "subject" => subject, "requester" => "agent", "at" => "now",
                  "by" => "human")
    end
    revoke = ->(id) { record.call("revoke" => id) }

    include_examples "an incremental fold",
                     projection: Lain::Sandbox::Grants::Live,
                     population: lambda {
                       [[], [grant.call("a", "/café", kind: "write")], [grant.call("a", "x.io"), revoke.call("a")],
                        [revoke.call("b"), grant.call("b", "y.io")],
                        [grant.call("a", "x.io"), record.call("other" => 1), grant.call("b", "y.io"),
                         revoke.call("a")]]
                     }

    it "passes over a record of another type" do
      folded = Lain::Sandbox::Grants::Live.over([grant.call("a", "x.io")])
      typed = Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_1", stream: :stdout, bytes: "x")

      expect(folded.step(typed)).to equal(folded)
    end

    it "keeps a revoked id dead, in whatever order the lines are read" do
      folded = [grant.call("a", "x.io"), revoke.call("a"), grant.call("a", "x.io")].permutation.map do |records|
        Lain::Sandbox::Grants::Live.over(records).value
      end

      expect(folded.uniq).to eq([[]])
    end
  end

  describe "NONE" do
    it "grants, records and enumerates nothing" do
      none = described_class::NONE
      answers = [grant(none), none.revoke("a")]

      expect(answers).to eq([nil, nil])
      expect([none.granted?(:host, "crates.io", requester: "agent"), none.to_a, none.each.to_a]).to eq([false, [], []])
      expect([none.each, none.each { nil }]).to match([an_instance_of(Enumerator), none])
    end
  end

  describe "what the config declared" do
    let(:rows) do
      [Lain::Config::Grants::Row.new(kind: :host, subject: "Crates.io", source: "user file"),
       Lain::Config::Grants::Row.new(kind: :device, subject: "/dev/kvm", source: "project file")]
    end
    let(:store) { described_class.for(root:, paths:, declared: rows) }

    it "grants a declared host to every requester, however it is spelled" do
      main = Lain::Requester.main

      expect([granted?, granted?(requester: "child"), store.granted?(:host, "CRATES.IO.", requester: main),
              store.granted?(:device, "/dev/kvm", requester: "child"),
              store.granted?(:host, "other.io", requester: "agent")]).to eq([true, true, true, true, false])
    end

    it "grants a device row to no host, a host row to no device, and nothing for a subject that is no string" do
      main = Lain::Requester.main

      expect([store.granted?(:host, "/dev/kvm", requester: main), store.granted?(:device, "Crates.io", requester: main),
              store.granted?(:host, nil, requester: main), store.granted?(:device, nil, requester: main)])
        .to eq([false, false, false, false])
    end

    it "never writes a declared grant into the file, and revokes none" do
      granted?

      expect([File.exist?(file), store.to_a, store.declared.map(&:source)])
        .to eq([false, [], ["user file", "project file"]])
      expect { store.revoke("crates.io") }.to raise_error(described_class::Unknown)
    end

    it "reads its rows from the config by default, and none where nothing is declared" do
      expect(described_class.for(root:, paths:).declared).to eq([])
    end

    it "is the null store's too: none declared" do
      expect(described_class::NONE.declared).to eq([])
    end
  end
end
