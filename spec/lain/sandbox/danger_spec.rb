# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Sandbox::Danger do
  around do |example|
    Dir.mktmpdir do |made|
      @root = File.realpath(made)
      Dir.mkdir(File.join(@root, "sub"))
      example.run
    end
  end

  let(:resolver) { Lain::Shell::Executable::Resolver.new(root: @root, fresh: Lain::Shell::Executable::Resolver::NeverFresh) }
  let(:worker_env) { Lain::WorkerEnv.new(cwd: @root, env: {}) }

  def danger_of(command)
    described_class.of(Lain::Shell::Stages.of(command, worker_env:, resolver:).stages)
  end

  it "names a push behind env and cd" do
    danger = danger_of("cd sub && env GIT_TRACE=1 git push origin main")

    expect(danger).to be_named
    expect(danger.name).to eq("git push")
  end

  it "names a push behind a bare assignment and git's own options" do
    expect(danger_of("GIT_TRACE=1 git -C sub push").name).to eq("git push")
  end

  it "names each publisher" do
    names = ["cargo publish", "gem push x.gem", "npm publish"].map { danger_of(_1).name }

    expect(names).to eq(["cargo publish", "gem push", "npm publish"])
  end

  it "names a listed verb by the words of text no parser read" do
    names = ["echo x; git -C sub push origin", "cat <<'EOF'\nx\ngh pr merge 3", "'cargo' publish"]
            .map { described_class.mentioned(_1).name }

    expect(names).to eq(["git push", "gh pr merge", "cargo publish"])
    expect(described_class.mentioned("echo push the git token")).not_to be_named
  end

  it "names a verb split by a line continuation, quotes, or many options" do
    pairs = (1..7).map { "-c k#{_1}=v" }.join(" ")
    spelled = ["git \\\npush", "g\"it\" push", "'gi't push", "git #{pairs} push origin"]

    expect(spelled.map { described_class.mentioned("echo x; #{_1}").name }).to all(eq("git push"))
  end

  it "names gh only before a gh command, and only for a write" do
    prose = ["print('gh')", "https://github.com/cli/gh", "ls ~/bin/gh", "the gh CLI is here", "gh pr view 3"]

    expect(prose.map { described_class.mentioned(_1).named? }).to all(be(false))
    expect(described_class.mentioned("cd x; gh pr merge 3").name).to eq("gh pr merge")
  end

  it "names a write in every gh command group, not only the common ones" do
    writes = ["gh ssh-key add k.pub", "gh auth login", "gh extension install o/x", "gh alias set co 'pr checkout'"]

    expect(writes.map { described_class.mentioned("echo x; #{_1}").named? }).to all(be(true))
  end

  it "names the first dangerous stage of a pipeline" do
    expect(danger_of("ls && git push").name).to eq("git push")
  end

  it "names a gh write and not a gh read" do
    expect(danger_of("gh pr view 12")).not_to be_named
    expect(danger_of("gh pr merge 12").name).to eq("gh pr merge")
  end

  it "reads a gh api the way the gh runner does" do
    expect(danger_of("gh api repos/x/y")).not_to be_named
    expect(danger_of("gh api -X DELETE repos/x/y").name).to eq("gh api")
  end

  it "names no danger for a harmless command" do
    expect(danger_of("git status")).to equal(described_class::NONE)
    expect(danger_of("git commit -m x")).not_to be_named
  end

  it "names a push behind env's own options" do
    expect(danger_of("env -u FOO git push").name).to eq("git push")
  end

  it "names a push behind each wrapper the shared reader peels" do
    ["nice git push", "time git push", "time LANG=C git push", "time -p TZ=UTC git push", "timeout 5 git push",
     "bundle exec git push"].each do |command|
      expect(danger_of(command).name).to eq("git push")
    end
  end

  it "names a push behind git's options" do
    ["git --no-pager push", "git -P push", "git --git-dir=.git push", "git --git-dir .git push",
     "git -c a=b push", "git -C a -c x=y --no-pager push", "git --config-env=a=B push"].each do |command|
      expect(danger_of(command).name).to eq("git push")
    end
  end

  it "names a gh write behind its repo flag in either form" do
    ["gh --repo=a/b pr merge 1", "gh -R=a/b pr merge 1", "gh --repo a/b pr merge 1"].each do |command|
      expect(danger_of(command).name).to eq("gh pr merge")
    end
  end

  it "does not name a build" do
    expect(danger_of("cargo build")).not_to be_named
  end

  it "names the first stage of a pipeline of dangers" do
    expect(danger_of("git push | gem push x").name).to eq("git push")
  end

  it "names a gh write behind its repo flag" do
    expect(danger_of("gh -R a/b pr merge 1").name).to eq("gh pr merge")
  end

  it "names a publisher run by path" do
    expect(danger_of("/usr/bin/npm publish").name).to eq("npm publish")
  end

  it "misses the wrappers the shared reader cannot peel" do
    ["sudo git push", "echo x | xargs git push", "cargo +nightly publish",
     "npm --registry x publish", "env -S 'git push'",
     "env -C sub git push", "env --chdir=sub git push"].each do |command|
      expect(danger_of(command)).not_to be_named
    end
  end

  it "names a danger behind command, builtin or exec, which run the word after them" do
    ["command git push", "command -p git push", "exec git push"].each do |command|
      expect(danger_of(command).name).to eq("git push"), command
    end
  end

  it "misses what it says it misses" do
    ["bash -c 'git push'", "rake release", "curl -X PUT https://example.com/x"].each do |command|
      expect(danger_of(command)).not_to be_named
    end
  end

  it "names no danger for no stages" do
    expect(described_class.of([])).to equal(described_class::NONE)
  end
end
