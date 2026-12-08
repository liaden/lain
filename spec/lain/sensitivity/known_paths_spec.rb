# frozen_string_literal: true

RSpec.describe Lain::Sensitivity::KnownPaths do
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => "/home/alice", "XDG_STATE_HOME" => "/home/alice/MyProj/state",
                           "XDG_RUNTIME_DIR" => "/run/user/1000" })
  end
  let(:known) { described_class.of(paths) }
  let(:lease) { "/home/alice/MyProj/state/lain/worktrees/3f9a1c7e5b20/9d41e07a6c83" }
  let(:unit) { "/run/user/1000/lain/sandbox/9f3a1c7e" }
  let(:research_id) { "3f9a1c7e5b20" }

  def blanked(text) = known.blank(text.b)

  it "blanks a lease root where it stands, keeping every offset" do
    text = "cd #{lease} && ls\n"

    root = "/home/alice/MyProj/state/lain/worktrees"

    expect(blanked(text)).to eq("cd #{" " * root.size}/3f9a1c7e5b20/9d41e07a6c83 && ls\n")
  end

  it "blanks the sandbox directories of the state home and the runtime dir" do
    expect(blanked("#{unit}/root")).to eq("#{" " * "/run/user/1000/lain/sandbox".size}/9f3a1c7e/root")
  end

  it "blanks the research root a researcher's kept checkout lives under" do
    kept = File.join(paths.container("research", key: research_id), "worktrees", "9d41e07a6c83")
    root = File.join(paths.state_home, "research")

    expect(blanked(kept)).to eq("#{" " * root.size}#{kept.delete_prefix(root)}")
  end

  it "leaves a path joined to a plus alone, since base64 holds one" do
    text = "/home/alice/MyProj/state/lain/worktrees+Xk9mP2qR7vL4nT8wZ3bY"

    expect(blanked(text)).to eq(text)
  end

  it "answers the same directories under another spelling" do
    aliased = known.map { _1.sub("/home/alice", "/home/<lain:home>") }
    text = "/home/<lain:home>/MyProj/state/lain/worktrees/3f9a1c7e5b20"

    expect(aliased.blank(text.b)).to eq("#{" " * "/home/<lain:home>/MyProj/state/lain/worktrees".size}/3f9a1c7e5b20")
  end

  it "leaves a path glued onto the end of a known one alone" do
    text = "#{lease.sub(%r{/[^/]+/[^/]+\z}, "")}AKIAIOSFODNN7EXAMPLE"

    expect(blanked(text)).to eq(text)
  end

  it "leaves a path that differs from a known one by a character alone" do
    text = "/home/alice/MyProj/state/lain/worktreez/3f9a1c7e5b20"

    expect(blanked(text)).to eq(text)
  end

  it "leaves a known path behind a longer prefix alone" do
    text = "/other/home/alice/MyProj/state/lain/worktrees/3f9a1c7e5b20"

    expect(blanked(text)).to eq(text)
  end

  describe "the project root's segments" do
    let(:rooted) { described_class.of(paths, root: "/home/alice/tmp/sfb-Q3/nyotes") }

    it "lists each segment of the root once" do
      expect(rooted.root_segments).to eq(%w[home alice tmp sfb-Q3 nyotes])
    end

    it "lists none when no root is known" do
      expect([known.root_segments, described_class::NONE.root_segments]).to eq([[], []])
    end

    it "keeps them under another spelling" do
      expect(rooted.map { _1.sub("/home/alice", "/home/<lain:user>") }.root_segments).to eq(rooted.root_segments)
    end

    it "is shareable with a root" do
      expect(Ractor.shareable?(rooted)).to be(true)
    end
  end

  it "blanks nothing when it holds no path" do
    expect(described_class::NONE.blank("anything".b)).to eq("anything")
  end

  it "is shareable" do
    expect(Ractor.shareable?(known)).to be(true)
  end
end
