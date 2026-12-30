# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::CheckoutSecrets, :seam do
  include_context "with a part under a real unit"

  let(:unit) { unit_for(limits: Lain::Limits::None) }
  let(:call) { Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", checkout: :rw, root: checkout) }
  let(:env_local) { File.join(checkout, ".env.local") }
  let(:server_pem) { File.join(checkout, "keys", "server.pem") }

  before do
    FileUtils.mkdir_p(File.join(checkout, "keys"))
    File.write(env_local, "old env bytes\n")
    File.write(server_pem, "old pem bytes\n")
    File.write(File.join(checkout, "README"), "readme\n")
  end

  def run(command, at: call)
    Lain::CallContext.within(at) { exec.call(command:, cwd: checkout, env: {}, timeout: 15) }
  end

  def part = unit.parts.grep(described_class).sole

  def at(argv, words) = argv.each_cons(words.size).find_index { _1 == words }

  def decoy_at(argv, path)
    argv.each_cons(3).find_index { |option, _, target| option == "--ro-bind" && target == path }
  end

  def argv_for(given = call)
    Lain::Sandbox::Argv.for(unit.parts, given, term: %w[true], home: unit.home, masks: unit.masks, chdir: checkout)
  end

  describe "a write to a masked file" do
    [["echo x > .env.local", ".env.local"], ["rm keys/server.pem", "keys/server.pem"],
     ["mv .env.local moved", ".env.local"], ["sed -i s/a/b/ .env.local", ".env.local"],
     ["mv keys keys2", "keys/server.pem"]].each do |command, named|
      it "fails for #{command}, keeps the host file, names #{named} as a decoy, and asks nothing" do
        unit.start
        capture = run(command)

        expect(capture.exit_status).not_to eq(0)
        expect([File.read(env_local), File.read(server_pem)]).to eq(["old env bytes\n", "old pem bytes\n"])
        expect(capture.stderr).to include("#{named} is a secret file the sandbox shows as a decoy, so the write " \
                                          "to it was refused and the file on disk is unchanged.")
        expect(journal.events.grep(Lain::Telemetry::LeaveRequested)).to eq([])
      end
    end
  end

  describe "the argv" do
    let(:outside) { File.realpath(Dir.mktmpdir("checkout-secrets-outside", "/var/tmp")) }
    let(:creds) { File.join(outside, ".env") }

    before do
      File.write(creds, "outside bytes\n")
      File.symlink(".env.local", File.join(checkout, "notes.txt"))
      File.symlink(creds, File.join(checkout, "creds"))
      FileUtils.mkdir_p(File.join(checkout, ".github", "workflows"))
      File.write(File.join(checkout, ".github", "workflows", "ci.yml"), "on: push\n")
      File.write(File.join(checkout, ".github", "workflows", ".env"), "workflow bytes\n")
    end

    after { FileUtils.remove_entry(outside) }

    def run_later_words(given = call) = unit.parts.grep(Lain::Sandbox::RunLaterBinds).sole.binds(given)

    it "binds each decoy after the checkout and every run-later word, a nested one after its parent" do
      unit.start
      part.arm(call)
      argv = argv_for
      after_earlier = [at(argv, ["--bind", checkout, checkout]), at(argv, run_later_words) + run_later_words.size]

      decoys = [env_local, server_pem, creds].map { decoy_at(argv, _1) }
      expect(decoys).to all(be > after_earlier.max)
      expect(at(argv, ["--bind", File.join(checkout, "keys"), File.join(checkout, "keys")])).to be < decoys[1]
      expect { Lain::Sandbox::Pinning.check(argv) }.not_to raise_error
    ensure
      part.after(call, journal:)
    end

    it "binds no parent of its own over a run-later directory or inside one" do
      unit.start
      part.arm(call)
      words = part.binds(call)

      github = File.join(checkout, ".github")
      expect(words.each_slice(3).select { _1.first == "--bind" }.map { _1[1] })
        .to eq([File.join(checkout, "keys")])
      expect(decoy_at(words, File.join(github, "workflows", ".env"))).not_to be_nil
      expect { Lain::Sandbox::Pinning.check(argv_for) }.not_to raise_error
    ensure
      part.after(call, journal:)
    end

    it "pins each chain at its shallowest directory alone, and a rename beneath it still reads the decoy" do
      deep = File.join(checkout, "a", "b", "c", ".env").tap { FileUtils.mkdir_p(File.dirname(_1)) }
      File.write(deep, "deep secret\n")
      File.write(File.join(checkout, "a", "b", ".env.local"), "near secret\n")
      unit.start
      part.arm(call)
      parents = part.binds(call).each_slice(3).select { _1.first == "--bind" }.map { _1[1] }
      part.after(call, journal:)

      capture = run("mv a/b a/x && cat a/x/c/.env a/x/.env.local", at: call.with(call_id: "call-mv"))

      expect(parents).to eq([File.join(checkout, "a"), File.join(checkout, "keys")])
      expect { Lain::Sandbox::Pinning.check(argv_for) }.not_to raise_error
      expect(capture.stdout).not_to include("secret")
    end

    it "binds the parent read-only for a read-only call" do
      ro = call.with(call_id: "call-ro", checkout: :ro)
      unit.start
      part.arm(ro)

      expect(at(part.binds(ro), ["--ro-bind", File.join(checkout, "keys"), File.join(checkout, "keys")])).to eq(0)
      expect { Lain::Sandbox::Pinning.check(argv_for(ro)) }.not_to raise_error
    ensure
      part.after(ro, journal:)
    end

    it "binds no parent while a lease's overlay is on" do
      overlaid = described_class.new(**part_options(overlaid: -> { true }))

      expect(overlaid.binds(call).each_slice(3).map(&:first)).not_to include("--bind")
      expect(decoy_at(overlaid.binds(call), server_pem)).not_to be_nil
    end
  end

  def part_options(**overrides)
    { root: checkout, list: Lain::Confine::MaskList.new(root: checkout, policy: sensitivity, journal:),
      hidden_roots: Lain::Sandbox::Argv.roots(@home), overlaid: -> { false }, earlier: ->(_call) { [] },
      decoy_files: Lain::Sandbox::DecoyFiles.new(dir: File.join(@home, "decoys")), journal:, **overrides }
  end

  it "journals once, and binds nothing for, a mask that lands on the checkout itself" do
    list = Struct.new(:masks) { def prime = self }
                 .new([Lain::Sensitivity::Policy::Mask.new(path: checkout, reason: :link)])
    over = described_class.new(**part_options(list:))

    words = [over.binds(call), over.binds(call)]

    expect(words).to eq([[], []])
    expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:requirer)).to eq([checkout])
  end

  it "primes the list as it starts, off the first call" do
    primed = []
    list = Struct.new(:masks) { define_method(:prime) { primed << :primed } }.new([])

    described_class.new(**part_options(list:)).start

    expect(primed).to eq([:primed])
  end

  it "binds nothing for a mask outside the checkout under a directory the sandbox starts empty" do
    hidden = File.join(@home, "elsewhere", ".env").tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, "x\n") }
    list = Struct.new(:masks) do
      def prime
        self
      end
    end.new([Lain::Sensitivity::Policy::Mask.new(path: hidden, reason: :name)])

    expect(described_class.new(**part_options(list:)).binds(call)).to eq([])
  end

  it "lays a lease call's decoys in a layer of their own and removes it when the call ends" do
    overlaid = described_class.new(**part_options(overlaid: -> { true }))
    overlaid.arm(call)
    layer = overlaid.layer_for(call).words.last

    expect(File.binread(File.join(layer, ".env.local"))).to eq("")
    overlaid.after(call, journal:)
    expect(File.exist?(layer)).to be(false)
  end

  describe "a masked file with another hard link" do
    it "decoys every listed name of the file, whichever name the list masks" do
      File.link(env_local, File.join(checkout, "plain.txt"))
      unit.start

      expect(run("cat plain.txt .env.local").stdout).to eq("")
    end

    it "fails the call closed when find cannot walk the whole checkout, though it found every link" do
      File.link(env_local, File.join(checkout, "plain.txt"))
      FileUtils.mkdir_p(shut = File.join(checkout, "shut"))
      File.chmod(0o000, shut)
      unit.start

      expect { run("true") }.to raise_error(described_class::UnfoundLink, /2 hard links, 0 of them/)
    ensure
      File.chmod(0o755, shut) if shut
    end

    it "decoys every link a bind mount shows twice, since it finds more names than links" do
      File.link(env_local, File.join(checkout, "plain.txt"))
      allow(Lain::Shell::Out).to receive(:new).and_wrap_original do |original, *argv, **options|
        doubled = ["sh", "-c", 'find "$@"; find "$@"', "sh", *argv.drop(1)]
        original.call(*(argv.first == "find" ? doubled : argv), **options)
      end
      unit.start

      expect(run("cat plain.txt .env.local").stdout).to eq("")
    end

    it "searches no link of a masked file outside the checkout" do
      Dir.mktmpdir("outside-mask") do |made|
        outside = File.join(made, ".env")
        File.write(outside, "SECRET=1\n")
        File.link(outside, File.join(made, "other"))
        list = Struct.new(:masks) { def prime = self }
                     .new([Lain::Sensitivity::Policy::Mask.new(path: outside, reason: :link)])
        # No root starts empty, so the mask outside the checkout is one the root bind would show.
        part = described_class.new(**part_options(list:, hidden_roots: []))

        part.arm(call)

        expect(part.binds(call).each_slice(3).map(&:last)).to include(outside)
      ensure
        part&.after(call, journal:)
      end
    end

    it "fails the call closed, naming the file, when one of its hard links lies outside the checkout" do
      File.link(env_local, File.join(@home, "outside-link"))
      unit.start

      expect do
        run("true")
      end.to raise_error(described_class::UnfoundLink,
                         /\.env\.local is a secret file with 2 hard links, 1 of them in the checkout/)
    end
  end

  # GNU sed 4.9 names only the file it staged the edit in, never the decoy it could not replace.
  describe "sed -i refused in words that name no target" do
    def noted(command, stderr)
      unit.start
      part.arm(call)
      capture = Lain::Exec::Capture.new(exit_status: 4, stdout: "", stderr:, size: stderr.bytesize, ceiling: 10_000)
      part.after(call, capture:, command:, cwd: checkout, journal:).grep(/the write to it was refused/)
    end

    def busy(dir) = "sed: cannot rename #{dir}/sedT90x82: Device or resource busy\n"

    def refusal_of(path) = format(described_class::REFUSED, path:)

    it "names the decoy the command named beside the staged file" do
      expect(noted("sed -i s/a/b/ keys/server.pem", busy("keys"))).to eq([refusal_of("keys/server.pem")])
    end

    it "names none where the command also named another file there, which the refusal may be about" do
      expect(noted("sed -i s/a/b/ .env.local README", busy("."))).to eq([])
    end

    it "names none where the staged file is not beside a decoy the command named" do
      expect(noted("sed -i s/a/b/ .env.local", busy("keys"))).to eq([])
    end
  end

  describe "a masked path the command names" do
    it "says once that each one reads as a decoy, and asks nothing" do
      unit.start
      capture = run("cat .env.local .env.local keys/server.pem README")

      notes = capture.stderr.scan(/[^;\[\]]*masked in the sandbox and reads as empty\./).map(&:strip)
      expect(notes).to eq([format(Lain::Exec::Sandboxed::NAMED_EMPTY, path: ".env.local"),
                           format(Lain::Exec::Sandboxed::NAMED_EMPTY, path: "keys/server.pem")])
      expect(journal.events.grep(Lain::Telemetry::LeaveRequested)).to eq([])
    end

    it "says nothing of a masked path the command does not name" do
      unit.start

      expect(run("cat README").stderr).not_to include("masked in the sandbox")
    end
  end

  it "reuses its snapshot while the list and the files hold, and takes a new one when a secret appears" do
    counted = Class.new(SimpleDelegator) do
      attr_reader :asked

      def entries(masks)
        (@asked ||= []) << masks.size
        __getobj__.entries(masks)
      end
    end.new(Lain::Confine::Decoys.new)
    cached = described_class.new(**part_options(decoys: counted))
    calls = Array.new(3) { |index| call.with(call_id: "call-#{index}") }
    sleep 0.05 # past the clock tick a file just written is judged afresh in

    calls.first(2).each do |each_call|
      cached.arm(each_call)
      cached.after(each_call, journal:)
    end
    File.write(File.join(checkout, ".env.staging"), "staging\n")
    cached.arm(calls.last)

    expect(cached.binds(calls.last).each_slice(3).map(&:last)).to include(File.join(checkout, ".env.staging"))
    expect(counted.asked).to eq([2, 3])
  ensure
    cached&.after(calls.last, journal:)
  end

  it "fails the call closed when the policy raises, with nothing spawned" do
    policy = Class.new(SimpleDelegator) { def mask_paths(*, **) = raise(Lain::Error, "the policy broke") }
                  .new(sensitivity.call)
    unit = unit_for(sensitivity: -> { policy }, limits: Lain::Limits::None)
    units = Lain::Sandbox::Units.new(chat: -> { unit })
    spawned = []
    recording = Class.new(SimpleDelegator) do
      define_method(:call) do |**given|
        spawned << given
        __getobj__.call(**given)
      end
    end
    inner = recording.new(Lain::Exec::Local.new)

    expect do
      Lain::CallContext.within(call) do
        Lain::Sandbox::Exec.new(inner:, units:).call(command: "cat README", cwd: checkout, env: {}, timeout: 15)
      end
    end.to raise_error(Lain::Error, /the policy broke/)
    expect(spawned).to eq([])
  end
end
