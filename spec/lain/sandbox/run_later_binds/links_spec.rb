# frozen_string_literal: true

RSpec.describe Lain::Sandbox::RunLaterBinds.const_get(:Links) do
  around do |example|
    Dir.mktmpdir("links") do |dir|
      @root = File.join(File.realpath(dir), "app")
      @elsewhere = File.join(File.realpath(dir), "elsewhere")
      FileUtils.mkdir_p([@root, @elsewhere])
      example.run
    end
  end

  let(:store) { Lain::Sandbox::RunLaterBinds.const_get(:Census).new(dir: File.join(File.dirname(@root), "state"), root: @root) }
  let(:links) { described_class.new(root: @root, store:) }

  it "puts back a link of the checkout that the call repointed" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])
    File.delete(mine)
    File.symlink("y", mine)

    expect([links.restore([mine]), File.readlink(mine)])
      .to eq([{ mine => described_class::Restored.new(ok: true, was: "x", now: "y") }, "x"])
  end

  it "never puts back a path outside the checkout, even one its caller allows and the store holds" do
    outside = File.join(@elsewhere, "l")
    File.symlink("kept", outside)
    store.save({ outside => "forged", "../elsewhere/l" => "forged" })

    expect([links.restore([outside, File.join(@root, "../elsewhere/l")]), File.readlink(outside)]).to eq([{}, "kept"])
  end

  it "never puts back a path of the checkout that the caller did not allow" do
    mine = File.join(@root, "a")
    File.symlink("kept", mine)
    store.save({ "a" => nil })

    expect([links.restore([]), File.symlink?(mine)]).to eq([{}, true])
  end

  it "holds only a link that was adopted, still leads where it did, and is allowed" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])

    expect([links.held?(mine, [mine]), links.held?(mine, [])]).to eq([true, false])
  end

  it "reads as unreadable, restoring and holding nothing, when what is kept is corrupt" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    FileUtils.mkdir_p(File.join(File.dirname(@root), "state"))
    File.write(File.join(File.dirname(@root), "state", "trail"), "garbage\n")

    expect([links.readable?, links.restore([mine]), links.held?(mine, [mine]), links.foreign([mine])])
      .to eq([false, {}, false, 0])
  end

  it "counts the kept entries it does not use" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    store.save({ "a" => "x", "../elsewhere/l" => "y" })

    expect(links.foreign([mine])).to eq(1)
  end

  it "reads a trail adopted by one spelling of the checkout through another" do
    alias_root = File.join(File.dirname(@root), "alias")
    File.symlink(@root, alias_root)
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])
    File.delete(mine)
    File.symlink("y", mine)
    other = described_class.new(root: alias_root, store:)
    through = File.join(alias_root, "a")

    expect(other.restore([through]).keys).to eq([through])
    expect(File.readlink(mine)).to eq("x")
  end

  it "puts back a link only when it still leads where a call was seen leaving it" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])
    File.delete(mine)
    File.symlink("y", mine)

    expect([links.restore([mine], planted: { "a" => "z" }), File.readlink(mine)])
      .to eq([{ mine => described_class::Restored.new(ok: false, was: "x", now: "y") }, "y"])
    expect([links.restore([mine], planted: { "a" => "y" })[mine].ok, File.readlink(mine)]).to eq([true, "x"])
  end

  it "leaves a link alone that no call was seen leaving" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])
    File.delete(mine)
    File.symlink("y", mine)

    expect([links.restore([mine], planted: {})[mine].ok, File.readlink(mine)]).to eq([false, "y"])
  end

  it "does not unlink a link that changed between being read and being put back" do
    mine = File.join(@root, "a")
    File.symlink("changed", mine)

    expect([links.send(:put_back, mine, "x", "seen"), File.readlink(mine)]).to eq([false, "changed"])
  end

  it "names the links that differ and where each leads now" do
    mine = File.join(@root, "a")
    File.symlink("x", mine)
    links.adopt([mine])
    File.delete(mine)

    expect(links.differing([mine])).to eq({ mine => nil })
  end
end
