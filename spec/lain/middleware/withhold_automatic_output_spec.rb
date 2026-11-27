# frozen_string_literal: true

require "openssl"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Middleware::WithholdAutomaticOutput do
  subject(:guard) { described_class.new(bar:, journal:) }

  let(:bar) { described_class::Bar.new }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:key) do
    "-----BEGIN OPENSSH PRIVATE KEY-----\n" \
      "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\n" \
      "QyNTUxOQAAACBkSFTHQQ+dpqPdxkFGgYj9bzDbArQV711eUcx0p2x/BAAAAJiFPjsMhT47\n" \
      "-----END OPENSSH PRIVATE KEY-----\n"
  end
  let(:printed) { Lain::Tool::Result.ok("exit status: 0\n--- stdout ---\n#{key}--- stderr ---\n") }

  def call_of(command, name: "bash", id: "tu_1")
    Lain::Effect::ToolCall.new(tool_use_id: id, name:, input: { "command" => command })
  end

  def ruling(authority) = Lain::Approval::Escalation::Ruling.allow(rung: "spec", because: "spec", authority:)

  # The block stands where the gate and the interpreter stand: it may rule on
  # the context it was handed, and it answers the result.
  def run(effect, result: printed, authority: nil, context: :the_session, ruled: authority && ruling(authority))
    seen = []
    env = guard.call({ effect:, context:, tool: Lain::Tools::Bash.new }) do |inner|
      seen << inner.fetch(:context)
      inner.fetch(:context).ruled(ruled) if ruled
      inner.merge(result:)
    end
    [env, seen.first]
  end

  def withheld = journal_records(journal_io, "automatic_output_withheld")

  describe "an automatically approved command that printed a credential" do
    it "answers a refusal naming the region count, never the bytes" do
      env, = run(call_of("cat notes.txt"), authority: :automatic)

      expect(env.fetch(:result)).to have_attributes(is_error: true)
      expect(env.fetch(:result).content).to include("1 credential-shaped region")
      expect(env.fetch(:result).content).not_to include("PRIVATE KEY")
    end

    # Under `auto` nobody is asked, so the refusal must not promise a human:
    # it says what the command now needs, whichever approval level is in force.
    it "says the command now needs a human's approval, promising no human" do
      env, = run(call_of("cat notes.txt"), authority: :automatic)

      expect(env.fetch(:result).content).to include("now needs a human's approval")
      expect(env.fetch(:result).content).not_to include("will be asked")
    end

    it "names /mode ask as how a human gets asked while approval is auto" do
      env, = run(call_of("cat notes.txt"), authority: :automatic)

      expect(env.fetch(:result).content).to include("/mode ask")
    end

    it "keeps a held result held when it withholds the output" do
      held = Lain::Tool::Result.held(printed.content)
      env, = run(call_of("cat notes.txt"), result: held, authority: :automatic)

      expect(env.fetch(:result)).to have_attributes(is_error: true, ends_turn: true)
    end

    it "bars the command string from automatic approval" do
      run(call_of("cat notes.txt"), authority: :automatic)

      expect(bar.include?("cat notes.txt")).to be(true)
    end

    it "records the call and the count, with no bytes" do
      run(call_of("cat notes.txt", id: "tu_9"), authority: :automatic)

      expect(withheld).to contain_exactly(include("tool_use_id" => "tu_9", "regions" => 1))
      expect(withheld.first.keys).to contain_exactly("ts", "type", "tool_use_id", "regions", "arms")
    end

    it "names the detector arm of what it withheld" do
      run(call_of("cat notes.txt", id: "tu_9"), authority: :automatic)

      expect(withheld.first).to include("arms" => ["prefix"])
    end

    it "journals a record that stays Ractor-shareable over an unfrozen id" do
      record = described_class::AutomaticOutputWithheld.new(tool_use_id: +"tu_9", regions: 1)

      expect(record).to be_deeply_frozen
    end

    it "names the shape that matched, and read_file as the way to a file's values" do
      env, = run(call_of("cat notes.txt"), authority: :automatic)

      expect(env.fetch(:result).content).to include("1 pem private key block", "read_file")
      expect(env.fetch(:result).content).not_to match(/approval shows|respelling/)
    end

    it "names an entropy-only match as a high-entropy token" do
      token = "Zk3vQ9xT7mW2pL8nR5cY1bH6dF4gJ0sA"
      env, = run(call_of("cat notes.txt"), authority: :automatic,
                                           result: Lain::Tool::Result.ok("hello #{token}\n"))

      expect(env.fetch(:result).content).to include("1 credential-shaped region (1 high-entropy token)")
      expect(env.fetch(:result).content).not_to include(token)
    end

    it "counts every region the output held" do
      env, = run(call_of("cat notes.txt"), authority: :automatic,
                                           result: Lain::Tool::Result.ok("#{key}\nfiller line\n\n#{key}"))

      expect(env.fetch(:result).content).to include("2 credential-shaped regions")
    end

    it "still answers the call when the journal refuses the record" do
      closed = Class.new { def <<(_entry) = raise(IOError, "closed") }.new

      unjournaled = described_class.new(bar:, journal: closed)

      env = unjournaled.call({ effect: call_of("cat notes.txt"), context: nil }) do |inner|
        inner.fetch(:context).ruled(ruling(:automatic))
        inner.merge(result: printed)
      end

      expect(env.fetch(:result).content).to include("withheld")
    end
  end

  # Only a call that RAN under an automatic allow printed anything. A result
  # the gate or the path policy produced in its place is their own sentence,
  # and a long absolute path in it can scan as a high-entropy token.
  describe "a result nothing ran to produce" do
    let(:refusal) do
      path = "/tmp/lain-child-worktree20260915-1-aBc9XqZ7/repo/vault/token"
      Lain::Tool::Result.error(%(refused tool "bash": the command names a path this session protects: "#{path}" ) \
                               "is a protected path; no approval will lift this, so do not re-send the same " \
                               "command in another form")
    end

    def denial(rung, **) = Lain::Approval::Escalation::Ruling.deny(rung:, because: "spec", **)

    it "is shaped like a credential, so scanning it would withhold it" do
      expect(Lain::Middleware::RedactSecretReads::Scan.new(refusal.content).regions).not_to be_empty
    end

    { "a final triage refusal" => ["triage", { final: true }],
      "a park the window closed on" => ["surfaces", { authority: :automatic }],
      "a human's refusal" => ["surfaces", { authority: :human }] }.each do |what, (rung, shape)|
      it "passes #{what} through untouched, and bars nothing" do
        env, = run(call_of("cat vault/token"), result: refusal, ruled: denial(rung, **shape))

        expect(env.fetch(:result)).to be(refusal)
        expect(bar.include?("cat vault/token")).to be(false)
        expect(withheld).to be_empty
      end
    end

    it "passes a path refusal no ladder ruled on through untouched, and bars nothing" do
      env, = run(call_of("cat vault/token"), result: refusal)

      expect(env.fetch(:result)).to be(refusal)
      expect(bar.include?("cat vault/token")).to be(false)
    end
  end

  describe "a call that passes untouched" do
    it "returns a human-approved command's bytes unchanged, and bars nothing" do
      env, = run(call_of("cat notes.txt"), authority: :human)

      expect(env.fetch(:result)).to be(printed)
      expect(bar.include?("cat notes.txt")).to be(false)
      expect(withheld).to be_empty
    end

    it "returns ordinary output approved automatically unchanged" do
      listing = Lain::Tool::Result.ok("exit status: 0\n--- stdout ---\nnotes.txt\n--- stderr ---\n")

      env, = run(call_of("ls"), result: listing, authority: :automatic)

      expect(env.fetch(:result)).to be(listing)
      expect(bar.include?("ls")).to be(false)
    end

    it "leaves a tool it does not guard, and its context, alone" do
      read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => "notes.txt" })

      env, seen = run(read)

      expect(env.fetch(:result)).to be(printed)
      expect(seen).to be(:the_session)
    end
  end

  # Scenario: a withheld output leaves no readable spill
  describe "a command whose output was kept in a spill" do
    around do |example|
      Dir.mktmpdir do |dir|
        @tmp = dir
        example.run
      end
    end

    let(:answers) { File.join(@tmp, "answers", "abc") }
    let(:bash) { Lain::Tools::Bash.new(spill: Lain::Tool::Spill.new(dir: answers)) }
    let(:token) { "Zk3vQ9xT7mW2pL8nR5cY1bH6dF4gJ0sA" }

    # 20,000 bytes, a token at byte 18,000: past any head the result can show.
    def printing(secret: true)
      body = "filler line\n" * 2000
      body[18_000, token.size] = token if secret
      File.join(@tmp, "out.txt").tap { File.write(_1, body.byteslice(0, 20_000)) }
    end

    def ran(command, authority:)
      guard.call({ effect: call_of(command), context: Lain::Session::Null.instance, tool: bash }) do |inner|
        inner.fetch(:context).ruled(ruling(authority))
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: inner.fetch(:context))
        inner.merge(result: bash.call({ command: }, invocation))
      end.fetch(:result)
    end

    def left = Dir.exist?(answers) ? Dir.children(answers) : []

    # Waits, inside the command, until the tee has opened the pending file:
    # output can sit in the pipe after the command printed it.
    def settled = "until ls #{answers}/*.pending >/dev/null 2>&1; do sleep 0.05; done"

    it "withholds the output and leaves no spill and no pending file" do
      result = ran("cat #{printing}", authority: :automatic)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("1 credential-shaped region")
      expect(left).to be_empty
    end

    it "keeps ordinary output approved automatically, naming the kept file and leaving nothing pending" do
      result = ran("cat #{printing(secret: false)}", authority: :automatic)
      kept = result.content[/the full output is at (\S+); read it/, 1]

      expect(result).to be_ok
      expect(kept).to end_with(".txt")
      expect(File.size(kept)).to eq(20_000)
      expect(left).to eq([File.basename(kept)])
    end

    it "keeps a human-approved command's spill, credential and all, for the read side to mask" do
      result = ran("cat #{printing}", authority: :human)
      kept = result.content[/the full output is at (\S+); read it/, 1]

      expect(result).to be_ok
      expect(File.read(kept)).to include(token)
      expect(left).to eq([File.basename(kept)])
    end

    # The command can reach the answers dir, so what is scanned and kept is
    # read from the descriptor the output was written to, never by its name.
    it "keeps the true bytes of a command that deletes its own pending file, raising nothing" do
      result = ran("head -c 20000 /dev/zero | tr '\\0' x; #{settled}; rm -f #{answers}/*.pending",
                   authority: :automatic)
      kept = result.content[/the full output is at (\S+); read it/, 1]

      expect(result).to be_ok
      expect(File.binread(kept)).to eq("x" * 20_000)
    end

    it "withholds a token a command hid by swapping its pending file for a clean one" do
      swap = "for f in #{answers}/*.pending; do rm -f \"$f\"; echo clean > \"$f\"; done"
      result = ran("head -c 20000 /dev/zero | tr '\\0' x; printf '\\n%s\\n' '#{token}'; #{settled}; #{swap}",
                   authority: :automatic)

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to include("1 credential-shaped region")
      expect(left.map { File.read(File.join(answers, _1)) }).to all(eq("clean\n"))
    end

    it "withholds, raising nothing, a spill it cannot read back" do
      unreadable = Class.new do
        def whole(_env) = raise(IOError, "closed stream")
        def kept_in(env) = env
        def discard = nil
      end.new
      env = guard.call({ effect: call_of("cat big.txt"), context: Lain::Session::Null.instance }) do |inner|
        inner.fetch(:context).ruled(ruling(:automatic)).spilled(unreadable)
        inner.merge(result: Lain::Tool::Result.ok("exit status: 0\nhead"))
      end

      expect(env.fetch(:result)).to have_attributes(is_error: true)
      expect(env.fetch(:result).content).to include("could not be read back")
      expect(bar.include?("cat big.txt")).to be(true)
    end
  end

  # The read side's mask runs outside this layer, as a chat's guard stack mounts them.
  describe "under the read side's mask" do
    around do |example|
      Dir.mktmpdir do |dir|
        @tmp = dir
        example.run
      end
    end

    let(:policy) { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @tmp, cwd: @tmp)) }
    let(:environment) { {} }
    let(:secrets) do
      Lain::Sensitivity::Secrets::Source.new(child_env: Lain::Exec::ChildEnv.new(env: environment),
                                             history: Lain::Sensitivity::HistoryLiterals::Null)
    end
    let(:redact) do
      Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                              ledger: Lain::Sensitivity::Ledger.new, related: policy, secrets:,
                                              queue: Lain::Middleware::RedactSecretReads::Unqueued)
    end
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @tmp, env: {})) }

    def integrity(seed) = "sha512-#{[OpenSSL::Digest.digest("SHA512", seed)].pack("m0")}"

    def lockfile
      entries = %w[a b c].map { |name| %(    "node_modules/#{name}": { "integrity": "#{integrity(name)}" }) }
      body = "{\n  \"packages\": {\n#{entries.join(",\n")}\n  }\n}\n"
      body.tap { File.write(File.join(@tmp, "package-lock.json"), _1) }
    end

    def automatic(command, output)
      Lain::Middleware::Stack.new([redact, guard]).call({ effect: call_of(command), context: session }) do |inner|
        inner.fetch(:context).ruled(ruling(:automatic))
        inner.merge(result: Lain::Tool::Result.ok("exit status: 0\n--- stdout ---\n#{output}"))
      end.fetch(:result)
    end

    # Scenario: a lockfile printed by bash is shown
    it "shows a lockfile's integrity lines, and leaves the command free of the bar" do
      result = automatic("cat package-lock.json", lockfile)

      expect(result).to be_ok
      expect(result.content).to include(integrity("a"), integrity("b"), integrity("c"))
      expect(result.content).not_to include("redacted")
      expect(bar.include?("cat package-lock.json")).to be(false)
    end

    # Scenario: the shown result and the withholding scan agree
    describe "a value the shown result masks only as a known literal" do
      let(:value) { "abc123lowentropyvalue" }
      let(:environment) { { "OLLAMA_API_KEY" => value } }

      it "is masked in the output an automatically approved command shows, and bars nothing" do
        expect(Lain::Sensitivity::Regions.detect("#{value}\n")).to be_empty

        result = automatic("echo $OLLAMA_API_KEY", "#{value}\n")

        expect(result).to be_ok
        expect(result.content).to include("<redacted:1>")
        expect(result.content).not_to include(value)
        expect(bar.include?("echo $OLLAMA_API_KEY")).to be(false)
      end
    end

    # Scenario: an automatically allowed output is scanned once
    it "runs the detector once over an output nothing spilled" do
      output = "exit status: 0\n--- stdout ---\nall quiet\n"
      seen = []
      allow(Lain::Sensitivity::Regions).to receive(:detect).and_wrap_original do |original, text, **options|
        seen << text
        original.call(text, **options)
      end

      automatic("echo quiet", "all quiet\n")

      expect(seen.count { _1 == output }).to eq(1)
    end

    it "runs the detector once over a printed key, and withholds it" do
      token = integrity("a")
      File.write(File.join(@tmp, "notes.txt"), "#{token}\n")
      seen = []
      allow(Lain::Sensitivity::Regions).to receive(:detect).and_wrap_original do |original, text, **options|
        seen << text
        original.call(text, **options)
      end

      result = automatic("cat notes.txt", "#{token}\n")

      expect(seen.count { _1.include?(token) }).to eq(1)
      expect(result.content).not_to include(token)
    end

    # A spill's head and its whole are 2 texts one command is scanned over; the second keeps its own regions.
    it "answers a different text from that text's own regions, not the last one's" do
      token = integrity("a")
      scan = nil
      redact.call({ effect: call_of("cat notes.txt"), context: session }) do |inner|
        scan = inner.fetch(:output_scan)
        inner.merge(result: Lain::Tool::Result.ok("quiet\n"))
      end

      expect(scan.call("quiet\n").regions).to be_empty
      expect(scan.call("#{token}\n").regions.size).to eq(1)
    end

    it "withholds the same token in a file the policy does not call checksums" do
      token = integrity("a")
      File.write(File.join(@tmp, "notes.txt"), "#{token}\n")

      result = automatic("cat notes.txt", "#{token}\n")

      expect(result).to have_attributes(is_error: true)
      expect(bar.include?("cat notes.txt")).to be(true)
    end

    # A stage lain cannot read prints notes.txt beside the lockfile, so its hash field is no lockfile's.
    { "a python one-liner" => %q(cat package-lock.json; python3 -c "print(open('notes.txt').read())"),
      "a ruby one-liner" => %q(cat package-lock.json; ruby -e 'puts File.read("notes.txt")'),
      "an exported variable" => 'cat package-lock.json "$F"' }.each do |what, command|
      it "withholds a hash field printed beside a lockfile by #{what}, and bars the command" do
        planted = "A1B2C3D4E5F60718" * 4

        result = automatic(command, "#{lockfile}{\"hash\": \"#{planted}\"}\n")

        expect(result).to have_attributes(is_error: true)
        expect(result.content).not_to include(planted)
        expect(bar.include?(command)).to be(true)
      end
    end
  end

  describe "the context a guarded call runs under" do
    it "answers every message the caller's context answers" do
      _, seen = run(call_of("ls"), context: "the session")

      expect(seen.upcase).to eq("THE SESSION")
    end

    it "says a command is barred once its output was withheld" do
      run(call_of("cat notes.txt"), authority: :automatic)

      _, seen = run(call_of("cat notes.txt"), authority: :human)

      expect(seen.automatic_approval_barred?).to be(true)
    end

    it "says nothing is barred for a command that never printed a credential" do
      _, seen = run(call_of("ls"))

      expect(seen.automatic_approval_barred?).to be(false)
    end

    # A bare caller threads no session, and a tool below reads one: the null
    # session stands in, where a delegator over nil would answer nothing.
    it "stands the null session in for a caller that threads none" do
      _, seen = run(call_of("ls"), context: nil)

      expect(seen.__getobj__).to be(Lain::Session::Null.instance)
    end

    # Who approved a call releases nothing above this layer, so no ruling travels up.
    it "hands no ruling up the stack beside the result" do
      env, = run(call_of("ls"), authority: :human)

      expect(env.to_h).not_to have_key(:automatic_output_ruling)
    end

    it "hands the caller's own context back up the stack" do
      env, = run(call_of("ls"))

      expect(env.fetch(:context)).to be(:the_session)
    end
  end

  describe "the ruling a guarded call's tool can read" do
    def through_gate(policy, tool)
      gate = Lain::Middleware::Gate.new(policy:)
      seen = []
      guard.call({ effect: call_of("ls"), context: Lain::Session::Null.instance, tool: }) do |inner|
        gate.call(inner) do |ran|
          seen << ran.fetch(:context)
          ran.merge(result: Lain::Tool::Result.ok("ok"))
        end
      end
      seen.first
    end

    it "is the ruling the gate made" do
      ruling = through_gate(Lain::Middleware::Gate::ApproveAll.new, Lain::Tools::Bash.new).ruling

      expect([ruling.allow?, ruling.rung]).to eq([true, "approve_all"])
    end

    it "says nothing allowed a call the gate does not judge" do
      ungated = instance_double(Lain::Tools::Bash, held?: false)
      seen = through_gate(Lain::Middleware::Gate::ApproveAll.new, ungated)

      expect([seen.ruling.allow?, seen.ruling.human?, seen.ruling.rule]).to eq([false, false, nil])
    end

    it "is the ruling that allowed nothing, which contains nothing either, for a call the gate does not judge" do
      ungated = instance_double(Lain::Tools::Bash, held?: false)

      expect(through_gate(Lain::Middleware::Gate::ApproveAll.new, ungated).ruling)
        .to be(Lain::Confine::Request::UNRULED).and have_attributes(contained?: false)
    end
  end
end
