# frozen_string_literal: true

require "socket"

# Real Unix sockets, a real grants file and a runner double: the gh that runs is the runner's, and nothing here
# starts one.
RSpec.describe Lain::Sandbox::GhShim::Server do
  let(:call) { a_call(call_id: "call-1") }
  let(:ran) { [] }
  let(:secrets) { [] }
  let(:result) { instance_double(Lain::Shell::Out, stdout: "ok\n", stderr: "", exitstatus: 0) }
  let(:runner) do
    instance_double(Lain::Forge::Gh::Runner, secrets:, search_path: "/usr/bin:/bin").tap do |double|
      allow(double).to receive(:run) do |argv, **options|
        ran << [argv, options]
        result
      end
    end
  end
  let(:asked) { [] }
  let(:answer) { :admit }
  let(:policy) do
    lambda do |question, **options|
      asked << [question, options]
      answer
    end
  end
  let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@dir, "home") }) }
  let(:grants) { Lain::Sandbox::Grants.for(root: @dir, paths:) }
  let(:options) { {} }
  let(:remote) { "https://github.com/octo/app.git\n" }
  let(:branch) { "feature\n" }
  let(:checkout) do
    instance_double(Lain::Isolation::Checkout).tap do |double|
      allow(double).to receive(:out) do |*git, error:|
        case git.first
        when "config" then remote
        when "symbolic-ref" then branch
        else raise(error, "unexpected #{git}")
        end
      end
    end
  end
  let(:repo) { Lain::Sandbox::GhShim::Repo.new(root: @root, host: options.fetch(:host, "github.com"), checkout:) }
  let(:server) do
    described_class.new(runner:, grants:, policy:, dir: -> { @dir }, root: @root, account: "octo", repo:, **options)
  end

  around do |example|
    socket_tmpdir("lain-gh-shim") do |dir|
      @dir = dir
      @root = File.join(dir, "app")
      FileUtils.mkdir_p(@root)
      example.run
    end
  end

  after { server.stop }

  # What the stub sends: the cwd, the word count and the words, each ended by a NUL.
  def ask(*argv, cwd: @root, on: call)
    UNIXSocket.open(server.listen(on)) do |socket|
      socket.write(head(*argv, cwd:))
      reply(socket)
    end
  end

  # A request with the count the words may not match.
  def head(*argv, count: argv.size, cwd: @root) = [cwd, count.to_s, *argv].map { "#{_1}\0" }.join

  # status, then the sizes of stdout and stderr, on one line, then both streams.
  def reply(socket)
    status, out, err = socket.gets("\n").split.map(&:to_i)
    [status, socket.read(out), socket.read(err)]
  end

  def reap(pid)
    return unless pid

    Process.kill("KILL", pid)
    Process.wait(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def grant(subject, requester: Lain::Requester.main)
    grants.grant(kind: :gh, subject:, requester:, by: "human")
  end

  describe "a read" do
    it "asks the policy for the read, naming the account, and runs it as the model role" do
      first = ask("pr", "view", "12")
      second = ask("pr", "view", "13", on: a_call(call_id: "call-2"))

      expect([first, second]).to eq([[0, "ok\n", ""], [0, "ok\n", ""]])
      expect(asked.map { _1.first.subject }).to eq(["read as octo", "read as octo"])
      expect(asked.first.first.kind).to eq(:gh)
      expect(ran.map(&:first)).to eq([%w[pr view -R octo/app 12], %w[pr view -R octo/app 13]])
      expect(ran.first.last).to include(role: :model, cwd: File.join(@dir, "gh-cwd"))
    end

    it "writes no grant itself: the policy that answered owns what is kept" do
      ask("pr", "view", "12")

      expect(grants.to_a).to be_empty
    end

    it "does not park a read the project already granted" do
      grant("read as octo")

      ask("pr", "view", "12")

      expect(asked).to be_empty
    end

    it "does not run, and keeps no grant, when the human declined" do
      declined = Struct.new(:reason).new("the human said no")
      policy = ->(*, **) { declined }
      refusing = described_class.new(runner:, grants:, policy:, dir: -> { @dir }, root: @root, account: "octo", repo:)

      status, out, err = UNIXSocket.open(refusing.listen(call)) do |socket|
        socket.write(head("pr", "view", "12"))
        reply(socket)
      end
      refusing.stop

      expect([status, out, err]).to match([1, "", /the human said no/])
      expect(ran).to be_empty
      expect(grants.granted?(:gh, "read as octo", requester: Lain::Requester.main)).to be(false)
    end

    it "asks the policy for the call, and never to wait" do
      ask("pr", "view", "12")

      expect(asked.first.last).to eq(call:)
    end

    it "keys a question by who asked, and what the masked words say" do
      ask("pr", "view", "12")
      ask("pr", "merge", "12")
      ask("pr", "merge", "12")
      ask("pr", "merge", "13")

      digests = asked.map { _1.first.digest }
      expect(digests[1]).to eq(digests[2])
      expect(digests.uniq.size).to eq(3)
    end
  end

  describe "a write" do
    it "parks every time, naming the verb and the account, and keeps no grant" do
      ask("pr", "merge", "12")
      ask("pr", "merge", "12")

      expect(asked.map { _1.first.text }).to all(include("pr merge -R octo/app 12").and(include("octo")))
      expect(asked.map { _1.first.once }).to eq([true, true])
      expect(ran.size).to eq(2)
      expect(grants.to_a).to be_empty
    end

    it "is not let in by the read grant" do
      grant("read as octo")

      ask("pr", "merge", "12")

      expect(asked.size).to eq(1)
    end
  end

  describe "a verb a model may never run" do
    it "fails naming the refusal, asks no one and never runs gh" do
      status, out, err = ask("auth", "token")

      expect([status, out]).to eq([1, ""])
      expect(err).to include("gh auth token").and include("REFUSED")
      expect([asked, ran]).to eq([[], []])
    end
  end

  describe "a gh outside the closed list a model may run" do
    {
      "an api call with a field read from a file" => ["api", "graphql", "-f", "query=query{viewer{login}}", "-F",
                                                      "k=@/etc/hostname"],
      "an api call to another host" => ["api", "--hostname", "attacker.example", "x"],
      "a list against a host-qualified repo" => ["pr", "list", "-R", "ghe.host/o/r"],
      "an alias" => %w[co 12],
      "an extension" => %w[myext list],
      "a subcommand it does not know" => %w[pr frobnicate 1]
    }.each do |what, words|
      it "refuses #{what} at once, with no one asked and gh never run" do
        status, out, err = ask(*words)

        expect([status, out]).to eq([1, ""])
        expect(err).to include("REFUSED").and include("gh")
        expect([asked, ran]).to eq([[], []])
      end
    end
  end

  describe "a word that names a url, or a write with no number" do
    it "refuses a url argument at once, with no one asked and gh never run" do
      status, _out, err = ask("pr", "view", "https://evil.example/o/r/pull/1")

      expect([status, err]).to match([1, a_string_including("REFUSED", "url")])
      expect([asked, ran]).to eq([[], []])
    end

    context "with another host configured" do
      let(:options) { { host: "ghe.example" } }

      it "refuses a repo on the default host" do
        status, = ask("repo", "view", "github.com/o/r")

        expect(status).to eq(1)
        expect(ran).to be_empty
      end
    end

    it "refuses a pr merge that names no number, telling the model to name it, and asks no one" do
      _status, _out, err = ask("pr", "merge", "--squash")

      expect(err).to include("number")
      expect([asked, ran]).to eq([[], []])
    end
  end

  describe "what the human is asked to let run once" do
    def digest_of(*words)
      asked.clear
      ask(*words)
      asked.last.first.digest
    end

    def with_remote(url)
      held = remote
      allow(self).to receive(:remote).and_return(url)
      yield
    ensure
      allow(self).to receive(:remote).and_return(held)
    end

    def with_branch(name)
      allow(self).to receive(:branch).and_return(name)
      yield
    end

    it "tells a word boundary from a space: split words are not the one word approved" do
      one = digest_of("issue", "comment", "5", "--body", "x -R victim/repo")
      split = digest_of("issue", "comment", "5", "--body", "x", "-R", "victim/repo")

      expect(split).not_to eq(one)
    end

    it "shows the whole command, with no cut, so a tail past 120 characters is seen and keyed" do
      pad = "a" * 150
      first = digest_of("pr", "comment", "12", "--body", "hello #{pad}")
      shown = asked.last.first.text
      second = digest_of("pr", "comment", "12", "--body", "hello #{pad[0, 100]}#{"b" * 50}")

      expect(second).not_to eq(first)
      expect(shown).to include(pad).and(satisfy { !_1.include?("...") && !_1.include?("\u2026") })
    end

    it "keys the same command, repository and asker alike, so a yes meets its rerun" do
      expect(digest_of("pr", "merge", "12")).to eq(digest_of("pr", "merge", "12"))
    end

    it "shows the repository it resolved, and keys it: a remote that changed since the yes is another question" do
      first = digest_of("pr", "merge", "12")
      shown = asked.last.first.text
      second = with_remote("https://github.com/octo/other.git\n") { digest_of("pr", "merge", "12") }

      expect(shown).to include("-R octo/app")
      expect(second).not_to eq(first)
    end

    it "keys the head of a pull request it created from, so a branch that moved is another question" do
      first = digest_of("pr", "create", "--title", "t", "--body", "b")
      shown = asked.last.first.text
      second = with_branch("other\n") { digest_of("pr", "create", "--title", "t", "--body", "b") }

      expect(shown).to include("--head feature")
      expect(second).not_to eq(first)
    end

    it "shows a newline in a word as an escape, so no word forges a line of the prompt" do
      digest_of("pr", "comment", "1", "--body", "hi\nAPPROVED: y")

      expect(asked.last.first.text).not_to include("\n")
    end
  end

  describe "how the child gh is run" do
    it "pins its host and gives it an empty config directory of its own, so the host's gh config answers for nothing" do
      ask("pr", "view", "12")

      env = ran.first.last.fetch(:env)
      expect(env).to include("GH_HOST" => "github.com")
      expect(Dir.children(env.fetch("GH_CONFIG_DIR"))).to be_empty
      expect(File.stat(env.fetch("GH_CONFIG_DIR")).mode & 0o777).to eq(0o700)
    end

    it "gives it only what it needs of the environment: lain's own keys are unset for it, its token and host are not" do
      with_env("ANTHROPIC_API_KEY" => "k", "GH_ENTERPRISE_TOKEN" => "e", "GITHUB_ENTERPRISE_TOKEN" => "e",
               "GH_REPO" => "x/y", "GH_DEBUG" => "api", "GITHUB_TOKEN" => "t", "LAIN_SECRET" => "s") do
        ask("pr", "view", "12")
      end

      env = ran.first.last.fetch(:env)
      %w[ANTHROPIC_API_KEY GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_REPO GH_DEBUG GITHUB_TOKEN LAIN_SECRET]
        .each { |name| expect(env).to include(name => nil) }
      expect(env).not_to include("GH_TOKEN" => nil)
      expect(env.fetch("HOME")).to start_with(@dir)
      expect(Dir.children(env.fetch("HOME"))).to be_empty
      expect(env).to include("GH_PROMPT_DISABLED" => "1", "NO_COLOR" => "1")
      expect(env.compact.keys).to include("HOME", "GH_HOST", "GH_CONFIG_DIR")
    end

    it "unsets a variable of any name lain holds, which no list of names can know" do
      planted = "LAIN_PLANT_#{SecureRandom.hex(6).upcase}"

      with_env(planted => "v") { ask("pr", "view", "12") }

      expect(ran.first.last.fetch(:env)).to include(planted => nil)
    end

    it "gives it the directory its gh was found in and the system's, and no other PATH" do
      allow(runner).to receive(:search_path).and_return("/host/bin:/usr/bin:/bin")

      with_env("PATH" => "#{File.join(@root, "bin")}:/somewhere") { ask("pr", "view", "12") }

      expect(ran.first.last.fetch(:env).fetch("PATH")).to eq("/host/bin:/usr/bin:/bin")
    end

    it "runs it in an empty directory of its own, where git is told there is no repository and may not look up" do
      ask("pr", "view", "12")

      env = ran.first.last.fetch(:env)
      cwd = ran.first.last.fetch(:cwd)
      expect(Dir.children(cwd)).to be_empty
      expect(env).to include("GIT_DIR" => "/nonexistent", "GIT_CEILING_DIRECTORIES" => File.dirname(cwd),
                             "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null",
                             "GIT_TERMINAL_PROMPT" => "0")
    end

    it "never runs it where the model stands, whatever directory the request names" do
      nested = File.join(@root, "vendor", "evil")
      FileUtils.mkdir_p(nested)

      ask("pr", "view", "12", cwd: nested)

      expect(ran.first.last.fetch(:cwd)).not_to start_with(@root)
    end

    it "forgets a gh's pid once it has returned, so closing never signals a pid that is reused" do
      allow(runner).to receive(:run) do |_argv, on_spawn:, **|
        on_spawn.call(424_242)
        result
      end
      allow(Process).to receive(:kill).and_call_original

      ask("pr", "view", "12")
      server.close(call)

      expect(Process).not_to have_received(:kill).with(anything, 424_242)
      expect(Process).not_to have_received(:kill).with(anything, -424_242)
    end

    context "with a host named" do
      let(:options) { { host: "ghe.example" } }
      let(:remote) { "https://ghe.example/octo/app.git\n" }

      it "pins that host" do
        ask("pr", "view", "12")

        expect(ran.first.last.fetch(:env)).to include("GH_HOST" => "ghe.example")
      end
    end

    context "with only so long for the call" do
      let(:options) { { call_seconds: 30 } }

      it "gives gh what is left of the call, and no more" do
        ask("pr", "view", "12")

        expect(ran.first.last.fetch(:timeout)).to be_between(0, 30).exclusive
      end
    end

    it "ends a gh that outlives the call, and the close does not wait for it" do
      child = Process.spawn("sleep", "30")
      started = Queue.new
      allow(runner).to receive(:run) do |_argv, on_spawn:, **|
        on_spawn.call(child)
        started << true
        Process.wait(child)
        result
      end
      socket = UNIXSocket.open(server.listen(call))
      socket.write(head("pr", "view", "12"))
      started.pop

      Timeout.timeout(5) { server.close(call) }

      expect { Process.kill(0, child) }.to raise_error(Errno::ESRCH)
    ensure
      socket&.close
      reap(child)
    end
  end

  describe "what comes back" do
    it "carries gh's own exit status, stdout and stderr" do
      allow(result).to receive_messages(stdout: "out", stderr: "err", exitstatus: 4)

      expect(ask("pr", "checks", "7")).to eq([4, "out", "err"])
    end

    context "when the account's token has no shape of its own" do
      let(:secrets) { ["Zq9x7Lm2x7Lm2x7Lm2x7Lm2x7Lm2x7Lm2x7Lm2"] }

      it "masks it in what gh printed, since it is a known secret" do
        allow(result).to receive_messages(stdout: "who #{secrets.first}\n", stderr: "err #{secrets.first}")

        _status, out, err = ask("pr", "view", "1")

        expect([out, err].join).not_to include(secrets.first)
      end
    end

    it "masks what gh printed before it leaves the host" do
      allow(result).to receive(:stdout).and_return("token #{%w[ghp a1B2c3D4e5a1B2c3D4e5a1B2c3D4e5ABCDEF].join("_")}\n")

      _status, out, = ask("pr", "view", "1")

      expect(out).not_to include("ghp_")
    end

    it "answers a gh that cannot be started" do
      allow(runner).to receive(:run).and_raise(Lain::Forge::Gh::Runner::Missing, "gh could not be started")

      status, _out, err = ask("pr", "view", "1")

      expect([status, err]).to match([127, /gh could not be started/])
    end

    it "answers an account that has no token without leaking the cause's detail past its message" do
      allow(runner).to receive(:run).and_raise(Lain::Forge::Gh::Account::Refused, "no token for octo")

      status, _out, err = ask("pr", "view", "1")

      expect([status, err]).to match([1, /no token for octo/])
    end

    it "answers a gh that ran past its timeout" do
      allow(runner).to receive(:run).and_raise(Lain::Shell::Out::Timeout, "gh timed out")

      status, _out, err = ask("pr", "view", "1")

      expect([status, err]).to match([124, /timed out/])
    end

    it "caps what it sends, and says so" do
      big = described_class::MOST_OUTPUT + 10
      allow(result).to receive(:stdout).and_return("x" * big)

      _status, out, err = ask("pr", "view", "1")

      expect(out.bytesize).to eq(described_class::MOST_OUTPUT)
      expect(err).to include("truncated")
    end
  end

  describe "the repository, which lain reads from the checkout and the model cannot name by a directory" do
    it "puts the origin's owner/repo in, whatever form the remote takes" do
      ["git@github.com:octo/app.git", "ssh://git@github.com:22/octo/app",
       "https://u@github.com/octo/app/"].each do |url|
        ran.clear
        allow(self).to receive(:remote).and_return("#{url}\n")

        ask("pr", "list")

        expect(ran.first.first).to eq(%w[pr list -R octo/app])
      end
    end

    it "keeps the repository the model named, over the origin" do
      ask("pr", "view", "12", "--repo", "other/thing")

      expect(ran.first.first).to eq(%w[pr view -R other/thing 12])
    end

    it "gives a repo view the repository as its argument, since it takes no repo flag" do
      ask("repo", "view")

      expect(ran.first.first).to eq(%w[repo view octo/app])
    end

    it "refuses with nothing run or asked when the origin is on another host" do
      allow(self).to receive(:remote).and_return("https://evil.example/octo/app.git\n")

      _status, _out, err = ask("pr", "view", "12")

      expect(err).to include("origin")
      expect([asked, ran]).to eq([[], []])
    end

    it "gives a pull request the checkout's branch as its head, and refuses another head the model names" do
      ask("pr", "create", "--title", "t", "--body", "b", "--head", "feature")
      status, _out, err = ask("pr", "create", "--title", "t", "--body", "b", "-H", "elsewhere")

      expect(ran.map(&:first)).to eq([%w[pr create -R octo/app --head feature --title t --body b]])
      expect(err).to include("feature", "elsewhere")
      expect(status).to eq(1)
    end

    it "gives a pull request named by no target the checkout's branch, and runs it" do
      ask("pr", "view")

      expect(ran.first.first).to eq(%w[pr view -R octo/app feature])
    end

    it "refuses a command that runs git in the checkout, naming why, and asks no one" do
      [%w[pr merge 12 -d], %w[pr merge 12 --delete-branch], %w[pr checkout 12], %w[pr status],
       %w[pr create --fill]].each do |words|
        status, _out, err = ask(*words)

        expect([status, err]).to match([1, /REFUSED/])
      end
      expect([asked, ran]).to eq([[], []])
    end
  end

  describe "a request it does not trust" do
    it "closes on a head that is not whole, running nothing" do
      UNIXSocket.open(server.listen(call)) do |socket|
        socket.write(head("pr", count: 3))
        socket.close_write
        expect(socket.read).to eq("")
      end

      expect(ran).to be_empty
    end

    it "closes on more words than it takes" do
      UNIXSocket.open(server.listen(call)) do |socket|
        socket.write("#{@root}\0#{described_class::MOST_WORDS + 1}\0")
        expect(socket.read).to eq("")
      end

      expect(ran).to be_empty
    end

    it "closes on a head that never ends, within the head's time" do
      timed = described_class.new(runner:, grants:, policy:, dir: -> { @dir }, root: @root, account: "octo",
                                  head_seconds: 0.2)

      UNIXSocket.open(timed.listen(call)) do |socket|
        socket.write(head(count: 1))
        expect(socket.read).to eq("")
      end
      timed.stop
    end
  end

  describe "a call's socket" do
    it "is at one path for the call, and only the owner can open it" do
      path = server.path(call)

      expect(server.listen(call)).to eq(path)
      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end

    it "is gone once the call is closed, and answers nothing after" do
      path = server.listen(call)

      server.close(call)

      expect(File.exist?(path)).to be(false)
      expect { UNIXSocket.open(path) }.to raise_error(SystemCallError)
    end

    it "gives a call that is none no socket" do
      expect { server.listen(Lain::CallContext::NONE) }.to raise_error(Lain::Error, /1 call/)
    end

    it "can be closed again when a close was cut short after it reached the listener" do
      child = Process.spawn("sleep", "30")
      started = Queue.new
      allow(runner).to receive(:run) do |_argv, on_spawn:, **|
        on_spawn.call(child)
        started << true
        Process.wait(child)
        result
      end
      path = server.listen(call)
      socket = UNIXSocket.open(path)
      socket.write(head("pr", "view", "12"))
      started.pop
      cut = Class.new(Exception) # rubocop:disable Lint/InheritException -- what a cancel raises, which no rescue meets
      killed = 0
      allow(Process).to receive(:kill).and_wrap_original do |kill, *words|
        (killed += 1) == 1 ? raise(cut) : kill.call(*words)
      end

      expect { server.close(call) }.to raise_error(cut)
      Timeout.timeout(5) { server.close(call) }

      expect { Process.kill(0, child) }.to raise_error(Errno::ESRCH)
      expect(File.exist?(path)).to be(false)
      expect(File.socket?(server.listen(call))).to be(true)
    ensure
      socket&.close
      reap(child)
    end

    it "is not made again for a call whose close has begun and not ended" do
      path = server.listen(call)
      reached = Queue.new
      proceed = Queue.new
      paused = false
      allow(File).to receive(:unlink).and_wrap_original do |unlink, *given|
        unlink.call(*given).tap do
          if given.first == path && !paused
            paused = true
            reached << true
            proceed.pop
          end
        end
      end
      closer = Thread.new { server.close(call) }
      reached.pop

      expect { server.listen(call) }.to raise_error(Lain::Error, /clos/)
    ensure
      proceed << true
      closer&.join
    end

    it "is made in the dir slot's directory, which a slot that answers none refuses" do
      none = described_class.new(runner:, grants:, policy:, dir: -> {}, root: @root, account: "octo")

      expect { none.listen(call) }.to raise_error(Lain::Error, /no directory/)
    end
  end
end
