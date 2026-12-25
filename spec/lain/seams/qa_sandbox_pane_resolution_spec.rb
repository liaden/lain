# frozen_string_literal: true

require "fileutils"
require "open3"
require "securerandom"

# The manual-QA driver helpers are emitted from single-quoted heredocs inside
# `qa-sandbox.sh`, so every line of their pane-resolution rule is literal string
# data: `bash -n` and shellcheck read the GENERATOR and never the rule. That gap
# is why the same defect -- a chat under a shell wrapper contributing no
# candidate, so an ambiguous send looked unambiguous and went to the other chat
# -- was emitted twice. This is the gate that reads the rule itself: generate a
# real sandbox, stand up a real tmux server carrying each pane shape that has
# mattered, and run the real helpers against it. No model, no network, and no
# chat is started; the question is only which pane a driver would aim at.
RSpec.describe "manual-QA sandbox pane resolution", :seam do
  let(:repo) { File.expand_path("../../..", __dir__) }
  let(:generator) { File.join(repo, ".claude/skills/manual-qa/scripts/qa-sandbox.sh") }
  # Unique per run: several agents share this box, so a fixed tag would build
  # over somebody else's sandbox and drive their server.
  #
  # Short on purpose, and it has to be: the tag names the sandbox directory and
  # the socket, the socket lives inside the sandbox's own TMUX_TMPDIR, and a
  # descriptive name there blows the 108-byte limit a unix socket path has --
  # measured, tmux answers "File name too long" and the fixture never comes up.
  let(:token) { "t#{SecureRandom.hex(4)}" }
  # The SANDBOX's own socket name, not an independent one: `drive.sh` and
  # `peek.sh` source the generated `env.sh` and take `QA_SOCK` from there, so a
  # separately named server here would exercise `panes.sh` and nothing that
  # runs it. An empty `-L` would be worse than either -- it resolves to the
  # DEFAULT tmux server, which may be the operator's own.
  let(:socket) { "lain-qa-#{token}" }
  # No Dir.mktmpdir: its date and pid suffix spends bytes of the socket path.
  let(:home) { @home ||= File.join(SocketTmpdir::BASE, "q#{SecureRandom.hex(3)}").tap { |dir| Dir.mkdir(dir, 0o700) } }
  # Where the generator puts a sandbox, given that HOME.
  let(:qa) { File.join(home, "tmp", "lain-qa-#{token}") }
  # A read has to be tellable from a refusal that printed nothing, so the two
  # panes an aimed read can land on announce themselves on screen. Neither word
  # may contain `lain`: the foreground chat is here to prove the degraded launch
  # still resolves, and a marker with the exe's name in it would prove nothing.
  let(:chat_marker) { "chatpanemarker" }
  let(:editor_marker) { "editorpanemarker" }
  # The generated env.sh evals `mise env` for its Ruby, and that lookup from a
  # spec once reinstalled the SHARED Ruby bare, wiping the bundle every checkout
  # on this box runs from. So the only mise these scripts can reach is this one.
  let(:mise_log) { File.join(home, "mise-calls") }
  let(:toolchain) { File.join(home, "toolchain").tap { |dir| write_fake_mise(dir) } }

  around do |example|
    example.run
  ensure
    leaked = pane_tree_pids
    server = server_identity
    Open3.capture3(env, "tmux", "-L", socket, "kill-server")
    refused = mise_calls.grep_v(ruby_lookup)
    FileUtils.remove_entry(@home) if @home && File.directory?(@home)
    reap(leaked + [server].compact)
    watched = leaked.select { |_, _, comm| comm == "nvim" } + Array(@stubborn)
    survivors = survivors_of(watched)
    raise "panes left processes behind: #{survivors}" unless survivors.empty?
    raise "the scripts asked mise for more than a Ruby: #{refused}" unless refused.empty?
  end

  # The directory the generated env.sh exports, which the helpers' own tmux calls
  # follow: a server started anywhere else is invisible to them. It sits inside
  # the home the `ensure` removes, so a run leaves nothing in the shared
  # /tmp/tmux-$UID tree and cannot collide with the operator's own tmux.
  def env = { "TMUX_TMPDIR" => File.join(qa, "tmux"), "PATH" => "#{toolchain}:#{ENV.fetch("PATH")}" }

  # Answers the one lookup env.sh makes with the Ruby running this spec, and
  # refuses anything else, so a new mise call fails here instead of installing.
  def write_fake_mise(dir)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "mise")
    File.write(path, <<~SH)
      #!/bin/sh
      printf '%s\\n' "$*" >> '#{mise_log}'
      if [ "$#" -eq 4 ] && [ "$1 $2 $3" = "env -s bash" ] && [ "${4#ruby@}" != "$4" ]; then
        printf 'export PATH="%s:$PATH"\\n' '#{RbConfig::CONFIG["bindir"]}'
        exit 0
      fi
      echo "the spec's stand-in for mise refuses: mise $*" >&2
      exit 97
    SH
    File.chmod(0o755, path)
  end

  def sh!(*argv, env: {})
    out, err, status = Open3.capture3(env, *argv)
    raise "#{argv.first} failed (#{status.exitstatus}): #{err}#{out}" unless status.success?

    out
  end

  # Taken before kill-server: once the panes' shells die, an embed server that
  # ignored the hangup is reparented to init and no longer traceable to a pane.
  def pane_tree_pids
    return [] unless @session

    roots = sh!("tmux", "-L", socket, "list-panes", "-a", "-F", "\#{pane_pid}", env:).split.map(&:to_i)
    children = process_children
    walk = ->(pid) { [pid, *children.fetch(pid, []).flat_map { |(child, _)| walk.call(child) }] }
    roots.flat_map(&walk).uniq.filter_map { |pid| identity(pid) }
  rescue RuntimeError
    []
  end

  # The server's own pid, so a kill-server that did not take is still followed by a kill.
  def server_identity
    return unless @session

    identity(sh!("tmux", "-L", socket, "display-message", "-p", "\#{pid}", env:).to_i)
  rescue RuntimeError
    nil
  end

  def process_children = sh!("ps", "-eo", "pid=,ppid=").lines.map { |line| line.split.map(&:to_i) }.group_by(&:last)

  # [pid, start time]: kill-server frees pids, and a reused one must not be signalled.
  # The comm is cut at the last paren because it may itself contain spaces.
  def identity(pid)
    stat = File.read("/proc/#{pid}/stat")
    [pid, stat[(stat.rindex(")") + 2)..].split[19], File.read("/proc/#{pid}/comm").strip]
  rescue Errno::ENOENT, Errno::ESRCH
    nil
  end

  def alive?(identities) = identities.select { |pid, start, _| identity(pid)&.at(1) == start }

  # TERM is ignored by exactly the processes that leaked, so KILL follows once
  # the grace runs out; a process that obeys TERM ends the wait early.
  def reap(identities)
    signal(identities, "TERM")
    survivors_of(identities, within: 0.2)
    signal(identities, "KILL")
  end

  def signal(identities, name)
    alive?(identities).map(&:first).each do |pid|
      Process.kill(name, pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  # Event poll, ending at the first look with nothing alive; `within` is only the
  # deadline after which a survivor is reported, since a KILLed process can take
  # a moment to be reaped by init.
  def survivors_of(identities, within: 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
    left = alive?(identities)
    while left.any? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep 0.05
      left = alive?(identities)
    end
    left
  end

  def tmux(*argv) = sh!("tmux", "-L", socket, *argv, env:)

  # The helpers run exactly as a round runs them -- as scripts, sourcing the
  # generated env.sh for themselves -- because how they resolve QA_SOCK and the
  # pin is part of what is under test. A refusal is an expected outcome here, so
  # this one hands back the status rather than raising on it.
  def helper(name, *args, vars: {})
    Open3.capture3(env.merge(vars), "bash", File.join(qa, name), *args)
  end

  # tmux prints the id it assigned, so no expectation has to guess %0 from %1.
  # The escape keeps tmux's own format placeholder out of Ruby's interpolation.
  def pane_id_format = "\#{pane_id}"

  def spawn(name, command)
    args = if @session
             ["new-window", "-d", "-n", name]
           else
             @session = true
             ["new-session", "-d", "-s", "panes", "-n", name]
           end
    tmux(*args, "-P", "-F", pane_id_format, command).strip
  end

  # `sleep` rather than `exit`: a pane whose command has died resolves only by
  # accident, and tmux reports it dead rather than reporting its command.
  def write_stub(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "sleep 600\n")
    path
  end

  def ruby_lookup = /\Aenv -s bash ruby@\S+\z/

  def mise_calls = File.exist?(mise_log) ? File.readlines(mise_log, chomp: true) : []

  def sandbox = @sandbox ||= sh!("bash", generator, token, repo, env: env.merge("HOME" => home))

  # The sandbox and the server it will be asked about, built once per example.
  def panes
    @panes ||= begin
      sandbox
      build_panes(write_stub(File.join(qa, "stub", "lain")), write_stub(File.join(qa, "phantom.rb")))
    end
  end

  # The shapes that have mattered, on one server:
  #   foreground -- a chat as the cockpit really runs one, its launch line
  #                 having ended in `exec`, and with no `lain` in its argv at
  #                 all, which is the degraded launch the resolver must keep.
  #   wrapped    -- a chat that is NOT its pane's foreground process. The defect.
  #                 It is `lain chat` by argv, because the lain exe alone no
  #                 longer qualifies: the cockpit's input pane is the lain exe too.
  #   input      -- that input pane's shape: `lain input`, wrapped the same way.
  #                 It is not a chat, and counting it made every stock cockpit
  #                 ambiguous. Wrapped so the only thing excluding it is argv.
  #   editor     -- nvim, which `peek.sh <n> nvim` has to go on reaching.
  #   wrapeditor -- an editor that is not its pane's foreground process either.
  #                 `peek.sh <n> nvim` asks the same question drive.sh does, and
  #                 a rule that answers it only for the chat has reverted on the
  #                 read side without saying so.
  #   phantom    -- a plain `ruby` backgrounded under a pane's shell, the shape
  #                 this sandbox's own counter.rb/pathcount.rb/proxy.rb take.
  # Two of each kind is not padding either: it is what makes a pin load-bearing,
  # since resolution alone can only refuse.
  def build_panes(stub, phantom)
    { foreground: spawn("chatfg", %(ruby -e 'puts "#{chat_marker}"; sleep 600')),
      wrapped: spawn("wrapped", "sh -c 'ruby #{stub} chat; sleep 600'"),
      input: spawn("input", "sh -c 'ruby #{stub} input; sleep 600'"),
      editor: spawn("editor", "nvim -u NONE -n #{marked_document}"),
      wrapeditor: spawn("wrapeditor", "sh -c 'nvim -u NONE -n; sleep 900'"),
      phantom: spawn("phantom", "sh -c 'ruby #{phantom} & sleep 600'") }
  end

  # A word no other pane on this server can put on screen, so a read of the
  # editor is tellable from a read of something else that merely succeeded.
  def marked_document
    File.join(qa, "editor.txt").tap { |path| File.write(path, "#{editor_marker}\n") }
  end

  # Sourced, never reimplemented: a copy of the rule here would pass while the
  # helper the round actually runs was broken.
  def panes_running(command_name)
    sh!("bash", "-c", <<~SH, env:).split
      set -euo pipefail
      export QA_SOCK=#{socket}
      . #{qa}/panes.sh
      qa_panes_running #{command_name}
    SH
  end

  # tmux answers before a pane's command has execed, so the shapes are not all
  # present the instant `new-window` returns.
  def poll_panes(command_name)
    panes # build the sandbox and the server before asking anything about them
    found = nil
    wait_until(timeout: 20, reason: "panes running #{command_name}") do
      found = panes_running(command_name)
      yield(found)
    end
    found
  end

  def settled(command_name, count) = poll_panes(command_name) { |found| found.size >= count }

  # A killed window is not gone the instant tmux returns either, and an example
  # about the empty case has to know the emptiness is the one it arranged.
  def drained(command_name) = poll_panes(command_name, &:empty?)

  # An exclusion is evidence only once the excluded process exists; before it
  # has execed, a resolver that would count it has nothing to count yet.
  def await_process(pattern)
    wait_until(timeout: 20, reason: "a process matching #{pattern}") { system("pgrep", "-f", pattern, out: File::NULL) }
  end

  def tooling? = system("command -v tmux >/dev/null 2>&1") && system("command -v nvim >/dev/null 2>&1")

  it "answers the helpers' Ruby lookup from the spec's own mise, never the shared install" do
    sandbox
    helper("peek.sh", "20")

    expect(mise_calls).to include(a_string_matching(ruby_lookup))
  end

  it "counts wrapped chats and editors, keeps the ordinary shapes, and ignores a bare ruby listener" do
    skip "needs tmux and nvim" unless tooling?
    chats = settled("ruby", 2)

    # The defect: the wrapper pane's foreground command is a shell, so a
    # resolver reading only what tmux calls the pane's current command sees one
    # chat where there are two, and sends to the survivor without a word.
    expect(chats).to contain_exactly(panes[:foreground], panes[:wrapped])
    # The narrowing that keeps the fix usable. The phantom's path contains
    # "lain" -- it lives under lain-qa-<tag> -- so a substring test over the
    # descendant's argv would NOT have excluded it, and every send for the rest
    # of a round would refuse.
    expect(chats).not_to include(panes[:phantom])
    # The other half of the discriminator: the input pane is the lain exe too,
    # and a rule that asks only "is it lain" calls every stock cockpit ambiguous.
    await_process("#{qa}/stub/lain input$")
    expect(panes_running("ruby")).to contain_exactly(panes[:foreground], panes[:wrapped])
    # Both aims, or the rule has drifted apart on the side nobody watched:
    # `lain up` always execs nvim into the foreground, so an editor rule that
    # matches only the foreground command passes every cockpit test there is and
    # is still the reverted defect.
    expect(settled("nvim", 2)).to contain_exactly(panes[:editor], panes[:wrapeditor])
  end

  it "refuses a pin that names a pane of the kind peek.sh was NOT asked for" do
    skip "needs tmux and nvim" unless tooling?
    settled("ruby", 2)
    settled("nvim", 2)

    pin = { "LAIN_QA_PANE" => panes[:foreground] }
    out, err, status = helper("peek.sh", "20", "nvim", vars: pin)

    # The pin used to be taken before the chat/nvim argument was read at all, so
    # this call came back with the CHAT's screen at exit 0 -- a reading of the
    # wrong surface with nothing about it that looked wrong.
    expect(out).not_to include(chat_marker)
    # The exact code, not merely "not success": a pin path that died for an
    # unrelated reason would satisfy the weaker expectation while the gate this
    # example exists for was gone.
    expect(status.exitstatus).to eq(2)
    # And it has to say which pane and what the alternatives were, or the driver
    # cannot re-aim without going back to tmux by hand.
    expect(err).to include(panes[:foreground], panes[:editor])

    # The same defect one typo away, now that the kind decides the query: an
    # unknown kind word used to fall through to `chat`, so `peek.sh 20 editor`
    # under a chat pin read the chat and said nothing.
    typo_out, _typo_err, typo = helper("peek.sh", "20", "editor", vars: pin)
    expect(typo_out).not_to include(chat_marker)
    expect(typo.exitstatus).to eq(2)

    # The liveness check the kind check was built beside, which now shares one
    # membership predicate with it and with drive.sh's.
    expect(helper("peek.sh", "20", vars: { "LAIN_QA_PANE" => "%99" }).last.exitstatus).to eq(1)
  end

  it "refuses a live pin with nowhere to re-aim, and says how to read that pane raw" do
    skip "needs tmux and nvim" unless tooling?
    settled("nvim", 2)
    settled("ruby", 2)
    [panes[:editor], panes[:wrapeditor]].each { |pane| tmux("kill-window", "-t", pane) }
    expect(drained("nvim")).to be_empty

    out, err, status = helper("peek.sh", "20", "nvim", vars: { "LAIN_QA_PANE" => panes[:foreground] })

    expect(out).to be_empty
    expect(status.exitstatus).to eq(2)
    expect(err).to include("no nvim pane here at all")
    # This arm has no other pane to offer, and a pane the resolver cannot
    # classify at all lands on it -- so without a remedy of its own, a driver
    # who is right and a resolver that is wrong end in a standoff. The pin is
    # what just failed, so the remedy cannot be another pin.
    expect(err).to include("capture-pane -p -t #{panes[:foreground]}")
  end

  it "honours a pin for the kind it does name, on both kinds" do
    skip "needs tmux and nvim" unless tooling?
    settled("ruby", 2)
    settled("nvim", 2)

    # Ambiguous without the pin, both ways: which is what a pin is FOR, and
    # what makes the two reads below evidence rather than coincidence.
    expect(helper("peek.sh", "20").last).not_to be_success
    expect(helper("peek.sh", "20", "nvim").last).not_to be_success

    chat, = helper("peek.sh", "20", vars: { "LAIN_QA_PANE" => panes[:foreground] })
    # A whole screen's worth of lines, not the 20 the other reads take: an empty
    # nvim fills every row it is not using with a `~`, which `peek.sh` counts as
    # content, so a short tail returns the bottom of the tildes and nothing of
    # the buffer -- the same "plausible text" trap in miniature.
    editor, = helper("peek.sh", "60", "nvim", vars: { "LAIN_QA_PANE" => panes[:editor] })

    expect(chat).to include(chat_marker)
    expect(editor).to include(editor_marker)
  end

  it "leaves drive.sh's pin as it was: checked for liveness, and still overriding an ambiguous send" do
    skip "needs tmux and nvim" unless tooling?
    settled("ruby", 2)
    journal = File.join(qa, "records", "journal.ndjson")
    File.write(journal, "{}\n")
    text = "sent-by-the-pane-resolution-spec"
    # A quiet window of 0 ends drive.sh at its first look: nothing is going to
    # write to that journal, and the typed text's echo is covered by drive.sh's
    # own 0.4s before Enter.
    args = ["drive.sh", text, "0", "15"]

    expect(helper(*args, vars: { "LAIN_QA_JOURNAL" => journal }).last.exitstatus).to eq(2)
    expect(helper(*args, vars: { "LAIN_QA_JOURNAL" => journal,
                                 "LAIN_QA_PANE" => "%99" }).last.exitstatus).to eq(1)

    out, _err, status = helper(*args, vars: { "LAIN_QA_JOURNAL" => journal,
                                              "LAIN_QA_PANE" => panes[:foreground] })

    expect(status).to be_success
    expect(out).to include("pane #{panes[:foreground]}")
    # The send landed where it was aimed and nowhere else -- the other chat
    # candidate is the pane an unpinned `head -1` used to pick.
    expect(tmux("capture-pane", "-p", "-t", panes[:foreground])).to include(text)
    expect(tmux("capture-pane", "-p", "-t", panes[:wrapped])).not_to include(text)
  end

  it "sends to the pane the cockpit records as its input and reads the one it records as its chat" do
    skip "needs tmux and nvim" unless tooling?
    settled("ruby", 2)
    journal = File.join(qa, "records", "journal.ndjson")
    File.write(journal, "{}\n")
    text = "sent-to-the-recorded-input-pane"
    args = ["drive.sh", text, "0", "15"]
    vars = { "LAIN_QA_JOURNAL" => journal }

    # Ambiguous to the resolver, so what follows is the options answering.
    expect(helper(*args, vars:).last.exitstatus).to eq(2)
    expect(helper("peek.sh", "20").last.exitstatus).to eq(2)

    # What `lain up` records on the session it builds. The input pane is not a
    # resolver candidate at all, so a send landing there came from the option.
    tmux("set-option", "-t", "panes", "@lain_input_pane", panes[:input])
    tmux("set-option", "-t", "panes", "@lain_chat_pane", panes[:foreground])

    out, _err, status = helper(*args, vars:)
    expect(status).to be_success
    expect(out).to include("pane #{panes[:input]}")
    expect(tmux("capture-pane", "-p", "-t", panes[:input])).to include(text)
    # A send to the chat pane is swallowed in a real cockpit, silently.
    expect(tmux("capture-pane", "-p", "-t", panes[:foreground])).not_to include(text)

    read, _err, read_status = helper("peek.sh", "20")
    expect(read_status).to be_success
    expect(read).to include(chat_marker)
  end

  # `flock -s suite.lock <command>` leaves the lock open on an fd of every descendant, so a server that
  # outlives its run holds the lock for as long as it lives and every later locked run queues behind it.
  it "starts a tmux server that holds no descriptor of the file its caller was handed" do
    skip "needs tmux and nvim" unless tooling?
    lock_path = File.join(home, "held.lock")
    File.write(lock_path, "")
    File.open(lock_path) do |lock|
      @session = true
      _out, err, status = Open3.capture3(env, "tmux", "-L", socket, "new-session", "-d", "-s", "panes", "sleep 600",
                                         9 => lock)
      raise "tmux failed: #{err}" unless status.success?
    end
    server = tmux("display-message", "-p", "-t", "panes", "\#{pid}").strip

    held = Dir["/proc/#{server}/fd/*"].filter_map do |fd|
      File.readlink(fd)
    rescue Errno::ENOENT
      nil
    end

    expect(held).not_to include(lock_path)
  end

  it "leaves no process of the panes behind, even one that ignores TERM and HUP" do
    skip "needs tmux and nvim" unless tooling?
    ready = File.join(home, "stubborn-ready")
    script = "%w[TERM HUP].each { |sig| trap(sig, %q(IGNORE)) }; " \
             "File.write(%q(#{ready}), Process.pid.to_s); sleep 600"
    # A grandchild of the pane's shell, so the tree walk is what finds it.
    spawn("stubborn", "sh -c \"ruby -e '#{script}' & wait\"")
    # Event: the file appears only once both traps are installed, so a teardown
    # that merely beats the traps to it cannot pass for a kill.
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    until File.exist?(ready) && !File.empty?(ready)
      raise "stubborn stub never installed its traps" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.1
    end
    @stubborn = [identity(File.read(ready).to_i)]
  end
end
