# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "openssl"
require "securerandom"

# Every git argv the subject spawns, run for real unless it names a word
# `failing` holds, which runs `false` in its place that many times, or the
# word `timing_out` names, which times out.
class HistoryLiteralsSpecSpy
  attr_reader :argvs

  # A command that outlived its bound.
  TimedOut = Struct.new(:argv) do
    def run_command = raise(Lain::Shell::Out::Timeout, "timed out")
  end

  def initialize(gate: nil, failing: {}, timing_out: nil)
    @argvs = []
    @gate = gate
    @failing = failing.dup
    @timing_out = timing_out
  end

  def call(*argv, **)
    @argvs << argv
    @gate&.pop if argv.include?("rev-list")
    return TimedOut.new(argv) if argv.include?(@timing_out)

    Lain::Shell::Out.new(*(failed?(argv) ? ["false"] : argv), **)
  end

  # @param word [String] fails the next commands naming it
  # @param times [Integer] how many of them fail
  def fail_next(word, times = 1) = @failing[word] = times

  def enumerations = runs("rev-list")

  def runs(word) = @argvs.count { _1.include?(word) }

  private

  def failed?(argv)
    word = @failing.keys.find { argv.include?(_1) && @failing[_1].positive? }
    word && (@failing[word] -= 1)
  end
end

# A policy that records every path it is asked to classify.
class HistoryLiteralsSpecCounting < SimpleDelegator
  attr_reader :classified

  def initialize(policy)
    super
    @classified = []
  end

  def classify(path, **)
    @classified << path
    __getobj__.classify(path, **)
  end
end

RSpec.describe Lain::Sensitivity::HistoryLiterals, :seam do
  let(:root) { File.join(@base, "repo") }
  let(:policy) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: File.join(@base, "home"), cwd: root,
                                                                     rules: Lain::Sensitivity::Rules.empty, root:),
                                  root:)
  end
  # Well past every stamp, so no take is racy.
  let(:later) { -> { Time.now + 3600 } }

  around do |example|
    Dir.mktmpdir("lain-history-literals") { |made| (@base = File.realpath(made)) and example.run }
  end

  def git(*) = SeedRepo.git(root, *)

  # HEAD~1 committed the dotenv and HEAD deleted it, so only history holds it.
  def seed_deleted(dotenv)
    SeedRepo.derived("history-literals #{dotenv}", into: root) do |dir|
      File.write(File.join(dir, ".env"), dotenv)
      SeedRepo.git(dir, "add", ".env")
      SeedRepo.git(dir, "commit", "-q", "-m", "add env")
      SeedRepo.git(dir, "rm", "-q", ".env")
      SeedRepo.git(dir, "commit", "-q", "-m", "drop env")
    end
  end

  def commit(name, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, name)))
    File.write(File.join(root, name), content)
    git("add", name)
    git("commit", "-q", "-m", "add #{name}")
  end

  it "lists a value a deleted sensitive file held in history" do
    seed_deleted("ADMIN_PIN=48291377\n")

    expect(described_class.new(root:, policy:).to_a).to include("48291377")
  end

  it "lists a value an untracked, ignored sensitive file holds" do
    seed_deleted("ADMIN_PIN=48291377\n")
    File.write(File.join(root, ".gitignore"), ".env.local\n")
    File.write(File.join(root, ".env.local"), "GREETING=correct horse battery\n")

    expect(described_class.new(root:, policy:).to_a).to include("correct horse battery")
  end

  # The files on disk are listed as the mask list lists them, over a tree a sandboxed call wrote.
  it "runs no fsmonitor the checkout's config names while it lists the files on disk" do
    seed_deleted("ADMIN_PIN=48291377\n")
    marker = File.join(@base, "fsmonitor-ran")
    git("config", "core.fsmonitor", "touch #{marker}; false")
    File.write(File.join(root, ".env.local"), "GREETING=correct horse battery\n")

    expect(described_class.new(root:, policy:).to_a).to include("correct horse battery")
    expect(File.exist?(marker)).to be(false)
  end

  describe "a repository whose own config names another work tree" do
    # A rule anchored on the root only matches a path joined to the project's own top, so a top that moved
    # to the other tree stops classifying the history path as sensitive.
    let(:vaulted) do
      Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: File.join(@base, "home"), cwd: root,
                                           rules: Lain::Sensitivity::Rules.from({ "denied" => ["/vault/"] }), root:),
        root:
      )
    end

    before do
      SeedRepo.derived("history-literals vault", into: root) do |dir|
        FileUtils.mkdir_p(File.join(dir, "vault"))
        File.write(File.join(dir, "vault", "key.txt"), "VAULT_PASS=zq81734905\n")
        SeedRepo.git(dir, "add", ".")
        SeedRepo.git(dir, "commit", "-q", "-m", "add vault")
        SeedRepo.git(dir, "rm", "-q", "-r", "vault")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop vault")
      end
    end

    it "lists a value history held under a root-anchored rule when core.worktree points elsewhere" do
      elsewhere = File.join(@base, "elsewhere").tap { FileUtils.mkdir_p(_1) }
      git("config", "core.worktree", elsewhere)

      expect(described_class.new(root:, policy: vaulted).to_a).to include("zq81734905")
    end

    it "lists a value history held when core.bare is true" do
      git("config", "core.bare", "true")

      expect(described_class.new(root:, policy: vaulted).to_a).to include("zq81734905")
    end
  end

  # A commondir a call plants after the reader was built names refs the clone does not hold; only the clone's
  # own git dir decides which history is read.
  it "reads only a clone's own refs, never those a planted commondir names" do
    seed_deleted("ADMIN_PIN=48291377\n")
    secret = git("rev-parse", "HEAD").stdout.strip
    git("reset", "-q", "--hard", "HEAD~2")
    git("reflog", "expire", "--expire=now", "--all")
    leases = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(root))
    FileUtils.mkdir_p(leases)
    clone = File.join(leases, "a")
    base = git("rev-parse", "HEAD").stdout.strip
    Lain::Isolation::Clone::Registry.new(repo_root: root, root: leases,
                                         shell_out_factory: Lain::Shell::Out.public_method(:new))
                                    .add(clone, base, reason: "held")
    clone_policy = Lain::Sensitivity::Policy.new(
      sensitivity: Lain::Sensitivity.new(home: File.join(@base, "home"), cwd: clone, rules: Lain::Sensitivity::Rules.empty,
                                         root: clone), root: clone
    )
    literals = described_class.new(root: clone, policy: clone_policy)
    evil = File.join(clone, "evil")
    FileUtils.mkdir_p(File.join(evil, "refs", "heads"))
    FileUtils.cp_r(File.join(root, ".git", "objects"), evil)
    File.write(File.join(evil, "refs", "heads", "planted"), "#{secret}\n")
    File.write(File.join(evil, "config"), "[core]\n\trepositoryformatversion = 0\n")
    File.write(File.join(clone, ".git", "commondir"), "../evil\n")

    expect(literals.to_a).not_to include("48291377")
  ensure
    FileUtils.rm_rf(leases) if leases
  end

  it "lists nothing an ordinary path held" do
    seed_deleted("ADMIN_PIN=48291377\n")
    commit("notes.txt", "COLOUR=ultraviolet-blue\n")

    expect(described_class.new(root:, policy:).to_a).not_to include("ultraviolet-blue")
  end

  it "lists no value shorter than the floor" do
    seed_deleted("PIN=1234\n")

    expect(described_class.new(root:, policy:).to_a).not_to include("1234")
  end

  it "answers frozen" do
    seed_deleted("ADMIN_PIN=48291377\n")

    expect(described_class.new(root:, policy:).to_a).to be_frozen
  end

  it "lists a value an amended-away commit held, reachable only through the reflog" do
    seed_deleted("ADMIN_PIN=48291377\n")
    commit(".npmrc", "TOKEN=amended-away-value\n")
    File.write(File.join(root, ".npmrc"), "TOKEN=amended-in-value\n")
    git("commit", "-q", "-a", "--amend", "-m", "amend")
    git("rm", "-q", ".npmrc")
    git("commit", "-q", "-m", "drop npmrc")

    expect(described_class.new(root:, policy:).to_a).to include("amended-away-value", "amended-in-value")
  end

  it "lists a lone line a value file holds, and no line of a file holding several" do
    seed_deleted("ADMIN_PIN=48291377\n")
    commit("secrets/token", "lone-line-value-1\n")
    commit("secrets/notes", "first-of-two-lines\nsecond-of-two-lines\n")

    expect(described_class.new(root:, policy:).to_a)
      .to include("lone-line-value-1").and(not_include("first-of-two-lines", "second-of-two-lines"))
  end

  it "lists a region the detector finds where nothing is assigned" do
    seed_deleted("ADMIN_PIN=48291377\n")
    token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
    commit("secrets/notes", "the deploy token\n#{token}\n")

    expect(described_class.new(root:, policy:).to_a).to include(token)
  end

  describe "#refusable" do
    let(:high) { "Zq8xV2nL4tR7yW1kP9mB3cJ6hD0sF5gA" }

    it "answers a value under a secret-named key and a high-entropy one, not ordinary config" do
      seed_deleted("APP_ENV=staging-eu\nAPP_HOST=myapp.internal:8080\nLOG_LEVEL=verbose-debug\n" \
                   "SECRET_KEY_BASE=fake-probe-secret-0123456789\nDB_PASSWORD=plainword99\nBUILD_SALT=#{high}\n")
      literals = described_class.new(root:, policy:)

      expect(literals.refusable).to contain_exactly("fake-probe-secret-0123456789", "plainword99", high)
      expect(literals.to_a).to include("staging-eu", "myapp.internal:8080", "verbose-debug")
    end

    it "answers a plain value under a short password name" do
      seed_deleted("DB_PW=hunter2xyz\nREDIS_PW=plainword77\n")

      expect(described_class.new(root:, policy:).refusable).to include("hunter2xyz", "plainword77")
    end

    it "answers a region the detector finds, and not a lone ordinary line" do
      seed_deleted("APP_ENV=staging-eu\n")
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      commit("secrets/notes", "the deploy token\n#{token}\n")
      commit("secrets/token", "lone-line-value-1\n")

      expect(described_class.new(root:, policy:).refusable).to include(token).and(not_include("lone-line-value-1"))
    end

    it "answers frozen" do
      seed_deleted("DB_PASSWORD=plainword99\n")

      expect(described_class.new(root:, policy:).refusable).to be_frozen
    end

    # One example per arm, each with a value no other arm accepts. A YAML line
    # and a JSON line are the shapes the file-wide region pass does not read
    # as an assignment, so only the arm under test can answer them.
    it "answers a low-entropy value under a secret-named key" do
      seed_deleted("deploy_key: plainword99\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["plainword99"])
    end

    it "answers a low-entropy value under an all-caps name glued to KEY" do
      seed_deleted("MASTERKEY=plainword99\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["plainword99"])
    end

    it "answers a low-entropy value under a name whose last word ends in an ordinary word's letters" do
      seed_deleted("DaemonKey=plainword99\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["plainword99"])
    end

    it "answers a low-entropy value under a name glued to Token after an ordinary word's letters" do
      seed_deleted("summonToken=plainword99\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["plainword99"])
    end

    it "answers a whole value the detector shapes, under a plain key" do
      url = "postgres://app:fakeS3cretPw@db.internal:5432/app"
      seed_deleted("DB_URL=#{url}\n")

      expect(described_class.new(root:, policy:).refusable).to include(url)
    end

    it "answers a high-entropy value the detector does not shape, under a plain key" do
      seed_deleted("\"salt\": \"Zq8xV2nL4tR7yW1=kP9mB3cJ6hD0sF5\",\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["Zq8xV2nL4tR7yW1=kP9mB3cJ6hD0sF5"])
    end

    it "keeps refusable a value one commit holds under a secret-named key and a later one under a plain key" do
      seed_deleted("APP_ENV=staging-eu\n")
      commit("secrets/first", "deploy_key: laterplain88\n")
      commit("secrets/later", "app_label: laterplain88\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["laterplain88"])
    end

    it "keeps refusable a value seen under a secret-named key and then a plain one" do
      seed_deleted("deploy_key: sharedvalue77\napp_label: sharedvalue77\n")

      expect(described_class.new(root:, policy:).refusable).to eq(["sharedvalue77"])
    end
  end

  describe "#split" do
    it "answers both sets from one read, the same as the two readers" do
      seed_deleted("APP_ENV=staging-eu\nDB_PASSWORD=plainword99\n")
      literals = described_class.new(root:, policy:)

      split = literals.split

      expect([split.known, split.refusable]).to eq([literals.to_a, literals.refusable])
      expect(split.known).to include("staging-eu", "plainword99")
      expect(Ractor.shareable?(split)).to be(true)
    end

    it "answers empty for a run with no project" do
      expect(described_class::Null.split).to have_attributes(known: [], refusable: [])
    end
  end

  describe "a value a non-sensitive file tracked at the starting commit also holds" do
    let(:dotenv) do
      "ADMIN_PIN=48291377\nNODE_ENV=development\nDB_HOST=localhost\nAPP_URL=http://127.0.0.1:3000\n"
    end

    before do
      seed_deleted(dotenv)
      commit("config/app.yml", "env: development\nhost: localhost\nurl: http://127.0.0.1:3000\n")
    end

    it "is not listed, while a value only the deleted file held still is" do
      expect(described_class.new(root:, policy:).to_a)
        .to include("48291377").and(not_include("development", "localhost", "http://127.0.0.1:3000"))
    end

    it "is still not listed after a ref moves" do
      literals = described_class.new(root:, policy:)
      literals.to_a
      commit("notes.txt", "x\n")

      expect(literals.to_a).to include("48291377").and(not_include("development"))
    end

    it "is listed when only a commit made after the first read holds it" do
      literals = described_class.new(root:, policy:)
      literals.to_a
      commit("notes.txt", "pin 48291377\n")

      expect(literals.to_a).to include("48291377")
    end

    it "still has its history and disk halves refreshed by a ref move" do
      literals = described_class.new(root:, policy:)
      literals.to_a
      File.write(File.join(root, ".gitignore"), ".env.local\n")
      File.write(File.join(root, ".env.local"), "GREETING=correct horse battery\n")
      commit(".npmrc", "TOKEN=fresh-commit-value\n")

      expect(literals.to_a).to include("fresh-commit-value", "correct horse battery")
    end

    it "is listed when only another sensitive file holds it too" do
      commit(".env.production", "PIN=48291377\n")

      expect(described_class.new(root:, policy:).to_a).to include("48291377")
    end

    it "is not listed when a tracked example file and a README both hold it" do
      commit(".env.example", "GREETING=example-greeting-value\n")
      commit("README", "Set GREETING to example-greeting-value.\n")

      expect(described_class.new(root:, policy:).to_a).not_to include("example-greeting-value")
    end

    it "is listed when the search fails" do
      literals = described_class.new(root:, policy:, shell: HistoryLiteralsSpecSpy.new(failing: { "grep" => 1 }))

      expect(literals.to_a).to include("48291377", "development", "localhost")
    end

    it "is listed when the search times out" do
      literals = described_class.new(root:, policy:, shell: HistoryLiteralsSpecSpy.new(timing_out: "grep"))

      expect(literals.to_a).to include("48291377", "development", "localhost")
    end

    it "is listed when the file holding it is only staged, since the search reads the starting commit" do
      File.write(File.join(root, "staged.txt"), "PIN 48291377\n")
      git("add", "staged.txt")

      expect(described_class.new(root:, policy:).to_a).to include("48291377")
    end

    it "is listed when only a binary file holds it" do
      File.binwrite(File.join(root, "blob.bin"), "\x00\x01 48291377 \x00")
      git("add", "blob.bin")
      git("commit", "-q", "-m", "binary")

      expect(described_class.new(root:, policy:).to_a).to include("48291377")
    end

    it "is not listed when a non-sensitive file whose name is not ASCII holds it" do
      commit("données/app.yml", "pin: 48291377\n")

      expect(described_class.new(root:, policy:).to_a).not_to include("48291377")
    end
  end

  describe "a value a tracked file holds only inside a longer token" do
    before do
      seed_deleted("ADMIN_PIN=48291377\nSALT=k9Qz7mWp2x\n")
      commit("data/ids.csv", "9482913770\nk9Qz7mWp2xLLnn8\n")
    end

    it "is listed" do
      expect(described_class.new(root:, policy:).to_a).to include("48291377", "k9Qz7mWp2x")
    end
  end

  describe "a root below the repository's top" do
    let(:top) { File.join(@base, "top") }
    let(:root) { File.join(top, "app") }

    before do
      SeedRepo.derived("history-literals below top", into: top) do |dir|
        File.write(File.join(dir, ".env"), "ADMIN_PIN=48291377\nNODE_ENV=development\n")
        FileUtils.mkdir_p(File.join(dir, "app"))
        File.write(File.join(dir, "app", "main.rb"), "puts 1\n")
        File.write(File.join(dir, "config.yml"), "env: development\n")
        SeedRepo.git(dir, "add", ".")
        SeedRepo.git(dir, "commit", "-q", "-m", "seed")
        SeedRepo.git(dir, "rm", "-q", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop env")
      end
    end

    it "frees a value a file outside the root holds" do
      expect(described_class.new(root:, policy:).to_a).to include("48291377").and(not_include("development"))
    end
  end

  it "lists a value a CRLF file assigns without its carriage return" do
    seed_deleted("ADMIN_PIN=48291377\r\nTOKEN=crlf-value-123\r\n")

    expect(described_class.new(root:, policy:).to_a).to include("crlf-value-123", "48291377")
  end

  describe "the size cap" do
    def sized(value, bytes) = "TOKEN=#{value}\n".then { "#{_1}#{"#" * (bytes - _1.bytesize - 1)}\n" }

    before { seed_deleted("ADMIN_PIN=48291377\n") }

    it "reads a history blob at the cap and skips one past it" do
      commit("secrets/at-cap", sized("history-at-cap", described_class::LARGEST))
      commit("secrets/past-cap", sized("history-past-cap", described_class::LARGEST + 1))

      expect(described_class.new(root:, policy:).to_a)
        .to include("history-at-cap").and(not_include("history-past-cap"))
    end

    it "reads a file on disk at the cap and skips one past it" do
      File.write(File.join(root, ".gitignore"), ".env.*\n")
      File.write(File.join(root, ".env.at"), sized("disk-at-cap", described_class::LARGEST))
      File.write(File.join(root, ".env.past"), sized("disk-past-cap", described_class::LARGEST + 1))

      expect(described_class.new(root:, policy:).to_a).to include("disk-at-cap").and(not_include("disk-past-cap"))
    end
  end

  describe "a root and a file whose names are not ASCII" do
    let(:root) { File.join(@base, "rép") }

    it "lists what history and the disk hold there" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit("données/.env", "TOKEN=non-ascii-history\n")
      File.write(File.join(root, "données", ".env.local"), "TOKEN=non-ascii-on-disk\n")

      expect(described_class.new(root:, policy:).prime.to_a).to include("non-ascii-history", "non-ascii-on-disk")
    end
  end

  describe "a git command that fails" do
    let(:literals) { described_class.new(root:, policy:, shell: spy, wall: later) }

    before do
      seed_deleted("ADMIN_PIN=48291377\n")
      File.write(File.join(root, ".gitignore"), ".env.local\n")
      File.write(File.join(root, ".env.local"), "GREETING=correct horse battery\n")
    end

    describe "rev-list" do
      let(:spy) { HistoryLiteralsSpecSpy.new(failing: { "rev-list" => 1 }) }

      it "keeps what is on disk, and is not retried until a ref moves" do
        2.times { literals.to_a }

        expect(literals.to_a).to include("correct horse battery").and(not_include("48291377"))
        expect(spy.enumerations).to eq(1)
      end

      it "is retried once a ref moves" do
        literals.to_a
        commit("notes.txt", "x\n")

        expect(literals.to_a).to include("48291377")
      end
    end

    describe "ls-files" do
      let(:spy) { HistoryLiteralsSpecSpy.new(failing: { "ls-files" => 1 }) }

      it "keeps what history holds, and is not retried until a ref moves" do
        2.times { literals.to_a }

        expect(literals.to_a).to include("48291377").and(not_include("correct horse battery"))
        expect(spy.runs("ls-files")).to eq(1)
      end
    end

    describe "rev-list and ls-files, after a read that succeeded" do
      let(:spy) { HistoryLiteralsSpecSpy.new }

      it "keeps the values the last read listed" do
        literals.to_a
        commit("notes.txt", "x\n")
        spy.fail_next("rev-list")
        spy.fail_next("ls-files")

        expect(literals.to_a).to include("48291377", "correct horse battery")
        expect(spy.runs("ls-files")).to eq(2)
      end
    end

    describe "cat-file" do
      let(:spy) { HistoryLiteralsSpecSpy.new(failing: { "--batch" => 1 }) }

      it "reads the blobs again once a ref moves" do
        expect(literals.to_a).not_to include("48291377")

        commit("notes.txt", "x\n")

        expect(literals.to_a).to include("48291377")
      end
    end
  end

  describe "git missing" do
    let(:missing) { ->(*argv, **opts) { Lain::Shell::Out.new("/nonexistent/git", *argv.drop(1), **opts) } }

    it "lists nothing, and raises nothing" do
      seed_deleted("ADMIN_PIN=48291377\n")

      expect(described_class.new(root:, policy:, shell: missing).prime.to_a).to eq([])
    end
  end

  describe "a prime that raises" do
    let(:raising) { instance_double(Lain::Sensitivity::Policy) }

    it "raises it again from the read that joins it" do
      seed_deleted("ADMIN_PIN=48291377\n")
      allow(raising).to receive(:classify).and_raise(ArgumentError, "unreadable rule")

      expect { described_class.new(root:, policy: raising).prime.to_a }.to raise_error(ArgumentError, "unreadable rule")
    end

    it "keeps the commit the first refresh started from, though that refresh raised" do
      seed_deleted("ADMIN_PIN=48291377\n")
      calls = 0
      allow(raising).to receive(:classify) do |path, **|
        (calls += 1) == 1 ? raise(ArgumentError, "once") : policy.classify(path)
      end
      literals = described_class.new(root:, policy: raising)
      expect { literals.to_a }.to raise_error(ArgumentError, "once")
      commit("notes.txt", "pin 48291377\n")

      expect(literals.to_a).to include("48291377")
    end

    it "raises again from the next read rather than answering an empty list" do
      seed_deleted("ADMIN_PIN=48291377\n")
      allow(raising).to receive(:classify).and_raise(ArgumentError, "unreadable rule")
      literals = described_class.new(root:, policy: raising).prime
      expect { literals.to_a }.to raise_error(ArgumentError)

      expect { literals.to_a }.to raise_error(ArgumentError, "unreadable rule")
    end
  end

  describe "the enumeration" do
    let(:spy) { HistoryLiteralsSpecSpy.new }
    let(:literals) { described_class.new(root:, policy:, shell: spy, wall: later) }

    before do
      seed_deleted("ADMIN_PIN=48291377\n")
    end

    it "runs once while no ref moves" do
      2.times { literals.to_a }

      expect(spy.enumerations).to eq(1)
    end

    it "runs again after a new commit, and lists what it added" do
      literals.to_a
      commit(".npmrc", "TOKEN=fresh-commit-value\n")

      expect(literals.to_a).to include("fresh-commit-value")
      expect(spy.enumerations).to eq(2)
    end
  end

  describe "the refs fingerprint" do
    let(:spy) { HistoryLiteralsSpecSpy.new }
    let(:literals) { described_class.new(root:, policy:, shell: spy, wall: later) }

    it "reads no ref file and runs no git child while no ref moves" do
      seed_deleted("ADMIN_PIN=48291377\n")
      literals.to_a
      read = []
      allow(File).to(receive(:binread).and_wrap_original do |orig, path, *rest|
        (read << path) && orig.call(path, *rest)
      end)

      literals.to_a

      expect(read.grep(%r{/\.git/(HEAD|packed-refs|refs/)})).to eq([])
      expect(spy.enumerations).to eq(1)
    end

    it "lists a value a commit on a new branch added" do
      seed_deleted("ADMIN_PIN=48291377\n")
      literals.to_a
      git("checkout", "-q", "-b", "feature")
      commit(".env", "FEATURE_PIN=branch-only-secret\n")

      expect(literals.to_a).to include("branch-only-secret")
    end

    it "still lists a value its commit lost to an amend" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit(".npmrc", "TOKEN=amended-away-value\n")
      literals.to_a
      File.write(File.join(root, ".npmrc"), "TOKEN=amended-in-value\n")
      git("commit", "-q", "-a", "--amend", "-m", "amend")

      expect(literals.to_a).to include("amended-away-value", "amended-in-value")
    end

    it "lists a value on a packed ref's branch once the refs are packed and the branch is gone" do
      seed_deleted("ADMIN_PIN=48291377\n")
      literals.to_a
      git("pack-refs", "--all")

      expect(literals.to_a).to include("48291377")
      expect(spy.enumerations).to eq(2)
    end
  end

  describe described_class::Fingerprint do
    let(:file) { File.join(@base, "ref") }
    let(:dir) { File.join(@base, "refs") }

    before do
      FileUtils.mkdir_p(dir)
      File.write(file, "a\n")
    end

    def taken(now: Time.now + 3600) = described_class.take([file, dir, File.join(@base, "absent")], now:)

    it "is unchanged since an earlier take of an unmoved set" do
      earlier = taken

      expect(taken).to be_unchanged_since(earlier)
    end

    it "moves when a file is replaced by rename, though its bytes and size match" do
      earlier = taken
      File.write("#{file}.new", "a\n")
      File.rename("#{file}.new", file)

      expect(taken).not_to be_unchanged_since(earlier)
    end

    it "moves when a directory gains an entry" do
      earlier = taken
      File.write(File.join(dir, "added"), "x")

      expect(taken).not_to be_unchanged_since(earlier)
    end

    it "moves when a path appears" do
      earlier = taken
      File.write(File.join(@base, "absent"), "x")

      expect(taken).not_to be_unchanged_since(earlier)
    end

    it "vouches for nothing when the earlier take fell within a tick of a change" do
      earlier = taken(now: File.stat(file).mtime + 0.001)

      expect(taken).not_to be_unchanged_since(earlier)
    end

    it "is never unchanged since nothing" do
      expect(taken).not_to be_unchanged_since(nil)
    end
  end

  describe "#stamps" do
    let(:spy) { HistoryLiteralsSpecSpy.new }
    let(:literals) { described_class.new(root:, policy:, shell: spy, wall: later) }

    before do
      seed_deleted("ADMIN_PIN=48291377\n")
      File.write(File.join(root, ".gitignore"), ".env.local\n")
      File.write(File.join(root, ".env.local"), "LOCAL_PIN=55501234\n")
    end

    def rewritten(path, bytes)
      File.write(path, bytes)
      File.utime(Time.now - 600, Time.now - 600, path)
    end

    it "is unchanged while nothing the history reads moved, and runs no second enumeration" do
      earlier = literals.stamps

      expect(literals.stamps).to be_unchanged_since(earlier)
      expect(spy.enumerations).to eq(1)
    end

    it "moves when an on-disk sensitive file is rewritten in place at the same length" do
      earlier = literals.stamps
      rewritten(File.join(root, ".env.local"), "LOCAL_PIN=55509999\n")

      expect(literals.stamps).not_to be_unchanged_since(earlier)
    end

    it "moves when a ref moves" do
      earlier = literals.stamps
      commit("notes.txt", "a note\n")

      expect(literals.stamps).not_to be_unchanged_since(earlier)
    end

    it "vouches for nothing when taken within a tick of a change" do
      stamped = File.stat(File.join(root, ".env.local")).mtime
      racy = described_class.new(root:, policy:, wall: -> { stamped + 0.001 })
      earlier = racy.stamps

      expect(racy.stamps).not_to be_unchanged_since(earlier)
    end

    # Written after the first take, so no on-disk stamp covers it and only the leaves can move.
    it "moves when the credentials decrypt to a new leaf" do
      earlier = literals.stamps
      key = SecureRandom.hex(16)
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "config/master.key"), key)
      File.write(File.join(root, "config/credentials.yml.enc"),
                 Lain::Sensitivity::RailsCredentials.seal("signing:\n  value: synthetic-leaf-4f9a2c\n", key:))

      expect(literals.stamps).not_to be_unchanged_since(earlier)
    end

    it "is never unchanged since nothing" do
      expect(literals.stamps).not_to be_unchanged_since(nil)
    end

    it "is one value forever for the null history" do
      expect(described_class::Null.stamps).to be_unchanged_since(described_class::Null.stamps)
    end
  end

  describe "a read during the prime" do
    let(:gate) { Queue.new }
    let(:literals) { described_class.new(root:, policy:, shell: HistoryLiteralsSpecSpy.new(gate:)) }

    before { seed_deleted("ADMIN_PIN=48291377\n") }

    after { 2.times { gate << :go } }

    it "waits for the prime to finish, and holds its values" do
      literals.prime
      reader = Thread.new { literals.to_a }

      expect(reader.join(0.2)).to be_nil
      gate << :go
      expect(reader.join(5)&.value).to include("48291377")
    end
  end

  # A missing object is fetched through the program the clone's own config names, so reading history
  # in a cloned repository would run that program before any prompt.
  describe "a partial clone whose history holds a blob it never fetched" do
    let(:marker) { File.join(@base, "MARKER") }

    before do
      source = File.join(@base, "source")
      SeedRepo.derived("history-literals partial-clone source", into: source) do |dir|
        File.write(File.join(dir, ".env"), "ADMIN_PIN=48291377\n")
        SeedRepo.git(dir, "add", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "add env")
        SeedRepo.git(dir, "rm", "-q", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop env")
      end
      SeedRepo.git(source, "config", "uploadpack.allowFilter", "true")
      SeedRepo.git(@base, "clone", "-q", "--filter=blob:none", "file://#{source}", root)
      git("config", "user.name", "spec")
      git("config", "user.email", "spec@example.com")
      commit(".env.local", "LOCAL_PIN=55501234\n")
      git("rm", "-q", ".env.local")
      git("commit", "-q", "-m", "drop local env")
      upload_pack = File.join(@base, "upload-pack")
      File.write(upload_pack, "#!/bin/sh\ntouch '#{marker}'\nexec git upload-pack \"$@\"\n")
      File.chmod(0o755, upload_pack)
      git("config", "remote.origin.uploadpack", upload_pack)
    end

    it "runs no program the repository names, and still lists the history it holds" do
      values = described_class.new(root:, policy:).to_a

      expect([File.exist?(marker), values]).to match([false, include("55501234")])
    end
  end

  describe "a root that is not a git repository" do
    before { FileUtils.mkdir_p(root) }

    it "lists nothing, and raises nothing" do
      expect(described_class.new(root:, policy:).prime.to_a).to eq([])
    end
  end

  describe "a launch after one that wrote the pointer file" do
    let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@base, "home"), "XDG_STATE_HOME" => File.join(@base, "state") }) }
    let(:pointer_file) do
      Dir.glob(File.join(paths.container("history-pointers", key: paths.project_hash(root)), "pointers-*.json")).sole
    end
    let(:counting) { HistoryLiteralsSpecCounting.new(policy) }

    def launch(policy: self.policy, shell: Lain::Shell::Out.public_method(:new), paths: self.paths)
      described_class.new(root:, policy:, paths:, shell:).split
    end

    # What a launch with no pointer file knows, which a launch reading one must equal.
    def cold
      launch(paths: Lain::Paths.new(env: { "HOME" => File.join(@base, "home"),
                                           "XDG_STATE_HOME" => Dir.mktmpdir("cold", @base) }))
    end

    def stored_blob(text) = SeedRepo.git(root, "hash-object", "-w", "--stdin", input: text).stdout.strip

    def tree_holding(dotenv)
      SeedRepo.git(root, "mktree", input: "100644 blob #{stored_blob(dotenv)}\t.env\n").stdout.strip
    end

    # An origin whose HEAD~2 held .env, the 2 commits after it holding none.
    def origin_with_deep_secret
      origin = File.join(@base, "origin")
      SeedRepo.derived("history-literals deep origin", into: origin) do |dir|
        File.write(File.join(dir, ".env"), "DEEP_KEY=deepsecret44120\n")
        SeedRepo.git(dir, "add", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "add env")
        SeedRepo.git(dir, "rm", "-q", ".env")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop env")
      end
      SeedRepo.git(origin, "config", "uploadpack.allowFilter", "true")
      "file://#{origin}"
    end

    def relative(classified) = classified.map { _1.delete_prefix("#{root}/") }

    # Nothing left on disk, so every path classified is one the history walk asked about.
    def seed_history_only(dotenv)
      seed_deleted(dotenv)
      git("rm", "-q", "README")
      git("commit", "-q", "-m", "drop readme")
    end

    def full_scans(spy) = spy.argvs.count { _1.include?("rev-list") && _1.include?("--objects") }

    it "classifies no path and still knows the secret" do
      seed_history_only("ADMIN_PIN=48291377\n")
      launch

      expect(launch(policy: counting).known).to include("48291377")
      expect(counting.classified).to be_empty
    end

    it "classifies no path over a repo with files on disk, and still knows what they hold" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit("notes.txt", "ordinary notes\n")
      File.write(File.join(root, ".env"), "API_TOKEN=disk-secret-5521\n")
      launch

      expect(launch(policy: counting).known).to include("48291377", "disk-secret-5521")
      expect(counting.classified).to be_empty
    end

    it "classifies only a file new on disk, and knows the secret it holds" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      FileUtils.mkdir_p(File.join(root, "svc"))
      File.write(File.join(root, "svc/.env"), "DB_PASSWORD=new-disk-6610\n")

      expect(launch(policy: counting).known).to include("48291377", "new-disk-6610")
      expect(relative(counting.classified)).to eq(["svc/.env"])
    end

    it "re-reads a remembered sensitive file on disk, so a value written since is known" do
      seed_deleted("ADMIN_PIN=48291377\n")
      File.write(File.join(root, ".env"), "API_TOKEN=first-disk-1111\n")
      launch
      File.write(File.join(root, ".env"), "API_TOKEN=second-disk-2222\n")

      expect(launch.known).to include("second-disk-2222").and(not_include("first-disk-1111"))
    end

    it "classifies only a new commit's paths, and knows both secrets" do
      seed_history_only("ADMIN_PIN=48291377\n")
      launch
      commit("svc/.env", "DB_PASSWORD=72619354\n")
      git("rm", "-q", "svc/.env")
      git("commit", "-q", "-m", "drop svc env")

      expect(launch(policy: counting).known).to include("48291377", "72619354")
      expect(relative(counting.classified)).to eq(["svc/.env"])
    end

    it "finds an old blob a new commit copies into a sensitive path" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit("notes.txt", "TOKENVALUE987654\n")
      git("rm", "-q", "notes.txt")
      git("commit", "-q", "-m", "drop notes")
      launch
      File.write(File.join(root, ".env"), git("show", "HEAD~1:notes.txt").stdout)
      git("add", ".env")
      git("commit", "-q", "-m", "copy notes into env")
      git("rm", "-q", ".env")
      git("commit", "-q", "-m", "drop env again")
      spy = HistoryLiteralsSpecSpy.new

      expect(launch(shell: spy).known).to include("TOKENVALUE987654")
      expect(full_scans(spy)).to eq(0)
    end

    it "knows what a shallow clone's deepening fetch brought in behind unmoved tips" do
      SeedRepo.git(@base, "clone", "-q", "--depth", "1", origin_with_deep_secret, root)
      launch
      git("fetch", "-q", "--deepen", "5")

      expect(launch.known).to include("deepsecret44120").and(match_array(cold.known))
    end

    it "knows a blob a partial clone fetched after the pointer file was written" do
      SeedRepo.git(@base, "clone", "-q", "--filter=blob:none", origin_with_deep_secret, root)
      launch
      git("show", "HEAD~1:.env")

      expect(launch.known).to include("deepsecret44120").and(match_array(cold.known))
    end

    it "knows a change only a merge holds, as a stash of a sensitive file does" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit("svc/.env", "DB_PASSWORD=committed1234\n")
      launch
      File.write(File.join(root, "svc/.env"), "DB_PASSWORD=stashed88123\n")
      git("stash", "-q")

      expect(launch.known).to include("stashed88123")
    end

    it "knows what a lightweight tag naming a tree holds" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      git("tag", "treetag", tree_holding("TREE_TOKEN=treesecret99001\n"))

      expect(launch.known).to include("treesecret99001")
    end

    it "knows what an annotated tag naming a tree holds" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      git("tag", "-a", "-m", "t", "annotree", tree_holding("TREE_TOKEN=treesecret99002\n"))

      expect(launch.known).to include("treesecret99002")
    end

    it "knows what a tag of a tag naming a tree holds" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      git("tag", "-a", "-m", "t", "inner", tree_holding("TREE_TOKEN=treesecret99003\n"))
      git("tag", "-a", "-m", "t", "outer", "inner")
      git("tag", "-d", "inner")

      expect(launch.known).to include("treesecret99003")
    end

    it "knows what a file renamed into a sensitive path holds" do
      seed_deleted("ADMIN_PIN=48291377\n")
      commit("notes.txt", "API_TOKEN=renamedsecret5150\n")
      launch
      git("mv", "notes.txt", ".env")
      git("commit", "-q", "-m", "rename into env")
      git("rm", "-q", ".env")
      git("commit", "-q", "-m", "drop env")

      expect(launch.known).to include("renamedsecret5150")
    end

    it "knows a new root commit's files where the config hides root diffs" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      git("config", "log.showRoot", "false")
      branch = git("rev-parse", "--abbrev-ref", "HEAD").stdout.strip
      git("checkout", "-q", "--orphan", "orphan")
      git("rm", "-rq", "--cached", ".")
      commit("orphan/.env", "ORPHAN_KEY=orphansecret4411\n")
      git("checkout", "-q", "-f", branch)
      FileUtils.rm_rf(File.join(root, "orphan"))

      expect(launch.known).to include("orphansecret4411")
    end

    it "rescans in full under a changed policy" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      widened = Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: File.join(@base, "home"), cwd: root,
                                           rules: Lain::Sensitivity::Rules.from({ "gated" => ["*.private"] }), root:),
        root:
      )
      spy = HistoryLiteralsSpecSpy.new

      launch(policy: widened, shell: spy)

      expect(full_scans(spy)).to eq(1)
    end

    it "runs no full scan when nothing moved" do
      seed_deleted("ADMIN_PIN=48291377\n")
      launch
      spy = HistoryLiteralsSpecSpy.new

      expect(launch(shell: spy).known).to include("48291377")
      expect(full_scans(spy)).to eq(0)
    end

    it "writes no secret value, and writes the file owner-only" do
      seed_deleted("TOKEN=SECRETVALUE123\n")

      expect(launch.known).to include("SECRETVALUE123")
      expect(File.binread(pointer_file)).not_to include("SECRETVALUE123")
      expect(File.stat(pointer_file).mode & 0o777).to eq(0o600)
    end

    it "rescans in full and rewrites the file when a scanned tip no longer exists" do
      seed_deleted("ADMIN_PIN=48291377\n")
      git("checkout", "-q", "-b", "pushed")
      commit("other.txt", "dropped\n")
      dropped = git("rev-parse", "HEAD").stdout.strip
      git("checkout", "-q", "-")
      launch
      git("branch", "-q", "-D", "pushed")
      git("reflog", "expire", "--expire=now", "--all")
      git("gc", "-q", "--prune=now")
      spy = HistoryLiteralsSpecSpy.new

      expect(launch(shell: spy).known).to include("48291377")
      expect(full_scans(spy)).to eq(1)
      expect(File.read(pointer_file)).not_to include(dropped)
    end
  end

  describe described_class::Null do
    it "lists nothing" do
      expect(described_class.to_a).to eq([])
    end
  end

  describe "Rails credentials" do
    # Sealed the way Rails seals credentials, without ActiveSupport: loading it here would
    # put its JSON extensions into every later example in the worker.
    def seal(yaml, key)
      cipher = OpenSSL::Cipher.new("aes-128-gcm").encrypt
      cipher.key = [key].pack("H*")
      iv = cipher.random_iv
      cipher.auth_data = ""
      data = cipher.update(Marshal.dump(yaml)) + cipher.final
      [data, iv, cipher.auth_tag].map { [_1].pack("m0") }.join("--")
    end

    it "lists a leaf the project's encrypted credentials hold" do
      key = SecureRandom.hex(16)
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "config/master.key"), key)
      File.write(File.join(root, "config/credentials.yml.enc"), seal("signing:\n  value: synthetic-leaf-4f9a2c\n", key))

      expect(described_class.new(root:, policy:).to_a).to include("synthetic-leaf-4f9a2c")
    end

    it "answers a leaf as refusable, so a read masks it" do
      key = SecureRandom.hex(16)
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "config/master.key"), key)
      File.write(File.join(root, "config/credentials.yml.enc"), seal("signing:\n  value: synthetic-leaf-7c1e5b\n", key))

      expect(described_class.new(root:, policy:).refusable).to include("synthetic-leaf-7c1e5b")
    end

    it "reports through the given callable a credentials file that will not decrypt, naming the file" do
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "config/master.key"), SecureRandom.hex(16))
      File.write(File.join(root, "config/credentials.yml.enc"), "not-decryptable")
      reasons = []

      described_class.new(root:, policy:, report: reasons.method(:<<)).to_a

      expect(reasons).to eq(["config/credentials.yml.enc did not decrypt"])
    end
  end
end
