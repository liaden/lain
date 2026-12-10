# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::Granted do
  let(:home) { File.join(base, "home") }
  let(:root) { File.join(home, "dev", "app") }
  let(:other) { File.join(home, "dev", "other") }
  let(:journal) { [] }
  let(:env) do
    { "HOME" => home, "XDG_RUNTIME_DIR" => File.join(base, "run"), "XDG_CONFIG_HOME" => File.join(base, "cfg"),
      "XDG_STATE_HOME" => File.join(base, "state") }
  end
  let(:paths) { Lain::Paths.new(env:) }
  let(:rules) { Lain::Sensitivity::Rules.empty }
  let(:chat_sensitivity) do
    over(rules)
  end
  let(:sensitivity) { -> { chat_sensitivity } }
  let(:permissive) do
    lambda {
      Struct.new(:x) do
        def exposes?(_dir) = false
        def related_directories = []
      end.new
    }
  end
  let(:rootfs) { "31 2 8:2 / / rw - ext4 /dev/disk rw\n" }
  let(:mounts) { Lain::Sandbox::Mountinfo.new(rootfs) }
  let(:dri) { File.join(base, "dri") }
  let(:call) { ->(*grants) { Lain::CallContext::NONE.with(checkout: :rw, grants:) } }
  let(:held) { [] }
  let(:asked) { [] }
  let(:live) do
    Lain::CallContext::Sources.new(grants: ->(origin) { held.dup.tap { asked << origin } }, marks: ->(_) { Set[] })
  end
  let(:base) { @base }

  around do |example|
    Dir.mktmpdir do |dir|
      @base = File.realpath(dir)
      FileUtils.mkdir_p([root, other, dri, File.join(home, ".ssh"), File.join(home, ".gnupg"),
                         File.join(home, ".config", "gh"), File.join(home, ".local", "state"),
                         File.join(base, "run", "lain"), File.join(base, "cfg", "lain"), File.join(base, "srv", "app")])
      example.run
    end
  end

  def over(rules)
    classifier = Lain::Sensitivity.new(home:, cwd: root, rules:, records: Lain::Sensitivity::Records.of(paths))
    Lain::Sensitivity::Policy.new(sensitivity: classifier, home:, root:)
  end

  def build(**over)
    described_class.new(root:, home:, journal:, paths:, sensitivity:, mounts:, devices: [dri], sources: live, **over)
  end

  def binds(*grants, **over) = build(**over).binds(call.call.tap { held.replace(grants) })

  def refusals = journal.map { _1.provider.split(":").first }

  def landing(path) = File.exist?(path) ? File.realpath(path) : path

  describe "the grants a call is bound with" do
    let(:sensitivity) { permissive }

    it "are the ones held when the bind is made, so a grant revoked since the call was minted binds nothing" do
      minted = call.call("write:#{other}")

      expect(build.binds(minted)).to eq([])
    end

    it "include a grant kept since the call was minted" do
      minted = call.call
      held.replace(["write:#{other}"])

      expect(build.binds(minted)).to eq(["--bind-try", other, other])
    end

    it "are asked of the call's own requester" do
      child = Lain::CallContext::Origin.child(requester: Lain::Requester.new(name: "researcher"), task: "t",
                                              spawn: "abc")
      build.binds(call.call.with(origin: child))

      expect(asked).to eq([child])
    end
  end

  describe "a device grant" do
    it "binds a path under the device list" do
      node = File.join(dri, "renderD128").tap { FileUtils.touch(_1) }

      expect(binds("device:#{dri}", "device:#{node}")).to eq(["--dev-bind-try", dri, dri, "--dev-bind-try", node, node])
    end

    it "binds a named device of the plan's list, whether or not this host has it" do
      expect(binds("device:/dev/dri", devices: Lain::Sandbox::Decision::DEVICES))
        .to eq(["--dev-bind-try", landing("/dev/dri"), landing("/dev/dri")])
    end

    it "binds nvidia's siblings by their bare prefix" do
      expect(binds("device:/dev/nvidiactl", devices: Lain::Sandbox::Decision::DEVICES).first).to eq("--dev-bind-try")
    end

    it "refuses any path that is no device, naming the rule" do
      expect([binds("device:#{other}", "device:/dev/null", "device:/etc", "device:/dev/dri/../../etc"), refusals])
        .to eq([[], %w[device] * 4])
    end

    it "refuses a link that leads out of the device list" do
      link = File.join(dri, "out").tap { File.symlink(other, _1) }

      expect([binds("device:#{link}"), refusals]).to eq([[], %w[device]])
    end
  end

  describe "a read or write grant" do
    it "adds a writable bind for write and a read-only one for read, at where they land" do
      cache = File.join(home, "cache").tap { FileUtils.mkdir_p(_1) }

      expect(binds("read:#{other}", "write:#{cache}"))
        .to eq(["--ro-bind-try", other, other, "--bind-try", cache, cache])
    end

    it "keeps a colon in the path it names" do
      colon = File.join(home, "dev", "a:b").tap { FileUtils.mkdir_p(_1) }

      expect(binds("read:#{colon}")).to eq(["--ro-bind-try", colon, colon])
    end

    it "binds a link at the directory it leads to" do
      link = File.join(home, "dev", "alias").tap { File.symlink(other, _1) }

      expect(binds("read:#{link}")).to eq(["--ro-bind-try", other, other])
    end

    it "reads a home-relative subject against the home" do
      expect(binds("read:~/dev/other")).to eq(["--ro-bind-try", other, other])
    end

    it "binds a path that does not exist yet, where it will be" do
      missing = File.join(home, "dev", "later")

      expect(binds("read:#{missing}")).to eq(["--ro-bind-try", missing, missing])
    end

    it "adds nothing for a host grant, a danger, an unknown kind or no grant" do
      expect([binds("host:crates.io", "danger:rm", "nonsense", "teleport:/tmp"), binds]).to eq([[], []])
    end

    it "allows a write to a sibling project, which is no parent of the checkout" do
      expect([binds("write:#{other}"), refusals]).to eq([["--bind-try", other, other], []])
    end
  end

  describe "a grant it refuses" do
    it "refuses a credential directory written by hand with a tilde" do
      expect(binds("read:~/.ssh", "read:~/.gnupg", "read:~/.config/gh")).to eq([])
    end

    it "journals the refusal once, naming the grant and the rule" do
      granted = build
      held.replace(["read:~/.ssh"])
      2.times { granted.binds(call.call) }

      expect(journal.map { [_1.capability, _1.requirer, _1.provider] })
        .to eq([[:sandbox_grant, "read:~/.ssh",
                 "credential: #{format(described_class::REFUSED.fetch(:credential), subject: "bind")}"]])
    end

    it "refuses a link that leads to a credential directory" do
      link = File.join(home, "dev", "innocent").tap { File.symlink(File.join(home, ".ssh"), _1) }

      expect([binds("read:#{link}"), refusals]).to eq([[], %w[credential]])
    end

    it "refuses a name inside a credential directory though it leads elsewhere" do
      link = File.join(home, ".ssh", "out").tap { File.symlink(other, _1) }

      expect([binds("read:#{link}"), refusals]).to eq([[], %w[credential]])
    end

    it "refuses a credential directory reached through a symlinked parent" do
      File.symlink(home, File.join(base, "linked"))

      expect([binds("read:#{base}/linked/.ssh"), refusals]).to eq([[], %w[credential]])
    end

    context "with a project that denies a directory" do
      let(:rules) { Lain::Sensitivity::Rules.from({ "denied" => ["~/dev/other"] }) }

      it "refuses what the chat's own rules name" do
        expect([binds("read:#{other}"), refusals]).to eq([[], %w[credential]])
      end
    end

    it "refuses lain's config directory wherever XDG_CONFIG_HOME puts it" do
      expect([binds("read:#{File.join(base, "cfg", "lain", "other")}"), refusals]).to eq([[], %w[own]])
    end

    it "refuses a subject that is no path that can be read" do
      expect([binds("read:/a\0b", "read:/a\xFFb", "read:~/\xFFb", "read:dev/other"),
              refusals]).to eq([[], %w[unreadable unreadable unreadable relative]])
    end

    it "journals a grant of bytes that are no text as text" do
      binds("read:/a\xFFb")

      expect(journal.map { _1.requirer.valid_encoding? }).to eq([true])
    end
  end

  describe "with the secret rules out of the way" do
    let(:sensitivity) { permissive }

    it "refuses the checkout, the home and every parent of either, for every kind" do
      held = [root, File.join(home, "dev"), home, base, "/"].product(%w[read write]).map do |dir, kind|
        "#{kind}:#{dir}"
      end

      expect([binds(*held), refusals.size]).to eq([[], held.size])
    end

    it "refuses the home even for a checkout that lies outside it" do
      srv = File.join(base, "srv", "app")

      expect([binds("write:#{home}", "read:#{home}", root: srv), refusals]).to eq([[], %w[above above]])
    end

    it "judges a checkout and a home given as links by where they land" do
      File.symlink(root, File.join(base, "root-link"))
      File.symlink(home, File.join(base, "home-link"))
      srv = File.join(base, "srv", "app")

      expect([binds("read:#{root}", root: File.join(base, "root-link")),
              binds("read:#{home}", root: srv, home: File.join(base, "home-link"))]).to eq([[], []])
    end

    it "refuses lain's state, config, runtime and the system's runtime, at, above and under" do
      held = [paths.state_home, File.join(paths.state_home, "sessions"), File.dirname(paths.state_home),
              paths.runtime_dir,
              File.join(paths.runtime_dir, "daemon"), File.join(base, "run", "bus"), File.join(base, "cfg", "lain"),
              File.join(base, "cfg", "lain", "x"), "/run/user/1000", "/run", "/sys/kernel", "/proc/self"]

      expect([binds(*held.map { "read:#{_1}" }), refusals.size]).to eq([[], held.size])
    end

    it "names each rule that refused" do
      binds("read:#{File.join(home, "dev")}", "read:/run/x")

      expect(refusals).to eq(%w[above own])
    end

    it "names the checkout rule for the checkout, and for a parent that lies in no directory of lain's" do
      binds("write:#{root}", "write:#{File.join(home, "dev")}")

      expect(refusals).to eq(%w[above above])
    end
  end

  describe "a name it is given for the home or the checkout that no path comparison sees" do
    let(:sensitivity) { permissive }
    let(:alias_row) { "300 31 8:2 #{home} /alias rw - ext4 /dev/disk rw\n" }
    let(:mounts) { Lain::Sandbox::Mountinfo.new(rootfs + alias_row) }

    it "refuses a bind alias of the home and of a parent of it" do
      expect([binds("write:/alias", "read:/alias", "write:/alias/dev"), refusals]).to eq([[], %w[above] * 3])
    end

    it "refuses a credential directory seen through the alias, with the secret rules asked" do
      expect([binds("read:/alias/.ssh", "read:/alias/.config/gh", sensitivity: -> { chat_sensitivity }), refusals])
        .to eq([[], %w[credential] * 2])
    end

    it "keeps a sibling project through the alias" do
      expect(binds("read:/alias/dev/other")).to eq(["--ro-bind-try", "/alias/dev/other", "/alias/dev/other"])
    end
  end

  describe "a parent of the mount point where the home or the checkout is also mounted" do
    let(:sensitivity) { permissive }
    let(:alias_row) { "300 31 8:2 #{home} /disk/nvme/tara rw - ext4 /dev/disk rw\n" }
    let(:checkout_row) { "301 31 8:2 #{root} /srv/work/app rw - ext4 /dev/disk rw\n" }
    let(:mounts) { Lain::Sandbox::Mountinfo.new(rootfs + alias_row + checkout_row) }

    it "is refused, at every level above the mount point, for every kind" do
      held = %w[/disk /disk/nvme /disk/nvme/tara /srv /srv/work /srv/work/app].product(%w[read write])

      expect([binds(*held.map { |dir, kind| "#{kind}:#{dir}" }), refusals.size]).to eq([[], held.size])
    end

    context "with the checkout outside the home" do
      let(:root) { File.join(base, "srv", "app") }
      let(:mounts) { Lain::Sandbox::Mountinfo.new(rootfs + alias_row) }

      it "refuses a parent of the home's mount point all the same" do
        expect([binds("read:/disk", "write:/disk/nvme"), refusals]).to eq([[], %w[above above]])
      end
    end

    it "leaves a directory beside the mount point alone" do
      expect(binds("read:/disk/other")).to eq(["--ro-bind-try", "/disk/other", "/disk/other"])
    end
  end

  describe "a call holding no grant" do
    it "binds nothing when the chat names no related directory" do
      expect(binds).to eq([])
    end
  end

  describe "a related directory of the chat" do
    let(:notes) { File.join(home, "notes") }
    let(:rules) { Lain::Sensitivity::Rules.new(related: [notes]) }

    before { FileUtils.mkdir_p([notes, File.join(home, "diary")]) }

    def relating(*dirs)
      chat = over(Lain::Sensitivity::Rules.new(related: dirs))
      build(sensitivity: -> { chat }).binds(call.call)
    end

    it "is bound read-only at its real path, whatever the call holds" do
      expect([binds, refusals]).to eq([["--ro-bind-try", notes, notes], []])
    end

    it "leaves a sibling of it unbound" do
      expect(binds).not_to include(File.join(home, "diary"))
    end

    it "is bound before the grants, so a write grant inside it stays writable" do
      inside = File.join(notes, "scratch").tap { FileUtils.mkdir_p(_1) }

      expect(binds("write:#{inside}")).to eq(["--ro-bind-try", notes, notes, "--bind-try", inside, inside])
    end

    it "masks a secret file inside it after the bind that shows the directory, as a read-only file of bytes" do
      FileUtils.mkdir_p(File.join(notes, ".ssh"))
      File.write(File.join(notes, ".ssh", "id_x"), "RELATEDSECRET\n")
      File.write(File.join(notes, "a.md"), "a note\n")

      shown = binds

      expect(shown.first(3)).to eq(["--ro-bind-try", notes, notes])
      expect(shown.drop(3).grep(/id_x|\.ssh/)).not_to be_empty
      expect(shown.drop(3)).not_to include(File::NULL, File.join(notes, "a.md"))
      expect(File.read(shown[shown.index(File.join(notes, ".ssh", "id_x")) - 1])).not_to include("RELATEDSECRET")
    end

    it "is told once when it is not there, and bound as nothing" do
      missing = File.join(home, "typo")
      granted = build(sensitivity: -> { over(Lain::Sensitivity::Rules.new(related: [missing])) })

      expect([granted.binds(call.call), granted.binds(call.call), journal.map(&:capability)])
        .to eq([[], [], [:related_directory]])
    end

    it "is judged by where a link to it lands" do
      FileUtils.mkdir_p(File.join(home, ".ssh", "keys"))
      link = File.join(home, "dev", "innocent").tap { File.symlink(File.join(home, ".ssh", "keys"), _1) }

      expect([relating(link), refusals]).to eq([[], %w[credential]])
    end

    it "leaves a mask alone where a link in it lands in the checkout, which must stay writable" do
      File.write(File.join(root, ".env"), "TOKEN=x\n")
      File.symlink(File.join(root, ".env"), File.join(notes, "linked.env"))

      expect(binds.flatten).not_to include(File.join(root, ".env"))
    end

    it "is skipped without a notice where it lies in the checkout, which is bound writable already" do
      inside = File.join(root, "docs").tap { FileUtils.mkdir_p(_1) }

      expect([relating(inside), refusals]).to eq([[], []])
    end

    context "with a mount that shows the home or one of its secret directories elsewhere" do
      let(:alias_row) { "300 31 8:2 #{home} /alias rw - ext4 /dev/disk rw\n" }
      let(:mounts) { Lain::Sandbox::Mountinfo.new(rootfs + alias_row) }

      it "refuses the alias of the home and of a credential directory in it" do
        expect([relating("/alias"), relating("/alias/.ssh"), refusals]).to eq([[], [], %w[credential credential]])
      end
    end

    {
      "the home" => ->(home, _base) { home },
      "above the home" => ->(_home, base) { base },
      "a secret directory" => ->(home, _base) { File.join(home, ".ssh") },
      "lain's own state" => ->(_home, base) { File.join(base, "state") }
    }.each do |name, pick|
      it "is refused with a notice when it is #{name}" do
        FileUtils.mkdir_p(File.join(base, "state"))

        chat = over(Lain::Sensitivity::Rules.new(related: [pick.call(home, base)]))
        granted = build(sensitivity: -> { chat })

        expect([granted.binds(call.call), granted.binds(call.call), journal.map(&:capability)])
          .to eq([[], [], [:sandbox_related]])
      end
    end
  end

  describe "the system's temporary directory" do
    let(:sensitivity) { permissive }

    it "is refused with the runtime directory set, at, above and under" do
      expect([binds("read:/tmp", "write:/tmp/tmux-1000", "read:/tmp/x/y"), refusals]).to eq([[], %w[own] * 3])
    end

    context "with no runtime directory in the environment" do
      let(:env) { super().except("XDG_RUNTIME_DIR") }

      it "is refused all the same" do
        expect([binds("read:/tmp", "write:/tmp/tmux-1000"), refusals]).to eq([[], %w[own] * 2])
      end
    end
  end

  describe "a state directory given as a link" do
    let(:sensitivity) { permissive }
    let(:target) { File.join(base, "elsewhere") }
    let(:env) { super().merge("XDG_STATE_HOME" => File.join(base, "statelink")) }

    before do
      FileUtils.mkdir_p(File.join(target, "lain"))
      File.symlink(target, File.join(base, "statelink"))
    end

    it "is refused by the directory it leads to" do
      expect([binds("read:#{File.join(target, "lain")}", "write:#{File.join(target, "lain", "sessions")}"), refusals])
        .to eq([[], %w[own own]])
    end
  end

  describe "in the parts a unit is built with" do
    let(:unit) { Lain::Sandbox::Unit.for_chat(root:, paths:, journal:, home:, sensitivity:, sources: live) }

    def unit_binds(*grants) = unit.parts.flat_map { _1.binds(call.call.tap { held.replace(grants) }) }

    it "binds a granted device and refuses a granted credential directory, journaling the refusal" do
      device = ["--dev-bind-try", landing("/dev/dri"), landing("/dev/dri")]
      bound = unit_binds("device:/dev/dri", "read:~/.ssh")

      expect([bound.each_cons(3).include?(device), bound.include?(File.join(home, ".ssh"))]).to eq([true, false])
      expect(refusals).to eq(%w[credential])
    end
  end

  describe "with a mount table that knows no other name for a file" do
    let(:sensitivity) { permissive }

    let(:mounts) do
      Struct.new(:none) do
        def shown(_path) = []

        def holds?(_above, _path) = false
      end.new
    end

    it "judges by the names alone" do
      expect([binds("write:#{root}", "write:#{File.join(home, "dev")}", "read:#{home}"),
              refusals]).to eq([[], %w[above] * 3])
    end

    it "asks the table whether one directory holds another, since that is how a bind alias of the home reads" do
      table = Struct.new(:aliased) do
        def shown(_path) = []

        def holds?(above, path) = [above, path] == aliased
      end
      alias_of_home = table.new(["/elsewhere", home])

      expect([binds("write:/elsewhere", mounts: alias_of_home), refusals]).to eq([[], %w[above]])
    end
  end

  describe "a path that is not there yet" do
    it "is judged after a `..` that follows a missing name has climbed" do
      expect([binds("device:#{dri}/missing/../../elsewhere"), refusals]).to eq([[], %w[device]])
    end

    it "is judged where its deepest directory leads, whatever its own name" do
      File.symlink(other, File.join(dri, "out2"))

      expect([binds("device:#{dri}/out2/newnode"), refusals]).to eq([[], %w[device]])
    end
  end

  describe "inside the sandbox", :seam do
    before do
      SandboxGate.require!(:userns)
    end

    def run(script, *grants)
      parts = [Lain::Sandbox::Home.new(root:), build]
      held.replace(grants)
      argv = Lain::Sandbox::Argv.for(parts, call.call, term: ["/bin/sh", "-c", script], home:)
      out, = Open3.capture3(*argv)
      out
    end

    it "shows a granted device directory and a granted sibling project" do
      FileUtils.touch(File.join(dri, "renderD128"))
      FileUtils.touch(File.join(other, "README"))

      out = run("ls #{dri}; ls #{other}", "device:#{dri}", "read:#{other}")

      expect(out.lines(chomp: true)).to eq(%w[renderD128 README])
    end

    it "shows a read-granted sibling's .env whole, and masks a secret that command prints as all output is" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      File.write(File.join(other, ".env"), "GITHUB_TOKEN=#{token}\n")
      printed = run("cat #{other}/.env", "read:#{other}")
      shell = Class.new do
        define_method(:call) { |**| Lain::Exec::Capture.new(exit_status: 0, stdout: printed, stderr: "") }
        define_method(:takes_term?) { |_term| false }
      end.new

      expect(printed).to include(token)
      expect(masked_output(shell)).to include("<redacted:1>").and(satisfy { !_1.include?(token) })
    end

    def masking
      Lain::Middleware::RedactSecretReads.new(
        identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []), ledger: Lain::Sensitivity::Ledger.new,
        queue: Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new), timeout: 0.1),
        journal: [], secrets: Lain::Sensitivity::Secrets::Source.new(
          child_env: Lain::Exec::ChildEnv.new(env: {}), history: Lain::Sensitivity::HistoryLiterals::Null
        )
      )
    end

    def masked_output(shell)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => "cat .env" })
      env = { effect:, context: Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {})),
              call_context: a_call }
      Sync do
        Lain::CallContext.within(a_call) do
          Lain::Middleware::Stack.new([masking]).call(env) do |inner|
            invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_bash", context: inner.fetch(:context))
            inner.merge(result: Lain::Tools::Bash.new(exec: shell).call(effect.input, invocation))
          end
        end
      end.fetch(:result).content
    end

    context "with a related directory holding pruned, tooling and secret paths" do
      let(:notes) { File.join(home, "notes") }
      let(:rules) { Lain::Sensitivity::Rules.new(related: [notes]) }

      before do
        FileUtils.mkdir_p([File.join(notes, "node_modules", "x"), File.join(notes, ".venv"),
                           File.join(notes, ".ssh")])
        File.write(File.join(notes, "node_modules", "x", "a.js"), "1\n")
        File.write(File.join(notes, ".venv", "a"), "1\n")
        File.write(File.join(notes, ".ssh", "id_x"), "RELATEDSECRET\n")
        File.write(File.join(notes, "a.md"), "a related note\n")
      end

      it "still runs the call, reads a masked directory empty and a masked file as empty, and shows the rest" do
        script = "ls -A #{notes}/node_modules/x | wc -l; ls -A #{notes}/.venv | wc -l; " \
                 "cat #{notes}/.ssh/id_x 2>&1; cat #{notes}/a.md; echo ran"
        out = run(script)

        expect(out.lines(chomp: true)).to eq(["0", "0", "a related note", "ran"])
      end
    end

    context "with a masked file whose decoy is gone before the box starts" do
      let(:notes) { File.join(home, "notes") }
      let(:rules) { Lain::Sensitivity::Rules.new(related: [notes]) }

      it "fails the call rather than showing the real file" do
        FileUtils.mkdir_p(notes)
        File.write(File.join(notes, ".env"), "TOKEN=RELATEDSECRET\n")
        argv = Lain::Sandbox::Argv.for([Lain::Sandbox::Home.new(root:), build], call.call.with(grants: []),
                                       term: ["/bin/sh", "-c", "cat #{notes}/.env"], home:)
        FileUtils.rm_rf(paths.container("decoys", key: "masks"))
        out, status = Open3.capture2e(*argv)

        expect([status.success?, out]).to match([false, not_include("RELATEDSECRET")])
      end
    end

    it "keeps a refused credential directory out of the sandbox" do
      FileUtils.touch(File.join(home, ".ssh", "id_ed25519"))

      out = run("ls -A #{home}/.ssh 2>&1; test -e #{home}/.ssh || echo gone", "read:~/.ssh")

      expect(out).to end_with("gone\n")
    end

    it "leaves the checkout writable when a grant at the checkout is refused" do
      run("touch #{root}/made", "read:#{root}")

      expect(File).to exist(File.join(root, "made"))
    end
  end
end
