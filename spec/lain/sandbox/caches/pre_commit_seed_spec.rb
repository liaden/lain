# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::Caches::PreCommitSeed do
  let(:seed) { described_class.new(root: @root, home: @cache) }
  let(:hooks) { "https://example.invalid/hooks" }
  let(:kept) { "ssh://git@example.invalid:22/kept.git" }

  before { absent_binary("no python3 with sqlite") unless system("/usr/bin/python3", "-c", "import sqlite3") }

  around do |example|
    Dir.mktmpdir("pre-commit-seed") do |dir|
      @base = File.realpath(dir)
      @root, @cache, @dest = %w[app pre-commit private].map { File.join(@base, _1) }
      FileUtils.mkdir_p([@root, @cache, @dest])
      put("repoaaa/py_env/bin/hook", "#!/bin/sh\n")
      put("repobbb/hook.py", "pass\n")
      config(hooks, kept)
      rows([hooks, "repoaaa"], [kept, "repobbb"])
      example.run
    end
  end

  def put(path, text) = File.join(@cache, path).tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, text) }

  def write(text) = File.write(File.join(@root, ".pre-commit-config.yaml"), text)

  def config(*urls, rev: "v1", hook: { "id" => "x" })
    write(YAML.dump("repos" => urls.map { { "repo" => _1, "rev" => rev, "hooks" => [hook.dup] } }))
  end

  def python(script, *) = Open3.capture2e("/usr/bin/python3", "-c", "import sqlite3,sys\n#{script}", *).first

  def rows(*given, ref: "v1")
    FileUtils.rm_f(File.join(@cache, "db.db"))
    python(<<~PY, File.join(@cache, "db.db"), @base, ref, *given.flat_map { |url, dir| [url, File.join(@cache, dir)] })
      db = sqlite3.connect(sys.argv[1])
      db.execute("CREATE TABLE repos (repo TEXT NOT NULL, ref TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY (repo, ref))")
      db.execute("CREATE TABLE configs (path TEXT NOT NULL, PRIMARY KEY (path))")
      for url, path in zip(sys.argv[4::2], sys.argv[5::2]):
          db.execute("INSERT INTO repos VALUES (?, ?, ?)", (url, sys.argv[3], path))
      db.execute("INSERT INTO configs VALUES (?)", (sys.argv[2] + "/dev/other/.pre-commit-config.yaml",))
      db.commit()
    PY
  end

  def filled
    described_class.new(root: @root, home: @cache).fill(@dest)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: @dest).reject { File.directory?(File.join(@dest, _1)) }
  end

  def copied = filled - ["db.db"]

  it "copies every repo entry the project names and neither the human's diffs nor the log" do
    put("patch12345", "diff\n")
    put("pre-commit.log", "log\n")

    expect(filled).to contain_exactly("db.db", "repoaaa/py_env/bin/hook", "repobbb/hook.py")
  end

  it "copies nothing beside the repos, whatever its name" do
    %w[.lock README config.json patch1-2 repository-secret.txt repounnamed/x].each { put(_1, "x") }

    expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
  end

  it "leaves out what another project's hooks are, from the db's bytes too" do
    put("repoccc/x", "x")
    rows([hooks, "repoaaa"], ["https://example.invalid/private-client", "repoccc"])

    expect(copied).to eq(["repoaaa/py_env/bin/hook"])
    bytes = File.binread(File.join(@dest, "db.db"))
    expect(bytes).to include(hooks)
    expect(bytes).not_to match(/private-client|dev.other/)
  end

  it "leaves out a repo the project names at another revision" do
    config(hooks, kept, rev: "v2")

    expect(copied).to eq([])
  end

  it "keeps the row of a hook's own dependencies, and no other's" do
    config(hooks, hook: { "id" => "x", "additional_dependencies" => %w[a==1 b] })
    rows(["#{hooks}:a==1,b", "repoaaa"], ["#{hooks}:--index-url=https://u:pw@h", "repobbb"])

    expect(copied).to eq(["repoaaa/py_env/bin/hook"])
  end

  %w[https://example.invalid/a/b.git https://example.invalid:8443/a ssh://git@example.invalid/a
     ssh://example.invalid/~x/a git@example.invalid:team/a.git].each do |url|
    it "takes #{url}" do
      config(url)
      rows([url, "repoaaa"])

      expect(copied).to eq(["repoaaa/py_env/bin/hook"])
    end
  end

  ["ssh://git:pw@h/x", "git+https://u:pw@h/x", "HTTPS://u:pw@h/x", "ftp://u:pw@h/x", "ftp://h/x", "http://h/x",
   "https://h/x?private_token=pw", "https://h/x#pw", "u:pw@h:x.git", "u@h:x.git", "https://h/a/b:pw@c",
   "http://p@ss/pw@h/x", "local:--index-url=https://h/x", "git::file:///x", "file:///x", "/srv/x", "../x", "~/x",
   "https://u@h/x", "https://h", "https:///x", "https://h/x\nhttps://h/y", "local", "meta"].each do |url|
    it "refuses #{url.inspect}, though the project names it" do
      config(url)
      rows([url, "repoaaa"])

      expect(copied).to eq([])
    end
  end

  it "copies no directory that a row does not name in the cache itself" do
    %w[repoeee repofff].each { put("#{_1}/x", "x") }
    rows([hooks, "../app"], [kept, "../elsewhere/repofff"])

    expect(copied).to eq([])
  end

  names = %w[.git/config .git/FETCH_HEAD .gitconfig .git-credentials .gitmodules .netrc .NETRC _netrc .env .env.local
             .envrc .npmrc npmrc .yarnrc .yarnrc.yml .yarnrc.yaml pip.ini pip.conf .pip/pip.conf .pip.conf .pypirc
             uv.toml poetry.toml auth.toml auth.json id_rsa id_ed25519 ID_RSA id_rsa_work id_foo_sk2 key.pem KEY.PEM
             server.key hook.log out.log.1 out.patch out.patch.orig out.diff patch123 patch1-2 .condarc .mambarc .gemrc
             .bundle/config .aws/credentials .ssh/id_rsa .config/gh/hosts.yml .kube/config .docker/config.json
             .gnupg/private-keys-v1.d/a .azure/tokens settings.xml nuget.config NuGet.Config .hg/hgrc .terraformrc
             .cargo/credentials.toml .CARGO/credentials .cargo.bak/credentials credentials credentials.toml
             credentials.toml.bak .netrc.bak .npmrc.bak pip.conf.bak auth.toml.bak id_rsa.bak notes.bak key.p12 key.pfx
             key.p8 key.ppk key.jks db.kdbx app.keystore .pgpass .vault-token .my.cnf .boto .s3cfg .htpasswd
             .token .databrickscfg .bowerrc .pnpmrc .bunfig.toml bunfig.toml gradle.properties _netrc.old pip.conf~
             .env.js .npmrc.py
             .package-lock.json direct_url.json service-account.json service-account-prod.json]
  it "takes 2 rows of 1 directory, as the db can hold" do
    config(hooks, kept)
    rows([hooks, "repoaaa"], [kept, "repoaaa"])
    filled

    expect(python("print(*[r[0] for r in sqlite3.connect(sys.argv[1]).execute('SELECT repo FROM repos')])",
                  File.join(@dest, "db.db")).split).to contain_exactly(hooks, kept)
  end

  ["", "py_env-python3/bin/", "node_env/lib/node_modules/x/"].each do |dir|
    it "leaves every file that may hold a credential out of #{dir.empty? ? "a repo's top" : dir}" do
      given = names.each_with_index.map { |name, i| ["https://example.invalid/r#{i}", "repo#{i}", name] }
      given.each do |_, repo, name|
        put("#{repo}/#{dir}#{name}", "token")
        put("#{repo}/ok", "x")
      end
      config(*given.map(&:first))
      rows(*given.map { _1.take(2) })

      arrived = copied
      expect(arrived.reject { _1.end_with?("/ok") }).to eq([])
      expect(arrived.size).to be > names.size / 3
    end
  end

  {
    "a bare git directory" => "py_env/src/mod.git", "a git directory of another name" => "py_env/anything"
  }.each do |label, dir|
    it "leaves out #{label}, by what it holds" do
      held = %w[HEAD config objects/x refs/heads/main]
      held.each { put("repoaaa/#{dir}/#{_1}", "token") }

      expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
    end
  end

  it "keeps a directory that holds only some of a git directory's names" do
    %w[HEAD refs/x].each { put("repoaaa/py_env/web/#{_1}", "x") }

    expect(copied).to include("repoaaa/py_env/web/HEAD")
  end

  {
    "cargo's git databases" => "rust_env/git/db/corp-1/config",
    "cargo's git checkouts" => "rust_env/git/checkouts/corp-1/x",
    "cargo's registry index" => "rust_env/registry/index/corp-1/config.json",
    "cargo's registry cache" => "rust_env/registry/cache/corp-1/a.crate",
    "go's module clones" => "go_env/pkg/mod/cache/vcs/abc/config", "go's env" => "go_env/env",
    "go's env in its own directory" => "goenv/go/env", "go's dot directory" => "py_env/.go/env"
  }.each do |label, path|
    it "leaves out #{label}" do
      put("repoaaa/#{path}", "token")

      expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
    end
  end

  it "keeps a package that is called git or registry" do
    kept = %w[py_env/site-packages/git/__init__.py py_env/node_modules/registry/index.js py_env/lib/app/db/x
              py_env/lib/app/checkouts/x py_env/lib/app/index/x py_env/lib/app/cache/x py_env/lib/env golangenv/lib/x
              golangenv/x]
    kept.each { put("repoaaa/#{_1}", "x") }

    expect(copied).to include(*kept.map { "repoaaa/#{_1}" })
  end

  it "keeps the dot directories an environment runs from" do
    %w[.bin .libs .dylibs .go].each { put("repoaaa/py_env/#{_1}/x", "x") }

    expect(copied.grep(%r{/\.}).size).to eq(4)
  end

  it "leaves out the dot directories an environment runs without, and the environment stays" do
    dots = %w[.git .github .gitlab .hg .svn .vscode .idea .circleci .husky .tox .nox .pytest_cache .mypy_cache
              .ruff_cache .cache .config .ssh .aws .azure .kube .docker .gnupg .npm .cargo .bundle .pip .gem .m2
              .sbt .terraform.d .password-store .ssh.bak .CONFIG]
    dots.each { put("repoaaa/py_env/#{_1}/x", "token") }

    expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
  end

  it "keeps a directory named like a patch, since a package of that name has its environment in it" do
    put("repoaaa/py_env/lib/patch_ng/__init__.py", "x")
    put("repoaaa/py_env/lib/patch_ng/data", "x")
    put("repoaaa/py_env/lib/patch-1.diff", "token")

    arrived = copied
    expect(arrived).to include("repoaaa/py_env/lib/patch_ng/data", "repoaaa/py_env/lib/patch_ng/__init__.py")
    expect(arrived).not_to include("repoaaa/py_env/lib/patch-1.diff")
  end

  it "keeps what is named as code, though a pattern would take it" do
    code = %w[semver/functions/patch.js prompt_toolkit/patch_stdout.py botocore/credentials.py x.login.js key.pem.js]
    code.each { put("repoaaa/py_env/#{_1}", "x") }

    expect(copied).to include(*code.map { "repoaaa/py_env/#{_1}" })
  end

  it "keeps a test's key out and the environment in" do
    %w[tests test fixtures __tests__ spec specs examples].each { put("repoaaa/node_env/x/#{_1}/key.pem", "x") }

    expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
  end

  describe "an environment that may not run without what is left out" do
    def left(path, mode: 0o644)
      File.chmod(mode, put("repoaaa/py_env/#{path}", "x"))
      described_class.new(root: @root, home: @cache).tap { _1.fill(@dest) }.left.sole
    end

    {
      "a program" => ["bin/patch-package", 0o755], "a key outside its tests" => ["lib/key.pem", 0o644],
      "a dot directory lain does not know" => [".pnpm/x.js", 0o644], "a directory of a name left out" =>
      ["lib/credentials/x.js", 0o644], "data named after a secret" => ["lib/credentials.json", 0o644]
    }.each do |label, (path, mode)|
      it "is left out whole for #{label}, by name, with its row" do
        expect(left(path, mode:)).to include(hooks, "v1", path.split("/")[0, 2].first)
        expect(File.exist?(File.join(@dest, "repoaaa"))).to be(false)
        expect(File.binread(File.join(@dest, "db.db"))).not_to include(hooks)
        expect(File.exist?(File.join(@dest, "repobbb", "hook.py"))).to be(true)
      end
    end

    it "is left out whole for a directory the user cannot open" do
      FileUtils.mkdir_p(File.join(@cache, "repoaaa/py_env/lib/shut"))
      File.chmod(0, File.join(@cache, "repoaaa/py_env/lib/shut"))

      expect(copied).to eq(["repobbb/hook.py"])
    ensure
      File.chmod(0o700, File.join(@cache, "repoaaa/py_env/lib/shut"))
    end

    it "stays whole for a file it leaves out anyway, though the user cannot read it" do
      File.chmod(0, put("repoaaa/py_env/.npmrc", "token"))

      expect(copied).to include("repoaaa/py_env/bin/hook")
    end

    it "is left out whole for a file with a second name, or one the user cannot read" do
      File.link(put("repobbb/hook2.py", "x"), File.join(@base, "second"))
      File.chmod(0, put("repoaaa/py_env/lib/shut.py", "x"))

      expect(copied).to eq([])
    end

    it "is left out whole when it is too deep" do
      put("repoaaa/#{"d/" * 200}x", "x")

      expect(copied).to eq(["repobbb/hook.py"])
    end

    it "is left out whole for a link to a program of a name left out" do
      File.symlink("../x", File.join(@cache, "repoaaa/py_env/bin/id_tool"))

      expect(copied).to eq(["repobbb/hook.py"])
    end
  end

  describe "what is copied", :seam do
    def run(*argv)
      words = ["/usr/bin/bwrap", "--unshare-user", "--unshare-net", "--unshare-pid", "--die-with-parent", "--clearenv",
               "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
               "--symlink", "usr/bin", "/bin", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp",
               "--bind", @dest, @cache, "--setenv", "PATH", "/usr/bin"]
      Open3.capture2e(*words, *argv).first
    end

    def program(path, text) = File.chmod(0o755, put(path, text))

    before do
      SandboxGate.require!(:userns)
    end

    it "runs a python hook" do
      env = File.join(@cache, "repoaaa", "py_env-python3")
      absent_binary("no python3 with venv") unless
        system("/usr/bin/python3", "-m", "venv", "--without-pip", env, %i[out err] => File::NULL)
      site = Dir.glob("#{env}/lib/python*/site-packages").first.delete_prefix("#{@cache}/")
      put("#{site}/made/__init__.py", "")
      put("#{site}/made/id_generator.py", "ID = 'ran'\n")
      put("#{site}/made/credentials.py", "from made.id_generator import ID\n")
      put("#{site}/made-1.dist-info/direct_url.json", "{\"url\": \"https://u:pw@h/x\"}")
      program("repoaaa/py_env-python3/bin/made", "#!#{env}/bin/python3\nfrom made.credentials import ID\nprint(ID)\n")
      filled

      expect(run(File.join(env, "bin", "made"))).to eq("ran\n")
      expect(Dir.glob("#{@dest}/**/direct_url.json")).to eq([])
    end

    it "runs a node hook" do
      absent_binary("no node") unless File.executable?("/usr/bin/node")
      modules = "repoaaa/node_env-system/lib/node_modules"
      put("#{modules}/made/node_modules/semver/functions/patch.js", "module.exports = 'ran'\n")
      put("#{modules}/.package-lock.json", "{\"resolved\": \"https://u:pw@h/x\"}")
      program("#{modules}/made/cli.js", "#!/usr/bin/node\nconsole.log(require('semver/functions/patch.js'))\n")
      FileUtils.mkdir_p(File.join(@cache, modules, ".bin"))
      File.symlink("../made/cli.js", File.join(@cache, modules, ".bin", "made"))
      filled

      expect(run(File.join(@cache, modules, ".bin", "made"))).to eq("ran\n")
      expect(Dir.glob("#{@dest}/**/.package-lock.json", File::FNM_DOTMATCH)).to eq([])
    end
  end

  it "leaves out each ssh key's name, its public and its certificate form" do
    keys = %w[id_rsa id_dsa id_ecdsa id_ed25519 id_ecdsa_sk id_ed25519_sk ID_DSA]
    keys.product(["", ".pub", "-cert", "-cert.pub"]).each { put("repoaaa/py_env/#{_1.join}", "x") }

    expect(copied).to contain_exactly("repoaaa/py_env/bin/hook", "repobbb/hook.py")
  end

  it "keeps a module whose name starts as a key's does" do
    %w[id_generator.py id_token.py id_rsa_helper.py].each { put("repoaaa/#{_1}", "x") }

    expect(copied).to include("repoaaa/id_generator.py", "repoaaa/id_token.py", "repoaaa/id_rsa_helper.py")
  end

  describe "a cacert.pem" do
    let(:path) { "repoaaa/py_env/certifi/cacert.pem" }

    it "arrives, as the certificates a hook's tools need" do
      put(path, "-----BEGIN CERTIFICATE-----\n")
      filled

      expect(File.read(File.join(@dest, path))).to eq("-----BEGIN CERTIFICATE-----\n")
    end

    it "is left out with a key in it, wherever it is" do
      # Joined here so the commit hook's secret scan does not read the fixture as a key.
      header = ["-----BEGIN RSA", "PRIVATE KEY-----"].join(" ")
      put(path, "-----BEGIN CERTIFICATE-----\n#{"x" * 70_000}\n#{header}\n")

      expect(copied).to eq(["repobbb/hook.py"])
    end

    it "is left out with a key in it, whatever its case or its encoding" do
      put("repoaaa/CACERT.PEM", "-----BEGIN CERTIFICATE-----\n-----BEGIN PRIVATE KEY-----\n")
      put("repobbb/cacert.pem", "-----BEGIN CERTIFICATE-----\n".b + "BEGIN OPENSSH PRIVATE KEY".encode("UTF-16LE").b)

      expect(copied).to eq([])
    end

    it "is left out when it holds no certificate" do
      put(path, "AccountKey=token\n")

      expect(copied).to eq(["repobbb/hook.py"])
    end

    it "is kept at 1 MB, and left out at 1 byte more" do
      head = "-----BEGIN CERTIFICATE-----\n"
      put(path, head + ("x" * ((1 << 20) - head.size)))
      put("repobbb/cacert.pem", head + ("x" * ((1 << 20) - head.size + 1)))

      expect(copied.grep(/cacert/)).to eq([path])
    end

    it "is no other name's excuse" do
      %w[my-cacert.pem cacert.pem.pem cert.pem].each do |name|
        put("repoaaa/tests/#{name}", "-----BEGIN CERTIFICATE-----\n")
      end

      expect(copied.grep(/pem/)).to eq([])
    end
  end

  it "keeps a link as a link and reads nothing through it" do
    secret = File.join(@base, "secret").tap { File.write(_1, "secret") }
    File.symlink(secret, File.join(@cache, "repoaaa", "key"))
    File.symlink("/usr/bin/python3", File.join(@cache, "repoaaa", "py_env", "bin", "python"))
    FileUtils.rm_rf(File.join(@cache, "repobbb"))
    File.symlink(@base, File.join(@cache, "repobbb"))
    filled

    expect(File.readlink(File.join(@dest, "repoaaa", "key"))).to eq(secret)
    expect(File.readlink(File.join(@dest, "repoaaa/py_env/bin/python"))).to eq("/usr/bin/python3")
    expect(File.symlink?(File.join(@dest, "repobbb")) || File.exist?(File.join(@dest, "repobbb"))).to be(false)
  end

  it "keeps a directory's mode, so what its owner alone may read stays so" do
    File.chmod(0o750, File.join(@cache, "repoaaa", "py_env"))
    filled

    expect(File.stat(File.join(@dest, "repoaaa", "py_env")).mode & 0o777).to eq(0o750)
  end

  it "reads no path that is nothing out of the db" do
    python(<<~PY, File.join(@cache, "db.db"), hooks, kept, File.join(@cache, "repobbb"))
      db = sqlite3.connect(sys.argv[1])
      db.execute("DROP TABLE repos")
      db.execute("CREATE TABLE repos (repo, ref, path)")
      db.execute("INSERT INTO repos VALUES (?, 'v1', NULL), (?, 'v1', ?)", sys.argv[2:])
      db.commit()
    PY

    expect(copied).to eq(["repobbb/hook.py"])
  end

  it "leaves out a repo that is a git directory itself" do
    %w[HEAD objects/x refs/x].each { put("repoaaa/#{_1}", "token") }

    expect(copied).to eq(["repobbb/hook.py"])
  end

  it "copies nothing when the db is a link or absent" do
    FileUtils.mv(File.join(@cache, "db.db"), File.join(@base, "db.db"))
    expect(filled).to eq([])
    File.symlink(File.join(@base, "db.db"), File.join(@cache, "db.db"))
    expect(filled).to eq([])
  end

  it "names a db it cannot read" do
    put("db.db", "not a database, at all, and long enough to be read as one" * 20)

    expect { seed.fill(@dest) }.to raise_error(described_class::Unread, /#{Regexp.escape(@cache)}/)
  end

  it "names the cache and the wait when the program does not exit" do
    hung = File.join(@base, "hung-python")
    File.write(hung, "#!/bin/sh\nexec sleep 30\n")
    File.chmod(0o755, hung)
    stub_const("#{described_class}::PYTHON", hung)
    stub_const("#{described_class}::BOUND", 0.3)

    expect { seed.fill(@dest) }.to raise_error(described_class::Unread, /#{Regexp.escape(@cache)}.*0\.3s/)
  end

  it "names the program it has not got" do
    stub_const("#{described_class}::PYTHON", "/usr/bin/no-such-python")

    expect { seed.fill(@dest) }.to raise_error(described_class::Unread, /No such file/)
  end

  it "writes nothing to the host's cache" do
    entries = -> { Dir.glob("**/*", base: @cache).map { [_1, File.lstat(File.join(@cache, _1)).mtime] } }

    expect { filled }.not_to(change { entries.call + [File.stat(@cache).mtime] })
  end

  it "gives the program none of the host's environment" do
    ENV["T138_PROBE"] = "x"
    allow(Lain::Shell::Out).to receive(:new).and_call_original
    filled

    expect(Lain::Shell::Out).to have_received(:new).twice do |*_, environment:, **|
      expect(environment.fetch("T138_PROBE")).to be_nil
    end
  ensure
    ENV.delete("T138_PROBE")
  end

  describe "#stamp" do
    def stamp = described_class.new(root: @root, home: @cache).stamp

    it "changes with the config" do
      expect { config(hooks) }.to(change { stamp })
    end

    {
      "an alias" => "repos: &a\n- {repo: 'https://h/x', rev: v1}\nb: *a\n",
      "a tag" => "--- !ruby/object:Object {}\n",
      "what does not parse" => "a: [",
      "no repos" => "a: 1\n",
      "a repo that is a number" => "repos: [{repo: 1, rev: v1}]\n",
      "a rev that is a number" => "repos: [{repo: 'https://h/x', rev: 1.2}]\n",
      "a rev that is a list" => "repos: [{repo: 'https://h/x', rev: [a]}]\n",
      "a rev that is null" => "repos: [{repo: 'https://h/x', rev: }]\n",
      "a rev that is no text" => "repos: [{repo: 'https://h/x', rev: !binary \"/v8=\"}]\n",
      "a repo that is no text" => "repos: [{repo: !binary \"/v8=\", rev: v1}]\n",
      "a dependency that is no text" =>
        "repos: [{repo: 'https://h/x', rev: v1, hooks: [{additional_dependencies: [!binary \"/v8=\"]}]}]\n",
      "a dependency that is a lone surrogate" =>
        "repos: [{repo: 'https://h/x', rev: v1, hooks: [{additional_dependencies: [\"\\uD800\"]}]}]\n",
      "a repo that is no table" => "repos: [x]\n",
      "hooks that are no list" => "repos: [{repo: 'https://h/x', rev: v1, hooks: 3}]\n",
      "a hook that is no table" => "repos: [{repo: 'https://h/x', rev: v1, hooks: [x]}]\n",
      "a dependency that is no string" =>
        "repos: [{repo: 'https://h/x', rev: v1, hooks: [{id: x, additional_dependencies: [1]}]}]\n",
      "deep nesting" => "a: #{"[" * 50_000}\n",
      "bytes that are no text" => "a: \xFF\n".b,
      "a top that is no table" => "[]\n"
    }.each do |label, text|
      it "is nil for a config with #{label}" do
        File.binwrite(File.join(@root, ".pre-commit-config.yaml"), text)

        expect(stamp).to be_nil
      end
    end

    it "is nil for a config that overruns the parser's stack" do
      allow(Psych).to receive(:safe_load).and_raise(SystemStackError)

      expect(stamp).to be_nil
    end

    {
      "repos that are no list" => { "repos" => 3 }, "a repo that is no table" => { "repos" => ["x"] },
      "no repos" => {}, "a top that is no table" => [], "a repo that is a number" => { "repos" => [3] },
      "hooks that are no list" => { "repos" => [{ "repo" => "https://h/x", "hooks" => 3 }] },
      "a hook that is no table" => { "repos" => [{ "repo" => "https://h/x", "hooks" => [3] }] },
      "a repo that is no string" => { "repos" => [{ "repo" => 3 }] },
      "a repo that is not valid" => { "repos" => [{ "repo" => "https://h/\xFF" }] },
      "dependencies that are no list" =>
        { "repos" => [{ "repo" => "https://h/x", "hooks" => [{ "additional_dependencies" => 3 }] }] }
    }.each do |label, table|
      it "answers for #{label} without a raise" do
        expect(described_class::Config.new(table).rows).to be_nil
      end
    end

    it "takes a local repo, which has no revision, and names no row of a repo without one" do
      local = { "repos" => [{ "repo" => "local" }, { "repo" => "https://h/x" }] }

      expect(described_class::Config.new(local).rows).to eq([])
    end

    it "takes 64 levels, and not 1 more, whichever way they are written" do
      flow = ->(depth) { "repos: []\nx: #{"[" * (depth - 1)}#{"]" * (depth - 1)}\n" }
      block = ->(depth) { "repos: []\nx:\n  #{"- " * (depth - 1)}a\n" }
      [flow, block].each do |nest|
        write(nest.call(64))
        expect(stamp).to be_a(String)
        write(nest.call(65))
        expect(stamp).to be_nil
      end
    end

    it "loads no document past the nesting, or with an alias, into Psych" do
      allow(Psych).to receive(:safe_load).and_call_original
      ["x: #{"[" * 30_000}", "x: #{"{a: " * 15_000}", "x:\n  #{"- " * 30_000}a\n", "a: &a [1]\nb: *a\n"].each do |text|
        write(text)
        expect(stamp).to be_nil
      end

      expect(Psych).not_to have_received(:safe_load)
    end

    it "reads few events of a document nested deep, however long it is" do
      events = 0
      allow_any_instance_of(described_class::Config::Nesting).to receive(:event_location) { events += 1 } # rubocop:disable RSpec/AnyInstance
      write("x: #{"[" * 60_000}")
      stamp

      expect(events).to be_between(60, 80)
    end

    it "names no URL longer than 512 letters, so none is matched slowly" do
      urls = [512, 513].map { "https://h/#{"a" * (_1 - 10)}" }
      config(*urls, "https://h/#{"a/" * 20_000}!")
      rows([urls[0], "repoaaa"], [urls[1], "repobbb"])

      expect(copied).to eq(["repoaaa/py_env/bin/hook"])
    end

    it "takes an empty config as one that names nothing" do
      write("")

      expect([stamp, described_class.new(root: @root, home: @cache).tap(&:stamp).note]).to match([nil, /config\.yaml/])
    end

    it "says why a config that is there seeds nothing, and says nothing where there is none" do
      write("a: [")
      noted = described_class.new(root: @root, home: @cache).tap(&:stamp)
      File.delete(File.join(@root, ".pre-commit-config.yaml"))
      silent = described_class.new(root: @root, home: @cache).tap(&:stamp)

      expect([noted.note, silent.note]).to match([/\.pre-commit-config\.yaml.*not seeded/, nil])
    end

    it "says why a config too large, or that is a link to nothing, seeds nothing" do
      write("#" * 70_000)
      large = described_class.new(root: @root, home: @cache).tap(&:stamp)
      File.delete(File.join(@root, ".pre-commit-config.yaml"))
      File.symlink("nowhere", File.join(@root, ".pre-commit-config.yaml"))
      link = described_class.new(root: @root, home: @cache).tap(&:stamp)

      expect([large.note, link.note]).to all(include("65536 bytes"))
    end

    it "says why for whatever reading one raises" do
      allow(Psych).to receive(:safe_load).and_raise(TypeError, "odd")
      noted = described_class.new(root: @root, home: @cache)

      expect([noted.stamp, noted.note]).to match([nil, /not seeded/])
    end

    it "takes 64 KiB, and not 1 byte more" do
      head = "repos: []\n#"
      write(head + ("x" * ((64 << 10) - head.size)))
      expect(stamp).to be_a(String)
      write(head + ("x" * ((64 << 10) - head.size + 1)))
      expect(stamp).to be_nil
    end

    it "is nil with no config, or one that is a link" do
      path = File.join(@root, ".pre-commit-config.yaml")
      FileUtils.mv(path, File.join(@base, "c.yaml"))
      expect(stamp).to be_nil
      File.symlink(File.join(@base, "c.yaml"), path)
      expect(stamp).to be_nil
    end
  end

  describe Lain::Sandbox::Caches::PreCommitSeed::Config do
    it "refuses a config it cannot read as one that names nothing" do
      expect { described_class.rows("a: &x [1]\nb: *x\n") }.to raise_error(described_class::Odd, /alias/)
    end
  end
end
