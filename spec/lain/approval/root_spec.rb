# frozen_string_literal: true

# The lexical containment question two readers share -- this classifier about
# a tool argument, and the approving shell rule about every word it would let
# through. Pinned at its own address, since either reader can change.
RSpec.describe Lain::Approval::Root do
  let(:root) { described_class.new("/project") }

  it "contains the root itself and what lies beneath it, and nothing beside it" do
    expect(root.contains?("/project")).to be(true)
    expect(root.contains?("lib/x.rb")).to be(true)
    expect(root.contains?("a/../b")).to be(true)
    expect(root.contains?("/projector/x")).to be(false)
    expect(root.contains?("../outside")).to be(false)
  end

  it "resolves a relative path against the base it is given, not the root" do
    expect(root.contains?("../README.md", from: "/project/lib")).to be(true)
    expect(root.contains?("README.md", from: "/elsewhere")).to be(false)
  end

  # A relative base would resolve against `Dir.pwd`, and a leading `~`
  # against getpwnam; both are refused rather than consulted.
  it "refuses a base it cannot place, and a home-relative path, without resolving either" do
    expect(root.contains?("x", from: "project")).to be(false)
    expect(root.contains?("x", from: nil)).to be(false)
    expect(root.contains?("~/x")).to be(false)
    expect(root.contains?("~project/x", from: "/")).to be(false)
  end

  it "is total over input it cannot read" do
    expect(root.contains?("a\0b")).to be(false)
    expect(root.contains?(42)).to be(false)
    expect(root.contains?((+"\xFF\xFE").force_encoding("UTF-16LE"))).to be(false)
  end

  it "compares bytes, whatever encoding either came in" do
    spelled = "/srv/caf\u00e9"
    pairs = [[spelled, "#{spelled}/x".b], [spelled.b, "#{spelled}/x"], ["/srv/caf\xE9", "/srv/caf\xE9/x".b]]

    expect(pairs.map { |path, inside| described_class.new(path).contains?(inside) }).to eq([true, true, true])
    expect(described_class.new(spelled).contains?("x".b, from: spelled)).to be(true)
    expect(described_class.new(spelled.b).contains?("/srv/caf\xC3")).to be(false)
  end

  it "answers as it did for 2 paths of 1 encoding" do
    paths = ["/project", "lib", "../x", "/projector", "/PROJECT", "", ".", "/", "caf\u00e9", "/project/caf\u00e9/..",
             "~"]

    expect(paths.map { root.contains?(_1) })
      .to eq([true, true, false, false, false, true, true, false, true, true, false])
  end

  # A caller that approves on a hit and one that refuses on a hit must both fail closed.
  it "tells a path that is outside from one it cannot compare" do
    unread = ["a\0b", 42, nil, "~/x", "/project".encode("UTF-16LE")]

    expect(unread.map { root.holds(_1) }).to all(be_nil)
    expect(unread.map { root.contains?(_1) }).to all(be(false))
    expect([root.holds("/project/x"), root.holds("/elsewhere"), root.holds("x", from: "project")])
      .to eq([true, false, nil])
  end

  it "offers a Null root that contains nothing at all" do
    expect(described_class::NOWHERE.contains?("/project", from: "/project")).to be(false)
    expect(root).to be_deeply_frozen
  end

  it "decides containment through Landing, the one order" do
    allow(Lain::Landing).to receive(:under?).and_call_original

    root.contains?("lib/x.rb")

    expect(Lain::Landing).to have_received(:under?).with("/project/lib/x.rb", "/project")
  end

  it "admits what lies under the filesystem root" do
    expect(described_class.new("/").contains?("/etc/hosts")).to be(true)
  end
end
