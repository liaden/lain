# frozen_string_literal: true

RSpec.describe Lain::DisplayPath do
  let(:identity) do
    Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => "/home/alice", "USER" => "alice" },
                                                 git: ->(_) {}, hostname: "box")
  end
  let(:checkout) { "/home/alice/.local/state/lain/worktrees/a/b" }

  def shown(text) = described_class.in(text, checkout:, identity:)

  it "shows a path inside the checkout relative to it, from its aliased spelling" do
    expect(shown("/home/<lain:home>/.local/state/lain/worktrees/a/b/docs/x.md")).to eq("docs/x.md")
  end

  it "shows a path inside the checkout relative to it, from its real spelling" do
    expect(shown("#{checkout}/docs/x.md")).to eq("docs/x.md")
  end

  it "shows the checkout itself as a dot" do
    expect(shown("cd #{checkout} && ls")).to eq("cd ./ && ls")
  end

  it "shows a path outside the checkout home-relative, in the real spelling" do
    expect(shown("/home/<lain:home>/.cargo/registry")).to eq("~/.cargo/registry")
  end

  it "shortens every path in a sentence and leaves other text alone" do
    text = "write #{checkout}/a.rb then /home/alice/b.rb in /etc/hosts"
    expect(shown(text)).to eq("write a.rb then ~/b.rb in /etc/hosts")
  end

  it "does not shorten a sibling that merely shares the checkout's prefix" do
    expect(shown("#{checkout}-old/x")).to eq("~/.local/state/lain/worktrees/a/b-old/x")
  end

  it "restores identity placeholders that are not part of a path" do
    expect(shown("by <lain:user>")).to eq("by alice")
  end

  it "shortens a root followed by sentence punctuation" do
    expect(shown("see /home/alice. then /home/alice, ok")).to eq("see ~. then ~, ok")
  end

  it "shows the checkout as ./ when it ends a sentence, so a dot never reads as the parent" do
    expect(shown("#{checkout}.")).to eq("./.")
    expect(shown("saved in #{checkout}.")).to eq("saved in ./.")
  end

  it "keeps a line number after the checkout" do
    expect(shown("#{checkout}:12")).to eq("./:12")
  end

  it "leaves a root alone mid-token" do
    expect(shown("a/home/alice/b http://h.com/home/alice/x")).to eq("a/home/alice/b http://h.com/home/alice/x")
  end

  it "leaves a name that merely extends the home alone" do
    expect(shown("/home/alicex/y /home/alice.d/y")).to eq("/home/alicex/y /home/alice.d/y")
  end

  it "skips the checkout pass for a blank or root checkout" do
    expect(described_class.in("/etc /usr", checkout: "", identity:)).to eq("/etc /usr")
    expect(described_class.in("/etc /usr", checkout: "/", identity:)).to eq("/etc /usr")
  end

  it "shortens a macOS style home, because the identity aliases the real home" do
    mac = Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => "/Users/bob", "USER" => "bob" },
                                                       git: ->(_) {}, hostname: "box")
    expect(described_class.in("/home/<lain:home>/.cargo and /Users/bob/x", checkout: "/Users/bob/w", identity: mac))
      .to eq("~/.cargo and ~/x")
  end
end
