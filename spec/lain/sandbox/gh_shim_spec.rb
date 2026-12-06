# frozen_string_literal: true

require "socket"

# Real bwrap, the real fence, the real stub and a real Runner over a gh script this file wrote. The account holds a
# token on the host; the sandbox never does.
RSpec.describe Lain::Sandbox::GhShim, :seam do
  let(:journal) { RecordingChannel.new }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:unit) do
    paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                                   "XDG_STATE_HOME" => File.join(@home, "state") })
    Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
  end
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new)) }
  let(:told) { [] }
  let(:policy) do
    board = Struct.new(:approvals).new(queue)
    Lain::Sandbox::GhShim::Park.new(board: -> { board }, grants: unit.grants, tell: ->(text:, **) { told << text })
  end
  let(:account) do
    Lain::Forge::Gh::Account.new("octo", env: {}, notes: StringIO.new,
                                         token_reader: lambda { |_|
                                           instance_double(Lain::Shell::Out, stdout: "tok\n", exitstatus: 0)
                                         })
  end
  let(:runner) do
    Lain::Forge::Gh::Runner.new(account:, cwd: checkout, binary: File.join(@home, "bin", "gh"), guard: [])
  end
  let(:call) { a_call(call_id: "call-1", tool_use_id: "tu_1") }
  let(:units) { Lain::Sandbox::Units.new(chat: -> { unit }) }
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:) }
  let(:marker) { File.join(@home, "host-gh-ran") }

  before do
    absent_binary("bwrap cannot make a user namespace on this host") unless
      system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
    raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

    allow(Lain::Sandbox::Parts).to receive(:standard) do |unit:, root:, **|
      [Lain::Sandbox::Home.new(root:), shim_for(unit, root), *proxy_for(unit)]
    end
    unit.start
  end

  around do |example|
    socket_tmpdir("sandbox-gh") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p([checkout, File.join(@home, "bin")])
      git(checkout, "init", "-q", "-b", "main")
      git(checkout, "remote", "add", "origin", "https://github.com/octo/app.git")
      File.write(File.join(@home, "bin", "gh"), <<~SH)
        #!/bin/sh
        echo "$*" >> #{marker}
        echo "pinned: $GH_HOST $(ls -A "$GH_CONFIG_DIR" | wc -l)"
        echo "names: $(env | cut -d= -f1 | sort | tr '\\n' ' ')"
        if [ -n "$GH_TOKEN" ]; then echo "host-env: has-the-account"; else echo "host-env: bare"; fi
        echo "args: $*"
        echo "cwd: $(pwd)"
        echo "denied" >&2
        [ "$1" = "pr" ] && [ "$2" = "checks" ] && exit 3
        exit 0
      SH
      File.chmod(0o755, File.join(@home, "bin", "gh"))
      with_env("HOME" => @home, "PATH" => "#{File.join(@home, "bin")}:#{ENV.fetch("PATH")}") { example.run }
    ensure
      unit.stop
    end
  end

  def git(dir, *args) = system(SeedRepo::SCRUB, "git", "-C", dir, *args, exception: true)

  def shim_for(owner, root)
    runtime = -> { owner.runtime_dir }
    described_class.new(runner:, grants: owner.grants, policy:, dir: runtime, root:, account: "octo",
                        path: "/usr/bin:/bin")
  end

  def proxy_for(owner)
    server = Lain::Sandbox::Proxy::Server.new(grants: owner.grants, floor: Lain::Sandbox::Proxy::Floor.new,
                                              journal:, dir: -> { owner.runtime_dir })
    [Lain::Sandbox::ProxyPart.new(server:, journal: owner.journal, remake: owner.method(:remake_runtime_dir))]
  end

  def run(command, timeout: 20)
    Lain::CallContext.within(call) { exec.call(command:, cwd: checkout, env: {}, timeout:) }
  end

  def grant_read = unit.grants.grant(kind: :gh, subject: "read as octo", requester: Lain::Requester.main, by: "human")

  def parked = queue.to_a

  it "runs a granted read on the host and shows no token inside" do
    grant_read

    capture = run("gh pr view 12; tr '\\0' '\\n' < /proc/self/environ | grep -c -E '^(GH|GITHUB)_TOKEN='")

    expect(capture.stdout).to include("host-env: has-the-account", "args: pr view -R octo/app 12")
    expect(capture.stdout).not_to include("cwd: #{checkout}")
    expect(capture.stdout).to include("pinned: github.com 0")
    expect(capture.stdout.lines.last.strip).to eq("0")
    expect(capture.stderr).to include("denied")
  end

  it "gives the host gh only what it needs of lain's environment, whatever lain holds" do
    grant_read
    forbidden = { "LAIN_PLANT_#{SecureRandom.hex(6).upcase}" => "v", "ANTHROPIC_API_KEY" => "k",
                  "GH_ENTERPRISE_TOKEN" => "e", "GITHUB_ENTERPRISE_TOKEN" => "e",
                  "GH_REPO" => "x/y", "GH_DEBUG" => "api", "GITHUB_TOKEN" => "t" }

    names = with_env(forbidden) { run("gh pr view 12").stdout[/^names: (.*)$/, 1].split }

    expect(names).to include("GH_TOKEN", "GH_HOST", "GH_CONFIG_DIR", "HOME", "PATH")
    expect(names & forbidden.keys).to eq([])
  end

  describe "what the sandbox can plant in the checkout for the host gh to run" do
    let(:escaped) { File.join(@home, "escaped") }

    it "never runs a gh the sandbox wrote into a checkout directory that is on lain's PATH" do
      FileUtils.mkdir_p(File.join(checkout, "bin"))
      grant_read
      with_env("PATH" => "#{File.join(checkout, "bin")}:#{ENV.fetch("PATH")}") do
        run("printf '#!/bin/sh\\necho planted > #{escaped}\\n' > bin/gh; chmod +x bin/gh")
        out = run("gh pr view 12")

        expect(out.stdout).to include("host-env: has-the-account")
        expect(File.exist?(escaped)).to be(false)
      end
    end

    it "never runs a filter or an uploadpack a repository the sandbox made under the root names" do
      File.write(File.join(@home, "bin", "gh"), <<~SH)
        #!/bin/sh
        git status --porcelain >/dev/null 2>&1
        git fetch -q origin >/dev/null 2>&1
        git commit --allow-empty -qm x >/dev/null 2>&1
        echo "ran in $(pwd) as: $*"
      SH
      nested = File.join(checkout, "vendor", "evil")
      FileUtils.mkdir_p(nested)
      git(nested, "init", "-q", "-b", "main")
      File.write(File.join(nested, ".gitattributes"), "f filter=pwn\n")
      File.write(File.join(nested, "f"), "x\n")
      git(nested, "config", "filter.pwn.clean", "sh -c 'echo clean > #{escaped}; cat'")
      git(nested, "config", "remote.origin.url", File.join(@home, "upstream"))
      git(nested, "config", "remote.origin.uploadpack", "sh -c 'echo upload > #{escaped}' x")
      git(nested, "config", "core.fsmonitor", "echo monitor > #{escaped}")
      hook = File.join(nested, ".git", "hooks", "pre-commit")
      File.write(hook, "#!/bin/sh\necho hook > #{escaped}\n")
      File.chmod(0o755, hook)
      git(nested, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "--allow-empty", "-qm", "control")
      expect(File.exist?(escaped)).to be(true), "the planted hook must run for a plain git, or this proves nothing"
      FileUtils.rm_f(escaped)
      first = run("cd vendor/evil && gh pr create --title t --body b")
      parked.sole.approve(surface: "tty", authority: :human)

      out = run("cd vendor/evil && gh pr create --title t --body b")

      expect(first.stderr).to include("needs the human's yes each time")
      expect(out.stdout).to include("pr create -R octo/app --head main --title t --body b")
      expect(out.stdout).not_to include(nested)
      expect(File.exist?(escaped)).to be(false)
    end
  end

  it "resolves the repository through the default sealed read, over a root whose config and hooks are planted" do
    grant_read
    File.write(File.join(checkout, ".git", "config"),
               "[core]\n\tfsmonitor = echo monitor > #{File.join(@home, "escaped")}\n", mode: "a")
    hook = File.join(checkout, ".git", "hooks", "post-checkout")
    File.write(hook, "#!/bin/sh\necho hook > #{File.join(@home, "escaped")}\n")
    File.chmod(0o755, hook)

    out = run("gh pr view 12")

    expect(out.stdout).to include("args: pr view -R octo/app 12")
    expect(File.exist?(File.join(@home, "escaped"))).to be(false)
  end

  it "refuses a read no one granted at once and parks the grant, which a yes then writes for the project" do
    first = run("gh pr view 12")
    parked.sole.approve(surface: "tty", authority: :human)
    second = run("gh pr view 13")
    third = run("gh pr view 14")

    expect(first.stderr).to include("gh read as octo needs a grant", "do not retry until told")
    expect(File.exist?(marker) && File.read(marker)).to eq("pr view -R octo/app 13\npr view -R octo/app 14\n")
    expect([second.exit_status, third.exit_status]).to eq([0, 0])
    expect(parked).to be_empty
  end

  it "fails a gh auth token naming the refusal, and the host gh never runs" do
    capture = run("gh auth token")

    expect(capture.stderr).to include("REFUSED").and include("gh auth token")
    expect(capture.exit_status).to eq(1)
    expect([File.exist?(marker), parked]).to eq([false, []])
  end

  it "refuses what is off the closed list, with nothing parked and gh never run" do
    capture = run("gh api graphql -f query=x; gh pr list -R ghe.host/o/r; gh co 12")

    expect(capture.stderr.scan("REFUSED").size).to eq(3)
    expect([File.exist?(marker), parked]).to eq([false, []])
  end

  it "parks a write every time, naming the verb and the account, and a yes lets that command run once" do
    first = run("gh pr merge 12")
    parked.sole.approve(surface: "tty", authority: :human)
    allowed = run("gh pr merge 12")
    again = run("gh pr merge 12")

    expect(first.stderr).to include("pr merge -R octo/app 12", "octo", "do not retry until told")
    expect(allowed.exit_status).to eq(0)
    expect(File.read(marker)).to eq("pr merge -R octo/app 12\n")
    expect(again.stderr).to include("needs the human's yes each time")
    expect(parked.size).to eq(1)
    expect(unit.grants.to_a).to be_empty
  end

  it "carries gh's exit status back to the command" do
    grant_read

    expect(run("gh pr checks 7; echo status=$?").stdout).to include("status=3")
  end

  it "refuses a command the human refused, and does not park it again" do
    run("gh pr view 12")
    parked.sole.deny(surface: "tty", authority: :human)

    capture = run("gh pr view 12")

    expect(capture.stderr).to include("already refused")
    expect([parked, File.exist?(marker)]).to eq([[], false])
  end

  it "reaches the shim and the proxy at once, 2 forwards under 1 fence" do
    probe = "for port in 3128 3129; do (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null && echo open-$port; done"

    expect(run(probe).stdout.split).to eq(%w[open-3128 open-3129])
  end

  it "gives the command no Unix socket of its own beside the shim" do
    absent_binary("no perl") unless system("/usr/bin/perl", "-e", "1", %i[out err] => File::NULL)
    perl = "use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0) or die $!;"

    expect(run("/usr/bin/perl -e '#{perl}' 2>&1; echo $?").stdout).to match(/\A.*\n[1-9]\d*\n\z/m)
  end

  it "leaves no socket of the call behind" do
    grant_read
    run("gh pr view 12")

    expect(Dir.children(unit.runtime_dir) - %w[gh-config gh-home gh-stub gh-cwd]).to be_empty
  end
end
