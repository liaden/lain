# frozen_string_literal: true

require "fileutils"
require "pathname"
require "rbconfig"
require "shellwords"
require "tmpdir"

# Runs real commands through the production construction path, in a plain
# directory standing in for a checkout: the command never asks git anything.
RSpec.describe Lain::Isolation::Verifier::Command, :seam do
  around do |example|
    Dir.mktmpdir("lain-verifier-command") do |dir|
      @dir = File.realpath(dir)
      FileUtils.mkdir_p(checkout)
      example.run
    end
  end

  let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@dir, "state"), "HOME" => @dir }) }
  let(:checkout) { File.join(@dir, "checkout") }
  let(:sha) { "0123456789ab#{"f" * 28}" }
  let(:candidate) { Lain::Isolation::Candidate.new(sha:, path: checkout) }

  let(:notices) { [] }
  # The commands outside "inside the host box" write beside the checkout and read the spec's own lock file,
  # which a real box hides.
  let(:box) do
    Class.new do
      def confined? = true

      def wrap(argv, env:, **) = Lain::Isolation::HostBox::Wrapped.new(argv:, env:)

      def audited(_cwd, **) = yield
    end.new
  end
  let(:suite_lock) { File.join(paths.state_home, "locks", "suite.lock") }

  before { allow(Lain::Isolation::HostBox).to receive(:detect).and_return(box) }

  def verifier(argv, **table)
    settings = { "verify" => argv }.merge(table.transform_keys(&:to_s))
    isolation = Lain::Config::Isolation.from(settings, path: nil)
    Lain::Isolation::Verifier.from(isolation, paths:, notice: notices.method(:<<))
  end

  def gone?(pid)
    Process.kill(0, pid)
    File.read("/proc/#{pid}/stat").split[2] == "Z"
  rescue Errno::ESRCH, Errno::ENOENT
    true
  end

  def drainer_script
    File.join(@dir, "verifying-child.rb").tap do |script|
      File.write(script, <<~RUBY)
        require "lain"
        paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => ARGV[1], "HOME" => ARGV[2] })
        isolation = Lain::Config::Isolation.from({ "verify" => ["sh", "-c", ARGV[3]] }, path: nil)
        if ARGV[5] == "unboxed"
          Lain::Isolation::HostBox.define_singleton_method(:detect) { |**| Lain::Isolation::HostBox::EnvOnly }
        end
        Lain::Isolation::Verifier.from(isolation, paths:).call(Lain::Isolation::Candidate.new(sha: ARGV[4], path: ARGV[0]))
      RUBY
    end
  end

  it "fails with the last 40 lines of what the command printed" do
    verification = verifier(["sh", "-c", "seq 1 100; exit 1"]).call(candidate)

    lines = verification.detail.lines.map(&:strip)
    expect([verification.outcome, verification.tip]).to eq([:failed, sha])
    expect(lines).to include("61", "100")
    expect(lines).not_to include("60")
  end

  it "keeps a failure's detail readable when the command printed bytes that are not UTF-8" do
    verification = verifier(["sh", "-c", "printf 'caf\\303\\251 \\377\\n'; exit 2"]).call(candidate)

    expect([verification.detail.valid_encoding?, verification.detail]).to match([true, /café /])
  end

  it "keeps the stdout summary when stderr is noisy, each stream's tail labelled" do
    script = "echo '3 examples, 1 failure'; i=0; while [ $i -lt 45 ]; do echo noise >&2; i=$((i+1)); done; exit 1"

    detail = verifier(["sh", "-c", script]).call(candidate).detail

    expect(detail).to match(/stdout.*\n3 examples, 1 failure\n.*stderr.*\n(noise\n){40}\z/m)
  end

  it "fails a program that cannot run, naming the command as a shell would spell it" do
    argv = [File.join(@dir, "no-such-suite"), "a b"]

    verification = verifier(argv).call(candidate)

    expect([verification.outcome, verification.detail])
      .to match([:failed, /\A`#{Regexp.escape(Shellwords.join(argv))}` could not run: No such file/])
  end

  it "fails a command killed by a signal, saying so" do
    verification = verifier(["sh", "-c", "echo dying; kill -9 $$"]).call(candidate)

    expect([verification.outcome, verification.detail]).to match([:failed, /killed by a signal.*dying/m])
  end

  describe "saying how a boxed run was confined" do
    let(:sentence) { "The box ran it with no network and no home, and sees only the repo and the toolchains." }

    it "tells a failed run, once, so a resolve or missing-file failure reads as the box" do
      detail = verifier(["sh", "-c", "echo gone >&2; exit 7"]).call(candidate).detail

      expect([detail.scan(sentence).size, detail]).to match([1, /exited 7\. #{Regexp.escape(sentence)}\n.*gone/m])
    end

    it "tells a run killed by a signal" do
      expect(verifier(["sh", "-c", "kill -9 $$"]).call(candidate).detail).to include(sentence)
    end

    it "tells a run that timed out" do
      detail = verifier(%w[sleep 30], verify_timeout: 1).call(candidate).detail

      expect(detail).to include(sentence)
    end

    it "stays silent on a pass" do
      expect(verifier(["true"]).call(candidate).detail).to eq("")
    end
  end

  describe "the git dir the audit sealed" do
    let(:sentinel) { Object.new }
    let(:box) { instance_double(Lain::Isolation::HostBox, confined?: true) }

    before do
      allow(box).to receive(:audited).and_yield(sentinel)
      allow(box).to receive(:wrap) { |argv, env:, **| Lain::Isolation::HostBox::Wrapped.new(argv:, env:) }
    end

    it "is the one the box is asked to wrap with" do
      verifier(["true"]).call(candidate)

      expect(box).to have_received(:wrap).with(anything, hash_including(git: sentinel))
    end
  end

  { "moved" => Lain::Sandbox::Pinning::Moved.new(dest: "/p/a/b", path: "/p/a", found: "is a link"),
    "unreadable" => Lain::Sandbox::Pinning::Unreadable.new("bwrap's --made-up cannot be placed") }.each do |what, error|
    it "fails a candidate whose box was refused as #{what}, with the sentence, and runs nothing" do
      allow(box).to receive(:wrap).and_raise(error)
      marker = File.join(@dir, "ran")

      verification = verifier(["touch", marker]).call(candidate)

      expect([verification.outcome, verification.detail, File.exist?(marker)])
        .to match([:failed, a_string_including("could not run", error.message), false])
    end
  end

  it "fails a candidate whose path is not a directory, creating nothing there" do
    missing = File.join(@dir, "gone")

    verification = verifier(%w[true]).call(Lain::Isolation::Candidate.new(sha:, path: missing))

    expect([verification.outcome, verification.detail, File.exist?(missing)])
      .to match([:failed, /#{Regexp.escape(missing)}.*not a directory/, false])
  end

  it "fails, rather than raising, when even the checkout's tmp is a file" do
    File.write(File.join(paths.state_home.tap { FileUtils.mkdir_p(_1) }, "verify"), "in the way")
    allow(Dir).to receive(:tmpdir).and_return(File.join(checkout, "elsewhere"))
    File.write(File.join(checkout, "tmp"), "in the way")

    verification = verifier(%w[true]).call(candidate)

    expect([verification.outcome, verification.detail]).to match([:failed, /could not run: File exists/])
  end

  it "runs in the expanded checkout when the candidate names it relatively" do
    relative = Lain::Isolation::Candidate.new(sha:, path: Pathname(checkout).relative_path_from(Dir.pwd).to_s)

    script = "test \"$PWD\" = #{checkout} && test -d \"$TMPDIR\""

    verification = verifier(["sh", "-c", script]).call(relative)

    expect(verification.outcome).to eq(:passed)
  end

  it "fails a command over its timeout, naming it, and leaves nothing of it running" do
    pid_file = File.join(@dir, "child.pid")

    script = "echo started; sleep 5 & echo $! > #{pid_file}; wait"
    verification = verifier(["sh", "-c", script], verify_timeout: 1).call(candidate)

    expect([verification.outcome, verification.detail]).to match([:failed, /timed out.*\nstarted\n/m])
    pid = Integer(File.read(pid_file))
    expect(wait_until(reason: "the timed-out command's child to die") { gone?(pid) }).to be(true)
  end

  it "sweeps what a killed run left in the state directory, where its own TMPDIR is made" do
    left = File.join(paths.state_home, "verify", "#{Lain::Isolation::Verifier::StaleGroup::TMP_PREFIX}0123abcd")
    FileUtils.mkdir_p(left)
    File.utime(0, 0, left)
    out = File.join(@dir, "tmpdir.out")

    verifier(["sh", "-c", "printf %s \"$TMPDIR\" > #{out}"]).call(candidate)

    expect([File.exist?(left), File.dirname(File.read(out))]).to eq([false, File.realpath(File.dirname(left))])
  end

  it "gives the command its own owner-only TMPDIR outside the checkout and no GIT_ context, then removes it" do
    out = File.join(@dir, "env.out")
    script = "printf '%s\\n' \"$TMPDIR\" \"${GIT_INDEX_FILE-absent}\" \"$(stat -c %a \"$TMPDIR\")\" > #{out}"

    verification = with_env("GIT_INDEX_FILE" => "/elsewhere/index") { verifier(["sh", "-c", script]).call(candidate) }

    tmp, git, mode = File.readlines(out, chomp: true)
    expect([verification.outcome, git, mode, File.basename(tmp), tmp.start_with?("#{checkout}/"), File.exist?(tmp)])
      .to match([:passed, "absent", "700", /\Alain-verify-\h{8}\z/, false, false])
  end

  it "hides the caller's GIT_OBJECT_DIRECTORY from the command" do
    out = File.join(@dir, "objects.out")
    script = "printf '%s' \"${GIT_OBJECT_DIRECTORY-absent}\" > #{out}"

    with_env("GIT_OBJECT_DIRECTORY" => "/elsewhere/objects") { verifier(["sh", "-c", script]).call(candidate) }

    expect(File.read(out)).to eq("absent")
  end

  it "runs while holding the suite lock" do
    lock = File.join(paths.state_home, "locks", "suite.lock")

    verification = verifier(["sh", "-c", "grep -q pid=#{Process.pid} #{lock}"]).call(candidate)

    expect(verification.outcome).to eq(:passed)
  end

  it "tells the command the suite lock is already held, so a nested suite run does not wait on it" do
    out = File.join(@dir, "held.out")

    verifier(["sh", "-c", "printf '%s' \"${LAIN_SUITE_LOCK_HELD-absent}\" > #{out}"]).call(candidate)

    expect(File.read(out)).to eq("1")
  end

  it "says once, through its notice, who holds the suite lock when the wait outlasts the patience" do
    release = Queue.new
    held = Queue.new
    FileUtils.mkdir_p(File.dirname(suite_lock))
    lock = Lain::FileLock.new(suite_lock, label: "the suite lock", patience: 0.1)
    holder = Thread.new { lock.hold { (held << true) && release.pop } }
    held.pop
    command = described_class.new(%w[true], timeout: 5, lock:, state_home: paths.state_home,
                                            notice: notices.method(:<<),
                                            shell_out_factory: Lain::Shell::Out.public_method(:new))
    verifying = Thread.new { command.call(candidate) }

    wait_until(timeout: 2, reason: "the waiting verify to say who holds the suite lock") { !notices.empty? }
    release << true
    holder.join
    verification = verifying.value

    said = /\Awaiting on pid=#{Process.pid} command=.* for the suite lock \(#{Regexp.escape(suite_lock)}\)\z/
    expect([verification.outcome, notices]).to match([:passed, [said]])
  end

  describe "inside the host box" do
    let(:box) { Lain::Isolation::HostBox.detect }
    let(:probe) { Lain::Liveness::Probe.new }
    let(:real_home) { Dir.home }

    before do
      allow(Lain::Isolation::HostBox).to receive(:detect).and_call_original
      SandboxGate.require!(:confined, probe: box)
    end

    it "gives the command a tmpfs home and no network" do
      secret = File.join(real_home, ".lain-t53-#{Process.pid}")
      File.write(secret, "real home")
      script = "ls -A \"$HOME\" > #{checkout}/home.out; exec 2> #{checkout}/net.out 3<>/dev/tcp/1.1.1.1/80"

      verification = verifier(["bash", "-c", script]).call(candidate)

      home = File.readlines(File.join(checkout, "home.out"), chomp: true)
      expect([verification.outcome, home.grep(/\A\.lain-t53-/), File.read(File.join(checkout, "net.out"))])
        .to match([:failed, [], /Network is unreachable/])
    ensure
      FileUtils.rm_f(secret)
    end

    it "reads a key in a home the spec made as absent, and the failed verify carries the failing check" do
      home = File.join(@dir, "fake-home")
      FileUtils.mkdir_p(File.join(home, ".ssh"))
      File.write(File.join(home, ".ssh", "id_ed25519"), "not a key")
      key = File.join(home, ".ssh", "id_ed25519")
      script = "cat #{key.shellescape} || { echo 'FAILED: reads_ssh_key'; exit 1; }"

      mise = ENV.fetch("MISE_DATA_DIR") { File.join(Dir.home, ".local", "share", "mise") }
      verification = with_env("HOME" => home, "MISE_DATA_DIR" => mise) do
        expect(Dir.home).to eq(home)
        verifier(["sh", "-c", script]).call(candidate)
      end

      expect(verification).to have_attributes(outcome: :failed, detail: /reads_ssh_key.*No such file/m)
    end

    it "refuses a command that plants a commondir, and the planted entry is gone" do
      system(SeedRepo::SCRUB, "git", "init", "-q", checkout, exception: true)
      planted = File.join(checkout, ".git", "commondir")

      expect { verifier(["sh", "-c", "echo X > .git/commondir"]).call(candidate) }
        .to raise_error(Lain::Error, /changed git state.*commondir/m)
      expect(File.exist?(planted)).to be(false)
    end

    it "refuses a command that leaves a repo it made undeletable in the checkout" do
      system(SeedRepo::SCRUB, "git", "init", "-q", checkout, exception: true)
      script = "git init -q hid && touch hid/x && chmod -R 555 hid"

      expect do
        verifier(["sh", "-c", script]).call(candidate)
      end.to raise_error(Lain::Error, %r{nested repo .*hid/ was added})
    ensure
      Dir.glob(File.join(checkout, "hid")).each { FileUtils.chmod_R("u+w", _1) }
    end

    # TMPDIR is its own bind mount, apart from the checkout, so a link or rename inside either works and one
    # between them is EXDEV. A suite already meets that wherever /tmp is another filesystem.
    it "lets the command hard-link and rename within its TMPDIR, and refuses either across the checkout" do
      File.write(File.join(checkout, "source"), "bytes\n")
      script = <<~SH
        echo bytes > "$TMPDIR/a" && ln "$TMPDIR/a" "$TMPDIR/b" && mv "$TMPDIR/b" "$TMPDIR/c" && cat "$TMPDIR/c" > within.out
        ln source "$TMPDIR/linked" 2> link.out
        python3 -c 'import os,sys; os.rename("source", sys.argv[1])' "$TMPDIR/moved" 2> move.out
        true
      SH

      verification = verifier(["sh", "-c", script]).call(candidate)

      expect([verification.outcome, *%w[within link move].map { File.read(File.join(checkout, "#{_1}.out")) }])
        .to match([:passed, "bytes\n", /Invalid cross-device link/, /Invalid cross-device link|EXDEV/])
    end

    # A copy, because the box's audit and quarantine act on the directory it runs in: never the real checkout.
    it "passes lain's own fast spec, counting its examples" do
      lain = File.join(@dir, "lain-copy")
      FileUtils.mkdir_p(lain)
      source = File.expand_path("../../../..", __dir__)
      %w[lib spec exe Gemfile Gemfile.lock lain.gemspec .rspec .ruby-version].each do |entry|
        FileUtils.cp_r(File.join(source, entry), File.join(lain, entry))
      end
      counted = File.join(lain, "verify-box-count.out")
      # super_diff colours rspec's summary whenever CI is set, whatever --no-color says, and CI crosses into the box.
      script = "env -u CI bundle exec rspec spec/lain/canonical_spec.rb > #{counted} 2>&1"

      verification = verifier(["sh", "-c", script]).call(Lain::Isolation::Candidate.new(sha:, path: lain))

      expect([verification.outcome, File.read(counted, encoding: "UTF-8")[/^\d+ examples?, 0 failures/]])
        .to eq([:passed, "49 examples, 0 failures"])
    end

    def members(pgid)
      Dir.children("/proc").grep(/\A\d+\z/).select { probe.group_of(_1.to_i) == pgid }
    end

    def reap(pgid)
      Process.kill(:KILL, -pgid)
      Process.wait(pgid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end

    describe "a box whose holder dies" do
      def boxed_group(tmp)
        wrapped = box.wrap(%w[sleep 60], cwd: checkout, env: Lain::Exec.child_env("TMPDIR" => tmp))
        Process.spawn(wrapped.env, *wrapped.argv, pgroup: true, unsetenv_others: false,
                                                  in: File::NULL, out: File::NULL, err: File::NULL)
      end

      it "is gone with its holder, and the next verify finds nothing left to stop" do
        script = "echo started > #{checkout}/started; sleep 60"
        lib = File.expand_path("../../../../lib", __dir__)
        drainer = Process.spawn(RbConfig.ruby, "-I", lib, drainer_script, checkout, File.join(@dir, "state"), @dir,
                                script, sha, "boxed", pgroup: true, out: File::NULL, err: File::NULL)
        wait_until(timeout: 20, reason: "the boxed verify to name its group") do
          File.size?(File.join(checkout, "started")) && File.read(suite_lock).include?(" verify_pgid=")
        end
        pgid = Integer(File.read(suite_lock)[/verify_pgid=(\d+)/, 1])
        Process.kill(:KILL, drainer)
        Process.wait(drainer)

        verification = verifier(%w[true]).call(candidate)

        ended = wait_until(reason: "the boxed group to end") { gone?(pgid) && members(pgid).empty? }
        expect([verification.outcome, ended]).to eq([:passed, true])
      ensure
        reap(pgid) if pgid
      end

      it "stops the box's whole group, which the lock line names by the host's pgid" do
        tmp = FileUtils.mkdir_p(File.join(paths.state_home, "verify", "lain-verify-0123456789ab")).first
        pgid = boxed_group(tmp)
        wait_until(reason: "the boxed sleep to start") { members(pgid).size > 1 }
        FileUtils.mkdir_p(File.dirname(suite_lock))
        File.write(suite_lock, "pid=999999999 command=x verify_pgid=#{pgid} start=#{probe.start_of(pgid)}\n")

        verification = verifier(%w[true]).call(candidate)

        expect([verification.outcome, wait_until(reason: "the boxed group to stop") { gone?(pgid) }])
          .to eq([:passed, true])
        expect(notices).to contain_exactly(a_string_including("stopped", "verify group #{pgid}"))
      ensure
        reap(pgid) if pgid
      end
    end
  end

  describe "without user namespaces" do
    let(:box) { Lain::Isolation::HostBox::EnvOnly }

    it "runs the argv as given and says what is not blocked" do
      out = File.join(@dir, "argv.out")

      verification = verifier(["sh", "-c", "echo plain > #{out}"]).call(candidate)

      expect([verification.outcome, File.read(out).strip, notices])
        .to match([:passed, "plain", [/absolute-path reads and network are not blocked/]])
    end

    it "does not claim a confinement the failed run never had" do
      expect(verifier(["sh", "-c", "exit 7"]).call(candidate).detail).not_to include("no network")
    end
  end

  describe "a verify group left by a holder that died" do
    let(:probe) { Lain::Liveness::Probe.new }
    let(:member) { File.join(@dir, "member.pid") }
    let(:leader) { File.join(@dir, "leader.pid") }

    def own_group(*argv)
      Process.spawn({ "TMPDIR" => @dir }, *argv, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL)
    end

    def stale(pgid, start)
      FileUtils.mkdir_p(File.dirname(suite_lock))
      File.write(suite_lock, "pid=999999999 command=lain land drain verify_pgid=#{pgid} start=#{start}\n")
    end

    def stopped(pid)
      Process.kill(:KILL, -pid)
    rescue Errno::ESRCH
      nil
    end

    def killed_mid_verify(script, box: "unboxed")
      lib = File.expand_path("../../../../lib", __dir__)
      drainer = Process.spawn(RbConfig.ruby, "-I", lib, drainer_script, checkout, File.join(@dir, "state"), @dir,
                              script, sha, box, pgroup: true, out: File::NULL, err: File::NULL)
      begin
        wait_until(timeout: 20, reason: "the first drainer's verify to name its group") do
          File.size?(member) && File.size?(leader) && File.read(suite_lock).include?(" verify_pgid=")
        end
      ensure
        Process.kill(:KILL, drainer)
        Process.wait(drainer)
      end
      Integer(File.read(leader))
    end

    it "stops a SIGKILLed drainer's verify group before the next verify starts, and names its own group" do
      pgid = killed_mid_verify("sleep 60 & echo $! > #{member}; echo $$ > #{leader}; wait")
      named = "^pid=#{Process.pid} .* verify_pgid=$$ start=[0-9]+$"
      script = "kill -0 -#{pgid} 2>/dev/null && exit 7; i=0; " \
               "until grep -Eq \"#{named}\" #{suite_lock}; do i=$((i+1)); [ $i -gt 100 ] && exit 8; sleep 0.05; done"

      verification = verifier(["sh", "-c", script]).call(candidate)

      expect([verification.outcome, verification.detail]).to eq([:passed, ""])
      expect([gone?(pgid), gone?(Integer(File.read(member)))]).to eq([true, true])
      expect(notices).to contain_exactly(a_string_including("stopped", "verify group #{pgid}"))
    ensure
      stopped(pgid) if pgid
    end

    it "kills nothing when the recorded group's pid now has another start time" do
      pid = own_group("sleep", "60")
      stale(pid, Integer(probe.start_of(pid)) + 1)

      verification = verifier(%w[true]).call(candidate)

      expect([verification.outcome, gone?(pid), notices]).to eq([:passed, false, []])
    ensure
      stopped(pid)
    end

    it "kills nothing and says so when the start time cannot be read" do
      pid = own_group("sleep", "60")
      stale(pid, probe.start_of(pid))
      blind = File.join(@dir, "no-proc")
      stale_group = Lain::Isolation::Verifier::StaleGroup.new(notice: notices.method(:<<), proc_root: blind,
                                                              lstart: ->(_pid) { "" })
      command = described_class.new(%w[true], timeout: 5, lock: Lain::Isolation::SuiteLock.for(paths:),
                                              state_home: paths.state_home,
                                              shell_out_factory: Lain::Shell::Out.public_method(:new), stale_group:)

      verification = command.call(candidate)

      expect([verification.outcome, gone?(pid)]).to eq([:passed, false])
      expect(notices).to contain_exactly(a_string_including("verify group #{pid}", "left it running"))
    ensure
      stopped(pid)
    end

    it "stops the group when its leader died of the broken pipe and a member still runs" do
      printing = "while :; do echo tick; sleep 0.1; done"
      pgid = killed_mid_verify("sleep 60 & echo $! > #{member}; echo $$ > #{leader}; #{printing}")
      wait_until(timeout: 10, reason: "the orphaned leader to die writing to its dead drainer") { gone?(pgid) }
      orphan = Integer(File.read(member))
      expect(gone?(orphan)).to be(false)

      verification = verifier(["sh", "-c", "kill -0 -#{pgid} 2>/dev/null && exit 7; exit 0"]).call(candidate)

      expect([verification.outcome, gone?(orphan)]).to eq([:passed, true])
      expect(notices).to contain_exactly(a_string_including("stopped", "verify group #{pgid}"))
    ensure
      stopped(pgid) if pgid
    end
  end
end
