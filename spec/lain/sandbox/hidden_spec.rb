# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Hidden do
  around do |example|
    Dir.mktmpdir("sandbox-hidden", "/tmp") do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p([File.join(checkout, "lib"), File.join(@home, ".ssh"), File.join(@home, "dev", "other")])
      File.write(File.join(@home, ".ssh", "id_ed25519"), "key\n")
      File.write(File.join(checkout, ".env"), "TOKEN=x\n")
      example.run
    end
  end

  def checkout = File.join(@home, "dev", "app")

  def home_part = Lain::Sandbox::Home.new(root: checkout)

  def binding_part(&binds)
    Class.new do
      include Lain::Sandbox::Part

      define_method(:binds, &binds)
    end.new
  end

  def binds(*words) = binding_part { |_call| words }

  def hidden(*parts, roots: [@home]) = described_class.new(parts:, roots:).hidden

  def covered?(path, entries) = entries.any? { path == _1 || path.start_with?("#{_1}/") }

  it "covers a key under the home and no file in the checkout" do
    entries = hidden(home_part)

    expect(covered?(File.join(@home, ".ssh", "id_ed25519"), entries)).to be(true)
    expect(covered?(File.join(checkout, ".env"), entries)).to be(false)
  end

  it "covers what sits beside the checkout on its parent chain" do
    expect(hidden(home_part)).to contain_exactly(File.join(@home, ".ssh"), File.join(@home, "dev", "other"))
  end

  it "covers a root no part binds under, whole" do
    expect(hidden(roots: [@home])).to eq([@home])
  end

  it "covers no path a later part binds" do
    tools = File.join(@home, ".ssh")

    expect(covered?(tools, hidden(home_part, binding_part { |_call| ["--ro-bind", tools, tools] }))).to be(false)
  end

  it "covers no path a bound link lands on" do
    link = File.join(File.dirname(@home), "link")
    File.symlink(File.join(@home, "dev", "other"), link)

    entries = hidden(binding_part { |_call| ["--bind", link, link] })

    expect(covered?(File.join(@home, "dev", "other", "file"), entries)).to be(false)
  end

  # The judge asks for this on a call, and a bind often sits under a directory of hundreds of thousands of entries.
  it "compares no entry beside the checkout with what is shown" do
    200.times { File.write(File.join(@home, "entry#{_1}"), "") }
    allow(Lain::Landing).to receive(:under?).and_call_original

    expect(hidden(home_part).size).to eq(202)
    expect(Lain::Landing).not_to have_received(:under?)
  end

  it "names an entry once when one root is inside another" do
    inside = File.join(@home, "dev")

    expect(hidden(home_part, roots: [@home, inside]))
      .to contain_exactly(File.join(@home, ".ssh"), File.join(@home, "dev", "other"))
    expect(hidden(home_part, roots: [@home, File.join(@home, ".ssh")]).tally.values).to all(eq(1))
  end

  it "names nothing in a bound directory that holds another bind" do
    File.write(File.join(checkout, "lib", "f"), "")
    lib = File.join(checkout, "lib")

    expect(covered?(File.join(checkout, ".env"), hidden(home_part, binding_part { |_call| ["--bind", lib, lib] })))
      .to be(false)
  end

  it "reads a root spelled with a trailing slash as the directory it names" do
    expect(hidden(home_part, roots: ["#{@home}/"]))
      .to contain_exactly(File.join(@home, ".ssh"), File.join(@home, "dev", "other"))
  end

  it "names nothing in a directory it cannot list, and raises nothing" do
    shut = File.join(@home, "dev")
    File.chmod(0o000, shut)

    expect(hidden(home_part)).to eq([File.join(@home, ".ssh")])
  ensure
    File.chmod(0o755, shut)
  end

  [["--ro-bind", "../other", "/opt"], ["--bind", "/opt", "tmp/other"], ["--tmpfs", "run"],
   ["--tmpfs", "7up"], ["--tmpfs", "-run"], ["--tmpfs", "run7"]].each do |words|
    it "refuses #{words.join(" ")}, whose relative path it cannot place" do
      part = binding_part { |_call| words }

      expect { hidden(part) }.to raise_error(Lain::Error, /#{Regexp.escape(words.join(" "))}/)
      expect { described_class.new(parts: [part], roots: [@home]).hides?(@home) }.to raise_error(Lain::Error)
    end
  end

  %w[--bind-fd --ro-bind-fd].each do |word|
    it "refuses #{word}, since what a descriptor names is unknown" do
      part = binding_part { |_call| ["--perms", "0700", "--dir", "/opt/x", word, "7", "/opt/y"] }

      expect { hidden(part) }.to raise_error(Lain::Error, /#{word}/)
      expect { described_class.new(parts: [part], roots: [@home]).hides?(@home) }.to raise_error(Lain::Error, /#{word}/)
    end
  end

  it "refuses a flag it cannot place, naming the words, where it would once have skipped them" do
    part = binding_part { |_call| ["--frobnicate", "/x"] }

    expect { hidden(part) }.to raise_error(Lain::Error, %r{--frobnicate /x})
    expect { described_class.new(parts: [part], roots: [@home]).view }.to raise_error(Lain::Error, /frobnicate/)
  end

  it "takes a number as no path" do
    expect(hidden(home_part, binding_part { |_call| ["--perms", "0700", "--dir", "/opt/x"] })).not_to be_empty
  end

  describe "#covers?" do
    def covers?(path, *parts, roots: [@home]) = described_class.new(parts:, roots:).covers?(path)

    it "answers as the hidden list does, for a path in each place" do
      lib = File.join(checkout, "lib")
      paths = [File.join(@home, ".ssh"), File.join(@home, ".ssh", "id_ed25519"), File.join(@home, "dev", "other"),
               checkout, File.join(checkout, ".env"), lib, @home, File.dirname(@home)]
      [[home_part], [home_part, binding_part { |_call| ["--bind", lib, lib] }], []].each do |parts|
        entries = hidden(*parts)
        expect(paths.map { covers?(_1, *parts) }).to eq(paths.map { covered?(_1, entries) })
      end
    end

    it "reads a root spelled with a trailing slash as the directory it names" do
      expect(covers?(File.join(@home, ".ssh", "id_ed25519"), roots: ["#{@home}/"])).to be(true)
    end

    # The 2 answers are 2 copies of 1 rule, so a seeded tree of links, shut and shown directories holds them together.
    it "answers as the hidden list does for every path of a seeded tree" do
      random = Random.new(7)
      tree = File.join(@home, "prop")
      nodes = [tree]
      FileUtils.mkdir_p(tree)
      60.times do
        parent = nodes.select { File.directory?(_1) }.sample(random:)
        path = File.join(parent, %w[a b c .env x].sample(random:))
        next if File.exist?(path) || File.symlink?(path)

        random.rand(5).zero? ? File.symlink(nodes.sample(random:), path) : FileUtils.mkdir_p(path)
        nodes << path
      end
      shut = File.join(tree, "shut")
      kept = File.join(shut, "deep", "kept")
      FileUtils.mkdir_p([kept, File.join(shut, "inner")])
      nodes.push(shut, kept, File.join(shut, "inner"))
      shown = [kept, *nodes.select { File.directory?(_1) && !File.symlink?(_1) }.sample(3, random:)]
      part = binding_part { |_call| shown.flat_map { ["--bind", _1, _1] } }
      File.chmod(0o111, shut)
      roots = [@home, tree, *nodes.sample(3, random:)]
      subject = described_class.new(parts: [part], roots:)
      entries = subject.hidden
      paths = nodes.flat_map { [_1, File.join(_1, "leaf")] } + [@home, File.dirname(@home)]
      existing = paths.select { File.exist?(_1) || File.symlink?(_1) }

      expect(existing.size).to be > 40
      expect(existing.map { subject.covers?(_1) }).to eq(existing.map { covered?(_1, entries) })
    ensure
      File.chmod(0o755, shut) if shut
    end

    it "lists no directory to answer" do
      allow(Dir).to receive(:each_child).and_call_original

      expect(covers?(File.join(@home, ".ssh", "id_ed25519"), home_part)).to be(true)
      expect(Dir).not_to have_received(:each_child)
    end

    it "covers nothing in a directory it cannot list" do
      shut = File.join(@home, "dev")
      File.chmod(0o000, shut)

      expect(covers?(File.join(shut, "other"), home_part)).to be(false)
    ensure
      File.chmod(0o755, shut)
    end
  end

  describe "#hides?" do
    let(:other) { File.join(@home, "dev", "other") }

    it "asks no part with a call when quiet, so a part's per-call state is left alone" do
      asked = []
      part = binding_part { |call| (asked << call.none?) && [] }
      call = Lain::CallContext.new(call_id: "c1", tool_use_id: "tu1")

      Lain::CallContext.within(call) { described_class.new(parts: [part], roots: [@home]).hides?(@home, quiet: true) }

      expect(asked).to eq([true])
    end

    it "answers many paths from one view, which asked the parts once" do
      asked = []
      part = binding_part { |_call| (asked << 1) && [] }
      view = described_class.new(parts: [part], roots: [@home]).view(quiet: true)

      expect([@home, File.join(@home, "x"), "/usr"].map { view.hides?(_1) }).to eq([true, true, false])
      expect(asked.size).to eq(1)
    end

    it "gives a view that is frozen" do
      expect(described_class.new(parts: [], roots: [@home]).view).to be_frozen
    end

    it "keeps the call's own grants and checkout when quiet, which only the sockets and stubs are left out of" do
      seen = []
      part = binding_part { |call| (seen << [call.checkout, call.origin]) && [] }
      call = Lain::CallContext.new(call_id: "c1", tool_use_id: "tu1", checkout: :ro)

      Lain::CallContext.within(call) { described_class.new(parts: [part], roots: [@home]).hides?(@home, quiet: true) }

      expect(seen).to eq([[:ro, call.origin]])
    end

    def hides?(path, *parts) = described_class.new(parts:, roots: [@home]).hides?(path)

    it "is false in a bound directory and outside every root" do
      expect([hides?(checkout, home_part), hides?(File.join(checkout, "lib"), home_part), hides?("/usr", home_part)])
        .to eq([false, false, false])
    end

    it "is true beside a bound directory, and for its parents, which are empty inside" do
      expect([File.join(@home, "dev", "other"), File.join(@home, "dev"), @home].map { hides?(_1, home_part) })
        .to all(be(true))
    end

    it "is true under the sandbox's own /dev and /proc" do
      expect(%w[/dev/shm /proc].map { hides?(_1, home_part) }).to eq([true, true])
    end

    where(:word) { [["--bind"], ["--bind-try"], ["--ro-bind"], ["--ro-bind-try"], ["--dev-bind"], ["--dev-bind-try"]] }
    with_them do
      it "takes that word as showing its target" do
        expect(hides?(other, binds(word, other, other))).to be(false)
      end

      it "takes that word as hiding its target when its source lands elsewhere, and the judge's list as showing it" do
        part = binds(word, checkout, other)

        expect([hides?(other, part), hides?("/opt", binds(word, other, "/opt"))]).to eq([true, true])
        expect(covered?(other, hidden(part))).to be(false)
      end
    end

    { "--overlay" => ["/upper", "/work"], "--tmp-overlay" => [], "--ro-overlay" => [] }.each do |word, before|
      it "takes #{word} as showing the directory it is laid over, and nothing it is made of" do
        part = binds(word, *before, other)

        expect([hides?(other, part), hides?(@home, part)]).to eq([false, true])
      end
    end

    where(:word) { [["--tmpfs"], ["--dev"], ["--proc"], ["--mqueue"]] }
    with_them do
      it "takes that word as hiding what it is mounted over" do
        expect(hides?("/opt/over", binds(word, "/opt/over"))).to be(true)
      end
    end

    it "is true beside a bound directory whose name begins like it" do
      expect(hides?("#{checkout}2", home_part)).to be(true)
    end

    it "reads a trailing slash and dots in a target as spelling" do
      ["#{other}/", "#{other}/../other", "#{@home}//dev/./other"].each do |spelled|
        expect(hides?(other, binds("--bind", other, spelled))).to be(false)
      end
    end

    # The link is under a directory the sandbox starts empty, so bwrap makes the target a directory of its own.
    describe "a target spelled through a link" do
      let(:dev) { File.join(@home, "dev") }
      let(:devl) { File.join(@home, "devl").tap { File.symlink(dev, _1) } }

      def hidden_at(*paths, **) = paths.map { |path| hides?(path, *parts_of(**)) }

      def parts_of(words:) = [binds(*words)]

      where(:word) do
        [
          ["--bind"],
          ["--bind-try"],
          ["--ro-bind"],
          ["--ro-bind-try"],
          ["--dev-bind"],
          ["--dev-bind-try"]
        ]
      end
      with_them do
        it "is hidden at both its name and landing" do
          [[word, devl, devl], [word, dev, devl]].each do |words|
            expect(hidden_at(dev, devl, checkout, words:)).to eq([true, true, true])
          end
        end
      end

      { "--overlay" => ["/upper", "/work"], "--tmp-overlay" => [], "--ro-overlay" => [] }.each do |word, before|
        it "is hidden at both for #{word}" do
          expect(hidden_at(dev, devl, words: ["--overlay-src", devl, word, *before, devl])).to eq([true, true])
        end
      end

      it "hides its name too, where the name is then a directory of the host's" do
        words = ["--bind", dev, devl]
        part = binding_part { |_call| words }
        hidden = described_class.new(parts: [part], roots: ["/nowhere"])
        land = Lain::Landing.method(:real)
        allow(Lain::Landing).to receive(:real) { |path| path == "asked" ? devl : land.call(path) }

        expect([hidden.hides?("asked"), hidden.hides?(dev)]).to eq([true, true])
      end

      it "hides what is bound below a link, and not what is bound below its landing after it" do
        cargo = FileUtils.mkdir_p(File.join(@home, "real", "registry")).first
        link = File.join(@home, ".cargo").tap { File.symlink(File.dirname(cargo), _1) }
        below = File.join(link, "registry")

        expect([hides?(cargo, binds("--bind", below, below)),
                hides?(cargo, binds("--bind", link, link, "--bind", below, below)),
                hides?(cargo, binds("--bind", link, link, "--bind", cargo, cargo))]).to eq([true, true, false])
      end

      it "hides the checkout that was replaced by a link" do
        part = home_part
        moved = File.join(@home, "moved")
        File.rename(checkout, moved)
        File.symlink(dev, checkout)

        expect([checkout, dev, File.join(dev, "other"), moved].map { hides?(_1, part) }).to all(be(true))
      end
    end

    it "takes a target as hidden where its source only begins or ends its path" do
      inside = FileUtils.mkdir_p(File.join(other, "in")).first
      like = FileUtils.mkdir_p("#{other}2").first

      expect([hides?(inside, binds("--bind", other, inside)), hides?(like, binds("--bind", other, like)),
              hides?(other, binds("--bind", inside, other))]).to eq([true, true, true])
    end

    it "compares where the path and the root land" do
      link = File.join(@home, "link").tap { File.symlink(other, _1) }
      linked = File.join(@home, "root").tap { File.symlink("/opt", _1) }

      expect(hides?(link, binds("--bind", other, other))).to be(false)
      expect(described_class.new(parts: [], roots: [linked]).hides?("/opt/x")).to be(true)
    end

    it "reads dots in a target not made yet as spelling" do
      part = binds("--tmpfs", "/opt/nope/../over")

      expect(hides?("/opt/over", part)).to be(true)
    end

    it "takes the last word on a path, so a tmpfs over a bind hides it again" do
      lib = File.join(checkout, "lib")

      expect(hides?(lib, home_part, binding_part { |_call| ["--tmpfs", lib] })).to be(true)
      expect(hides?(checkout, home_part, binding_part { |_call| ["--tmpfs", lib] })).to be(false)
    end
  end

  it "asks the parts about the call this fiber is inside" do
    asked = []
    part = binding_part do |call|
      asked << call
      []
    end
    call = Lain::CallContext::NONE.with(checkout: :ro)

    Lain::CallContext.within(call) { hidden(part) }

    expect(asked).to eq([call])
  end

  it "is not on, since the sandbox masks nothing a command prints" do
    expect(described_class.new(parts: [], roots: [@home])).not_to be_on
  end
end
