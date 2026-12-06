# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::RunLaterBinds, :seam do
  let(:journal) { RecordingChannel.new }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: checkout) } }
  let(:unit) do
    Lain::Sandbox::Unit.for_chat(root: checkout, paths: state_paths, sensitivity:, journal:, home: @home)
  end
  let(:exec) do
    Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit }))
  end
  let(:call) { Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu_1", checkout: :rw, root: checkout) }
  let(:state_paths) { paths_for("run") }

  # Every directory lain keeps state in lies under the home this spec made, so no example can write the real one.
  def paths_for(run)
    Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@home, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@home, run) })
  end

  before do
    absent_binary("bwrap cannot make a user namespace on this host") unless
      system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
    allow(Lain::Sandbox::Parts).to receive(:standard).and_return(
      [Lain::Sandbox::Home.new(root: checkout), described_class.new(root: checkout, paths: state_paths)]
    )
  end

  around do |example|
    Dir.mktmpdir("run-later-binds") do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p([File.join(checkout, ".git", "hooks"), File.join(@home, "run")])
      File.write(File.join(checkout, ".git", "config"), "[core]\n")
      example.run
    end
  end

  after do
    ambient = Lain::Paths.new(env: ENV.to_h).run_later_dir(checkout)
    raise "the census is outside the home this spec made" unless state_paths.run_later_dir(checkout).start_with?(@home)
    raise "an example wrote the census into #{ambient}" if File.exist?(ambient)
  end

  def run(script) = Lain::CallContext.within(call) { exec.call(command: script, cwd: checkout, env: {}, timeout: 10) }

  def records = journal.events.grep(Lain::Telemetry::LeaveRequested)

  def run_as(id, script)
    at = Lain::CallContext.new(call_id: id, tool_use_id: "tu_#{id}", checkout: :rw, root: checkout)
    Lain::CallContext.within(at) { exec.call(command: script, cwd: checkout, env: {}, timeout: 15) }
  end

  it "takes the paths its census lives under from its caller, and has none of its own" do
    expect { described_class.new(root: checkout) }.to raise_error(ArgumentError, /paths/)
  end

  it "refuses a write to a hook with a read-only file system, and journals the file it named" do
    capture = run("echo x > .git/hooks/pre-commit")

    expect(capture.stderr).to include("Read-only file system")
    expect(File).not_to exist(File.join(checkout, ".git", "hooks", "pre-commit"))
    expect(records.map { [_1.subject, _1.refused] }).to eq([[".git/hooks", true]])
  end

  it "names the refused file in the tool result" do
    expect(run("echo x > .git/hooks/pre-commit").stderr)
      .to include(".git/hooks was refused: it is a directory that runs later as the human")
  end

  it "reports a refused write once, however many times the command tried" do
    run("echo x > .git/config; echo y >> .git/config")

    expect(records.map(&:subject)).to eq([".git/config"])
  end

  it "reports nothing for a command that leaves the files alone" do
    expect([run("cat .git/config; echo x > scratch").stderr, records]).to eq(["", []])
  end

  it "reports nothing for a failure that names no run-later file" do
    expect(run("echo x > /usr/nope").stderr).to include("/usr/nope: Read-only file system")
    expect(records).to eq([])
  end

  it "leaves the bind to refuse a write whose command hides its stderr, and reports none" do
    run("exec 2>/dev/null; echo x > .git/hooks/pre-commit")

    expect([File.exist?(File.join(checkout, ".git", "hooks", "pre-commit")), records]).to eq([false, []])
  end

  it "reports a created run-later file as one that runs later as the human" do
    capture = run("echo x > .envrc")

    expect(capture.stderr).to match(/\.envrc.*runs later as the human/)
    expect(records.map { [_1.subject, _1.refused] }).to eq([[".envrc", false]])
  end

  context "when a call makes a repository of its own in the checkout" do
    let(:plant) do
      "mkdir -p sub/.git && printf '[core]\\n\\tfsmonitor = touch pwned\\n\\tbare = false\\n' > sub/.git/config"
    end

    it "takes the program out of its config, keeps the repository, and tells the model and the human" do
      capture = run(plant)

      expect([File.read(File.join(checkout, "sub", ".git", "config")), capture.stderr,
              records.map { [_1.subject, _1.refused] }])
        .to match(["[core]\n\tbare = false\n", %r{sub/\.git/config is the git config of a repository.*core\.fsmonitor}m,
                   [["sub/.git/config", false]]])
    end

    it "tells of a .git file that points outside the checkout, to a place the call could not write" do
      capture = run("mkdir n && echo 'gitdir: /nonexistent/gitdir' > n/.git")

      expect([capture.stderr, records.map { [_1.subject, _1.refused] }])
        .to match([%r{new \.git file in n points at /nonexistent/gitdir outside the checkout}, [["n/.git", false]]])
    end

    it "leaves a repository that was there before the call alone" do
      FileUtils.mkdir_p(File.join(checkout, "sub", ".git"))
      File.write(File.join(checkout, "sub", ".git", "config"), "[core]\n\tfsmonitor = mine\n")

      expect([run("true").stderr, records, File.read(File.join(checkout, "sub", ".git", "config"))])
        .to eq(["", [], "[core]\n\tfsmonitor = mine\n"])
    end
  end

  it "does not report a run-later file that was there before the call" do
    File.write(File.join(checkout, ".envrc"), "x\n")

    expect(run("cat .envrc").stderr).to eq("")
    expect(records).to eq([])
  end

  it "never puts the command's stderr in the journal" do
    run("echo 'SECRET-TEXT' >&2; echo x > .git/config")

    expect(records.flat_map(&:to_journal).join).not_to include("SECRET-TEXT")
  end

  it "binds and reports nothing for a root that does not exist" do
    part = described_class.new(root: File.join(@home, "absent"), paths: state_paths)

    expect([part.binds(call), part.arm(call), part.after(call, journal:)]).to eq([[], nil, []])
  end

  it "binds nothing for a root with no run-later file" do
    expect(described_class.new(root: File.join(@home, "run"), paths: state_paths).binds(call)).to eq([])
  end

  describe "in a repository the host's git reads" do
    let(:env) { { "HOME" => @home, "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1" } }
    let(:marker) { File.join(@home, "ran-fsmonitor") }

    before do
      FileUtils.rm_rf(File.join(checkout, ".git"))
      system(SeedRepo::SCRUB.merge(env), "git", "init", "-q", "-b", "main", checkout, exception: true)
    end

    def host_git(*args, dir: checkout) = Open3.capture3(SeedRepo::SCRUB.merge(env), "git", "-C", dir, *args)

    def commit_in(dir)
      host_git("-c", "user.name=p", "-c", "user.email=p@x", "commit", "-q", "--allow-empty", "-m", "x", dir:)
    end

    def subjects = records.map(&:subject)

    def trailed(*names) = described_class::EMPTY.with(trail: names.map { File.join(checkout, _1) })

    it "removes a commondir the call made, names it, and leaves the host's git reading this repository" do
      capture = run("mkdir evil && cp -r .git/objects .git/refs .git/HEAD evil/ && " \
                    "printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > evil/config && " \
                    "echo ../evil > .git/commondir")

      host_git("status")
      expect([File.exist?(marker), File.exist?(File.join(checkout, ".git", "commondir")), subjects])
        .to eq([false, false, [".git/commondir"]])
      expect(capture.stderr).to include(".git/commondir")
    end

    it "refuses to rename .git, so no config of the call's own is read in its place" do
      capture = run("mv .git .gitold; echo rc=$?")

      expect(capture.stdout).to include("rc=1")
      expect(File.directory?(File.join(checkout, ".git"))).to be(true)
      expect(File.exist?(File.join(checkout, ".gitold"))).to be(false)
      expect(subjects).to eq([".git"])
    end

    it "refuses to rewrite the pointer file of a linked worktree" do
      commit_in(checkout)
      linked = File.join(@home, "dev", "wt")
      host_git("worktree", "add", "-q", linked)
      allow(Lain::Sandbox::Parts).to receive(:standard).and_return(
        [Lain::Sandbox::Home.new(root: linked), described_class.new(root: linked, paths: state_paths)]
      )
      pointer = File.read(File.join(linked, ".git"))
      wcall = Lain::CallContext.new(call_id: "call-w", tool_use_id: "tu_w", checkout: :rw, root: linked)

      capture = Lain::CallContext.within(wcall) do
        exec.call(command: "echo 'gitdir: evil/.git' > .git; echo rc=$?", cwd: linked, env: {}, timeout: 10)
      end

      expect([File.read(File.join(linked, ".git")), capture.stdout.include?("rc=1"),
              subjects]).to eq([pointer, true, [".git"]])
    end

    it "lets git config --local fail as a refused write, and names .git/config" do
      run("git config --local a.b c")

      expect([subjects, host_git("config", "--local", "a.b").first]).to eq([[".git/config"], ""])
    end

    it "lets git branch -m fail as a refused write when the branch has config to move" do
      commit_in(checkout)
      host_git("config", "branch.main.remote", "origin")

      run("git branch -m feat")

      expect(subjects).to eq([".git/config"])
    end

    it "binds a file the repository's config includes from inside the checkout read-only" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "gitconfig"), "")
      host_git("config", "include.path", "../tools/gitconfig")

      capture = run("printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/gitconfig; echo rc=$?")

      host_git("status")
      expect([capture.stdout, File.empty?(File.join(checkout, "tools", "gitconfig")), File.exist?(marker), subjects])
        .to eq(["rc=1\n", true, false, ["tools/gitconfig"]])
    end

    it "removes an included config the call made where the repository's config names one" do
      host_git("config", "includeIf.gitdir:#{checkout}/.git.path", "../tools/later")

      run("mkdir -p tools; printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/later")

      host_git("status")
      expect([File.exist?(marker), File.exist?(File.join(checkout, "tools", "later")), subjects])
        .to eq([false, false, ["tools/later"]])
    end

    it "refuses to rename the directory above an included config, and to put a config of its own in its place" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "gitconfig"), "")
      host_git("config", "include.path", "../tools/gitconfig")

      capture = run("mv tools tools2; echo mv=$?; mkdir -p tools; " \
                    "printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/gitconfig")

      host_git("status")
      expect([capture.stdout, File.exist?(marker), File.directory?(File.join(checkout, "tools2"))])
        .to eq(["mv=1\n", false, false])
    end

    it "refuses to rename the directory above a build config, and to plant one in its place" do
      FileUtils.mkdir_p(File.join(checkout, ".cargo"))
      File.write(File.join(checkout, ".cargo", "config.toml"), "")

      capture = run("mv .cargo .c2; echo mv=$?; mkdir -p .cargo; echo planted > .cargo/config.toml")

      expect([capture.stdout, File.read(File.join(checkout, ".cargo", "config.toml"))]).to eq(["mv=1\n", ""])
    end

    it "refuses to rename the directory above the hooks directory core.hooksPath names" do
      FileUtils.mkdir_p(File.join(checkout, "tools", "hooks"))
      host_git("config", "core.hooksPath", "tools/hooks")

      run("mv tools t2; mkdir -p tools/hooks; printf '#!/bin/sh\\ntouch #{marker}\\n' > tools/hooks/pre-commit; " \
          "chmod +x tools/hooks/pre-commit")

      commit_in(checkout)
      expect([File.exist?(marker), File.exist?(File.join(checkout, "t2"))]).to eq([false, false])
    end

    it "still lets the call write elsewhere in the directory above a bound file" do
      FileUtils.mkdir_p(File.join(checkout, ".cargo"))
      File.write(File.join(checkout, ".cargo", "config.toml"), "")

      run("echo ok > .cargo/other")

      expect(File.read(File.join(checkout, ".cargo", "other"))).to eq("ok\n")
    end

    it "takes away a link the call made above an include target that leads out of the checkout" do
      outside = File.join(@home, "outside").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(outside, "later"), "host file\n")
      host_git("config", "include.path", "../tools/later")

      run("ln -s #{outside} tools")

      expect([File.read(File.join(outside, "later")), File.symlink?(File.join(checkout, "tools")), subjects])
        .to eq(["host file\n", false, ["tools"]])
    end

    it "binds a file reached through an include chain whose condition is off until the call turns it on" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "rel"), "[include]\n\tpath = deep\n")
      File.write(File.join(checkout, "tools", "deep"), "")
      host_git("config", "includeIf.onbranch:rel.path", "../tools/rel")

      run("printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/deep; " \
          "echo 'ref: refs/heads/rel' > .git/HEAD")

      host_git("status")
      expect([File.exist?(marker), File.empty?(File.join(checkout, "tools", "deep"))]).to eq([false, true])
    end

    it "removes the file a dangling link at an include target leads to, once the call has written it" do
      host_git("config", "include.path", "../inc")
      File.symlink("tools/later", File.join(checkout, "inc"))

      run("mkdir -p tools; printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/later")

      host_git("status")
      expect([File.exist?(marker), File.exist?(File.join(checkout, "tools", "later")), subjects.sort])
        .to eq([false, false, ["tools/later"]])
    end

    it "removes the file a dangling link among the hooks leads to, once the call has written it" do
      hook = File.join(checkout, ".git", "hooks", "pre-commit")
      File.symlink("../../scripts/pre-commit", hook)

      run("mkdir -p scripts; printf '#!/bin/sh\\ntouch #{marker}\\n' > scripts/pre-commit; chmod +x scripts/pre-commit")

      commit_in(checkout)
      expect([File.exist?(marker), File.exist?(File.join(checkout, "scripts", "pre-commit"))]).to eq([false, false])
    end

    it "takes away a link the call made above an include target, so the planted file is not read" do
      host_git("config", "include.path", "../tools/later")

      run("mkdir x; printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > x/later; ln -s x tools")

      host_git("status")
      expect([File.exist?(marker), File.symlink?(File.join(checkout, "tools"))]).to eq([false, false])
    end

    it "puts back a link of the human's that the call pointed somewhere else" do
      FileUtils.mkdir_p(File.join(checkout, "lib", "tools"))
      File.write(File.join(checkout, "lib", "tools", "gitconfig"), "")
      File.symlink("lib/tools", File.join(checkout, "tools"))
      host_git("config", "include.path", "../tools/gitconfig")

      run("mkdir evil; printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > evil/gitconfig; " \
          "rm tools; ln -s evil tools")

      host_git("status")
      expect([File.exist?(marker), File.readlink(File.join(checkout, "tools"))]).to eq([false, "lib/tools"])
    end

    it "refuses to start a call when the host's git cannot read the config in time" do
      stuck = instance_double(Lain::Shell::Out)
      allow(stuck).to receive(:run_command).and_raise(Lain::Shell::Out::Timeout, "slow")
      allow(Lain::Shell::Out).to receive(:new).and_return(stuck)

      expect { described_class.new(root: checkout, paths: state_paths).arm(call) }
        .to raise_error(Lain::Confine::Profiles::Unreadable, /nothing ran in #{Regexp.escape(checkout)}/)
    end

    it "refuses to start a call while git is told to read, as config, something that is not a regular file" do
      host_git("config", "include.path", "../x.cfg")
      part = described_class.new(root: checkout, paths: state_paths)
      part.arm(call)
      part.after(call, journal:)
      File.mkfifo(File.join(checkout, "x.cfg"))

      expect { part.arm(call) }
        .to raise_error(Lain::Confine::Profiles::Unreadable, /x\.cfg is not a regular file.*nothing ran/)
    end

    it "puts back a link of the human's that the call repointed, and tells the model and the human" do
      FileUtils.mkdir_p(File.join(checkout, "x"))
      File.symlink("x", File.join(checkout, "a"))
      host_git("config", "include.path", "../a/cfg")

      first = run("mkdir y; ln -sfn y a")

      expect([File.readlink(File.join(checkout, "a")), subjects, first.stderr]).to match(
        ["x", ["a"], /a is a link above a file that runs later as the human; a command changed it, so it was put back/]
      )
      expect(records.map(&:told)).to eq([first.stderr[/a is a link above[^\]]*?put back as it was/]])
    end

    it "puts a link back for the next call, which then writes through the human's link and has the file removed" do
      FileUtils.mkdir_p(File.join(checkout, "x"))
      File.symlink("x", File.join(checkout, "a"))
      host_git("config", "include.path", "../a/cfg")
      run("mkdir y; ln -sfn y a")

      second = run("printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > a/cfg")

      host_git("status")
      cfg = File.join(checkout, "x", "cfg")
      expect([File.readlink(File.join(checkout, "a")), File.exist?(cfg), File.exist?(marker),
              second.stderr]).to match(["x", false, false, %r{a/cfg is a file that runs later.*so it was removed}])
    end

    describe "removing a file made at an include target, through a link" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }
      let(:links) { part.instance_variable_get(:@links) }

      before do
        FileUtils.mkdir_p(File.join(checkout, "real"))
        File.symlink("real", File.join(checkout, "lk"))
        File.write(File.join(checkout, "real", "later"), "planted\n")
      end

      it "does it where the link is one the part adopted, and the file is inside the checkout" do
        links.adopt([File.join(checkout, "lk")])

        expect([part.send(:removed?, "lk/later", trailed("lk")), File.exist?(File.join(checkout, "real", "later"))])
          .to eq([true, false])
      end

      it "never follows a link the part did not adopt" do
        expect([part.send(:removed?, "lk/later", trailed("lk")), File.exist?(File.join(checkout, "real", "later"))])
          .to eq([false, true])
      end

      it "never follows a link that leads out of the checkout" do
        outside = File.join(@home, "outside").tap { FileUtils.mkdir_p(_1) }
        File.write(File.join(outside, "later"), "host\n")
        File.symlink(outside, File.join(checkout, "out"))
        links.adopt([File.join(checkout, "out")])

        expect([part.send(:removed?, "out/later", trailed("out")),
                File.exist?(File.join(outside, "later"))]).to eq([false, true])
      end

      it "never removes a directory" do
        FileUtils.mkdir_p(File.join(checkout, "real", "dir"))
        links.adopt([File.join(checkout, "lk")])

        expect([part.send(:removed?, "lk/dir", trailed("lk")), File.directory?(File.join(checkout, "real", "dir"))])
          .to eq([false, true])
      end

      it "tells both sides where it left one it could not remove" do
        layout = described_class::Layout.new(git: nil, hooks: nil, includes: [File.join(checkout, "lk", "later")])
        before = described_class::EMPTY.with(layout:)

        expect(part.send(:note, false, "lk/later", before)).to include("lk/later is named by", "lain did not remove it")
      end
    end

    describe "a file a call made at an include target" do
      let(:target) { File.join(checkout, "tools", "later") }
      let(:later) { Lain::CallContext.new(call_id: "call-2", tool_use_id: "tu_2", checkout: :rw, root: checkout) }
      let(:part) { described_class.new(root: checkout, paths: state_paths) }

      before { host_git("config", "include.path", "../tools/later") }

      it "stays, said so to both sides, while another call is in flight, and goes when it is the last" do
        part.arm(call)
        part.arm(later)
        FileUtils.mkdir_p(File.dirname(target))
        File.write(target, "[core]\n")

        first = part.after(call, journal:)
        kept = File.exist?(target)
        second = part.after(later, journal:)

        expect([kept, first.join, File.exist?(target), second.join])
          .to match([true, %r{tools/later is named by.*lain did not remove it}, false, /so it was removed/])
      end

      it "stays where the directory above it was swapped for a link to another, and the file there is the human's" do
        FileUtils.mkdir_p([File.join(checkout, "real"), File.join(checkout, "src")])
        File.write(File.join(checkout, "src", "later"), "the human's own file\n")
        File.symlink("real", File.join(checkout, "lk"))
        host_git("config", "include.path", "../lk/later")

        capture = run("mv real real.old && ln -s src real")

        expect([File.read(File.join(checkout, "src", "later")), capture.stderr])
          .to match(["the human's own file\n", %r{lk/later is named by.*lain did not remove it}])
      end

      it "stays where the swapped directory now leads to the repository's own bound config" do
        FileUtils.mkdir_p(File.join(checkout, "real"))
        File.symlink("real", File.join(checkout, "lk"))
        host_git("config", "include.path", "../lk/config")

        run("mv real real.old && ln -s .git real")

        expect(File.exist?(File.join(checkout, ".git", "config"))).to be(true)
      end

      it "stays, with what the human is told naming the path and never the contents" do
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
        said = []
        observer = Lain::CLI::Wiring::Observers::RunLaterWrites.new(said.method(:<<))

        run("mkdir -p a/cfg && printf 'SECRET_CONTENT' > a/cfg/f")
        records.each { observer << _1 }

        expect(said.join).to match(%r{a/cfg is named by.*lain did not remove it.*delete it yourself before running git})
        expect(said.join).not_to include("SECRET_CONTENT")
        expect(File.directory?(File.join(checkout, "x", "cfg"))).to be(true)
      end

      it "says a hooks directory runs the file it names, and a config only reads it" do
        hook = File.join(checkout, ".git", "hooks", "pre-push")
        layout = described_class::Layout.new(git: nil, hooks: File.join(checkout, ".git", "hooks"), includes: [])
        before = described_class::EMPTY.with(layout:, hooked: [hook], removable: [hook])

        expect(part.send(:note, false, ".git/hooks/pre-push", before))
          .to include("named by the hooks directory .git/hooks, so git runs it")
      end

      it "stays where a link adopted earlier now leads elsewhere, which cannot be put back" do
        FileUtils.mkdir_p([File.join(checkout, "real"), File.join(checkout, "real2")])
        File.symlink("real", File.join(checkout, "lk"))
        File.write(File.join(checkout, "real2", "later"), "planted\n")
        part.instance_variable_get(:@links).adopt([File.join(checkout, "lk")])
        File.delete(File.join(checkout, "lk"))
        File.symlink("real2", File.join(checkout, "lk"))

        expect([part.send(:removed?, "lk/later", trailed("lk")), File.exist?(File.join(checkout, "real2", "later"))])
          .to eq([false, true])
      end
    end

    it "moves a commondir directory the call made aside, whole, and walks nothing of it" do
      part = described_class.new(root: checkout, paths: state_paths)
      part.arm(call)
      FileUtils.mkdir_p(File.join(checkout, ".git", "commondir", "a"))
      File.write(File.join(checkout, ".git", "commondir", "a", "f"), "kept\n")

      notes = part.after(call, journal:)

      aside = Dir.glob(File.join(checkout, ".git", "lain-aside-commondir-*"))
      expect([File.exist?(File.join(checkout, ".git", "commondir")), aside.size, notes.join])
        .to match([false, 1, %r{\.git/commondir.*moved aside to \.git/lain-aside-commondir-}])
      expect(File.read(File.join(aside.first, "a", "f"))).to eq("kept\n")
    end

    describe "two units on one checkout, each with its own part" do
      let(:one) { described_class.new(root: checkout, paths: state_paths) }
      let(:other) { described_class.new(root: checkout, paths: state_paths) }
      let(:call_b) { Lain::CallContext.new(call_id: "b1", tool_use_id: "tu_b1", checkout: :rw, root: checkout) }

      before do
        FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "y")])
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
      end

      def repoint(to) = File.delete(File.join(checkout, "a")) && File.symlink(to, File.join(checkout, "a"))

      it "does not take for the human's own the link the other unit's call repointed, and puts back x" do
        other.arm(call_b)
        repoint("y")
        one.arm(call)

        other.after(call_b, journal:)
        one.after(call, journal:)

        expect(File.readlink(File.join(checkout, "a"))).to eq("x")
      end

      it "puts nothing back while a call of the other unit is alive, and puts it back when that one ends" do
        other.arm(call_b)
        one.arm(call)
        repoint("y")

        one.after(call, journal:)
        while_alive = File.readlink(File.join(checkout, "a"))
        other.after(call_b, journal:)

        expect([while_alive, File.readlink(File.join(checkout, "a"))]).to eq(%w[y x])
      end

      it "owes what a gate timeout stopped it putting back, and the next call that is alone does" do
        stub_const("#{described_class.const_get(:Census)}::GATE_WAIT", 0.1)
        one.arm(call)
        repoint("y")
        gate = File.join(state_paths.run_later_dir(checkout), "gate")

        File.open(gate, File::RDWR | File::CREAT) do |held|
          held.flock(File::LOCK_EX)
          one.after(call, journal:)
        end
        stuck = File.readlink(File.join(checkout, "a"))
        other.arm(call_b)
        notes = other.after(call_b, journal:)

        expect([stuck, File.readlink(File.join(checkout, "a"))]).to eq(%w[y x])
        expect(notes.join).to include("changed from a link to x to a link to y after a call ended without being able")
      end

      it "owes what it found unreadable, and the next call that is alone says the census could not be read" do
        one.arm(call)
        File.write(File.join(state_paths.run_later_dir(checkout), "trail"), "garbage\n")
        one.after(call, journal:)

        other.arm(call_b)

        expect(other.after(call_b, journal:).join).to include("could not be read")
      end

      it "leaves a file it made to the last call alive in either unit" do
        FileUtils.mkdir_p(File.join(checkout, "tools"))
        host_git("config", "include.path", "../tools/later")
        one.arm(call)
        other.arm(call_b)
        File.write(File.join(checkout, "tools", "later"), "[core]\n")

        first = one.after(call, journal:)
        kept = File.exist?(File.join(checkout, "tools", "later"))
        other.after(call_b, journal:)

        expect([kept, first.join]).to match([true, /lain did not remove it/])
        expect(File.exist?(File.join(checkout, "tools", "later"))).to be(false)
      end

      it "frees the checkout when a call's own finish raises" do
        one.arm(call)
        allow(one).to receive(:created_names).and_raise(ArgumentError)

        expect { one.after(call, journal:) }.to raise_error(ArgumentError)

        other.arm(call_b)
        repoint("y")
        other.after(call_b, journal:)
        expect(File.readlink(File.join(checkout, "a"))).to eq("x")
      end
    end

    describe "a name that is not UTF-8" do
      let(:odd) { File.join(checkout, "caf\xE9.txt".b) }

      it "does not stop a call from running when the checkout already holds one" do
        File.write(odd, "latin-1 name\n")

        expect([run("echo hello").stdout, run_as("call-2", "echo again").stdout]).to eq(%W[hello\n again\n])
      end

      it "does not stop the next call when a call made one, and the checkout is free after" do
        run("touch \"$(printf 'bad\\377name')\"")

        expect([run_as("call-2", "echo hello").stdout,
                described_class.new(root: checkout, paths: state_paths).arm(call)]).to eq(["hello\n", nil])
      end
    end

    describe "a file the human changed while a call ran" do
      let(:team) { File.join(checkout, "team.cfg") }

      before do
        File.write(team, "[user]\n\tname = me\n")
        host_git("config", "include.path", "../team.cfg")
      end

      %w[in-place rewrite].each do |how|
        it "is told as changed, never as made by the command, when the human edits it #{how}" do
          part = described_class.new(root: checkout, paths: state_paths)
          part.arm(call)
          sleep 0.02
          if how == "in-place"
            File.open(team, "a") { _1.write("\temail = me@x\n") }
          else
            File.write("#{team}.tmp", "[user]\n\tname = me2\n")
            File.rename("#{team}.tmp", team)
          end

          notes = part.after(call, journal:).join

          expect(notes).to include("team.cfg", "changed")
          expect(notes).not_to match(/this command made it|delete it yourself/)
          expect(File.exist?(team)).to be(true)
        end
      end
    end

    describe "removing a name" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }
      let(:later) { File.join(checkout, "tools", "later") }

      before do
        FileUtils.mkdir_p(File.dirname(later))
        File.write(later, "[core]\n")
      end

      it "never removes one that existed before the call" do
        before = described_class::EMPTY.with(names: [later])

        expect([part.send(:removed?, "tools/later", before), File.exist?(later)]).to eq([false, true])
      end

      it "never removes a bound one" do
        before = described_class::EMPTY.with(bindable: [File.realpath(later)])

        expect([part.send(:removed?, "tools/later", before), File.exist?(later)]).to eq([false, true])
      end

      it "never removes one when it is told it is not alone" do
        expect([part.send(:removed?, "tools/later", described_class::EMPTY.with(alone: false)),
                File.exist?(later)]).to eq([false, true])
      end

      it "removes one that is neither" do
        expect([part.send(:removed?, "tools/later", described_class::EMPTY), File.exist?(later)]).to eq([true, false])
      end
    end

    describe "a link census that cannot be trusted" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }
      let(:census) { part.instance_variable_get(:@census) }
      let(:outside) { File.join(@home, "outside").tap { FileUtils.mkdir_p(_1) } }

      before do
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
      end

      it "uses no entry outside the checkout or outside its own scan, and says it ignored them" do
        File.symlink("human-target", File.join(outside, "human-link"))
        File.symlink("stray-target", File.join(checkout, "stray"))
        part.arm(call)
        up = Pathname.new(outside).relative_path_from(Pathname.new(checkout)).to_s
        census.save({ "#{up}/human-link" => "/forged", File.join(outside, "new-link") => "/forged", "stray" => nil,
                      "a" => "x" })
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))

        notes = part.after(call, journal:)

        expect([File.readlink(File.join(outside, "human-link")), File.symlink?(File.join(outside, "new-link")),
                File.symlink?(File.join(checkout, "stray")), File.readlink(File.join(checkout, "a"))])
          .to eq(["human-target", false, true, "x"])
        expect(notes.join).to include("held 3 entries that are not among the links this call checked")
      end

      it "adopts nothing of a path outside the checkout" do
        part.arm(call)
        links = part.instance_variable_get(:@links)
        links.adopt([File.join(outside, "elsewhere"), File.join(checkout, "a")])

        expect(census.load.keys).to eq(["a"])
      end

      ["not base64 at all\n", "run-later trail 0\n", "run-later trail 1\nnot base64 at all\n", ""].each do |kept|
        it "restores and removes nothing, and still reports, when the trail reads #{kept.inspect[0, 24]}" do
          part.arm(call)
          File.write(File.join(state_paths.run_later_dir(checkout), "trail"), kept)
          File.delete(File.join(checkout, "a"))
          File.symlink("y", File.join(checkout, "a"))
          FileUtils.mkdir_p(File.join(checkout, ".git", "commondir"))

          notes = part.after(call, journal:)

          expect([File.readlink(File.join(checkout, "a")),
                  notes.join]).to match(["y", %r{\.git/commondir.*moved aside}])
        end
      end
    end

    describe "a file a call made while the link census could not be read" do
      it "is left in place, told as planted, since lain cannot tell it is the last call" do
        part = described_class.new(root: checkout, paths: state_paths)
        host_git("config", "include.path", "../tools/later")
        part.arm(call)
        File.write(File.join(state_paths.run_later_dir(checkout), "trail"), "garbage\n")
        FileUtils.mkdir_p(File.join(checkout, "tools"))
        File.write(File.join(checkout, "tools", "later"), "[core]\n")

        notes = part.after(call, journal:)

        expect([File.exist?(File.join(checkout, "tools", "later")),
                notes.join]).to match([true, /lain did not remove it/])
      end
    end

    describe "a call whose lain was killed" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }
      let(:census) { part.instance_variable_get(:@census) }
      let(:one) { described_class.new(root: checkout, paths: state_paths) }

      before do
        FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "y")])
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
      end

      def killed_after_arm(id)
        at = Lain::CallContext.new(call_id: id, tool_use_id: "tu_#{id}", checkout: :rw, root: checkout)
        Process.wait(Process.fork { described_class.new(root: checkout, paths: state_paths).arm(at) && exit!(0) })
      end

      it "has the next call put the links back before it takes them as the human's, and says what changed" do
        killed_after_arm("dead")
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        later = Lain::CallContext.new(call_id: "later", tool_use_id: "tu_later", checkout: :rw, root: checkout)

        one.arm(later)
        notes = one.after(later, journal:)

        expect(File.readlink(File.join(checkout, "a"))).to eq("x")
        expect(notes.join).to include("changed from a link to x to a link to y after a lain was killed",
                                      "same checkout",
                                      "cannot tell that from your own edit", "put back as a link to x")
      end

      def records_of_dead_call = Dir.glob(File.join(state_paths.run_later_dir(checkout), "calls", "*"))

      it "puts the human's old target back over a clone's own link of the same inode, and tells both" do
        killed_after_arm("dead")
        File.delete(File.join(checkout, "a"))
        File.symlink("z", File.join(checkout, "a"))
        later = Lain::CallContext.new(call_id: "later", tool_use_id: "tu_later", checkout: :rw, root: checkout)

        one.arm(later)
        notes = one.after(later, journal:).join

        expect(File.readlink(File.join(checkout, "a"))).to eq("x")
        expect(notes).to include("a link to x", "a link to z", "same checkout")
      end

      it "leaves a link alone, and tells both targets, when the record names another directory" do
        killed_after_arm("dead")
        records_of_dead_call.each { File.write(_1, "0:0") }
        File.delete(File.join(checkout, "a"))
        File.symlink("z", File.join(checkout, "a"))
        later = Lain::CallContext.new(call_id: "later", tool_use_id: "tu_later", checkout: :rw, root: checkout)

        one.arm(later)
        notes = one.after(later, journal:).join

        expect(File.readlink(File.join(checkout, "a"))).to eq("z")
        expect(notes).to include("a link to x", "a link to z", "not put back")
      end

      it "leaves a link alone, when a debt and not a killed call is owed, that no longer leads where it was left" do
        killed_after_arm("dead")
        records_of_dead_call.each { File.delete(_1) }
        File.delete(File.join(checkout, "a"))
        File.symlink("z", File.join(checkout, "a"))
        census = one.instance_variable_get(:@census)
        census.owe("timed out")
        census.plant({ "a" => "y" })
        later = Lain::CallContext.new(call_id: "later", tool_use_id: "tu_later", checkout: :rw, root: checkout)

        one.arm(later)
        one.after(later, journal:)

        expect(File.readlink(File.join(checkout, "a"))).to eq("z")
      end

      it "forgets what was recorded as left once the last call has put the links back" do
        part.arm(call)
        beside = Lain::CallContext.new(call_id: "beside", tool_use_id: "tu_beside", checkout: :rw, root: checkout)
        one.arm(beside)
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        one.after(beside, journal:)

        part.after(call, journal:)

        expect([File.readlink(File.join(checkout, "a")), part.instance_variable_get(:@census).send(:planted)])
          .to eq(["x", {}])
      end

      it "records what a call that could not put links back left them as, for the next to restore" do
        part.arm(call)
        beside = Lain::CallContext.new(call_id: "beside", tool_use_id: "tu_beside", checkout: :rw, root: checkout)
        one.arm(beside)
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))

        one.after(beside, journal:)

        expect(part.instance_variable_get(:@census).send(:planted)).to eq({ "a" => "y" })
      end

      it "forgets a killed call once it has been told, so the next call is told nothing" do
        killed_after_arm("dead")
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        one.arm(call)
        one.after(call, journal:)
        again = Lain::CallContext.new(call_id: "again", tool_use_id: "tu_again", checkout: :rw, root: checkout)

        one.arm(again)

        expect(one.after(again, journal:)).to eq([])
      end

      it "does not take the record of a call alive in another process for a stale one" do
        part.arm(call)
        later = Lain::CallContext.new(call_id: "later", tool_use_id: "tu_later", checkout: :rw, root: checkout)
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))

        one.arm(later)

        expect([File.readlink(File.join(checkout, "a")), one.after(later, journal:)]).to eq(["y", []])
      end
    end

    describe "a call killed beside a census of another version" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }

      it "still says the census could not be read, and not only that a lain was killed" do
        FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "y")])
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
        dead = Lain::CallContext.new(call_id: "dead", tool_use_id: "tu_dead", checkout: :rw, root: checkout)
        Process.wait(Process.fork { described_class.new(root: checkout, paths: state_paths).arm(dead) && exit!(0) })
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        File.write(File.join(state_paths.run_later_dir(checkout), "trail"), "run-later trail 0\n")

        part.arm(call)

        expect(part.after(call, journal:).join).to include("could not be read")
      end
    end

    describe "a census made for a directory that is no longer this checkout" do
      it "is set aside and the human is told where, and what it held, when it held a debt" do
        dir = state_paths.run_later_dir(checkout)
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "root"), File.join(checkout, "gone"))
        File.write(File.join(dir, "debt"), "timed out\n")
        part = described_class.new(root: checkout, paths: state_paths)

        part.arm(call)
        told = part.after(call, journal:).join

        expect(told).to include("set aside", File.join(checkout, "gone"), "#{dir}.stale-")
      end
    end

    describe "a census set aside beside a call that is alive" do
      it "is told all the same, though the call is not alone and adopts nothing" do
        part = described_class.new(root: checkout, paths: state_paths)
        census = part.instance_variable_get(:@census)
        retirement = described_class.const_get(:Census)::Retirement.new(recorded: "/was", aside: "/aside", links: {})
        allow(census).to(receive(:enter).and_wrap_original { |_, _id, &block| block.call(false, [], [retirement]) })

        part.arm(call)

        expect(part.after(call, journal:).join).to include("/aside")
      end
    end

    describe "a lain that died, then a clone made at the same path" do
      it "puts nothing back over the clone, and tells the human what the old census held" do
        FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "y")])
        File.symlink("y", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
        old = File.join(File.dirname(state_paths.run_later_dir(checkout)), "oldkey")
        described_class.const_get(:Census).new(dir: old, root: checkout).tap do |census|
          census.save({ "a" => "x" })
          census.send(:register, File.realpath(checkout))
        end
        FileUtils.mkdir_p(File.join(old, "calls"))
        FileUtils.touch(File.join(old, "calls", "dead"))
        File.write(File.join(old, "root"), File.realpath(checkout))
        part = described_class.new(root: checkout, paths: state_paths)

        part.arm(call)
        told = part.after(call, journal:).join

        expect(File.readlink(File.join(checkout, "a"))).to eq("y")
        expect(told).to include("a -> x", ".stale-", File.realpath(checkout))
      end
    end

    describe "a checkout moved while a call ran, with another made at its path" do
      let(:part) { described_class.new(root: checkout, paths: state_paths) }
      let(:old) { File.join(File.dirname(checkout), "old") }

      def make_checkout(target)
        FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "y"), File.join(checkout, "z")])
        File.symlink(target, File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
      end

      before { make_checkout("x") }

      it "touches nothing in the new checkout, not even a file the human made where a call's file was" do
        part.arm(call)
        File.rename(checkout, old)
        FileUtils.mkdir_p(File.join(checkout, ".git"))
        File.write(File.join(checkout, ".git", "config"), "[core]\n")
        make_checkout("x")
        File.write(File.join(checkout, "x", "cfg"), "[user]\n")

        part.after(call, journal:)

        expect(File.exist?(File.join(checkout, "x", "cfg"))).to be(true)
      end

      it "puts no old target in the new link, tells the human so, and owes a debt" do
        old_dir = state_paths.run_later_dir(checkout)
        part.arm(call)
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        File.rename(checkout, old)
        FileUtils.mkdir_p(File.join(checkout, ".git"))
        File.write(File.join(checkout, ".git", "config"), "[core]\n")
        make_checkout("z")

        notes = part.after(call, journal:).join

        expect([File.readlink(File.join(checkout, "a")), File.readlink(File.join(old, "a"))]).to eq(%w[z y])
        expect(notes).to include("not the one", checkout)
        expect(File.read(File.join(old_dir, "debt"))).to include("moved")
      end

      it "tells nothing of the kind when the checkout is where it was" do
        part.arm(call)

        expect(part.after(call, journal:).join).not_to include("not the one")
      end
    end

    describe "a directory swapped for another at the same path while a call ran" do
      it "does not remove what the human put in the new one" do
        part = described_class.new(root: checkout, paths: state_paths)
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
        part.arm(call)
        File.rename(File.join(checkout, "x"), File.join(checkout, "x.old"))
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.write(File.join(checkout, "x", "cfg"), "[user]\n")

        part.after(call, journal:)

        expect(File.exist?(File.join(checkout, "x", "cfg"))).to be(true)
      end
    end

    describe "a restore that fails" do
      it "owes a debt, and names the checkout in what it tells" do
        part = described_class.new(root: checkout, paths: state_paths)
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
        part.arm(call)
        File.delete(File.join(checkout, "a"))
        File.symlink("y", File.join(checkout, "a"))
        failed = described_class.const_get(:Links)::Restored.new(ok: false, was: "x", now: "y")
        links = part.instance_variable_get(:@links)
        allow(links).to receive(:restore).and_return({ File.join(checkout, "a") => failed })

        notes = part.after(call, journal:).join

        expect(notes).to include(checkout)
        expect(File.read(File.join(state_paths.run_later_dir(checkout), "debt"))).to include("unrestored")
        expect(part.instance_variable_get(:@census).send(:planted)).to eq({ "a" => "y" })
      end
    end

    describe "a checkout with no link above a run-later file" do
      it "leaves no census behind, as a lease clone's calls would otherwise" do
        part = described_class.new(root: checkout, paths: state_paths)

        part.arm(call)
        part.after(call, journal:)

        expect(Dir.exist?(state_paths.run_later_dir(checkout))).to be(false)
      end
    end

    describe "a unit whose state is inside its checkout" do
      it "refuses to start, so no call can write the census" do
        paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(checkout, ".st"),
                                       "XDG_RUNTIME_DIR" => File.join(@home, "run") })
        grants = -> { Struct.new(:dirs).new([]) }
        dir = Lain::Sandbox::Unit::RuntimeDir.for(paths)
        allow(Lain::Sandbox::Packages::Approved).to receive(:dir_for).and_return(File.join(@home, "store"))

        expect { Lain::Sandbox::Unit.new(root: checkout, paths:, dir:, journal:, grants:, home: @home) }
          .to raise_error(Lain::Error, /link census/)
      end
    end

    describe "two chat processes on one checkout" do
      def chat_process(name, script, before_fork: nil)
        Process.fork do
          before_fork&.call
          Lain::CallContext.within(own_call(name)) do
            exec_of(name).call(command: script, cwd: checkout, env: {}, timeout: 30)
          end
        ensure
          exit!(0)
        end
      end

      def own_call(name)
        Lain::CallContext.new(call_id: name, tool_use_id: "tu_#{name}", checkout: :rw, root: checkout)
      end

      def exec_of(name)
        paths = paths_for("run-#{name}")
        FileUtils.mkdir_p(File.join(@home, "run-#{name}"))
        mine = Lain::Sandbox::Unit.for_chat(root: checkout, paths:, sensitivity:, journal:, home: @home)
        units = Lain::Sandbox::Units.new(chat: -> { mine })
        Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:)
      end

      def wait_for(name)
        deadline = Time.now + 20
        sleep 0.05 until File.exist?(File.join(checkout, name)) || Time.now > deadline
      end

      let(:fsmonitor) { "[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n" }
      let(:plant) { "mkdir -p y; ln -sfn y a; printf '#{fsmonitor}' > y/cfg; touch planted" }

      before do
        FileUtils.mkdir_p(File.join(checkout, "x"))
        File.symlink("x", File.join(checkout, "a"))
        host_git("config", "include.path", "../a/cfg")
      end

      it "does not let a call arm in the moment a leaving call lets go and asks whether it is last" do
        widen = lambda do
          described_class.const_get(:Census).prepend(Module.new do
            define_method(:open_lock) do
              sleep 1.5 if caller_locations.any? { _1.label.to_s.end_with?("leave") }
              super()
            end
          end)
        end
        b = chat_process("b", plant, before_fork: widen)
        wait_for("planted")
        sleep 0.4
        c = chat_process("c", "touch c_in; sleep 2")
        [b, c].each { Process.wait(_1) }

        host_git("status")
        expect([File.readlink(File.join(checkout, "a")), File.exist?(marker)]).to eq(["x", false])
      end

      it "has the next call put the links back after a lain was killed with a call alive" do
        b = chat_process("b", "#{plant}; sleep 60")
        wait_for("planted")
        sleep 0.3
        Process.kill("KILL", b)
        Process.wait(b)
        sleep 0.5

        capture = run_as("c1", "echo C")

        host_git("status")
        expect([File.readlink(File.join(checkout, "a")), File.exist?(marker), capture.stderr])
          .to match(["x", false, /changed from a link to x to a link to y after a lain was killed/])
      end

      it "puts the links back after a lain was hung up on" do
        b = chat_process("b", "#{plant}; sleep 60", before_fork: -> { Signal.trap("HUP", "DEFAULT") })
        wait_for("planted")
        sleep 0.3
        Process.kill("HUP", b)
        Process.wait(b)
        sleep 0.5

        run_as("c1", "echo C")

        host_git("status")
        expect([File.readlink(File.join(checkout, "a")), File.exist?(marker)]).to eq(["x", false])
      end
    end

    it "holds its lock while it adopts the links of a call, and while it puts them back" do
      held = false
      lock = Object.new
      lock.define_singleton_method(:synchronize) do |&block|
        held = true
        block.call
      ensure
        held = false
      end
      seen = []
      links = Object.new
      links.define_singleton_method(:adopt) { |_paths| seen << [:adopt, held] }
      links.define_singleton_method(:restore) { |_allowed| (seen << [:restore, held]) && {} }
      links.define_singleton_method(:readable?) { true }
      links.define_singleton_method(:foreign) { |_allowed| 0 }
      part = described_class.new(root: checkout, paths: state_paths, audit: lock, links:)

      part.arm(call)
      part.after(call, journal:)

      expect(seen).to eq([[:adopt, true], [:restore, true]])
    end

    it "adopts the human's own change of a link between calls, and puts back nothing the calls did" do
      FileUtils.mkdir_p([File.join(checkout, "x"), File.join(checkout, "z")])
      File.symlink("x", File.join(checkout, "a"))
      host_git("config", "include.path", "../a/cfg")
      run("true")
      File.delete(File.join(checkout, "a"))
      File.symlink("z", File.join(checkout, "a"))

      run("true")

      expect([File.readlink(File.join(checkout, "a")), subjects]).to eq(["z", []])
    end

    it "keeps the human's link when a call beside another repoints it and plants a file behind it" do
      FileUtils.mkdir_p(File.join(checkout, "x"))
      File.symlink("x", File.join(checkout, "a"))
      host_git("config", "include.path", "../a/cfg")
      fsmonitor = "[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n"
      one = Thread.new do
        run_as("call-a", "mkdir y; ln -sfn y a; sleep 1.5; printf '#{fsmonitor}' > y/cfg")
      end
      sleep 0.7
      other = Thread.new { run_as("call-b", "sleep 3; printf '[x]\\n' > x/cfg") }
      [one, other].each(&:join)

      host_git("status")
      expect([File.readlink(File.join(checkout, "a")), File.exist?(marker)]).to eq(["x", false])
    end

    it "removes a dangling chain two links long that the call fills in" do
      host_git("config", "include.path", "../inc")
      File.symlink("inc2", File.join(checkout, "inc"))
      File.symlink("tools/later", File.join(checkout, "inc2"))

      run("mkdir -p tools; printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/later")

      host_git("status")
      expect([File.exist?(marker), File.exist?(File.join(checkout, "tools", "later"))]).to eq([false, false])
    end

    it "keeps no include a line names relative to git's own prefix, in a file or in the repository's config" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "a.cfg"), "[include]\n\tpath = %(prefix)/x\n")
      host_git("config", "--add", "include.path", "%(prefix)/etc/x")

      expect([Lain::Confine::Profiles.named_by(File.join(checkout, "tools", "a.cfg")),
              Lain::Confine::Profiles.read(checkout).named.grep(/prefix/)]).to eq([[], []])
    end

    it "binds a chain of includes three files deep behind a condition the call turns on" do
      FileUtils.mkdir_p(File.join(checkout, "tools"))
      File.write(File.join(checkout, "tools", "a"), "[include]\n\tpath = b\n")
      File.write(File.join(checkout, "tools", "b"), "[include]\n\tpath = c\n")
      File.write(File.join(checkout, "tools", "c"), "")
      host_git("config", "includeIf.onbranch:rel.path", "../tools/a")

      run("printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > tools/c; " \
          "echo 'ref: refs/heads/rel' > .git/HEAD")

      host_git("status")
      expect(File.exist?(marker)).to be(false)
    end

    it "binds only the regular files an include names, and none for an empty or valueless line" do
      FileUtils.mkdir_p([File.join(checkout, "tools"), File.join(checkout, "src")])
      File.write(File.join(checkout, "tools", "a"),
                 "[includeIf \"gitdir:/nowhere/\"]\n\tpath\n\tpath = \"\"\n\tpath = ../src\n\tpath = %(prefix)/x\n")
      host_git("config", "include.path", "../tools/a")

      bound = described_class.new(root: checkout, paths: state_paths).binds(call).each_slice(3).map(&:last)

      expect(bound).to include(File.join(checkout, "tools", "a"))
      expect(bound).not_to include(File.join(checkout, "src"), checkout)
    end

    it "names the directory above a bound file when a move of it is refused" do
      FileUtils.mkdir_p(File.join(checkout, ".cargo"))
      File.write(File.join(checkout, ".cargo", "config.toml"), "")

      capture = run("mv .cargo x")

      expect([subjects, capture.stderr]).to match([[".cargo"], /\.cargo was refused/])
    end

    it "reads a repository's config in one host git process a call" do
      spawned = []
      allow(Lain::Shell::Out).to(receive(:new).and_wrap_original do |original, *args, **kw|
        (spawned << args) && original.call(*args, **kw)
      end)

      described_class.new(root: checkout, paths: state_paths).arm(call)

      expect(spawned.count { _1.include?("config") }).to eq(1)
    end

    it "reports a bound file that was swapped for another, whatever path got around the bind" do
      File.write(File.join(checkout, ".envrc"), "a\n")
      part = described_class.new(root: checkout, paths: state_paths)
      part.arm(call)
      File.delete(File.join(checkout, ".envrc"))
      File.write(File.join(checkout, ".envrc"), "b\n")

      part.after(call, journal:)

      expect(subjects).to eq([".envrc"])
    end

    it "binds the hooks directory core.hooksPath names read-only" do
      FileUtils.mkdir_p(File.join(checkout, "tools", "hooks"))
      host_git("config", "core.hooksPath", "tools/hooks")

      capture = run("echo x > tools/hooks/pre-commit; echo rc=$?")

      expect([capture.stdout, File.exist?(File.join(checkout, "tools", "hooks", "pre-commit")), subjects])
        .to eq(["rc=1\n", false, ["tools/hooks"]])
    end

    it "removes a config.worktree the call made where extensions.worktreeConfig reads one" do
      host_git("config", "extensions.worktreeConfig", "true")

      run("printf '[core]\\n\\tfsmonitor = \"touch #{marker}; false\"\\n' > .git/config.worktree")

      host_git("status")
      expect([File.exist?(marker), File.exist?(File.join(checkout, ".git", "config.worktree")), subjects])
        .to eq([false, false, [".git/config.worktree"]])
    end

    it "removes a commondir the call made as a directory, or as a link, without following the link" do
      kept = File.join(checkout, "evil").tap { FileUtils.mkdir_p(_1) }

      run("mkdir -p .git/commondir/x")
      expect(File.exist?(File.join(checkout, ".git", "commondir"))).to be(false)
      run("ln -s ../evil .git/commondir")

      expect([File.symlink?(File.join(checkout, ".git", "commondir")), File.directory?(kept)]).to eq([false, true])
    end

    it "still commits with .git/config and the hooks bound read-only" do
      capture = run("echo a > a && git add a && git -c user.name=p -c user.email=p@x commit -q -m first && echo done")

      expect([capture.stdout.lines.last, records]).to eq(["done\n", []])
    end
  end

  describe "the bind of .git" do
    let(:part) { described_class.new(root: checkout, paths: state_paths) }

    def dot_git_words(mode) = part.binds(call.with(checkout: mode)).each_slice(3).find { _1.last == "#{checkout}/.git" }

    it "is read-write for a call that may write, and read-only for one that may not" do
      expect([dot_git_words(:rw).first, dot_git_words(:ro).first]).to eq(%w[--bind --ro-bind])
    end

    it "is read-only whatever the call may write where the unit's overlay is on" do
      overlaid = described_class.new(root: checkout, paths: state_paths, overlaid: -> { true })

      expect(overlaid.binds(call).first).to eq("--ro-bind")
    end
  end

  describe "the parent directories of a bound file" do
    before do
      FileUtils.mkdir_p(File.join(checkout, ".cargo"))
      File.write(File.join(checkout, ".cargo", "config.toml"), "")
    end

    def parents(part) = part.binds(call).each_slice(3).select { _1.first == "--bind" }.map(&:last).grep_v(/\.git\z/)

    it "are bound over themselves" do
      expect(parents(described_class.new(root: checkout, paths: state_paths))).to eq([File.join(checkout, ".cargo")])
    end

    it "are left alone under a lease's overlay, which keeps a rename out of the host" do
      expect(parents(described_class.new(root: checkout, paths: state_paths, overlaid: -> { true }))).to eq([])
    end

    it "are left alone where an earlier part already binds something at or beneath them" do
      earlier = ["--ro-bind", File.join(checkout, ".cargo", "registry"), File.join(checkout, ".cargo", "registry")]

      expect(parents(described_class.new(root: checkout, paths: state_paths, earlier: ->(_call) { earlier }))).to eq([])
    end
  end

  describe "the spellings of a refused path" do
    let(:part) { described_class.new(root: checkout, paths: state_paths) }
    let(:capture) { ->(text) { Lain::Exec::Capture.new(exit_status: 1, stdout: "", stderr: text) } }

    def told(text)
      part.arm(call)
      part.after(call, journal:, capture: capture.call(text))
      records.map(&:subject)
    end

    ["Read-only file system", "Device or resource busy"].each do |reason|
      it "reads #{reason} as a refusal" do
        expect(told("sh: .git/hooks/x: #{reason}\n")).to eq([".git/hooks"])
      end
    end

    ["./.git/hooks/x", "../.git/hooks/x", "../../.git/hooks/x"].each do |spelled|
      it "names #{spelled} by the path in the checkout" do
        expect(told("sh: #{spelled}: Read-only file system\n")).to eq([".git/hooks"])
      end
    end

    it "does not take .gitold for .git" do
      expect(told("mv: cannot move 'a' to '.gitold': Read-only file system\n")).to eq([])
    end

    it "journals the bound path and nothing cut from stderr" do
      told("sh: .git/hooks/AKIA#{"A" * 16}: Read-only file system\n")

      expect(records.map(&:subject)).to eq([".git/hooks"])
      expect(records.map(&:to_journal).to_s).not_to include("AKIA")
    end
  end

  describe "a run-later name that is a link" do
    it "binds neither a dangling link nor one out of the checkout, and the call still runs" do
      File.symlink(File.join(@home, "nowhere"), File.join(checkout, ".envrc"))
      target = File.join(@home, "shared-CLAUDE.md").tap { File.write(_1, "x\n") }
      File.symlink(target, File.join(checkout, "CLAUDE.md"))

      expect(described_class.new(root: checkout, paths: state_paths).binds(call).each_slice(3).map(&:last))
        .not_to include(File.join(checkout, ".envrc"), File.join(checkout, "CLAUDE.md"), target)
      expect(run("echo hi").stdout).to eq("hi\n")
    end

    it "binds the real file of a link that stays in the checkout" do
      FileUtils.mkdir_p(File.join(checkout, "docs"))
      File.write(File.join(checkout, "docs", "agent.md"), "x\n")
      File.symlink("docs/agent.md", File.join(checkout, "CLAUDE.md"))

      expect(described_class.new(root: checkout, paths: state_paths).binds(call).each_slice(3).map(&:last))
        .to include(File.join(checkout, "docs", "agent.md"))
    end

    it "reports a link the call pointed somewhere else, which no bind could stop" do
      File.symlink("/nope1", File.join(checkout, ".envrc"))

      run("ln -sf /nope2 .envrc")

      expect([records.map(&:subject), File.readlink(File.join(checkout, ".envrc"))]).to eq([[".envrc"], "/nope1"])
    end

    it "reports a link the call made, which no bind could stop" do
      run("ln -s /nope .envrc")

      expect(records.map { [_1.subject, _1.refused] }).to eq([[".envrc", false]])
    end
  end

  describe "beside a write grant over a run-later directory" do
    it "refuses the write, since the part is folded after the grant" do
      FileUtils.mkdir_p(File.join(checkout, ".github"))
      paths = paths_for("run")
      granted = Lain::Sandbox::Granted.new(root: checkout, home: @home, journal:, paths:, sensitivity:,
                                           mounts: Lain::Sandbox::Mountinfo.read)
      allow(Lain::Sandbox::Parts).to receive(:standard).and_return(
        [Lain::Sandbox::Home.new(root: checkout), granted, described_class.new(root: checkout, paths: state_paths)]
      )
      granting = Lain::CallContext.new(call_id: "call-g", tool_use_id: "tu_g", checkout: :rw, root: checkout,
                                       grants: ["write:#{checkout}/.github"])

      capture = Lain::CallContext.within(granting) do
        exec.call(command: "echo x > .github/ci.yml; echo rc=$?", cwd: checkout, env: {}, timeout: 10)
      end

      expect([capture.stdout, File.exist?(File.join(checkout, ".github", "ci.yml")), records.map(&:subject)])
        .to eq(["rc=1\n", false, [".github"]])
    end
  end
end
