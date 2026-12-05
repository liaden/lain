# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Caches::CargoSeed do
  let(:registry) { "index.crates.io-1949cf8c6b5b557f" }
  let(:seed) { described_class.new(root: @root, home: @cargo) }

  around do |example|
    Dir.mktmpdir("cargo-seed") do |dir|
      base = File.realpath(dir)
      @root, @cargo, @dest = %w[app cargo private].map { File.join(base, _1) }
      FileUtils.mkdir_p([@root, @cargo, @dest])
      %w[serde-1.0.2 unlocked-0.3.0].each { crate(_1) }
      lock(%w[serde 1.0.2])
      example.run
    end
  end

  def put(path, text) = path.tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, text) }

  def host(*) = File.join(@cargo, *)

  def crate(full, reg = registry)
    name = full.sub(/-\d.*/, "")
    put(host("registry/cache", reg, "#{full}.crate"), "packed #{full}")
    put(host("registry/src", reg, full, "src", "lib.rs"), "// #{full}")
    put(host("registry/index", reg, ".cache", name[0, 2], name[2, 2], name), "index of #{name}")
    put(host("registry/index", reg, "config.json"), "{}")
  end

  def package(name, version, source = "registry+https://github.com/rust-lang/crates.io-index")
    checksum = Digest::SHA256.hexdigest("packed #{name}-#{version}")
    "[[package]]\nname = #{name.inspect}\nversion = #{version.inspect}\nsource = \"#{source}\"\n" \
      "checksum = \"#{checksum}\"\n"
  end

  def write(text) = File.write(File.join(@root, "Cargo.lock"), text)

  def lock(*rows) = write("version = 4\n#{rows.map { package(*_1) }.join}")

  def filled
    described_class.new(root: @root, home: @cargo).fill(@dest)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: @dest).reject { File.directory?(File.join(@dest, _1)) }
  end

  def stamp = described_class.new(root: @root, home: @cargo).stamp

  it "copies the crate and index entry of each crate the lock names, and no unpacked source" do
    expect(filled).to contain_exactly("cache/#{registry}/serde-1.0.2.crate", "index/#{registry}/.cache/se/rd/serde",
                                      "index/#{registry}/config.json")
  end

  it "finds the index entry of a name of 1, 2 and 3 letters, whatever its case" do
    %w[1/a 2/ab 3/a/abc].each { put(host("registry/index", registry, ".cache", _1), "index") }
    lock(%w[a 1.0.0], %w[Ab 1.0.0], %w[abc 1.0.0])

    expect(filled.grep(/\.cache/).map { _1[%r{\.cache/(.*)}, 1] }).to contain_exactly("1/a", "2/ab", "3/a/abc")
  end

  it "copies no credentials, config or other file of the home" do
    %w[credentials credentials.toml config config.toml binstall.toml .crates.toml registry/credentials.toml
       git/db/private/config].each { put(host(_1), "token") }
    put(host("registry/index", registry, ".cargo-auth"), "token")

    expect(filled.size).to eq(3)
  end

  it "copies nothing of a second registry" do
    crate("serde-1.0.2", "corp.example-0123456789abcdef")

    expect(filled.grep(/corp/)).to eq([])
  end

  it "copies nothing of a git dependency" do
    lock(["serde", "1.0.2", "git+https://example.invalid/serde"])

    expect(filled.grep(/serde/)).to eq([])
  end

  it "copies no crate whose bytes are not the lock's, since cargo checks none it finds in its cache" do
    File.write(host("registry/cache", registry, "serde-1.0.2.crate"), "x", mode: "a")

    expect(filled.grep(/crate\z/)).to eq([])
  end

  it "copies no crate the lock has no checksum for" do
    write(package("serde", "1.0.2").sub(/^checksum.*\n/, ""))

    expect(filled.grep(/crate\z/)).to eq([])
  end

  it "copies no directory in place of a crate, an index entry or the config" do
    [["cache/#{registry}/serde-1.0.2.crate"], ["index/#{registry}/.cache/se/rd/serde"],
     ["index/#{registry}/config.json"]].flatten.each do |path|
      FileUtils.rm_rf(host("registry", path))
      put(host("registry", path, "credentials.toml"), "token")
    end

    expect(filled).to eq([])
  end

  it "follows no link out of the cache, at the file or a directory on the way" do
    secret = put(File.join(@root, "..", "secret", "serde-1.0.2.crate"), "packed serde-1.0.2")
    File.delete(host("registry/cache", registry, "serde-1.0.2.crate"))
    File.symlink(secret, host("registry/cache", registry, "serde-1.0.2.crate"))
    FileUtils.rm_rf(host("registry/index"))
    File.symlink(File.dirname(secret), host("registry/index"))

    expect(filled).to eq([])
  end

  it "copies no hard link, which can be to a file outside the cache" do
    path = host("registry/cache", registry, "serde-1.0.2.crate")
    File.delete(path)
    File.link(put(File.join(@root, "secret"), "packed serde-1.0.2"), path)

    expect(filled.grep(/crate\z/)).to eq([])
  end

  it "passes over a FIFO, which would hang the launch" do
    path = host("registry/cache", registry, "serde-1.0.2.crate")
    File.delete(path)
    File.mkfifo(path)

    expect(filled.grep(/crate\z/)).to eq([])
  end

  it "passes over a FIFO in place of an index entry or config.json" do
    [host("registry/index", registry, ".cache/se/rd/serde"),
     host("registry/index", registry, "config.json")].each do |path|
      File.delete(path)
      File.mkfifo(path)
    end

    expect(filled).to eq(["cache/#{registry}/serde-1.0.2.crate"])
  end

  it "reads no path out of a name or a version" do
    put(host("registry", "secret-1.0.0.crate"), "packed ../../secret-1.0.0")
    FileUtils.mkdir_p(host("registry/cache", registry, "serde-1.0.2"))
    put(host("registry", "secret.crate"), "packed serde-1.0.2/../../../secret")
    lock(["../../secret", "1.0.0"], ["serde", "1.0.2/../../../secret"])

    expect(filled.grep(/secret/)).to eq([])
  end

  it "takes no date for a version" do
    put(host("registry/cache", registry, "serde-1979-05-27.crate"), "x")
    write("[[package]]\nname = \"serde\"\nversion = 1979-05-27\n" \
          "source = \"registry+https://github.com/rust-lang/crates.io-index\"\n")

    expect(filled.grep(/serde/)).to eq([])
  end

  it "passes over a name the disk cannot hold" do
    long = "a" * 64
    lock([long, "1.0.0-#{"b" * 58}"])
    stub_const("#{described_class}::LONGEST", 1 << 16)
    lock(["a" * 300, "1.0.0"])

    expect(filled).to contain_exactly("index/#{registry}/config.json")
  end

  it "keeps a file's mode and time and writes nothing to the host's cache" do
    crate = host("registry/cache", registry, "serde-1.0.2.crate")
    File.chmod(0o640, crate)
    File.utime(1, 1_000_000, crate)
    entries = -> { Dir.glob("**/*", base: @cargo).map { [_1, File.lstat(host(_1)).mtime, File.lstat(host(_1)).mode] } }
    expect { filled }.not_to(change(&entries))

    copy = File.stat(File.join(@dest, "cache", registry, "serde-1.0.2.crate"))
    expect([copy.mode & 0o777, copy.mtime.to_i]).to eq([0o640, 1_000_000])
  end

  describe "#stamp" do
    it "changes with the lock" do
      expect { lock(%w[serde 1.0.3]) }.to(change { stamp })
    end

    it "is nil with no lock, a lock that does not parse, or one that is a link" do
      write("<<<<<<< HEAD\n")
      expect(stamp).to be_nil
      File.delete(File.join(@root, "Cargo.lock"))
      expect(stamp).to be_nil
      File.symlink(put(File.join(@cargo, "other.lock"), "version = 4\n"), File.join(@root, "Cargo.lock"))
      expect(stamp).to be_nil
    end

    it "takes an empty lock as one that names nothing" do
      write("")

      expect([stamp, filled.grep(/serde/)]).to match([String, []])
    end

    it "says why a lock that is there seeds nothing, and says nothing where there is none" do
      write("<<<<<<< HEAD\n")
      noted = described_class.new(root: @root, home: @cargo).tap(&:stamp)
      File.delete(File.join(@root, "Cargo.lock"))
      silent = described_class.new(root: @root, home: @cargo).tap(&:stamp)

      expect([noted.note, silent.note]).to match([/Cargo\.lock.*not seeded/, nil])
    end

    it "says why a lock that is no lock seeds nothing, and why a link, which may lead nowhere, does" do
      write("package = 3\n")
      odd = described_class.new(root: @root, home: @cargo).tap(&:stamp)
      File.delete(File.join(@root, "Cargo.lock"))
      File.symlink("nowhere", File.join(@root, "Cargo.lock"))
      link = described_class.new(root: @root, home: @cargo).tap(&:stamp)

      expect([odd.note, link.note]).to all(include("Cargo.lock is not seeded"))
    end

    it "says a lock that is no lock holds what it should not, without a raise" do
      ["package = [1]\n", "package = 3\n", "[[package]]\nname = 1\n"].each do |text|
        write(text)
        expect(described_class.new(root: @root, home: @cargo).tap(&:stamp).note).to include("not what it should")
      end
    end

    it "says why for whatever reading one raises" do
      allow(Lain::Ext::Toml).to receive(:parse).and_raise(TypeError, "odd")
      noted = described_class.new(root: @root, home: @cargo)

      expect([noted.stamp, noted.note]).to match([nil, /not seeded/])
    end

    it "says a lock that is not valid UTF-8 is no text file" do
      File.binwrite(File.join(@root, "Cargo.lock"), "version = 4\n# \xFF\xFE\n")
      odd = described_class.new(root: @root, home: @cargo).tap(&:stamp)

      expect(odd.note).to include("not a text file")
    end

    it "is nil for a lock that is a FIFO" do
      File.delete(File.join(@root, "Cargo.lock"))
      File.mkfifo(File.join(@root, "Cargo.lock"))

      expect(stamp).to be_nil
    end

    [["a number for a name", "[[package]]\nname = 1\nversion = \"1.0.0\"\n"],
     ["no version", "[[package]]\nname = \"a\"\n"],
     ["a package that is no table", "package = [1]\n"],
     ["packages that are no list", "package = 3\n"],
     ["a name of 65 letters", "[[package]]\nname = \"#{"a" * 65}\"\nversion = \"1.0.0\"\n"],
     ["a version of 65 letters", "[[package]]\nname = \"a\"\nversion = \"1.0.0-#{"a" * 59}\"\n"],
     ["bytes that are no text", "a = \"\xFF\"\n".b],
     ["deep nesting", "x = #{"[" * 20_000}#{"]" * 20_000}\n"]].each do |label, text|
      it "is nil for a lock with #{label}" do
        File.binwrite(File.join(@root, "Cargo.lock"), text)

        expect(stamp).to be_nil
      end
    end

    it "takes 10,000 packages and 64 letters, and not 1 package more" do
      name = "a" * 64
      lock(*([[name, "1.0.0-#{"b" * 58}"]] * 10_000))
      expect(stamp).to be_a(String)
      lock(*([%w[a 1.0.0]] * 10_001))
      expect(stamp).to be_nil
    end

    it "takes 4 MB, and not 1 byte more" do
      most = 4 << 20
      write("##{"x" * (most - 1)}")
      expect(stamp).to be_a(String)
      write("##{"x" * most}")
      expect(stamp).to be_nil
    end
  end
end
