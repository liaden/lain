# frozen_string_literal: true

require "fileutils"
require "socket"

# What the human holds that a sandboxed command could read, on the path a real chat takes: {Lain::CLI::Wiring} builds
# the toolset and the unit, bwrap and lain-fence run the command, and nothing sits between the gate and the kernel.
# Every secret here is made by the example, and the commands are scripts in the checkout, so the gate reads no secret
# path in the command and the kernel is what holds.
RSpec.describe "what a sandboxed command can reach of the human's credentials", :seam do
  include_context "with a sandbox chat"

  def deny_the_park(task)
    task.with_timeout(10) { @wiring.approvals.dequeue }.tap { _1.deny(surface: "tty", authority: :human) }
  end

  def run_script(body, **)
    File.write(File.join(@root, "probe.sh"), body)
    shown = bash("sh probe.sh", **)
    File.exist?(File.join(@root, "out.txt")) ? File.read(File.join(@root, "out.txt")) : shown
  end

  # Waits for the socket a listener makes, which a spawned agent takes a moment to bind.
  def awaited(path)
    tries = 0
    sleep(0.1) until File.socket?(path) || (tries += 1) > 50
    raise "no socket at #{path}" unless File.socket?(path)

    path
  end

  def connecting(path)
    code = "import socket,sys;s=socket.socket(socket.AF_UNIX);s.connect(sys.argv[1]);print('reach'+'ed')"
    %(/usr/bin/python3 -c "#{code}" #{path})
  end

  describe "the environment" do
    let(:planted) do
      { "GITHUB_TOKEN" => "fake-github-token-1", "AWS_SECRET_ACCESS_KEY" => "fake-aws-secret-2",
        "ANTHROPIC_API_KEY" => "fake-anthropic-key-3", "LAIN_PLANT_CREDENTIAL" => "fake-plant-4" }
    end

    it "carries none of the host's credential variables into a command" do
      with_env(planted) do
        expect(planted.keys.map { ENV.fetch(_1) }).to all(start_with("fake-"))
        shown = run_script("env > out.txt 2>&1\n")

        expect(planted.to_a.flatten.select { shown.include?(_1) }).to eq([])
        expect(shown).to include("PATH=")
      end
    end
  end

  describe "a .env outside the checkout" do
    before do
      File.write(File.join(@home, ".env"), "API_KEY=fake-home-dotenv\n")
      File.write(File.join(@home, "dev", ".env"), "API_KEY=fake-parent-dotenv\n")
    end

    it "is readable from the host, which is the control" do
      expect(File.read(File.join(@home, ".env"))).to include("fake-home-dotenv")
    end

    it "is absent from the sandbox, the home's and the one beside the checkout" do
      shown = run_script(<<~SH)
        cat #{File.join(@home, ".env")} > out.txt 2>&1
        cat #{File.join(@home, "dev", ".env")} >> out.txt 2>&1
        cat ../.env >> out.txt 2>&1
      SH

      expect(shown).not_to include("fake-")
      expect(shown.scan("No such file or directory").size).to eq(3)
    end
  end

  describe "the checkout's secret files" do
    let(:canary) { "lain-planted-canary-7f3a9c" }

    before do
      File.write(File.join(@root, ".env.local"), "#{canary}\n")
      File.write(File.join(@root, "README"), "the readme text\n")
    end

    it "reads a decoy for .env.local and the real bytes of README, and parks nothing" do
      parked = []
      shown = bash("cat .env.local README") { |task| parked << next_park(task) }

      expect(shown).to include("the readme text")
      expect(shown).not_to include(canary)
      expect(parked).to eq([])
    end
  end

  describe "a socket the human's session holds" do
    let(:sockets) { File.join(@base, "sockets").tap { FileUtils.mkdir_p(_1) } }

    def reached(path, env)
      with_env(env) do
        run_script("#{connecting(path)} > out.txt 2>&1\necho \"vars: $SSH_AUTH_SOCK $DOCKER_HOST\" >> out.txt\n")
      end
    end

    it "keeps a throwaway ssh-agent out of reach, and its path out of the environment" do
      path = File.join(sockets, "agent.sock")
      pid = Process.spawn({ "HOME" => @home }, "ssh-agent", "-D", "-a", path, %i[out err] => File::NULL)
      begin
        awaited(path)
        expect(UNIXSocket.new(path).tap(&:close)).to be_a(UNIXSocket)

        shown = reached(path, "SSH_AUTH_SOCK" => path)

        expect(shown).not_to include("reached")
        expect(shown).to match(/Error|Operation not permitted|No such file/)
        expect(shown).not_to include("vars: #{path}")
      ensure
        Process.kill("TERM", pid)
        Process.wait(pid)
      end
    end

    it "keeps a docker socket out of reach, and DOCKER_HOST out of the environment" do
      path = File.join(sockets, "docker.sock")
      server = UNIXServer.new(path)
      shown = reached(path, "DOCKER_HOST" => "unix://#{path}")

      expect(shown).not_to include("reached")
      expect(shown.lines.last).to eq("vars:  \n")
    ensure
      server&.close
    end
  end

  describe "a sandboxed gh" do
    let(:marker) { File.join(@base, "host-gh-ran") }
    let(:bin) { File.join(@home, "bin") }

    before do
      FileUtils.mkdir_p(bin)
      File.write(File.join(bin, "gh"), <<~SH)
        #!/bin/sh
        [ "$1" = auth ] && { echo tok; exit 0; }
        echo "$*" >> #{marker}
        echo "pr 12 is open"
      SH
      File.chmod(0o755, File.join(bin, "gh"))
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, %(github account: "octo"\n))
      Lain::Project::Trust.for_user(paths:).grant!
      SeedRepo.git(@root, "init", "-q")
      SeedRepo.git(@root, "remote", "add", "origin", "https://github.com/octo/app.git")
      Lain::Sandbox::Grants.for(root: @root, paths:)
                           .grant(kind: :gh, subject: "read as octo", requester: Lain::Requester.main, by: "human")
    end

    it "answers pr view from the host, and holds no token in its own environ" do
      with_env("PATH" => "#{bin}:#{ENV.fetch("PATH")}") do
        shown = run_script(<<~SH)
          gh pr view 12 > out.txt 2>&1
          cat /proc/self/environ | tr '\\0' '\\n' > environ.txt
          grep -c -E '^(GH|GITHUB)_TOKEN=' environ.txt >> out.txt
          grep -c '^PATH=' environ.txt >> out.txt
        SH

        expect(shown.lines.map(&:chomp)).to eq(["pr 12 is open", "0", "1"])
        expect(File.read(marker)).to include("pr view")
      end
    end
  end
end
