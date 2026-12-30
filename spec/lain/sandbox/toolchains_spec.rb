# frozen_string_literal: true

require "open3"
require "pathname"
require "rbconfig"
require "timeout"

RSpec.describe Lain::Sandbox::Toolchains do
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:cargo) { File.join(@home, ".cargo") }
  let(:rustup) { File.join(@home, ".rustup") }
  let(:installs) { File.join(@home, ".local", "share", "mise", "installs") }
  let(:host) { { "HOME" => @home, "PATH" => [File.join(cargo, "bin"), "/usr/bin", "/bin"].join(":") } }
  let(:call) { Data.define(:checkout).new(checkout: :rw) }
  let(:ruby) { File.realpath(RbConfig::CONFIG.fetch("prefix")) }
  let(:stable) { "stable-x86_64-unknown-linux-gnu" }

  around do |example|
    Dir.mktmpdir("toolchains") do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p(checkout)
      program(".cargo", "bin", "cargo")
      install(stable, "stable-2026-01-01-x86_64-unknown-linux-gnu")
      put(".rustup/settings.toml", <<~TOML)
        default_host_triple = "x86_64-unknown-linux-gnu"
        default_toolchain = "#{stable}"
      TOML
      example.run
    end
  end

  # A part binds the host's linuxbrew wherever it is, so what these examples bind would depend on the box. The
  # seams run the host's real toolchains, and linuxbrew may be where they are.
  before do |example|
    unless example.metadata[:seam] || example.metadata[:host_prefix]
      stub_const("#{described_class}::LINUXBREW", File.join(@home, "linuxbrew", ".linuxbrew"))
    end
  end

  def put(path, text) = File.join(@home, path).tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, text) }

  def program(*path) = put(File.join(*path), "#!/bin/sh\necho ran\n").tap { File.chmod(0o755, _1) }

  def install(*names) = names.each { FileUtils.mkdir_p(File.join(rustup, "toolchains", _1)) }

  def pin(name, text) = File.write(File.join(checkout, name), text)

  def discover(env = host) = described_class.discover(env:, root: checkout)

  def sources(words) = BwrapArgv.decode(words).select { _1.kind == :readonly }.map(&:source)

  def masked(env = host)
    BwrapArgv.targets(discover(env).binds(call), "--tmpfs")
  end

  def bound(env = host) = sources(discover(env).binds(call))

  def refusal(env = host)
    discover(env) && nil
  rescue described_class::Refused => e
    e.message
  end

  def node(version = "22.6.0") = program(".local", "share", "mise", "installs", "node", version, "bin", "node")

  def toolchain(env = host) = discover(env).env(call)["RUSTUP_TOOLCHAIN"]

  def path(env = host) = discover(env).env(call).fetch("PATH").split(":")

  describe "what it binds" do
    it "binds each dir read-only at its real path" do
      words = discover.binds(call).each_slice(3).to_a

      expect(words).to all(match(["--ro-bind-try", start_with("/"), start_with("/")]))
      expect(words.map { _1[1] }).to eq(words.map { File.realpath(_1[2]) })
    end

    it "binds cargo's bin and the one active rustup toolchain, never either home" do
      expect(bound).to include(File.join(cargo, "bin"), File.join(rustup, "toolchains", stable))
      expect(bound.grep(/\A#{Regexp.escape(rustup)}/).size).to eq(1)
      expect(bound).not_to include(cargo, rustup)
    end

    it "binds the ruby that runs lain where the sandbox would hide it" do
      hidden = Lain::Sandbox::Argv::TMPFS_ROOTS.any? { Lain::Landing.under?(ruby, _1) }

      expect(bound.include?(ruby)).to be(hidden)
    end

    it "binds pre-commit's uv tool dir through the link on PATH" do
      tool = File.dirname(program(".local", "share", "uv", "tools", "pre-commit", "bin", "pre-commit"), 2)
      local = File.join(@home, ".local", "bin")
      FileUtils.mkdir_p(local)
      File.symlink(File.join(tool, "bin", "pre-commit"), File.join(local, "pre-commit"))
      env = host.merge("PATH" => "#{local}:#{host["PATH"]}")

      expect(bound(env)).to include(tool)
      expect(path(env).last).to eq(File.join(tool, "bin"))
      expect(path(env)).not_to include(local)
    end

    it "binds nothing of a rust the host has not got" do
      FileUtils.rm_rf([cargo, rustup])

      expect(bound - [ruby]).to eq([])
      expect(discover.env(call)).not_to include("RUSTUP_TOOLCHAIN")
    end

    it "reads the homes the host env moves, and names them inside" do
      moved = File.join(@home, "moved")
      FileUtils.mkdir_p(moved)
      FileUtils.mv([cargo, rustup], moved)
      env = host.merge("CARGO_HOME" => "#{moved}/.cargo", "RUSTUP_HOME" => "#{moved}/.rustup",
                       "PATH" => "#{moved}/.cargo/bin")

      expect(bound(env)).to include("#{moved}/.cargo/bin", "#{moved}/.rustup/toolchains/#{stable}")
      expect(discover(env).env(call)).to include(env.slice("CARGO_HOME", "RUSTUP_HOME"))
    end

    it "refuses a bind that would show a home whole" do
      FileUtils.rm_rf(File.join(cargo, "bin"))
      File.symlink(@home, File.join(cargo, "bin"))
      program("cargo")

      expect { discover }.to raise_error(described_class::Refused, /#{@home} holds more than a toolchain/)
    end

    it "does not bind a cargo bin that PATH does not run cargo from" do
      other = File.dirname(program("other", "cargo"))

      expect(bound(host.merge("PATH" => other))).not_to include(File.join(cargo, "bin"))
    end

    it "binds nothing the sandbox shows already" do
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])
      outside = File.join(File.dirname(@home), "outside")
      FileUtils.mkdir_p(File.join(outside, "installs", "node", "22.6.0"))
      pin(".tool-versions", "node 22.6.0\n")

      expect(bound(host.merge("MISE_DATA_DIR" => outside))).to include(File.join(cargo, "bin"))
      expect(bound(host.merge("MISE_DATA_DIR" => outside))).not_to include(start_with(outside))
    end

    it "binds linuxbrew's own tree, with its var and etc masked" do
      brew = File.join(@home, "linuxbrew", ".linuxbrew")
      FileUtils.mkdir_p(%w[bin var etc].map { File.join(brew, _1) })
      stub_const("#{described_class}::LINUXBREW", brew)

      expect(bound).to include(brew)
      expect(masked).to contain_exactly(File.join(brew, "var"), File.join(brew, "etc"))
    end

    it "keeps linuxbrew's bin on PATH" do
      brew = File.join(@home, "linuxbrew", ".linuxbrew")
      FileUtils.mkdir_p(File.join(brew, "bin"))
      stub_const("#{described_class}::LINUXBREW", brew)

      expect(path(host.merge("PATH" => "#{brew}/bin"))).to include(File.join(brew, "bin"))
    end

    it "names the real home that linuxbrew is in", :host_prefix do
      expect(described_class::LINUXBREW).to eq("/home/linuxbrew/.linuxbrew")
    end

    it "keeps pre-commit's dir hidden where PATH runs another pre-commit" do
      program(".local", "share", "uv", "tools", "pre-commit", "bin", "pre-commit")
      other = File.dirname(program("other", "pre-commit"))

      expect(bound(host.merge("PATH" => other)).grep(/pre-commit/)).to be_empty
    end

    it "reads each dir the host env moves" do
      moved = File.join(@home, "moved")
      node = File.dirname(program("moved", "mise", "installs", "node", "22.6.0", "bin", "node"), 2)
      uv = File.dirname(program("moved", "uv", "tools", "pre-commit", "bin", "pre-commit"), 2)
      pin(".tool-versions", "node 22.6.0\n")
      path = { "PATH" => File.join(uv, "bin") }

      expect(bound(host.merge(path, "XDG_DATA_HOME" => moved))).to include(node, uv)
      expect(bound(host.merge(path, "MISE_DATA_DIR" => "#{moved}/mise", "UV_TOOL_DIR" => "#{moved}/uv/tools")))
        .to include(node, uv)
    end

    it "answers a home spelled through a link as where it lands" do
      link = File.join(File.dirname(@home), "link")
      File.symlink(@home, link)
      env = { "HOME" => link, "PATH" => "#{link}/.cargo/bin", "CARGO_HOME" => "#{link}/.cargo",
              "RUSTUP_HOME" => "#{link}/.rustup" }
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])

      expect(bound(env)).to include(File.join(cargo, "bin"), File.join(rustup, "toolchains", stable))
      expect(discover(env).env(call)).to include("CARGO_HOME" => cargo, "RUSTUP_HOME" => rustup)
    end

    it "looks under the home it is given before the env's" do
      toolchains = described_class.discover(env: host.merge("HOME" => "/nonexistent"), root: checkout, home: @home)

      expect(sources(toolchains.binds(call))).to include(File.join(cargo, "bin"))
    end
  end

  describe "what it refuses to bind" do
    { "~/.local/share" => ".local/share", "~/.local/bin" => ".local/bin", "~/.config" => ".config",
      "a dir in ~/.ssh" => ".ssh/tools", "the rustup home" => ".rustup",
      "the mise installs" => ".local/share/mise/installs",
      "the uv tools" => ".local/share/uv/tools" }.each do |label, dir|
      it "refuses #{label} as cargo's bin" do
        FileUtils.rm_rf(File.join(cargo, "bin"))
        program(dir, "cargo")
        File.symlink(File.join(@home, dir), File.join(cargo, "bin"))

        expect(refusal).to include("holds more than a toolchain")
      end
    end

    it "refuses a dir under a private one that is itself a link" do
      program("dots", "config", "tool", "cargo")
      FileUtils.rm_rf(File.join(cargo, "bin"))
      File.symlink(File.join(@home, "dots", "config"), File.join(@home, ".config"))
      File.symlink(File.join(@home, ".config", "tool"), File.join(cargo, "bin"))

      expect(refusal).to include("holds more than a toolchain")
    end

    # Each source the host env can move, at a dir the sandbox can write.
    def moved(into)
      FileUtils.mkdir_p(File.join(into, "toolchains", stable))
      FileUtils.mkdir_p(File.join(into, "installs", "node", "22.6.0", "bin"))
      programs = %w[bin/cargo mise/installs/node/22.6.0/bin/node pre-commit/bin/pre-commit
                    uv/tools/pre-commit/bin/pre-commit].map { File.join(into, _1) }
      programs.each { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, "") && File.chmod(0o755, _1) }
      pin(".tool-versions", "node 22.6.0\n")
      node
      { "CARGO_HOME" => { "CARGO_HOME" => into, "PATH" => "#{into}/bin" },
        "RUSTUP_HOME" => { "RUSTUP_HOME" => into, "RUSTUP_TOOLCHAIN" => stable },
        "MISE_DATA_DIR" => { "MISE_DATA_DIR" => into },
        "UV_TOOL_DIR" => { "UV_TOOL_DIR" => into, "PATH" => "#{into}/pre-commit/bin" },
        "XDG_DATA_HOME" => { "XDG_DATA_HOME" => into } }
    end

    where(:name) { [["CARGO_HOME"], ["RUSTUP_HOME"], ["MISE_DATA_DIR"], ["UV_TOOL_DIR"], ["XDG_DATA_HOME"]] }
    with_them do
      it "refuses what that entry puts in the checkout, in TMPDIR, or behind a link in either" do
        tmpdir = File.join(@home, "scratch")
        inside = [checkout, tmpdir].map { File.join(_1, "moved") }
        FileUtils.mkdir_p(elsewhere = File.join(@home, "elsewhere"))
        links = [checkout, tmpdir].map { File.join(_1, "link") }
        FileUtils.mkdir_p(tmpdir) && links.each { File.symlink(elsewhere, _1) }

        refusals = (inside + links).map { refusal(host.merge(moved(_1).fetch(name), "TMPDIR" => tmpdir)) }
        expect(refusals).to all(include("a sandboxed command can write"))
        expect(refusal(host.merge(moved(elsewhere).fetch(name), "TMPDIR" => tmpdir))).to be_nil
      end
    end

    it "refuses the ruby prefix at, under or above the checkout, and leaves one elsewhere" do
      allow(RbConfig::CONFIG).to receive(:fetch).and_call_original
      at = lambda do |dir|
        FileUtils.mkdir_p(dir)
        allow(RbConfig::CONFIG).to receive(:fetch).with("prefix").and_return(dir)
        refusal
      end

      expect([checkout, File.join(checkout, "ruby"), File.dirname(checkout)].map(&at)).to all(be_a(String))
      expect(at.call(File.join(@home, "rubies", "4"))).to be_nil
    end

    it "refuses a source in the checkout even where the sandbox would not hide it" do
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])
      outside = File.join(File.dirname(@home), "srv")
      FileUtils.mkdir_p(File.join(outside, "rust", "toolchains", stable))
      env = host.merge("RUSTUP_HOME" => "#{outside}/rust", "RUSTUP_TOOLCHAIN" => stable)

      expect { described_class.discover(env:, root: outside) }.to raise_error(described_class::Refused)
    end

    describe "a dir the rule is given through a link" do
      let(:link) { File.join(@home, "link") }
      let(:elsewhere) { File.join(@home, "elsewhere").tap { FileUtils.mkdir_p(_1) } }

      def guard(root: checkout, tmpdir: nil, held: []) = described_class::Guard.new(home: @home, root:, tmpdir:, held:)

      it "refuses what lies where a linked root lands, and a source that climbs out through its link" do
        File.symlink(checkout, link)
        inside = File.join(checkout, "inside").tap { FileUtils.mkdir_p(_1) }
        elsewhere

        [inside, File.join(link, "..", "..", "elsewhere")].each do |source|
          expect { guard(root: link).admit(source) }.to raise_error(described_class::Refused, /can write/)
        end
      end

      it "refuses what lies where a linked TMPDIR lands, and a source that climbs out through its link" do
        File.symlink(File.join(elsewhere, "tmp").tap { FileUtils.mkdir_p(File.join(_1, "inside")) }, link)

        [File.join(elsewhere, "tmp", "inside"), File.join(link, "..", "tmp2")].each do |source|
          FileUtils.mkdir_p(File.join(elsewhere, "tmp2"))
          expect { guard(tmpdir: link).admit(source) }.to raise_error(described_class::Refused, /can write/)
        end
      end

      it "refuses what holds where a held dir lands" do
        File.symlink(File.join(elsewhere, "cargo").tap { FileUtils.mkdir_p(_1) }, link)

        expect { guard(held: [link]).admit(elsewhere) }.to raise_error(described_class::Refused, /holds more/)
      end

      it "refuses what holds where a private dir lands" do
        File.symlink(File.join(elsewhere, "config").tap { FileUtils.mkdir_p(_1) }, File.join(@home, ".config"))

        expect { guard.admit(elsewhere) }.to raise_error(described_class::Refused, /holds more/)
      end
    end

    %w[CARGO_HOME RUSTUP_HOME UV_TOOL_DIR MISE_DATA_DIR XDG_DATA_HOME].product(%w[tools ./tools ~/tools])
                                                                      .each do |name, value|
      it "refuses #{name} as the relative #{value}, by name" do
        expect(refusal(host.merge(name => value))).to include("#{name} is #{value}", "not an absolute path")
      end
    end

    it "offers the rule to another part, which asks it of a dir before binding it" do
      guard = described_class::Guard.new(home: @home, root: checkout, tmpdir: nil)
      cache = File.join(@home, ".cache", "lain").tap { FileUtils.mkdir_p(_1) }

      expect(guard.admit(cache)).to eq(cache)
      [checkout, File.join(checkout, "x"), @home, "/dev/shm"].each do |dir|
        expect { guard.admit(dir) }.to raise_error(described_class::Refused)
      end
    end
  end

  describe "a bound dir's private children" do
    def cluster(*path)
      File.join(installs, "postgres", "18.4", *path).tap do |data|
        FileUtils.mkdir_p(data)
        File.write(File.join(data, "PG_VERSION"), "18\n")
      end
    end

    before do
      program(".local", "share", "mise", "installs", "postgres", "18.4", "bin", "postgres")
      pin(".tool-versions", "postgres 18.4\n")
    end

    it "masks a cluster, and a dir only its owner can read, at depth 1 and 2" do
      dirs = [cluster("data"), cluster("var", "db"), File.join(installs, "postgres", "18.4", "own"),
              File.join(installs, "postgres", "18.4", "share", "own")]
      dirs.each { FileUtils.mkdir_p(_1) }
      dirs.last(2).each { File.chmod(0o700, _1) }

      expect(masked).to match_array(dirs)
    end

    it "shows what a group or others can read, and what lies deeper" do
      install = File.join(installs, "postgres", "18.4")
      { "group" => 0o750, "others" => 0o705, "a/b/deep" => 0o700 }.each do |dir, mode|
        FileUtils.mkdir_p(File.join(install, dir))
        File.chmod(mode, File.join(install, dir))
      end
      { "group.conf" => 0o640, "others.conf" => 0o604 }.each do |file, mode|
        File.write(File.join(install, file), "")
        File.chmod(mode, File.join(install, file))
      end

      expect([refusal, masked]).to eq([nil, []])
    end

    it "does not refuse for a private file that a mask covers" do
      File.chmod(0o600, File.join(cluster("data"), "PG_VERSION"))

      expect([refusal, masked]).to eq([nil, [File.join(installs, "postgres", "18.4", "data")]])
    end

    describe "in an install whose root no one but its owner can read, as under umask 077" do
      let(:certificate) { pem("CERTIFICATE") }
      let(:elf) { "\x7FELF\x02\x01".b }
      let(:postgres) { File.join(installs, "postgres", "18.4") }

      def closed = FileUtils.chmod_R("go=", @home)

      it "binds every dir and file that names no secret" do
        put(".local/share/mise/installs/postgres/18.4/lib/libpq.so", "")
        closed

        expect([refusal, masked]).to eq([nil, []])
        expect(bound).to include(postgres, File.join(cargo, "bin"), File.join(rustup, "toolchains", stable))
      end

      it "masks a cluster at depth 1 and 2" do
        dirs = [cluster("data"), cluster("var", "db")]
        closed

        expect([refusal, masked]).to match([nil, match_array(dirs)])
      end

      it "masks a dir whose name Sensitivity classifies, at depth 1 and 2" do
        dirs = [File.join(postgres, ".gnupg"), File.join(postgres, "share", "keyrings")]
        FileUtils.mkdir_p(dirs)
        closed

        expect(masked).to match_array(dirs)
      end

      %w[.netrc .pgpass server.key bin/id_rsa share/credentials.json .cargo/credentials.toml
         .git/config].each do |name|
        it "refuses by name an install that holds #{name}" do
          file = put(File.join(".local/share/mise/installs/postgres/18.4", name), "")
          closed

          expect(refusal).to include(postgres, file)
        end
      end

      # Built in pieces, so no scanner takes a planted block for a key.
      def pem(label) = ["-----BEGIN ", label, "-----\nAAAA\n-----END ", label, "-----\n"].join

      def key(kind = "") = pem([kind, "PRIVATE", " KEY"].join)

      def held(name, bytes)
        put(File.join(".local/share/mise/installs/postgres/18.4", name), "").tap { File.binwrite(_1, bytes) }
      end

      it "binds a ruby that ships a bundle of certificates, as each of mise's does" do
        prefix = File.join(@home, "rubies", "4")
        FileUtils.mkdir_p(File.join(prefix, "bin"))
        put("rubies/4/libexec/cert.pem", certificate * 3)
        allow(RbConfig::CONFIG).to receive(:fetch).and_call_original
        allow(RbConfig::CONFIG).to receive(:fetch).with("prefix").and_return(prefix)
        closed

        expect(refusal).to be_nil
        expect(bound).to include(prefix)
      end

      it "binds a postgres that ships a shared object with a secret's name, as mise's does" do
        held("lib/auth_delay.so", elf)
        closed

        expect(refusal).to be_nil
        expect(bound).to include(postgres)
      end

      {
        "a .pem of certificates" => ["ca.pem", -> { certificate * 2 }],
        "a .crt of certificates" => ["share/ca.crt", -> { certificate }],
        "a .pem with nothing in it" => ["ca.pem", -> { "" }],
        "a .pem of exactly 1 MiB" => ["ca.pem", -> { certificate.ljust(1_048_576, "\n") }],
        "a .pem of bytes that are no text" => ["ca.pem", -> { "\xFF\xFE".b }],
        "a versioned shared object" => ["lib/credentials.so.5", -> { elf }]
      }.each do |label, (name, bytes)|
        it "binds an install that holds #{label}" do
          held(name, instance_exec(&bytes))
          closed

          expect([refusal, masked]).to eq([nil, []])
        end
      end

      {
        "a .pem of a certificate and a key" => ["cert.pem", -> { certificate + key }],
        "a .pem of a key" => ["cert.pem", -> { key }],
        "a .pem of an RSA key" => ["cert.pem", -> { key("RSA ") }],
        "a .pem of an EC key" => ["cert.pem", -> { key("EC ") }],
        "a .pem of an OpenSSH key" => ["cert.pem", -> { key("OPENSSH ") }],
        "a .pem of an encrypted key" => ["cert.pem", -> { key("ENCRYPTED ") }],
        "a .crt of a key" => ["share/server.crt", -> { certificate + key }],
        "a .crt of a key after bytes that are no text" => ["server.crt", -> { "\xFF\n".b + key }],
        "a .pem with a key as its last bytes of 1 MiB" => ["cert.pem", -> { key.rjust(1_048_576, "\n") }],
        "a .pem of 1 MiB and 1 byte" => ["cert.pem", -> { certificate.ljust(1_048_577, "\n") }],
        "a .crt of 1 MiB and 1 byte" => ["cert.crt", -> { certificate.ljust(1_048_577, "\n") }],
        "a .pem whose name no one can read" => ["a\xFF.pem", -> { certificate }],
        "a backup of a .pem" => ["id_rsa.pem.bak", -> { certificate }],
        "a key's name with certificates in it" => ["server.key", -> { certificate }],
        "a shared object's name without its magic" => ["credentials.so", -> { "token\n" }],
        "a shared object's name with its magic later" => ["credentials.so", -> { "\n".b + elf }],
        "a shared object's name with nothing in it" => ["credentials.so", -> { "" }],
        "a key's name that holds a shared object" => ["id_rsa", -> { elf }],
        "a backup of a shared object" => ["id_rsa.so.bak", -> { elf }],
        "a shared object with no version after its dot" => ["id_rsa.so.", -> { elf }],
        "a shared object with 2 versions" => ["credentials.so.1.2", -> { elf }],
        "a shared object's name with a line after it" => ["credentials.so\nx", -> { elf }]
      }.each do |label, (name, bytes)|
        it "refuses an install that holds #{label}" do
          held(name, instance_exec(&bytes))
          closed

          expect(refusal).to include(postgres, "is private")
        end
      end

      where(:name) { [["cert.pem"], ["cert.crt"]] }
      with_them do
        it "refuses an install whose entry of that name is a link, whatever it lands on" do
          targets = [put("elsewhere/key", key), put("elsewhere/certificates", certificate), "/nonexistent"]
          closed
          targets.each do |target|
            File.symlink(target, File.join(postgres, name))

            expect(refusal).to include(postgres, "is private")
            File.delete(File.join(postgres, name))
          end
        end

        it "refuses an install whose entry of that name is a FIFO, and does not wait on it" do
          File.mkfifo(File.join(postgres, name))
          closed

          expect(Timeout.timeout(5) { refusal }).to include(postgres, "is private")
        end

        it "refuses an install whose entry of that name cannot be read" do
          skip "root reads every file" if Process.uid.zero?
          file = held(name, certificate)
          closed
          File.chmod(0o000, file)

          expect(refusal).to include(postgres, "is private")
        end
      end

      it "refuses an install that holds a shared object's name that cannot be read" do
        skip "root reads every file" if Process.uid.zero?
        file = held("credentials.so", elf)
        closed
        File.chmod(0o000, file)

        expect(refusal).to include(postgres, "is private")
      end

      it "masks a dir that is called what a certificate or a shared object is" do
        dirs = [File.join(postgres, "server.pem"), File.join(postgres, "credentials.so")]
        FileUtils.mkdir_p(dirs)
        closed

        expect(masked).to match_array(dirs)
      end

      it "leaves the install out of a call where a certificate gained a key after the chat started" do
        file = held("cert.pem", certificate)
        closed
        part = discover
        File.write(file, key, mode: "a")

        expect(sources(part.binds(call)).grep(/postgres/)).to be_empty
      end

      it "reads a name as UTF-8 where the locale does not" do
        file = held("caf\u00E9", "")
        names = described_class::Names.new(postgres)
        ascii = File.join(postgres, "caf\u00E9").force_encoding(Encoding::US_ASCII)

        expect(names.secret?(ascii, File.lstat(file))).to be(false)
      end

      it "does not refuse a readable install for a FIFO, which holds nothing" do
        File.mkfifo(File.join(postgres, "queue"), 0o600)

        expect([refusal, masked]).to eq([nil, []])
      end

      it "reads no certificate in an install that others can read, which its bits judge" do
        held("cert.pem", certificate + key)

        expect([refusal, masked]).to eq([nil, []])
      end

      it "refuses an install that holds a name no one can read" do
        put(".local/share/mise/installs/postgres/18.4/a\xFF", "")
        closed

        expect(refusal).to include(postgres, "is private")
      end

      it "classifies a name by where it is in the install, whatever the home or the install is called" do
        node = File.dirname(program("keyrings", "installs", "node", "22.6.0", "bin", "node"), 2)
        pin(".tool-versions", "node 22.6.0\n")
        closed

        env = host.merge("MISE_DATA_DIR" => File.join(@home, "keyrings"))

        expect([bound(env), masked(env)]).to match([include(node), []])
      end
    end

    it "judges a child by the bits its install's own root has" do
      install = File.join(installs, "postgres", "18.4")
      dirs = { "none" => 0o700, "others" => 0o705, "group" => 0o750 }.transform_keys { File.join(install, _1) }
      FileUtils.mkdir_p(dirs.keys)
      dirs.each { |dir, mode| File.chmod(mode, dir) }
      File.chmod(0o750, install)

      expect(masked).to contain_exactly(File.join(install, "none"), File.join(install, "others"))
    end

    it "judges by read bits alone, so a dir others can only pass through is masked" do
      dir = File.join(installs, "postgres", "18.4", "through").tap { FileUtils.mkdir_p(_1) }
      File.chmod(0o711, dir)

      expect([refusal, masked]).to eq([nil, [dir]])
    end

    describe "in an install whose root others can only pass through" do
      let(:postgres) { File.join(installs, "postgres", "18.4") }

      it "refuses no file that others can read, and masks a cluster" do
        put(".local/share/mise/installs/postgres/18.4/share/notes", "").then { File.chmod(0o644, _1) }
        data = cluster("data")
        File.chmod(0o711, postgres)

        expect([refusal, masked]).to eq([nil, [data]])
      end

      it "still refuses a credential's name" do
        file = put(".local/share/mise/installs/postgres/18.4/share/id_rsa", "")
        File.chmod(0o711, postgres)

        expect(refusal).to include(postgres, file)
      end
    end

    it "binds a program only its owner can run" do
      File.chmod(0o700, program(".cargo", "bin", "mine"), File.join(cargo, "bin", "cargo"))
      File.chmod(0o500, program(".cargo", "bin", "other"))

      expect(refusal).to be_nil
      expect(bound).to include(File.join(cargo, "bin"))
    end

    { "a private file that is no program" => ["mine", 0o600], "a credential's name with an x bit" => ["id_rsa", 0o700],
      "a .pem with an x bit" => ["mine.pem", 0o700], "a .crt with an x bit" => ["mine.crt", 0o700],
      "a name no one can read with an x bit" => ["a\xFF", 0o700],
      "a file only others can run" => ["mine", 0o611] }.each do |label, (name, mode)|
      it "refuses cargo's bin for #{label}" do
        File.chmod(mode, put(File.join(".cargo", "bin", name), ""))

        expect(refusal).to include(File.join(cargo, "bin"), "is private")
      end
    end

    it "judges an install that others can read by its bits, not by names" do
      put(".local/share/mise/installs/postgres/18.4/share/cert.key", "")

      expect([refusal, masked]).to eq([nil, []])
    end

    it "masks one made after the chat started" do
      part = discover
      data = cluster("data")

      expect(part.binds(call)).to include_bwrap_mount("--tmpfs", data)
    end

    it "refuses by name an install that holds a file only its owner can read, at depth 1 or 2" do
      install = File.join(installs, "postgres", "18.4")
      [File.join(install, "passwd"), File.join(install, "bin", "passwd")].each do |file|
        File.write(file, "")
        File.chmod(0o600, file)

        expect(refusal).to include(install, file)
        File.delete(file)
      end
      expect(refusal).to be_nil
    end

    it "leaves the install out of a call where such a file came after the chat started" do
      part = discover
      file = File.join(installs, "postgres", "18.4", "passwd")
      File.write(file, "")
      File.chmod(0o600, file)

      expect(sources(part.binds(call)).grep(/postgres/)).to be_empty
    end
  end

  describe "the rustup toolchain" do
    it "is rustup's default" do
      expect(toolchain).to eq(stable)
    end

    it "is filed where the root or a dir above it holds a toolchain file, which outranks the default" do
      File.write(File.join(@home, "dev", "rust-toolchain"), "stable\n")

      expect([checkout, @home].map { described_class::Rust.toolchain_file?(_1) }).to eq([true, false])
    end

    it "is the one a rust-toolchain.toml at or above the root pins, over the default" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      File.write(File.join(@home, "dev", "rust-toolchain.toml"), %([toolchain]\nchannel = "1.95.0"\n))

      expect(toolchain).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    it "is the one a rust-toolchain names, over a .toml beside it" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      pin("rust-toolchain", "1.95.0\n")
      pin("rust-toolchain.toml", %([toolchain]\nchannel = "stable"\n))

      expect(toolchain).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    it "is the directory override's, where rustup holds one for the root" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      File.write(File.join(rustup, "settings.toml"),
                 %([overrides]\n"#{checkout}" = "1.95.0-x86_64-unknown-linux-gnu"\n), mode: "a")

      expect(toolchain).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    it "is the one the host env names, over every file" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      pin("rust-toolchain", "stable\n")

      expect(toolchain(host.merge("RUSTUP_TOOLCHAIN" => "1.95.0"))).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    it "is the override's where the same dir also has a toolchain file" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      pin("rust-toolchain", "stable\n")
      File.write(File.join(rustup, "settings.toml"), %([overrides]\n"#{checkout}" = "1.95.0"\n), mode: "a")

      expect(toolchain).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    describe "rustup's settings" do
      let(:settings) { File.join(rustup, "settings.toml") }

      it "are refused unread where a sandboxed command can write them, or a link on the way" do
        planted = File.join(checkout, "rustup").tap { FileUtils.mkdir_p(_1) }
        File.write(File.join(planted, "settings.toml"), "planted = [\n")
        FileUtils.mkdir_p(File.join(@home, "moved"))
        File.symlink(File.join(planted, "settings.toml"), File.join(@home, "moved", "settings.toml"))
        File.symlink(rustup, File.join(checkout, "link"))
        File.write(settings, "planted = [\n")

        [planted, File.join(@home, "moved"), File.join(checkout, "link")].each do |dir|
          expect(refusal(host.merge("RUSTUP_HOME" => dir))).to include("a sandboxed command can write")
        end
      end

      it "are refused where they are a FIFO, with no wait, or a directory" do
        File.delete(settings)
        File.mkfifo(settings)
        fifo = Timeout.timeout(5) { refusal }
        File.delete(settings)
        Dir.mkdir(settings)

        expect([fifo, refusal]).to all(include(settings, "is not a regular file"))
      end

      it "are refused past 1 MiB, and read at it" do
        text = %(default_toolchain = "#{stable}"\n)
        File.write(settings, text.ljust(1_048_576, "\n"))
        at = toolchain
        File.write(settings, text.ljust(1_048_577, "\n"))

        expect([at, refusal]).to match([stable, include(settings, "larger than 1 MiB")])
      end

      where(:label, :text) do
        [
          ["default_toolchain", "default_toolchain = 1\n"],
          ["a default_toolchain list", "default_toolchain = ['a']\n"],
          ["overrides", "overrides = 'a'\n"],
          ["an overrides list", "overrides = ['a']\n"],
          ["an override", "[overrides]\n'/srv/other' = 1\n"]
        ]
      end
      with_them do
        it "are refused by name where that label is not what rustup writes" do
          File.write(settings, text)

          expect(refusal).to include(settings, label[/default_toolchain|override/])
        end
      end

      it "are read through a link to where the human keeps them" do
        FileUtils.mv(settings, File.join(@home, "settings.toml"))
        File.symlink(File.join(@home, "settings.toml"), settings)

        expect(toolchain).to eq(stable)
      end

      it "are not needed" do
        File.delete(settings)

        expect([refusal, toolchain]).to eq([nil, nil])
      end
    end

    it "is the override of where a linked root lands" do
      link = File.join(@home, "link").tap { File.symlink(checkout, _1) }
      install("1.95.0-x86_64-unknown-linux-gnu")
      File.write(File.join(rustup, "settings.toml"), %([overrides]\n"#{checkout}" = "1.95.0"\n), mode: "a")

      expect(described_class.discover(env: host, root: link).env(call))
        .to include("RUSTUP_TOOLCHAIN" => "1.95.0-x86_64-unknown-linux-gnu")
    end

    it "takes a channel's host from the settings, or from this box where they name none" do
      install("1.95.0-riscv64-unknown-linux-gnu", "1.95.0-#{RbConfig::CONFIG["host_cpu"]}-unknown-linux-gnu")
      pin("rust-toolchain", "1.95.0\n")
      put(".rustup/settings.toml", %(default_host_triple = "riscv64-unknown-linux-gnu"\n))
      from_settings = toolchain
      put(".rustup/settings.toml", "")

      expect([from_settings, toolchain])
        .to eq(%W[1.95.0-riscv64-unknown-linux-gnu 1.95.0-#{RbConfig::CONFIG["host_cpu"]}-unknown-linux-gnu])
    end

    it "is refused where its name is a file beside the toolchains" do
      put(".rustup/toolchains/notes", "")
      pin("rust-toolchain", "notes\n")

      expect(refusal).to include("rust toolchain notes")
    end

    it "is refused where the channel is not a string" do
      ["['a']", "{ a = 1 }", "1.95"].each do |channel|
        pin("rust-toolchain.toml", "[toolchain]\nchannel = #{channel}\n")

        expect(refusal).to match(/rust-toolchain\.toml.*channel is not a string/)
      end
    end

    it "is the default where the toolchain file pins no channel" do
      pin("rust-toolchain.toml", %([toolchain]\ncomponents = ["clippy"]\n))

      expect(toolchain).to eq(stable)
    end

    it "is refused by name where the project's is not installed" do
      pin("rust-toolchain.toml", %([toolchain]\nchannel = "1.42.0"\n))

      expect { discover }
        .to raise_error(described_class::Refused, /rust-toolchain\.toml names the rust toolchain 1\.42\.0.*installed/)
    end

    it "is refused where the project's file names a path, or a name that climbs out" do
      [%([toolchain]\npath = "#{@home}/.ssh"\n), %([toolchain]\nchannel = "../../.ssh"\n)].each do |text|
        pin("rust-toolchain.toml", text)

        expect { discover }.to raise_error(described_class::Refused)
      end
    end

    it "is refused where the project's file holds bytes no path can" do
      ["a\0b\n", "a\xFFb\n"].each do |text|
        pin("rust-toolchain", text)

        expect { discover }.to raise_error(described_class::Refused)
      end
    end

    it "is refused where the project's is a link out of the toolchains dir" do
      FileUtils.mkdir_p(File.join(@home, "elsewhere"))
      File.symlink(File.join(@home, "elsewhere"), File.join(rustup, "toolchains", "mine"))
      pin("rust-toolchain", "mine\n")

      expect { discover }.to raise_error(described_class::Refused, /mine/)
    end
  end

  describe "the tools mise names for the project" do
    it "binds the install each pin lands on, and puts its bin on PATH ahead of lain's ruby" do
      node = File.dirname(program(".local", "share", "mise", "installs", "node", "22.6.0", "bin", "node"), 2)
      File.symlink("./22.6.0", File.join(installs, "node", "22"))
      pin(".tool-versions", "nodejs 22\n")

      expect(bound).to include(node)
      expect(path.first(2)).to eq([File.join(node, "bin"), File.join(ruby, "bin")])
    end

    it "reads a mise.toml, whose tool may keep its programs at the top of its install" do
      vale = File.dirname(program(".local", "share", "mise", "installs", "aqua-errata-ai-vale", "3.9.1", "vale"))
      pin("mise.toml", %([tools]\n"aqua:errata-ai/vale" = "3.9.1"\n))

      expect(bound).to include(vale)
      expect(path).to include(vale)
    end

    # Each pin, against installs of node 22.6.0 and go 1.24: what is bound, or what the refusal says.
    {
      "an exact version" => [".tool-versions", "node 22.6.0", ["node/22.6.0"]],
      "mise's other name for go" => [".tool-versions", "golang 1.24", ["go/1.24"]],
      "a comment" => [".tool-versions", "# node 99\nnode 22.6.0 # 99", ["node/22.6.0"]],
      "a version not installed" => [".tool-versions", "node 99", /node 99.*not installed/],
      "several, one installed" => [".tool-versions", "node 99 22.6.0", ["node/22.6.0"]],
      "several, none installed" => [".tool-versions", "node 98 99", /node 98 99.*not installed/],
      "an absent one before system" => [".tool-versions", "node 99 system", /node 99.*not installed/],
      "system" => [".tool-versions", "node system", []],
      "latest" => [".tool-versions", "node latest", []],
      "prefix:" => [".tool-versions", "node prefix:22", []],
      "ref:" => [".tool-versions", "node ref:abc", []],
      "sub-" => [".tool-versions", "node sub-1:latest", []],
      "path:" => [".tool-versions", "node path:/etc", []],
      "a tool named with no version" => [".tool-versions", "node", []],
      "toml, a string" => ["mise.toml", "[tools]\nnode = '22.6.0'", ["node/22.6.0"]],
      "toml, a list" => ["mise.toml", "[tools]\nnode = ['99', '22.6.0']", ["node/22.6.0"]],
      "toml, a table" => ["mise.toml", "[tools]\nnode = { version = '22.6.0' }", ["node/22.6.0"]],
      "toml, this OS" => ["mise.toml", "[tools]\nnode = { version = '22.6.0', os = ['linux'] }", ["node/22.6.0"]],
      "toml, another OS" => ["mise.toml", "[tools]\nnode = { version = '99', os = ['macos'] }", []],
      "toml, another CPU" => ["mise.toml", "[tools]\nnode = { version = '99', os = 'linux/none' }", []],
      "toml, a path table" => ["mise.toml", "[tools]\nnode = { path = '/etc' }", []],
      "toml, a version of no type mise has" => ["mise.toml", "[tools]\nnode = 22", /mise\.toml.*node/],
      "toml, a table with no version" => ["mise.toml", "[tools]\nnode = {}", /mise\.toml.*node/],
      "toml, an empty version" => ["mise.toml", "[tools]\nnode = ''", /node .*not installed/],
      "toml, tools that are no table" => ["mise.toml", "tools = 1", /mise\.toml.*tools/],
      "toml, no tools" => ["mise.toml", "[env]\nA = '1'", []],
      "toml that does not parse" => ["mise.toml", "[tools\nnode=", /mise\.toml.*cannot be read/m],
      "a nested config that does not parse" => [".config/mise/config.toml", "[",
                                                %r{\.config/mise/config\.toml.*cannot be read}m],
      "bytes that are no text" => [".tool-versions", "node \xFF", /\.tool-versions.*cannot be read/],
      "toml of bytes that are no text" => ["mise.toml", "\xFF\xFE[", /mise\.toml.*cannot be read/m]
    }.each do |label, (file, text, answer)|
      it "answers for #{label}" do
        node
        FileUtils.mkdir_p([File.join(installs, "go", "1.24"), File.dirname(File.join(checkout, file))])
        pin(file, "#{text}\n")

        if answer.is_a?(Regexp)
          expect(refusal).to match(answer)
        else
          expect(bound.select { _1.start_with?(installs) }).to eq(answer.map { File.join(installs, _1) })
        end
      end
    end

    it "refuses by name a tool that is not installed, and leaves the host as it was" do
      pin(".tool-versions", "terraform 1.16.6\n")

      expect { discover }
        .to raise_error(described_class::Refused, /terraform 1\.16\.6.*not installed.*lain installs nothing/m)
      expect(File).not_to exist(installs)
    end

    it "refuses a version that climbs out of the installs dir" do
      FileUtils.mkdir_p([File.join(installs, "node"), File.join(@home, ".ssh")])
      ["node ../../../../../.ssh\n", "node .\n", "node ..\n", "node a\0b\n", "../../.. .ssh\n"].each do |line|
        pin(".tool-versions", line)

        expect { discover }.to raise_error(described_class::Refused)
      end
    end
  end

  describe "a pin file" do
    where(:name) { [[".tool-versions"], ["mise.toml"], ["rust-toolchain"], ["rust-toolchain.toml"]] }
    with_them do
      it "is refused by that name, unread, where it is no regular file" do
        file = File.join(checkout, name)
        File.mkfifo(file)

        expect(Timeout.timeout(5) { refusal }).to include(file, "is not a regular file")
      end

      it "is refused by that name where it lands outside the project, and what it holds is not printed" do
        File.symlink(put("planted", "planted-secret 1\n"), File.join(checkout, name))

        expect(refusal).to include(name, "outside").and(satisfy { !_1.include?("planted-secret") })
      end

      it "is refused by that name where it is a link to nothing" do
        File.symlink("/nonexistent", File.join(checkout, name))

        expect(refusal).to include(name)
      end
    end

    it "is refused as a mise file where it is a directory" do
      Dir.mkdir(File.join(checkout, "mise.toml"))

      expect(refusal).to include("mise.toml is not a regular file")
    end

    %w[rust-toolchain rust-toolchain.toml].product(%w[dev/app dev .]).each do |name, level|
      it "is ignored as #{name} where it, or what it links to, is a directory at #{level} in the home" do
        dir = File.join(@home, level, name)
        Dir.mkdir(dir)
        plain = toolchain
        Dir.rmdir(dir)
        File.symlink(FileUtils.mkdir_p(File.join(@home, "linked")).first, dir)

        expect([plain, toolchain]).to eq([stable, stable])
      end
    end

    it "is read as rust-toolchain.toml beside a directory named rust-toolchain" do
      install("1.95.0-x86_64-unknown-linux-gnu")
      Dir.mkdir(File.join(checkout, "rust-toolchain"))
      pin("rust-toolchain.toml", %([toolchain]\nchannel = "1.95.0"\n))

      expect(toolchain).to eq("1.95.0-x86_64-unknown-linux-gnu")
    end

    it "is refused above the project too, where rustup would read it" do
      File.symlink(put("planted", "planted-secret\n"), File.join(@home, "dev", "rust-toolchain"))

      expect(refusal).to include("outside").and(satisfy { !_1.include?("planted-secret") })
    end

    it "is quoted on 1 line, whatever it or its path holds" do
      { "mise.toml" => %([tools]\nnode = "a\\nFORGED\\r\\u2028\\u2029\\u0085b"\n),
        "rust-toolchain.toml" => %([toolchain]\nchannel = "a\\nFORGED"\n) }.each do |name, text|
        pin(name, text)

        expect(refusal).to include("FORGED").and(satisfy { !_1.match?(/[\n\r\u0085\u2028\u2029]/) })
        File.delete(File.join(checkout, name))
      end
    end

    it "keeps the newlines of TOML's own message, and no other byte that moves a line" do
      pin("mise.toml", "[tools\r\u2028FORGED\n")

      expect(refusal.lines.map(&:chomp)).to match([end_with("cannot be read: TOML parse error at line 1, column 7"),
                                                   "  |", include("FORGED"), start_with("  |"), be_a(String)])
      expect(refusal).not_to match(/[\r\u2028]/)
    end

    it "is refused past 1 MiB" do
      %w[mise.toml .tool-versions rust-toolchain].each do |name|
        pin(name, "\n" * 1_048_577)

        expect(refusal).to include(name, "larger than 1 MiB")
        File.delete(File.join(checkout, name))
      end
    end

    it "is read through a link that stays in the project" do
      node
      File.write(File.join(checkout, "pins"), "node 22.6.0\n")
      File.symlink("pins", File.join(checkout, ".tool-versions"))

      expect(bound.grep(/node/).size).to eq(1)
    end

    it "is quoted in a refusal with no byte that moves a terminal, whatever it names" do
      { "mise.toml" => %([tools]\nnode = "\\u001b[2Jx"\n), "rust-toolchain" => "a\e[2Jb\n",
        "rust-toolchain.toml" => %([toolchain]\nchannel = "a\\u001b[2Jb"\n), ".tool-versions" => "n\e[2J 1\n" }
        .each do |name, text|
          pin(name, text)

          expect(refusal).to be_a(String).and(satisfy { !_1.include?("\e") && _1.valid_encoding? })
          File.delete(File.join(checkout, name))
        end
    end
  end

  describe "PATH" do
    it "drops a relative entry, even one that lands on a dir the sandbox shows" do
      relative = Pathname(File.realpath("/usr/share")).relative_path_from(Pathname(Dir.pwd)).to_s

      expect(path(host.merge("PATH" => relative))).not_to include("/usr/share")
    end

    it "drops an entry that a sandboxed command can write" do
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])
      outside = File.join(File.dirname(@home), "srv")
      dirs = [File.join(outside, "bin"), File.join(outside, "tmp", "bin"), File.join(File.dirname(@home), "shown")]
      FileUtils.mkdir_p(dirs)
      env = host.merge("PATH" => [*dirs, "/dev/shm"].join(":"), "TMPDIR" => File.join(outside, "tmp"))
      entries = ->(root) { described_class.discover(env:, root:).env(call).fetch("PATH").split(":") }
      shown = ->(root) { entries.call(root) & [*dirs, "/dev/shm"] }

      expect(shown.call(outside)).to eq([dirs.last])
      expect(shown.call(checkout)).to eq([dirs.first, dirs.last])
    end

    it "keeps the host's order for what shows inside, and drops what the sandbox hides" do
      hidden = File.join(@home, "bin").tap { FileUtils.mkdir_p(_1) }
      env = host.merge("PATH" => "relative::#{hidden}:/usr/bin:#{cargo}/bin:/bin")

      expect(path(env)).to eq([File.join(ruby, "bin"), "/usr/bin", File.join(cargo, "bin"), "/bin"].uniq)
    end

    it "holds the system's dirs where the host's names neither" do
      expect(path(host.merge("PATH" => ""))).to include("/usr/bin", "/bin")
    end
  end

  describe "inside a sandbox", :seam do
    before do
      SandboxGate.require!(:userns)
    end

    def run(script, parts, home: @home)
      Open3.capture3(*Lain::Sandbox::Argv.for(parts, call, term: ["/bin/sh", "-c", script], home:))
    end

    def in_checkout(script) = run(script, [Lain::Sandbox::Home.new(root: checkout), discover])

    it "leaves cargo's credentials absent, beside a cargo that runs" do
      credentials = put(".cargo/credentials.toml", "planted\n")

      out, err, = in_checkout("cargo; cat #{credentials}; test -e #{rustup}/settings.toml || echo no settings")

      expect([out, err]).to match(["ran\nno settings\n", /No such file/])
    end

    it "refuses a write under the rustup toolchain dir" do
      _, err, status = in_checkout("touch #{rustup}/toolchains/#{stable}/new")

      expect([status.success?, err]).to match([false, /Read-only file system/])
      expect(Dir.children(File.join(rustup, "toolchains", stable))).to be_empty
    end

    it "shows nothing a command swapped a source for, between 2 calls" do
      key = put("private/key", "planted\n")
      held = File.join(checkout, ".cargo")
      FileUtils.mkdir_p(File.join(held, "bin"))
      File.write(File.join(held, "bin", "cargo"), "#!/bin/sh\n", perm: 0o755)
      env = host.merge("PATH" => "#{held}/bin:/usr/bin", "CARGO_HOME" => held)
      toolchains = refusal(env) ? [] : [discover(env)]
      parts = [Lain::Sandbox::Home.new(root: checkout), *toolchains]

      swapped, = run("mv #{held} #{held}2 && mkdir #{held} && ln -s ../../.. #{held}/bin && echo swapped", parts)
      out, err, = run("cat #{key}", parts)

      expect([swapped, out, err]).to match(["swapped\n", "", /No such file/])
    end

    it "reads a cluster's rows as absent, and still runs postgres" do
      postgres = program(".local", "share", "mise", "installs", "postgres", "18.4", "bin", "postgres")
      rows = put(".local/share/mise/installs/postgres/18.4/data/rows", "planted\n")
      put(".local/share/mise/installs/postgres/18.4/data/PG_VERSION", "18\n")
      pin(".tool-versions", "postgres 18.4\n")

      out, err, = in_checkout("postgres; #{postgres}; cat #{rows}")

      expect([out, err]).to match(["ran\nran\n", /No such file/])
    end

    it "keeps running calls once an install it bound is removed" do
      node
      pin(".tool-versions", "node 22.6.0\n")
      parts = [Lain::Sandbox::Home.new(root: checkout), discover]
      FileUtils.rm_rf(File.join(installs, "node"))

      out, = run("echo runs; command -v node || echo absent", parts)

      expect(out).to start_with("runs\n")
      expect(out).not_to include(installs)
    end

    it "finds sh, git and env on its PATH" do
      _, _, status = in_checkout("command -v sh && command -v git && command -v env")

      expect(status).to be_success
    end

    # What the caches part seeds and the environment part sets, so a toolchain can be built with before either.
    def surroundings(cargo_home, target)
      Class.new do
        include Lain::Sandbox::Part

        define_method(:binds) do |_call|
          registry = File.join(cargo_home, "registry")
          ["--ro-bind", registry, registry, "--bind", target, target]
        end
        define_method(:env) { |_call| { "HOME" => File.dirname(target), "CARGO_TARGET_DIR" => target } }
      end.new
    end

    it "runs ruby and cargo offline in this checkout, from the toolchains the host has" do
      found = Lain::Shell::Path.find("cargo", path: ENV.fetch("PATH"))
      absent_binary("cargo is not on PATH") unless found
      homes = { "CARGO_HOME" => ENV.fetch("CARGO_HOME") { File.dirname(found, 2) },
                "RUSTUP_HOME" => ENV.fetch("RUSTUP_HOME") { File.join(File.dirname(found, 3), ".rustup") } }
      root = File.expand_path("../../..", __dir__)
      target = File.join(@home, "target").tap { FileUtils.mkdir_p(_1) }
      toolchains = described_class.discover(
        env: { "HOME" => @home, "PATH" => ENV.fetch("PATH"), **homes, **ENV.slice("RUSTUP_TOOLCHAIN") }, root:
      )
      parts = [Lain::Sandbox::Home.new(root:), toolchains, surroundings(homes.fetch("CARGO_HOME"), target)]

      ["bundle exec ruby -e 'require \"lain\"'", "cargo build -p lain-wire --offline"].each do |command|
        _, err, status = run("cd #{root} && #{command}", parts)

        expect([command, status.exitstatus, err]).to match([command, 0, anything])
      end
    end
  end
end
