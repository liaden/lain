# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Tools::ReadFile do
  subject(:tool) { described_class.new }

  around do |example|
    Dir.mktmpdir do |dir|
      @tmpdir = dir
      example.run
    end
  end

  attr_reader :tmpdir

  def write(name, content)
    path = File.join(tmpdir, name)
    File.write(path, content)
    path
  end

  it "reads a file's full contents" do
    path = write("hello.txt", "hello\nworld\n")
    expect(tool.call(path:)).to eq(Lain::Tool::Result.ok("hello\nworld\n"))
  end

  it_behaves_like "a tool answering a bad file target", :file do
    def call_with(path) = tool.call(path:)
  end

  it "does not care about the invocation it is handed" do
    path = write("a.txt", "a")
    invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1")
    expect(tool.call({ path: }, invocation)).to eq(Lain::Tool::Result.ok("a"))
  end

  describe "recording reads on the session (invocation.context)" do
    let(:session) { Lain::Session.new }

    def invocation_with(session)
      Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session)
    end

    it "records a successful read on the threaded session" do
      path = write("read.txt", "contents")

      tool.call({ path: }, invocation_with(session))

      expect(session.read?(path)).to be(true)
    end

    it "does not record a path it never read" do
      path = write("read.txt", "contents")
      tool.call({ path: }, invocation_with(session))

      expect(session.read?(File.join(tmpdir, "never.txt"))).to be(false)
    end

    it "does not record a failed read" do
      missing = File.join(tmpdir, "nope.txt")

      tool.call({ path: missing }, invocation_with(session))

      expect(session.read?(missing)).to be(false)
    end

    # A Session::Null context keeps the tool working with nothing recorded.
    it "records into a Session::Null context without raising" do
      path = write("read.txt", "contents")
      invocation = invocation_with(Lain::Session::Null.instance)

      result = tool.call({ path: }, invocation)

      expect(result).to eq(Lain::Tool::Result.ok("contents"))
    end
  end

  describe "resolving relative paths against the session WorkerEnv" do
    def invocation_with(session)
      Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session)
    end

    it "resolves a relative path against Dir.pwd under the default WorkerEnv" do
      write("rel.txt", "relative-default")
      Dir.chdir(tmpdir) do
        result = tool.call({ path: "rel.txt" }, invocation_with(Lain::Session.new))
        expect(result).to eq(Lain::Tool::Result.ok("relative-default"))
      end
    end

    it "resolves a relative path under an injected WorkerEnv cwd" do
      write("rel.txt", "under-sandbox")
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: tmpdir, env: ENV.to_h))

      result = tool.call({ path: "rel.txt" }, invocation_with(session))

      expect(result).to eq(Lain::Tool::Result.ok("under-sandbox"))
    end

    it "records the RESOLVED path so a later read-before-write contract still matches" do
      write("rel.txt", "x")
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: tmpdir, env: ENV.to_h))

      tool.call({ path: "rel.txt" }, invocation_with(session))

      expect(session.read?(File.join(tmpdir, "rel.txt"))).to be(true)
    end
  end

  # A window is what makes a file too large to read whole still reachable.
  # The three facts that matter are the BYTES returned, the COMPLETENESS the
  # read-set records, and that neither moves when no window is asked for.
  describe "reading a window of a file" do
    def invocation_with(session)
      Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session)
    end

    def numbered(count) = (1..count).map { |n| "line #{n}\n" }.join

    def span(from, to) = (from..to).map { |n| "line #{n}\n" }.join

    # The in-band disclosure a SHORT window carries, in grep's register: it
    # names the window and the fact of partialness, never a total the tool
    # would have to read the whole file to know.
    def notice(described)
      "... window only: #{described}; edit_file accepts this file only once " \
        "the windows you have read cover every line of it"
    end

    it "returns only the requested window, and one line saying it is a window" do
      path = write("big.txt", numbered(500))

      result = tool.call(path:, offset: 201, limit: 200)

      expect(result).to eq(Lain::Tool::Result.ok(span(201, 400) + notice("lines 201-400")))
    end

    it "takes an offset alone as 'from here to the end'" do
      path = write("big.txt", numbered(10))

      expect(tool.call(path:, offset: 8))
        .to eq(Lain::Tool::Result.ok(span(8, 10) + notice("lines 8-10")))
    end

    it "takes a limit alone as 'the first n lines'" do
      path = write("big.txt", numbered(10))

      expect(tool.call(path:, limit: 3))
        .to eq(Lain::Tool::Result.ok(span(1, 3) + notice("lines 1-3")))
    end

    it "keeps a final line that has no newline of its own, and separates the notice from it" do
      path = write("ragged.txt", "a\nb\nc")

      expect(tool.call(path:, offset: 2, limit: 2))
        .to eq(Lain::Tool::Result.ok("b\nc\n#{notice("lines 2-3")}"))
    end

    # A COMPLETE window withholds nothing, so a notice on it would be noise --
    # and it must stay byte-identical to the unwindowed read, because the
    # COMPLETE read-set recording and the Whole-routing of `offset: 1` both rest
    # on the full-cover case being indistinguishable from a whole read.
    it "adds no notice when the window reaches both ends of the file" do
      path = write("small.txt", numbered(100))

      expect(tool.call(path:, offset: 1, limit: 100)).to eq(Lain::Tool::Result.ok(numbered(100)))
    end

    it "adds no notice when the limit overshoots the end from line one" do
      path = write("small.txt", numbered(100))

      expect(tool.call(path:, offset: 1, limit: 10_000)).to eq(Lain::Tool::Result.ok(numbered(100)))
    end

    it "says so plainly when the window lands past the end of the file" do
      path = write("small.txt", numbered(10))

      expect(tool.call(path:, offset: 500, limit: 10))
        .to eq(Lain::Tool::Result.ok(notice("no lines at or after line 500")))
    end

    it "records a PARTIAL read when the window leaves lines unseen" do
      path = write("big.txt", numbered(500))
      session = Lain::Session.new

      tool.call({ path:, offset: 201, limit: 200 }, invocation_with(session))

      expect(session.read?(path)).to be(false)
      expect(session.partially_read?(path)).to be(true)
    end

    it "records a partial read when the window starts past the first line, even to EOF" do
      path = write("big.txt", numbered(10))
      session = Lain::Session.new

      tool.call({ path:, offset: 2 }, invocation_with(session))

      expect(session.read?(path)).to be(false)
      expect(session.partially_read?(path)).to be(true)
    end

    # The deadlock this card exists to prevent: without it, a file too
    # big to read unwindowed would be permanently uneditable.
    # The span, the version and the call are what let windows add up and a
    # rewind take a read away, so the tool has to hand over all three.
    it "records the lines a window covered, the file's version and the call that read it" do
      path = write("big.txt", numbered(50))
      journal = []
      session = Lain::Session.new(journal:)

      tool.call({ path:, offset: 11, limit: 10 }, invocation_with(session))
      tool.call({ path:, offset: 41 }, invocation_with(session))

      expect(journal.map { |record| [record.lines, record.tool_use_id] })
        .to eq([[[11, 20], "tu_1"], [[41, nil], "tu_1"]])
      expect(journal.map(&:identity)).to all(eq(Lain::Session::FileIdentity.of(path).to_h.transform_keys(&:to_s)))
    end

    it "records a whole read as every line of the file" do
      path = write("small.txt", numbered(3))
      journal = []

      tool.call({ path: }, invocation_with(Lain::Session.new(journal:)))

      expect(journal.map(&:lines)).to eq([[1, nil]])
    end

    it "counts windows over the same file as a COMPLETE read once they cover it" do
      path = write("big.txt", numbered(50))
      session = Lain::Session.new

      tool.call({ path:, offset: 1, limit: 30 }, invocation_with(session))
      tool.call({ path:, offset: 31, limit: 20 }, invocation_with(session))

      expect(session.read?(path)).to be(true)
    end

    it "tells the model that windows add up" do
      expect(tool.description).to include("windows add up")
    end

    it "records a COMPLETE read when the window covers the whole file" do
      path = write("small.txt", numbered(100))
      session = Lain::Session.new

      tool.call({ path:, offset: 1, limit: 100 }, invocation_with(session))

      expect(session.read?(path)).to be(true)
    end

    it "counts a window whose limit overshoots the end as complete" do
      path = write("small.txt", numbered(100))
      session = Lain::Session.new

      tool.call({ path:, offset: 1, limit: 10_000 }, invocation_with(session))

      expect(session.read?(path)).to be(true)
    end

    it "counts an offset of 1 with no limit as complete" do
      path = write("small.txt", numbered(100))
      session = Lain::Session.new

      tool.call({ path:, offset: 1 }, invocation_with(session))

      expect(session.read?(path)).to be(true)
    end

    it "counts an empty file covered by a window as completely read" do
      path = write("empty.txt", "")
      session = Lain::Session.new

      result = tool.call({ path:, offset: 1, limit: 10 }, invocation_with(session))

      expect(result).to eq(Lain::Tool::Result.ok(""))
      expect(session.read?(path)).to be(true)
    end

    # ... and the same file with NO window, which is a different reader
    # entirely. This had zero coverage: every empty-file example above passes
    # an offset or a limit and so routes to Window, while Whole is the path
    # every other caller in the repo takes. `File.read` WITH A LENGTH answers
    # nil at EOF -- which every zero-length file is -- so a `touch`ed .rb, an
    # empty __init__.py or a .keep raised FrozenError out of the length-read's
    # nil fallback, past #perform's rescue, and reached the model as a nonsense
    # refusal naming a frozen String.
    it "reads an empty file with no window at all" do
      path = write("empty.txt", "")
      session = Lain::Session.new

      result = tool.call({ path: }, invocation_with(session))

      expect(result).to eq(Lain::Tool::Result.ok(""))
      expect(session.read?(path)).to be(true)
    end

    # The same repudiated claim as the example far below, restated for the
    # empty file, and the only one of the four a UTF-8 locale hides -- `capped`
    # returns `+""` tagged UTF-8 by name where `File.read` returns `""` tagged
    # with whatever the locale guessed, so under `LC_ALL=C` this asserted the
    # tool must hand back US-ASCII. What matters about an empty read is that it
    # is an EMPTY String the Timeline can hold, and the tag is the tool's own
    # answer rather than the locale's.
    it "hands an empty file back as an empty UTF-8 String, whatever the locale says" do
      path = write("empty.txt", "")

      result = tool.call(path:)

      expect(result.content).to eq("")
      expect(result.content.encoding).to eq(Encoding::UTF_8)
    end

    # The unwindowed path is the one every other caller in the repo takes,
    # and its bytes are pinned above ("reads a file's full contents").
    it "leaves the unwindowed read complete and byte-identical" do
      path = write("small.txt", numbered(100))
      session = Lain::Session.new

      result = tool.call({ path: }, invocation_with(session))

      expect(result).to eq(Lain::Tool::Result.ok(numbered(100)))
      expect(session.read?(path)).to be(true)
    end

    it "refuses a zero or negative offset as malformed input" do
      path = write("small.txt", numbered(10))

      expect { tool.call(path:, offset: 0) }
        .to raise_error(Lain::Tool::InvalidInput, /Offset must be greater than or equal to 1/)
    end

    it "refuses a zero or negative limit as malformed input" do
      path = write("small.txt", numbered(10))

      expect { tool.call(path:, limit: 0) }
        .to raise_error(Lain::Tool::InvalidInput, /Limit must be greater than or equal to 1/)
    end

    it "records nothing when a windowed read fails" do
      missing = File.join(tmpdir, "nope.txt")
      session = Lain::Session.new

      tool.call({ path: missing, offset: 1, limit: 10 }, invocation_with(session))

      expect(session.read?(missing)).to be(false)
      expect(session.partially_read?(missing)).to be(false)
    end

    it "advertises offset and limit in the schema the model sees" do
      properties = described_class.new.input_schema.fetch("properties")

      expect(properties.keys).to include("offset", "limit")
    end

    # Fix 1: `offset` and `limit` are the only inputs here that reach Ruby's own
    # allocator, and a number past what a JSON integer carries exactly used to
    # arrive as a bare `RangeError: bignum too big to convert into 'long'` --
    # naming neither parameter nor remedy, beside the clean message `offset: 0`
    # already produced.
    describe "a line number too large to mean anything" do
      it "refuses a limit past the exact-JSON-integer ceiling by name" do
        path = write("small.txt", numbered(10))

        expect { tool.call(path:, limit: 10**20) }
          .to raise_error(Lain::Tool::InvalidInput, /Limit must be less than or equal to/)
      end

      it "refuses an oversized offset by name, for the same reason" do
        path = write("small.txt", numbered(10))

        expect { tool.call(path:, offset: 10**20) }
          .to raise_error(Lain::Tool::InvalidInput, /Offset must be less than or equal to/)
      end

      it "publishes both ceilings in the schema the model sees" do
        properties = described_class.new.input_schema.fetch("properties")

        expect(properties.fetch("limit")).to include("maximum")
        expect(properties.fetch("offset")).to include("maximum")
      end

      # The measured half: `lazy.first(n)` RESERVES an Array of n slots before
      # a single line is read (773 MB at n=10^8, measured), so a permitted-but
      # -large limit is an allocation the model chose. `lazy.take(n).force`
      # reserves nothing. Under an address-space cap the difference is a
      # `NoMemoryError`, which is not a StandardError and so escapes
      # Effect::Handler::Live's rescue and propagates past the loop.
      it "reserves no address space in proportion to a large limit" do
        skip "no /proc/self/status here -- the address-space check needs procfs" unless File.exist?("/proc/self/status")
        path = write("small.txt", numbered(10))
        before = vm_size_kb

        tool.call(path:, limit: 50_000_000)

        expect(vm_size_kb - before).to be < 10_000
      end
    end

    # Fix 2: `offset: 1` with no limit IS the whole file, so it must take the
    # whole-file path rather than materialise every line as its own String.
    # Left routed to Window it was strictly worse than the File.read it is
    # equivalent to -- and, once the whole-artifact bound covers the unwindowed
    # read, it would have been a one-keyword bypass of that bound at the highest
    # memory cost of the three spellings.
    describe "an offset of one with no limit" do
      # As many lines as fit under the ceiling, so the whole read is served and
      # a line-by-line walk would still allocate visibly more.
      let(:many) { numbered(1700) }

      it "returns bytes identical to the unwindowed read" do
        path = write("many.txt", many)

        expect(tool.call(path:, offset: 1)).to eq(tool.call(path:))
      end

      it "records the same complete read the unwindowed path records" do
        path = write("many.txt", many)
        session = Lain::Session.new

        tool.call({ path:, offset: 1 }, invocation_with(session))

        expect(session.read?(path)).to be(true)
      end

      it "allocates like a whole read, not like a line-by-line one" do
        path = write("many.txt", many)
        whole = objects_allocated { tool.call(path:) }

        windowed = objects_allocated { tool.call(path:, offset: 1) }

        expect(windowed).to be < whole + 1000
      end
    end
  end

  def vm_size_kb = File.read("/proc/self/status")[/VmSize:\s+(\d+)/, 1].to_i

  # The contract this file's own subject states -- "never a
  # raise" -- run as a table over the shapes that break readers. Once PER
  # READER, because the empty-file defect lived exactly in the gap between
  # them: there was an empty-file example, it passed offset/limit, and the
  # default path had no coverage at all.
  # The version a read is recorded under has to be the version its bytes came
  # from. It is named from the OPEN descriptor and asked again once the bytes
  # are read: a file renamed over the path after the open cannot lend its name
  # to bytes it never held, and a file rewritten in place under the read is of
  # no one version, so that read is not recorded and the result says so.
  describe "a file that changes while it is read", :seam do
    let(:session) { Lain::Session.new }

    def lines_of(word) = (1..10).map { |n| "#{word} #{n}\n" }.join

    def invocation(id) = Lain::Tool::Invocation.new(tool_use_id: id, context: session)

    # Runs `change` the first time the tool opens `path`, between the open and
    # the first byte read -- through the tool's own File.open, not a double.
    def changing_after_open(path, reader, &change)
      armed = true
      allow(File).to receive(:open).and_wrap_original do |original, *args, **options, &opened|
        next original.call(*args, **options, &opened) unless armed && args.first == path && opened

        original.call(*args, **options) do |file|
          armed = false
          allow(file).to receive(reader).and_wrap_original do |read, *sizes, &each|
            change&.call
            change = nil
            read.call(*sizes, &each)
          end
          opened.call(file)
        end
      end
    end

    it "reads the file it opened when another is renamed over the path, and counts it as that version" do
      path = write("notes.rb", lines_of("old"))
      tool.call({ path:, offset: 1, limit: 5 }, invocation("tu_top"))
      changing_after_open(path, :each_line) do
        File.write("#{path}.tmp", lines_of("NEW LINE"))
        File.rename("#{path}.tmp", path)
      end

      bottom = tool.call({ path:, offset: 6 }, invocation("tu_bottom"))

      expect(bottom.content).to include("old 6")
      expect(bottom.content).not_to include("NEW LINE")
      expect(session.read?(path)).to be(true)
    end

    it "records no window read from a file rewritten in place under it, and tells the model so" do
      path = write("notes.rb", lines_of("old"))
      tool.call({ path:, offset: 1, limit: 5 }, invocation("tu_top"))
      changing_after_open(path, :each_line) { File.write(path, lines_of("rewritten, longer")) }

      bottom = tool.call({ path:, offset: 6 }, invocation("tu_bottom"))

      expect(bottom.content).to end_with(Lain::Tools::ReadFile::UNSETTLED)
      expect([session.read?(path), session.partially_read?(path)]).to eq([false, true])
    end

    it "records no whole read of a file rewritten in place under it" do
      path = write("notes.rb", lines_of("old"))
      changing_after_open(path, :read) { File.write(path, lines_of("rewritten, longer")) }

      result = tool.call({ path: }, invocation("tu_whole"))

      expect(result).to have_attributes(is_error: false, content: end_with(Lain::Tools::ReadFile::UNSETTLED))
      expect([session.read?(path), session.partially_read?(path)]).to eq([false, false])
    end
  end

  describe "the tier-1 read contract, over pathological file shapes" do
    def file_of(bytes) = File.join(tmpdir, "shape.bin").tap { |path| File.binwrite(path, bytes) }

    # The half of the contract only a FILESYSTEM can pose, and the reason it is
    # not folded into "a tier-1 read that never raises" below: `Memory::Item`
    # cannot hold non-UTF-8 bytes at all -- `Canonical` refuses them at
    # construction -- so "invalid UTF-8" is a file shape and not a shared one,
    # and a per-host row filter would be exactly the maintenance tax that the
    # deliberately weak assertion -- argued in the shared group's own header in
    # spec/support/shared_examples/tier_one_read_contract.rb -- exists to avoid.
    # These rows live here rather than beside that group because this file is
    # their only host.
    context "when the path itself is the pathology, whichever reader answers" do
      def read_at(path) = tool.call(path:)

      # `[path, should_refuse]`. A device and a fifo have no size to bound and must
      # be refused; a symlink to an ordinary file is an ordinary file and must not
      # be -- that row is what reddens if `File.file?` is ever "tidied" to
      # `File.ftype`, which is lstat-based and answers "link".
      #
      # Invalid UTF-8 refuses (QA round 10). This row read `false` until then, on
      # the reasoning that a tool which does not decode has nothing to object to
      # -- but the bytes it handed back could not become an `Event`, so
      # `Canonical.normalize` killed the whole ask on `Timeline#commit`, naming no
      # file. A read whose result cannot be recorded is a failed read, and saying
      # so here is what keeps it one.
      def path_shapes
        {
          "a file of invalid UTF-8" => [binary_file("\xFF\xFE alpha\n".b), true],
          "a symlink to an ordinary file" => [symlink_to_file, false],
          "a missing path" => [File.join(tmpdir, "absent.txt"), true],
          "a directory" => [tmpdir, true],
          "a character device" => ["/dev/null", true],
          "a fifo" => [fifo, true]
        }
      end

      def binary_file(bytes)
        File.join(tmpdir, "binary.bin").tap { |path| File.binwrite(path, bytes) }
      end

      def symlink_to_file
        target = File.join(tmpdir, "target.txt")
        File.write(target, "through a link\n")
        File.join(tmpdir, "link.txt").tap { |link| File.symlink(target, link) }
      end

      def fifo
        File.join(tmpdir, "pipe").tap { |path| File.mkfifo(path) }
      end

      it "answers every path shape with a Tool::Result and no raise" do
        path_shapes.each do |shape, (path, refuses)|
          result = nil

          expect { result = read_at(path) }.not_to raise_error, shape
          expect(result).to be_a(Lain::Tool::Result), shape
          expect(result.is_error).to be(refuses), shape
        end
      end
    end

    context "when read unwindowed, which is what every other caller in the repo does" do
      def read_ceiling = Lain::Tools::ReadFile::BOUND.limit

      def read_of(bytes) = tool.call(path: file_of(bytes))

      it_behaves_like "a tier-1 read that never raises"
    end

    # `limit` is what routes to Window rather than Whole, and it is deliberately
    # far past any row here so the limit is what is being tested rather than
    # the line count. Every row is one line or a few, so a window's own limit
    # is the longest line it serves.
    context "when read through a window" do
      def read_ceiling = Lain::Tools::ReadFile::LINE_LIMIT

      def read_of(bytes) = tool.call(path: file_of(bytes), offset: 1, limit: 10_000_000)

      it_behaves_like "a tier-1 read that never raises"
    end
  end

  # From QA round 10: a file whose bytes are not valid UTF-8 used to come
  # back as a SUCCESS, and the ask then died several objects later inside
  # the Timeline's commit: the Ruby `Event::Payload#initialize` called
  # `Canonical.normalize`, which refuses a String it cannot pin to UTF-8, and
  # `Lain::Ext::Timeline#commit` refuses the same bytes today. The
  # model learned nothing, the turn never landed, and the message named no
  # file. The refusal moves that verdict to the one place that still knows
  # which path produced the bytes, and it asks exactly the question
  # `Canonical` will ask later so the two cannot disagree.
  describe "refusing a file whose bytes could never become a turn" do
    let(:session) { Lain::Session.new }

    def invocation_with(context) = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context:)

    def binary(bytes) = File.join(tmpdir, "random.bin").tap { |path| File.binwrite(path, bytes) }

    it "refuses a file of invalid UTF-8 with an error Result naming the file" do
      path = binary("\xFF\xFE\x00\x01 alpha\n".b)

      result = tool.call(path:)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include(path).and include("not valid UTF-8")
    end

    # This file's doctrine is that a refusal names somewhere to go, and for
    # bytes that are text to nobody that somewhere is outside read_file.
    it "names an action that is not another read_file call" do
      path = binary("\xFF\xFE\x00\x01 alpha\n".b)

      expect(tool.call(path:).content).to include(*Lain::Tools::ReadFile::NOT_TEXT_NARROWER)
    end

    # The whole point of refusing HERE rather than there: what comes back is
    # committable, so the ask continues instead of being interrupted.
    it "hands back content the Timeline can commit, so the ask survives" do
      path = binary("\xFF\xFE\x00\x01 alpha\n".b)

      result = tool.call(path:)

      expect { Lain::Canonical.normalize(result.content) }.not_to raise_error
    end

    # A refusal carries the verdict and none of the bytes -- the same property
    # {Lain::Tools::ReadFile::Refused} already has for an oversized read.
    it "carries none of the file's bytes" do
      path = binary("\xFF\xFE\x00\x01 alpha\n".b)

      expect(tool.call(path:).content.b).not_to include("alpha")
    end

    it "refuses a window over the same file, not just the whole read" do
      path = binary("\xFF\xFE alpha\n\xFF beta\n".b)

      result = tool.call(path:, offset: 1, limit: 1)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include(path).and include("not valid UTF-8")
    end

    it "records no read, so a refused file teaches the model nothing about it" do
      path = binary("\xFF\xFE\x00\x01 alpha\n".b)

      tool.call({ path: }, invocation_with(session))

      expect(session.read?(path)).to be(false)
    end

    # The refusal above is only useful if it is TRUE. A bare `File.read` tags
    # its result with `Encoding.default_external`, which a C locale makes
    # US-ASCII -- and `Canonical`'s question then refuses an ordinary UTF-8
    # file, so the model would be handed a true-sounding lie about a file it
    # can read. This pins the mechanism the tool controls (the read names its
    # own encoding) rather than the locale, exactly as `file_symbols_spec.rb`
    # pins it for the sibling tools.
    it "still reads an ordinary UTF-8 file when the default external encoding is US-ASCII" do
      path = write("accented.txt", "héllo wörld\n")

      result = under_us_ascii { tool.call(path:) }

      expect(result).to have_attributes(ok?: true, content: "héllo wörld\n")
    end

    # `File.foreach` takes the locale's guess too, so the window reader needs
    # its own row: without it the refusal above would fire on a good file the
    # moment the model passed an offset.
    #
    # A COMPLETE window, and the completeness is the whole point of the shape.
    # {Window#disclosed}'s incomplete branch builds its content by
    # INTERPOLATION -- `"#{terminated(seen.join)}#{notice(seen.size)}"` -- and
    # interpolating a US-ASCII-tagged invalid String into a UTF-8 literal
    # silently re-tags the result UTF-8, so an incomplete window is committable
    # whatever `foreach` was told and this row would pass with the fix reverted.
    # A complete window returns `seen.join` raw and keeps the bad tag, so it is
    # the only shape that can hold the fix honest.
    it "still reads a complete WINDOW of an ordinary UTF-8 file when the default external encoding is US-ASCII" do
      path = write("accented.txt", "héllo\nwörld\nthird\n")

      result = under_us_ascii { tool.call(path:, offset: 1, limit: 3) }

      expect(result).to have_attributes(ok?: true, content: "héllo\nwörld\nthird\n")
    end

    # The predicate duplicates `Canonical`'s question rather than calling it
    # (`normalize` deduplicates the String it returns, which would intern a
    # quarter-megabyte of file contents on every tier-1 read). This row is what
    # keeps the copy honest: whatever the bytes, the result must be
    # committable, and it must be an error exactly when the file is not UTF-8.
    it "answers every byte shape with content Canonical can commit" do
      {
        "plain ASCII" => "alpha\n",
        "valid UTF-8" => "héllo\n",
        "a lone continuation byte" => "\x80".b,
        "a truncated multi-byte character" => "caf\xC3".b,
        "an unassigned lead byte" => "\xFF\xFE\n".b,
        "NUL bytes" => "alpha\x00beta\n",
        "an empty file" => ""
      }.each do |shape, bytes|
        result = tool.call(path: binary(bytes))

        expect { Lain::Canonical.normalize(result.content) }.not_to raise_error, shape
        expect(result.is_error).to be(!bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?), shape
      end
    end

    # {Read#deliver} ships `contents` UNCONVERTED, so the question it has to
    # ask is "are these bytes already committable", not Canonical's wider "could
    # they be converted". Canonical accepts UTF-16 because it converts on the
    # way in; accepting it here would put one encoding on the wire to the model
    # and a different one on the Timeline. No reader produces UTF-16 today, and
    # this row is what keeps it that way LOUDLY rather than by luck. The gate is
    # the same-bytes question, not the same-tag one: ASCII-only content under an
    # ASCII-compatible tag passes, which is what an empty window needs.
    it "refuses contents Canonical could convert but this tool would not have converted" do
      read = Lain::Tools::ReadFile::Read.new(contents: "hello".encode(Encoding::UTF_16LE),
                                             lines: Lain::Session::WHOLE_FILE,
                                             identity: Lain::Session::FileIdentity::ABSENT)

      result = read.deliver(session, File.join(tmpdir, "utf16.txt"), "tu_1")

      expect(result).to have_attributes(is_error: true)
    end

    # `Encoding.default_external=` is process-global, so the restore is an
    # `ensure` rather than an `after` -- a failing example must not leave the
    # rest of this worker's files reading as US-ASCII.
    def under_us_ascii
      previous = Encoding.default_external
      Encoding.default_external = Encoding::US_ASCII
      yield
    ensure
      Encoding.default_external = previous
    end
  end

  # Peak RSS reached by a FORKED child running the block, in kB. VmHWM only
  # rises and is never reset, so a delta taken in this process is meaningless
  # once the worker has peaked higher elsewhere; two children forked from the
  # same parent inherit the same mark, so the difference between them belongs
  # to the block and to nothing before it.
  def peak_rss_in_child(&)
    reader, writer = IO.pipe
    pid = fork { report_peak_rss(reader, writer, &) }
    writer.close
    reported = reader.read
    reader.close
    Process.wait(pid)
    # A child that died says so, LOUDLY. Silence used to read as 0, and two
    # zeroes subtract to a passing assertion -- a guard that measures nothing
    # and stays green is worse than no guard, which is the whole lesson of the
    # VmHWM reading this replaced.
    raise "the child reported no peak RSS: #{reported.inspect}" unless reported.match?(/\A\d+\z/)

    reported.to_i
  end

  # `exit!` in an ENSURE, and both halves are load-bearing. `exit!` rather than
  # `exit` so the child never runs RSpec's at_exit hooks and reports a second
  # suite result over the parent's; `ensure` so a raise inside the block cannot
  # let the child fall back into the runner and go on executing the worker's
  # remaining examples -- which under parallel_rspec is indistinguishable from
  # the OOM-kill shape CLAUDE.md warns about.
  def report_peak_rss(reader, writer)
    reader.close
    yield
    writer.write(File.read("/proc/self/status")[/VmHWM:\s+(\d+)/, 1])
  rescue StandardError => e
    writer.write("failed: #{e.class}: #{e.message}")
  ensure
    writer.close
    exit!(0)
  end

  def objects_allocated
    GC.start
    before = GC.stat(:total_allocated_objects)
    yield
    GC.stat(:total_allocated_objects) - before
  end

  # The whole-artifact bound. A file's contents have no partial form, so an
  # oversized read is REFUSED and told where to go instead (Tool::Bounds'
  # stated boundary) rather than truncated into an answer that reads complete.
  # The three facts that matter are that the bytes are never read, that the
  # refusal carries none of them, and that the window's door stays open.
  describe "refusing a read that is too large to hand back" do
    def invocation_with(session)
      Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session)
    end

    # Sparse: File.size reports the apparent length while the file occupies
    # almost no disk, so an example can offer a size no read should pay for
    # without writing the bytes it is asserting are never read.
    def sparse(name, size)
      path = File.join(tmpdir, name)
      File.open(path, "w") { |file| file.truncate(size) }
      path
    end

    # Real bytes, one line each, so a window over them is a window over
    # something rather than over a hole.
    def filled(name, size)
      line = "#{"x" * 63}\n"
      write(name, line * (size / line.bytesize))
    end

    let(:ceiling) { Lain::Tools::ReadFile::BOUND.limit }

    describe "an unwindowed read of a file over the ceiling" do
      let(:path) { write("doc.md", "#{"d" * 99}\n" * 200) }

      it "returns the lines that fit and says where to continue" do
        result = tool.call(path:)

        shown = result.content.lines.count { _1.start_with?("d") }
        expect(result).to have_attributes(is_error: false)
        expect(result.content.bytesize).to be <= ceiling
        expect(shown).to be_between(100, 163)
        expect(result.content).to end_with("... #{shown} of 200 lines shown; continue with offset: #{shown + 1}")
      end

      it "records the first window as a partial read, so the rest can be read to complete it" do
        session = Lain::Session.new

        tool.call({ path: }, invocation_with(session))

        expect(session.read?(path)).to be(false)
        expect(session.partially_read?(path)).to be(true)
      end

      it "continues from the offset it names until the file is covered" do
        session = Lain::Session.new
        first = tool.call({ path: }, invocation_with(session))
        next_offset = Integer(first.content[/continue with offset: (\d+)\z/, 1])

        tool.call({ path:, offset: next_offset }, invocation_with(session))

        expect(session.read?(path)).to be(true)
      end

      it "counts a final unterminated line toward the total" do
        unterminated = write("tail.txt", "#{"x\n" * 9000}tail")

        expect(tool.call(path: unterminated).content)
          .to end_with("... 8064 of 9001 lines shown; continue with offset: 8065")
      end

      it "counts CRLF lines once each" do
        crlf = write("crlf.txt", "#{"a" * 98}\r\n" * 300)

        expect(tool.call(path: crlf).content).to end_with("... 161 of 300 lines shown; continue with offset: 162")
      end

      it "serves the first window of a file with invalid UTF-8 past it" do
        bad = File.join(tmpdir, "bad.txt")
        File.binwrite(bad, "#{"ok\n" * 8000}\xff\xfe\n")

        result = tool.call(path: bad)

        expect(result).to have_attributes(is_error: false)
        expect(result.content).to end_with("... 5376 of 8001 lines shown; continue with offset: 5377")
      end

      it "stops counting at a fixed byte budget and says the total is more than that" do
        stub_const("Lain::Tools::ReadFile::COUNT_BUDGET", 65_536)
        long = write("long.txt", "#{"d" * 99}\n" * 2000)

        expect(tool.call(path: long).content)
          .to end_with("... 161 of more than 655 lines shown; continue with offset: 162")
      end

      it "still refuses a file whose first line alone is over the line limit" do
        long = sparse("one.json", ceiling + 3)

        expect(tool.call(path: long)).to have_attributes(is_error: true)
      end
    end

    it "refuses an unwindowed read of a file over the ceiling" do
      path = sparse("huge.bin", ceiling + 1)

      result = tool.call(path:)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include(path, (ceiling + 1).to_s, ceiling.to_s)
    end

    it "tells the human a file is over the limit, beside the model's text" do
      path = sparse("huge.bin", ceiling + 1)

      result = tool.call(path:)

      expect(result.human).to eq("read_file refused: over the 16 KB limit")
      expect(result.content).to include(path, (ceiling + 1).to_s)
    end

    it "keeps the size when it reads differently from the limit" do
      path = sparse("huge.bin", ceiling * 2)

      expect(tool.call(path:).human).to eq("read_file refused: 32 KB, over the 16 KB limit")
    end

    it "says only that a window passed the limit, since the walk stops at the first line over it" do
      path = write("service.rb", "#{"x" * 99}\n" * 215)

      expect(tool.call(path:, offset: 1, limit: 215).human).to eq("read_file refused: over 16 KB")
    end

    it "names a window measured whole as a window" do
      path = write("service.rb", "#{"x" * 99}\n" * 164)

      expect(tool.call(path:, offset: 1, limit: 163).human).to eq("read_file refused: over the 16 KB window")
    end

    it "does not pass a measured prefix off as the size when a line is split" do
      path = write("one.json", "#{"y" * (Lain::Tools::ReadFile::LINE_LIMIT + 10)}\n")

      expect(tool.call(path:, offset: 1, limit: 5).human).to eq("read_file refused: over 15.8 KB")
    end

    it "does not pass the bytes read off as the size when the file grew past its stat" do
      expect(described_class.grew_past("a.log", ceiling + 1).deliver(nil, nil, nil).human)
        .to eq("read_file refused: over 16 KB")
    end

    it "refuses the same file read through one window that covers it" do
      path = write("service.rb", "  def call = nil # #{"x" * 40}\n" * (30 * 1024 / 60))

      expect(tool.call(path:, offset: 1, limit: 10_000)).to have_attributes(is_error: true)
    end

    # Windows add up, and that is the only way a file over the ceiling becomes
    # editable: two windows, each under it, that together cover every line.
    it "leaves a file over the ceiling editable through windows that add up" do
      path = filled("over.txt", (ceiling * 2) - 4096)
      session = Lain::Session.new
      half = File.foreach(path).count / 2

      top = tool.call({ path:, offset: 1, limit: half }, invocation_with(session))
      bottom = tool.call({ path:, offset: half + 1 }, invocation_with(session))

      expect([top, bottom]).to all(have_attributes(is_error: false))
      expect(session.read?(path)).to be(true)
    end

    # The one route a file whose line no read can cover still has: it is
    # uneditable through edit_file, so every refusal that meets such a line says
    # so and names an in-place edit through bash, which goes to approval.
    it "names an in-place bash edit in every refusal that meets a line over the ceiling" do
      one_line = sparse("one.json", ceiling + 3)
      lines = (1..200).map { |n| "line #{n}\n" }
      lines[40] = "#{"B" * (ceiling + 1024)}\n"
      blocked = write("blocked.txt", lines.join)

      refusals = [tool.call(path: one_line), tool.call(path: one_line, offset: 1, limit: 5),
                  tool.call(path: blocked, offset: 1, limit: 100), tool.call(path: blocked, offset: 100, limit: 10)]

      expect(refusals).to all(have_attributes(is_error: true))
      expect(refusals.map(&:content)).to all(include("sed -i", "ruby -i", "approval", "edit_file"))
    end

    # The notice a partial window carries is part of what the model is handed,
    # so it counts against the same ceiling as the lines.
    it "counts a partial window's notice inside the ceiling" do
      path = write("hundreds.txt", "#{"w" * 99}\n" * 400)

      nearly = tool.call(path:, offset: 1, limit: 163)
      under = tool.call(path:, offset: 1, limit: 150)

      expect(nearly).to have_attributes(is_error: true)
      expect(nearly.content).to include("ceiling of #{ceiling}")
      expect(under).to have_attributes(is_error: false)
      expect(under.content.bytesize).to be <= ceiling
    end

    it "never advises a limit of about one line" do
      path = write("wide_lines.txt", "#{"w" * 9000}\n" * 3)

      expect(tool.call(path:).content).not_to include("about 1 lines")
    end

    it "tells a refused window that windows add up" do
      path = filled("vast.txt", ceiling * 3)

      expect(tool.call(path:, offset: 1, limit: 10_000).content).to include("windows add up")
    end

    # `offset` and `limit` count LINES, so advising them for a file that
    # is ONE line is advice the model cannot act on -- QA spent a round trip on
    # a 1,200,003-byte one-line JSON being told to window a file that refuses
    # every window in turn. The branch is exactly the one where the advice is
    # wrong: a file whose first line no window can admit.
    describe "a file whose first line alone is over the ceiling" do
      it "sends a one-line file over the ceiling to a byte range instead" do
        path = sparse("one.json", ceiling + 3)

        content = tool.call(path:).content

        expect(content).to include("head -c",
                                   "one line alone is over the #{Lain::Tools::ReadFile::LINE_LIMIT}-byte line limit")
        expect(content).not_to include(Lain::Tools::ReadFile::WINDOWS)
      end

      # The byte range is advice for bash, so it has to fit bash's own ceiling
      # or the model is sent from one refusal straight into another.
      it "sizes the byte range it names to bash's ceiling" do
        path = sparse("one.json", ceiling + 3)

        content = tool.call(path:).content

        expect(content).to include("head -c #{Lain::Tools::Bash::OUTPUT_BOUND.limit} ")
      end

      it "still names the structural tools alongside the byte range" do
        path = sparse("one.json", ceiling + 3)

        content = tool.call(path:).content

        expect(content).to include("file_symbols", "ast_search")
        expect(content).not_to include("code_outline")
      end

      # The boundary is LongLine's own, and it is one byte off the obvious
      # reading of it. Window#read chunks at `LINE_LIMIT + 1` and LongLine
      # refuses any chunk OVER that limit, so a first line of exactly
      # `limit + 1` bytes INCLUDING its newline arrives whole and IS refused --
      # a probe asking "is there a newline within limit + 1 bytes" answers yes
      # for this file and reopens the very loop this closes.
      it "sends a first line of exactly the line limit plus its newline to a byte range too" do
        path = write("edge.json", "#{"x" * Lain::Tools::ReadFile::LINE_LIMIT}\n#{"y" * ceiling}\n")

        content = tool.call(path:).content

        expect(content).to include("head -c")
        expect(content).not_to include(Lain::Tools::ReadFile::WINDOWS)
      end

      it "carries none of the one-line file's bytes into the refusal" do
        path = write("one.json", "SENTINEL" * ((ceiling / 8) + 2))

        expect(tool.call(path:).content).not_to include("SENTINEL")
      end

      it "records nothing on the session for the one-line file it refused" do
        path = sparse("one.json", ceiling + 3)
        session = Lain::Session.new

        tool.call({ path: }, invocation_with(session))

        expect(session.read?(path)).to be(false)
        expect(session.partially_read?(path)).to be(false)
      end
    end

    it "records nothing on the session for a read it refused" do
      path = sparse("huge.bin", ceiling + 1)
      session = Lain::Session.new

      tool.call({ path: }, invocation_with(session))

      expect(session.read?(path)).to be(false)
      expect(session.partially_read?(path)).to be(false)
    end

    it "still reads a file exactly at the ceiling" do
      path = filled("edge.txt", ceiling)

      expect(tool.call(path:)).to have_attributes(is_error: false)
    end

    # A window is not an unbounded escape from the bound: a limit large enough
    # to cover a huge file is a whole-artifact read wearing a window's clothes,
    # so the bytes a window HANDS BACK carry the same ceiling.
    it "refuses a window that hands back more than the ceiling" do
      path = filled("vast.txt", ceiling + 65_536)

      result = tool.call(path:, offset: 1, limit: 10_000_000)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include(path, ceiling.to_s)
    end

    it "names the span it measured, and its true size, when it refuses a window" do
      line = "#{"x" * 63}\n"
      over = (ceiling / line.bytesize) + 1
      path = filled("vast.txt", ceiling + 65_536)

      content = tool.call(path:, offset: 1, limit: 10_000_000).content

      expect(content).to include("lines 1-#{over}", (over * line.bytesize).to_s)
    end

    it "carries none of the refused window's bytes" do
      path = write("vast.txt", "SENTINEL\n" * ((ceiling / 9) + 2))

      expect(tool.call(path:, offset: 1, limit: 10_000_000).content).not_to include("SENTINEL")
    end

    it "records nothing on the session for a window it refused" do
      path = filled("vast.txt", ceiling + 65_536)
      session = Lain::Session.new

      tool.call({ path:, offset: 1, limit: 10_000_000 }, invocation_with(session))

      expect(session.read?(path)).to be(false)
      expect(session.partially_read?(path)).to be(false)
    end

    it "leaves a narrower window of the same file readable" do
      path = filled("vast.txt", ceiling + 65_536)

      expect(tool.call(path:, offset: 1, limit: 100)).to have_attributes(is_error: false)
    end

    # A file with no line separator at all is ONE line, and `File.foreach`
    # hands a line over entire -- so without a byte limit on the read itself a
    # single-line file is materialised before any byte counter can see it, and
    # the failure at scale is a `NoMemoryError`, which is not a StandardError
    # and so escapes Effect::Handler::Live's rescue exactly as the window's own
    # `first(n)` note describes. Measured on a 512 MiB sparse file: 0 kB peak
    # RSS on the whole-read arm, 512 MB on the window arm.
    #
    # The teeth here are BEHAVIOURAL and so cannot decay with process order:
    # the size the refusal names is the size it MEASURED, and a reader that had
    # materialised the line would have had to say the whole 8 MiB to say
    # anything at all.
    it "weighs a separatorless file one chunk at a time, never as one line" do
      path = sparse("oneline.bin", ceiling * 8)

      result = tool.call(path:, offset: 1, limit: 1)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("the first #{Lain::Tools::ReadFile::LINE_LIMIT + 1} bytes")
      expect(result.content).not_to include((ceiling * 8).to_s)
    end

    # The measured half, in a CHILD so the reading is order-independent: VmHWM
    # is a process-lifetime high-water mark that only rises, so a delta taken
    # in this process reads 0 for any call staying under a peak the worker
    # already hit -- and under parallel_rspec a worker has run many files at
    # ~150 MB before reaching here. Two children forked from the same parent
    # inherit the same mark, so the difference between them is the call's own.
    it "costs a chunk of memory, not a file's worth" do
      skip "fork and procfs are what this measures with" unless Process.respond_to?(:fork) &&
                                                                File.exist?("/proc/self/status")
      big = sparse("oneline.bin", 8 * 1024 * 1024)
      small = write("small.txt", "x\n")

      control = peak_rss_in_child { tool.call(path: small, offset: 1, limit: 1) }
      measured = peak_rss_in_child { tool.call(path: big, offset: 1, limit: 1) }

      expect(measured - control).to be < 4096
    end

    # ... and it must not tell such a file's reader to narrow a window, because
    # no offset and no limit reaches inside one line. The subject names a byte
    # prefix of the line, which is the only thing that was measured.
    it "sends a single over-long line somewhere other than a narrower window" do
      path = write("minified.js", "x" * (ceiling + 1024))

      content = tool.call(path:, offset: 1, limit: 1).content

      expect(content).to include("of line 1 of #{path}", "bash")
      expect(content).not_to include("smaller limit")
    end

    # The byte limit that keeps a long line weighable SPLITS it, and
    # `offset`/`limit` count LINES -- so a walk that counts chunks steps over a
    # split boundary and renumbers every line after it. Measured before the
    # fix: `offset: 2, limit: 3` on this file returned is_error=false with
    # 512 KB of line 1's TAIL labelled "lines 2-4". A wrong answer returned as
    # a success is the one outcome the whole-artifact doctrine exists to
    # prevent, so the file refuses whatever the offset.
    describe "a file holding a line over the ceiling" do
      let(:path) do
        write("mixed.txt", "#{"A" * (ceiling + (ceiling / 2))}\nsecond\nthird\nfourth\n")
      end

      where(:window) do
        [
          [{ offset: 2, limit: 3 }],
          [{ offset: 3, limit: 2 }],
          [{ offset: 4, limit: 2 }],
          [{ offset: 2 }]
        ]
      end
      with_them do
        it "refuses that window rather than renumbering past the split" do
          result = tool.call(path:, **window)

          expect(result).to have_attributes(is_error: true)
          expect(result.content).to include("of line 1 of #{path}")
        end
      end

      it "hands back no byte of the over-long line under any offset" do
        expect(tool.call(path:, offset: 2, limit: 3).content).not_to include("AAAA")
      end

      # The rule is "if the walk touches an over-ceiling line, refuse", with no
      # exception for the ONE line past the window that decides completeness --
      # so a short line followed by a huge one is refused too, naming the huge
      # one. That is a real loss and it is the honest simple rule: the
      # alternative is a second notion of which chunks count, and no file is
      # made uneditable by it, because a line over the ceiling can reach no
      # window at all.
      it "refuses even a window whose only oversized line is the one past its end" do
        short = write("head.txt", "first\n#{"A" * (ceiling + 1024)}\n")

        result = tool.call(path: short, offset: 1, limit: 1)

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include("of line 2 of #{short}")
      end

      it "leaves a file of short lines untouched by that rule" do
        band = filled("band.txt", ceiling * 3)

        expect(tool.call(path: band, offset: 1, limit: 100)).to have_attributes(is_error: false)
      end

      # The line number is counted from COMPLETED lines, so it is the file's
      # own numbering rather than the walk's: a separatorless file is one line
      # however far past its end the offset reaches.
      it "names line 1 of a separatorless file whatever offset was asked for" do
        separatorless = sparse("oneline.bin", ceiling * 4)

        expect(tool.call(path: separatorless, offset: 500).content).to include("of line 1 of")
      end

      # The refusal has to name a window that would WORK, and for a long line
      # the model did not ask to see that is not the head of the file by
      # default. A window ending at line M pulls line M+1 as its completeness
      # probe, so the last window a file blocked at line N can serve ends at
      # N-2 -- which is where the arithmetic in these examples comes from, and
      # following it is asserted rather than assumed.
      describe "the narrower action it names" do
        let(:blocked) do
          lines = (1..200).map { |n| "line #{n}\n" }
          lines[40] = "#{"B" * (ceiling + 1024)}\n"
          write("blocked.txt", lines.join)
        end

        it "tells a window that starts before the long line where to stop" do
          content = tool.call(path: blocked, offset: 1, limit: 100).content

          expect(content).to include("stop the window before line 41: offset 1 with limit at most 39")
          expect(tool.call(path: blocked, offset: 1, limit: 39)).to have_attributes(is_error: false)
        end

        it "says the long line is BEFORE a window that starts after it, and names one that works" do
          content = tool.call(path: blocked, offset: 100, limit: 10).content

          expect(content).to include("line 41 is before the window you asked for and cannot be walked past")
          expect(content).to include("offset 1 with limit at most 39")
          expect(tool.call(path: blocked, offset: 1, limit: 39)).to have_attributes(is_error: false)
        end

        it "does not send a window far into the file to a byte range at the head of it" do
          expect(tool.call(path: blocked, offset: 100, limit: 10).content).not_to include("head -c")
        end

        # Nothing before line 1 or 2 can be read, so there the only honest
        # advice really is to leave read_file.
        it "falls back to a byte range when the very first line is the long one" do
          first = write("first.txt", "B" * (ceiling + 1024))

          content = tool.call(path: first, offset: 1, limit: 5).content

          expect(content).to include("head -c")
        end
      end
    end

    # `whole_lines?` answered "was the last chunk split", which is one byte
    # away from "is one line over the ceiling": a line of exactly the chunk
    # limit INCLUDING its newline arrives whole, so the model was told to
    # narrow a window that had nothing to narrow -- offset 1/limit 2 and
    # offset 1/limit 1 returned byte-identical refusals. Any single chunk over
    # the ceiling is now the long-line case, whether or not it ends in one.
    it "never advises narrowing a window that has only one line in it" do
      path = write("exact.txt", "#{"x" * ceiling}\n")

      one = tool.call(path:, offset: 1, limit: 1)
      two = tool.call(path:, offset: 1, limit: 2)

      expect(one.content).to include("of line 1 of #{path}")
      expect(one.content).not_to include("smaller limit")
      expect(two.content).to eq(one.content)
    end

    # `File.size` is 0 for a character device and for a fifo, so the stat
    # that makes the whole-read refusal free waves both through. Measured
    # under `ulimit -v`: `read_file /dev/zero` died with NoMemoryError, which
    # is not a StandardError and so escapes both #perform's rescue and
    # Effect::Handler::Live's -- the identical route closed on the window arm,
    # left open on the arm the memory claim is about.
    it "refuses a character device rather than believing its size" do
      skip "no /dev/zero here" unless File.exist?("/dev/zero")

      result = tool.call(path: "/dev/zero")

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("regular file")
    end

    it "refuses a fifo for the same reason" do
      path = File.join(tmpdir, "pipe")
      File.mkfifo(path)

      expect(tool.call(path:)).to have_attributes(is_error: true, content: /regular file/)
    end

    # ... and the stat is a decision, not a guarantee: an appender writing
    # between the stat and the read handed back 1,309,696 bytes through a
    # 262,144-byte ceiling. Stubbing the stat is the deterministic stand-in
    # for that race -- the read itself must be capped too.
    it "caps the read as well as the stat, so a file that grew is still refused" do
      path = filled("grew.txt", ceiling * 2)
      allow(File).to receive(:size).and_call_original
      allow(File).to receive(:size).with(path).and_return(10)

      result = tool.call(path:)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include(ceiling.to_s)
    end

    # ... and it says only what it measured. Having just learned the stat was
    # wrong, this branch knows a PREFIX and not a total, so it names the prefix
    # rather than a size it cannot check.
    it "names the prefix it measured, not a total it does not know, when a file grew" do
      path = filled("grew.txt", ceiling * 2)
      allow(File).to receive(:size).and_call_original
      allow(File).to receive(:size).with(path).and_return(10)

      content = tool.call(path:).content

      expect(content).to include("the first #{ceiling + 1} bytes of #{path}")
      expect(content).to include(Lain::Tools::ReadFile::WINDOWS)
    end

    # The read NAMES its encoding rather than inheriting the locale's
    # guess, which is why this compares against the file's BYTES and against
    # UTF-8 by name. It used to compare against a bare `File.read`'s encoding,
    # i.e. against `Encoding.default_external` -- a claim that is true under a
    # UTF-8 locale and, under `LC_ALL=C`, pins the very defect the tool now
    # avoids.
    it "hands back the file's bytes tagged UTF-8, whatever the locale says" do
      utf8 = write("utf8.txt", "héllo wörld\n" * 10)

      result = tool.call(path: utf8)

      expect(result.content).to eq(File.binread(utf8).force_encoding(Encoding::UTF_8))
      expect(result.content.encoding).to eq(Encoding::UTF_8)
    end
  end
end
