# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Packages::Standing do
  let(:standing) { described_class.new }
  let(:change_class) { Lain::Sandbox::Packages::Changes::Change }

  def change(name, file: "Gemfile.lock")
    change_class.new(ecosystem: :bundler, file:, name:, version: "1.0.0", previous: nil, raw: name)
  end

  def note(name, kind: :waiting) = standing.set(name, change(name), "#{name} waits", kind:)

  it "gives each note by itself up to 5 of one kind in one lockfile" do
    Array.new(5) { note("gem#{_1}") }

    expect(standing.notes).to eq(Array.new(5) { "gem#{_1} waits" })
  end

  it "gives one summary at 6, which names the first 3 and counts them all" do
    Array.new(6) { note("gem#{_1}") }

    expect(standing.notes.sole).to match(/\A6 dependencies in Gemfile\.lock need approval \(gem0, gem1, gem2, \.\.\.\)/)
  end

  it "counts each kind in each lockfile on its own" do
    Array.new(5) { note("gem#{_1}") }
    Array.new(5) { note("bad#{_1}", kind: :refused) }

    expect(standing.notes.size).to eq(10)
  end

  it "says nothing of a package that is judging or approved" do
    standing.set("a", change("a"), :judging)
    standing.set("b", change("b"), :approved)

    expect(standing.notes).to be_empty
  end

  it "forgets what a lockfile no longer holds, and holds the rest" do
    note("a")
    note("b")
    standing.keep(%w[a])

    expect([standing.key?("a"), standing.key?("b"), standing.notes]).to eq([true, false, ["a waits"]])
  end

  it "drops what is only judging" do
    standing.set("a", change("a"), :judging)
    note("b")
    standing.drop_judging

    expect([standing.key?("a"), standing.state("b")]).to eq([false, "b waits"])
  end

  it "deletes one entry" do
    note("a")
    standing.delete("a")

    expect(standing.state("a")).to be_nil
  end

  it "names a lockfile below the root by its path, in what blocks and in a summary" do
    standing.set("a", change("a", file: "web/Gemfile.lock"), "a waits", kind: :waiting)

    expect(standing.blocking.sole).to have_attributes(file: "web/Gemfile.lock")
  end

  it "counts a lockfile below the root apart from the root's" do
    Array.new(5) { note("gem#{_1}") }
    Array.new(5) { standing.set("w#{_1}", change("w#{_1}", file: "web/Gemfile.lock"), "w waits", kind: :waiting) }

    expect(standing.notes.size).to eq(10)
  end
end
