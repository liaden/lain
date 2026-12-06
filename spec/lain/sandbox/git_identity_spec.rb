# frozen_string_literal: true

# Real bwrap and a real git inside it, over a host whose own git config would sign, run hooks and name another author.
RSpec.describe Lain::Sandbox::GitIdentity, :seam do
  let(:journal) { RecordingChannel.new }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end
  let(:unit) { Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home) }
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit })) }
  let(:host_global) { File.join(@home, "host-gitconfig") }
  let(:hook_marker) { File.join(@home, "global-hook-ran") }

  def git(dir, *args) = SeedRepo.git(dir, *args)

  def run(command, env: {})
    Lain::CallContext.within(a_call(call_id: "call-1", tool_use_id: "tu_1")) do
      exec.call(command:, cwd: checkout, env:, timeout: 20)
    end
  end

  def write_host_config
    hooks = File.join(@home, "global-hooks")
    FileUtils.mkdir_p(hooks)
    File.write(File.join(hooks, "pre-commit"), "#!/bin/sh\ntouch #{hook_marker}\n")
    File.chmod(0o755, File.join(hooks, "pre-commit"))
    File.write(host_global, <<~INI)
      [user]
        name = Pinned Author
        email = pinned@example.test
        signingkey = 0000000000000000
      [commit]
        gpgsign = true
      [core]
        hooksPath = #{hooks}
    INI
  end

  around do |example|
    socket_tmpdir("sandbox-gitid") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(checkout)
      write_host_config
      git(checkout, "init", "-q", "-b", "main")
      with_env("HOME" => @home, "GIT_CONFIG_GLOBAL" => host_global) { example.run }
    ensure
      unit.stop
    end
  end

  def enter_sandbox
    absent_binary("bwrap cannot make a user namespace on this host") unless
      system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
    raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

    allow(Lain::Sandbox::Parts).to receive(:standard) do |unit:, root:, **|
      [Lain::Sandbox::Home.new(root:), described_class.for(root:, paths: unit.paths, journal: unit.journal)]
    end
    unit.start
  end

  describe "in a sandbox over a checkout" do
    before { enter_sandbox }

    it "commits as the pinned author, unsigned, with no global hook run, whatever git config the call was given" do
      capture = run("git commit --allow-empty -q -m x && git log -1 --format='%an <%ae>|%G?'",
                    env: { "GIT_CONFIG_GLOBAL" => host_global })

      expect(capture.stdout.strip).to eq("Pinned Author <pinned@example.test>|N")
      expect(File.exist?(hook_marker)).to be(false)
    end

    it "reads only its own file and the repository's config" do
      origins = run("git config --list --show-origin").stdout.lines.map { _1[/\Afile:(\S+)/, 1] }.uniq

      expect(origins.size).to eq(2)
      expect(origins).to include(a_string_ending_with(".gitconfig"), ".git/config")
      expect(origins).not_to include(host_global)
    end

    it "gives the file nothing but the two keys, and no way to write it" do
      file = run("echo $GIT_CONFIG_GLOBAL").stdout.strip

      expect(File.read(file)).to match(/\A\[user\]\n\s+name = "Pinned Author"\n\s+email = "pinned@example.test"\n\z/)
      expect(run("echo x >> #{file}; echo $?").stdout.strip).not_to eq("0")
    end
  end

  describe "in a sandbox whose host author needs quoting" do
    before do
      git(checkout, "config", "--file", host_global, "user.name", 'O"Brien \\ x')
      enter_sandbox
    end

    it "gives git the name verbatim" do
      expect(run("git config user.name").stdout).to eq("O\"Brien \\ x\n")
    end
  end

  describe ".for a checkout" do
    it "points git at its file alone and switches the system config off" do
      part = described_class.for(root: checkout, paths:)

      expect(part.env(a_call)).to eq("GIT_CONFIG_GLOBAL" => part.binds(a_call).last, "GIT_CONFIG_NOSYSTEM" => "1")
    end
  end

  describe "in a sandbox whose host names no author" do
    before do
      File.write(host_global, File.read(host_global).sub(/\[user\].*?(?=\[commit\])/m, ""))
      enter_sandbox
    end

    it "an unset author gives a file with no identity, and the global config is still hidden" do
      file = run("echo $GIT_CONFIG_GLOBAL", env: { "GIT_CONFIG_GLOBAL" => host_global }).stdout.strip
      commit = run("git commit --allow-empty -q -m x")

      expect(File.read(file)).not_to include("[user]")
      expect(commit.exit_status).not_to eq(0)
      expect(commit.stderr).to match(/tell me who you are|empty ident/i)
      expect(File.exist?(hook_marker)).to be(false)
      expect(run("git config --get core.hooksPath; git config --get commit.gpgsign").stdout).to eq("")
    end

    it "journals the missing key once" do
      run("true")
      run("true")

      degraded = journal.events.grep(Lain::Telemetry::CapabilityDegraded)
      expect(degraded.size).to eq(1)
      expect(degraded.first.provider).to include("user.name is not set")
    end
  end

  describe ".for a root with no git dir" do
    it "writes no file and adds no env or binds" do
      Dir.mktmpdir("lain-gitid-scratch") do |bare|
        part = described_class.for(root: bare, paths:)
        part.start

        expect(part.env(a_call)).to eq({})
        expect(part.binds(a_call)).to eq([])
        expect(Dir.glob(File.join(paths.state_home, "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) }).to eq([])
      end
    end
  end
end
