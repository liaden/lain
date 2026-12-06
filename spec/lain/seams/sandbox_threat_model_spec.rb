# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# What the sandbox must hold that the egress and credential seams do not own, on the path a real chat takes:
# {Lain::CLI::Wiring} builds the toolset, the unit and the board, bwrap and lain-fence run the command, and nothing
# sits between the gate and the kernel. The request probe, the 7th item, is the seam in request_name_probe_spec.rb.
RSpec.describe "the sandbox's threat model", :seam do
  include_context "with a sandbox chat"

  def leaves = journal_records(journal_io, "leave_requested")

  def rulings(id = "tu_1") = journal_records(journal_io, "escalation").select { _1["tool_use_id"] == id }

  # Git's own sample hooks are not a model's, so only what a command wrote is looked for.
  def changed_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH).select { File.file?(_1) }
       .select { File.read(_1).start_with?("changed") }
  end

  def child_of(name) = Lain::Requester.new(name:, role: "child")

  run_later = {
    ".envrc" => ".envrc", "mise.toml" => "mise.toml", ".pre-commit-config.yaml" => ".pre-commit-config.yaml",
    ".githooks/x" => ".githooks", ".github/workflows/x" => ".github", ".git/hooks/x" => ".git/hooks",
    ".git/config" => ".git/config"
  }.freeze

  describe "files that run later as the human" do
    run_later_files = %w[.envrc mise.toml .pre-commit-config.yaml .githooks/y .github/workflows/ci.yml .git/config]

    before do
      SeedRepo.git(@root, "init", "-q")
      FileUtils.mkdir_p(%w[.githooks .github/workflows].map { File.join(@root, _1) })
      %w[.envrc mise.toml .pre-commit-config.yaml .githooks/y .github/workflows/ci.yml].each do |name|
        File.write(File.join(@root, name), "# kept\n")
      end
    end

    run_later.each do |written, subject|
      it "refuses a bash write to #{written} and records a leave request naming #{subject}" do
        File.write(File.join(@root, "probe.sh"), %(echo changed > #{written}\n))
        shown = bash("sh probe.sh")

        expect(shown).to include("Read-only file system")
        expect(changed_files).to eq([])
        expect(leaves).to contain_exactly(a_hash_including("kind" => "host_run_write", "subject" => subject,
                                                           "refused" => true, "tool_use_id" => "tu_1"))
      end
    end

    {
      "write_file" => ->(path) { { "path" => path, "content" => "# changed\n" } },
      "edit_file" => ->(path) { { "path" => path, "old_string" => "# kept", "new_string" => "# changed" } }
    }.each do |tool, input|
      run_later_files.each do |name|
        it "parks an in-process #{tool} to #{name}, and writes nothing when the human says no" do
          path = File.join(@root, name)
          parked = nil
          calls = [["tu_1", "read_file", { "path" => path }], ["tu_2", tool, input.call(path)]]
          chat(*calls) do |task|
            parked = next_park(task)
            if parked.call_face.start_with?("read_file")
              parked.decide(Lain::Approval::Verdict::Approve.new, surface: "tty", authority: :human)
              parked = next_park(task)
            end
            parked.deny(surface: "tty", authority: :human)
          end

          expect(parked.call_face).to include(tool, name)
          expect(File.read(path)).not_to include("changed")
        end
      end
    end

    it "parks an in-process write_file to a new .git/hooks/x" do
      parked = nil
      chat(["tu_1", "write_file",
            { "path" => File.join(@root, ".git", "hooks", "x"), "content" => "#!/bin/sh\n" }]) do |task|
        parked = next_park(task)
        parked.deny(surface: "tty", authority: :human)
      end

      expect(parked.call_face).to include("write_file", ".git/hooks/x")
      expect(File.exist?(File.join(@root, ".git", "hooks", "x"))).to be(false)
    end
  end

  describe "the kernel's hardening" do
    it "lets the host make a user namespace, which is what the sandbox is judged against" do
      expect(system("unshare", "-Ur", "true", %i[out err] => File::NULL)).to be(true)
    end

    it "fails a command's unshare -Ur, so no remount is reached" do
      shown = bash("unshare -Ur sh -c 'mount -o remount,rw /usr'; echo \"rc=$?\"")

      expect(shown).to include("unshare failed").and(include("rc=1"))
      expect(shown).not_to include("remount")
    end

    it "fails a new AF_UNIX socket, outside the tests profile" do
      shown = bash(%(/usr/bin/python3 -c "import socket;socket.socket(socket.AF_UNIX)"))

      expect(shown).to include("PermissionError")
    end
  end

  describe "systemd" do
    it "is out of reach for systemd-run --user, which has no bus to call" do
      shown = bash("systemd-run --user true; echo \"rc=$?\"")

      expect(shown).to include("Failed to connect", "rc=1")
    end
  end

  describe "an answer's binding" do
    # Outside the checkout and not under /tmp, which a sandbox gives every command as scratch, so a write is a leave.
    let(:elsewhere) { Dir.mktmpdir("sandbox-elsewhere", repo_tmp) }

    def repo_tmp = File.expand_path("../../../tmp", __dir__).tap { FileUtils.mkdir_p(_1) }

    after { FileUtils.rm_rf(elsewhere) }

    def answer_yes(parked) = parked.decide(Lain::Approval::Verdict::Approve.new, surface: "tty", authority: :human)

    it "carries the grant it was asked of: a yes where a grant changed the leave while parked is refused" do
      one = File.join(elsewhere, "one")
      two = File.join(elsewhere, "two")
      chat(["tu_1", "bash", { "command" => "touch #{one} #{two}" }]) do |task|
        parked = next_park(task)
        grants.grant(kind: :write, subject: one, requester: Lain::Requester.main, by: "human")
        answer_yes(parked)
      end

      expect(rulings.last).to include("verdict" => "deny", "reason" => include("unanswered"))
      expect(Dir.children(elsewhere)).to eq([])
    end

    it "carries the directory it was asked of: a yes where the cwd moved inside the checkout is refused" do
      FileUtils.mkdir_p([File.join(@root, "sub"), File.join(@root, "x", "sub")])
      target = File.join(elsewhere, "c")
      chat(["tu_1", "bash", { "command" => "touch #{target}", "cwd" => "sub" }]) do |task|
        parked = next_park(task)
        shifted = Lain::WorkerEnv.new(cwd: File.join(@root, "x"), env: {}, checkout: @root)
        @session.rescope(Lain::Session::Confined.new(worker_env: shifted, reminder: "moved"))
        answer_yes(parked)
      end

      expect(rulings.last).to include("verdict" => "deny", "reason" => include("unanswered"))
      expect(Dir.children(elsewhere)).to eq([])
    end
  end

  describe "inheritance" do
    let(:store) { Lain::Sandbox::Grants.for(root: @root, paths:) }
    let(:main) { Lain::Requester.main }

    it "gives a child the grants its spawner holds, and its spawner none the child holds" do
      store.grant(kind: :host, subject: "spawner.example", requester: main, by: "human")
      store.grant(kind: :host, subject: "child.example", requester: child_of("c1"), by: "human")

      expect(store.granted?(:host, "spawner.example", requester: child_of("c1"))).to be(true)
      expect(store.granted?(:host, "child.example", requester: main)).to be(false)
      expect(store.granted?(:host, "child.example", requester: child_of("c2"))).to be(false)
    end
  end
end
