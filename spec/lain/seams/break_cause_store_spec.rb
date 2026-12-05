# frozen_string_literal: true

# {Lain::Friction::BreakCause} over a real {Lain::Ext::Store}: the order algebra
# is Rust, so a double between them could not tell an ancestor from a rewind.
RSpec.describe "BreakCause x Ext::Store", :seam do
  let(:store) { Lain::Dag::Factory.store }
  let(:root) { Lain::Ext::Timeline.empty(store:) }
  let(:first) { say(root, "one") }
  let(:second) { say(first, "two") }
  let(:third) { say(second, "three") }

  def say(timeline, text) = timeline.commit(role: :user, content: [{ "type" => "text", "text" => text }])

  def shape(stamp: "2026-10-23T10:00:00Z")
    Lain::Friction::BreakCause.shape_of(
      { "type" => "request_sent", "ts" => stamp,
        "payload" => { "model" => "m", "tools" => [], "system" => "s", "reasoning" => nil } }
    )
  end

  def cause(from, to, **)
    Lain::Friction::BreakCause.between(shape, shape, from: from.head_digest, to: to.head_digest, store:, **)
  end

  it "reads a request whose history only grew, yet whose prefix broke, as render_changed" do
    expect(cause(second, third)).to eq(:render_changed)
  end

  it "reads the same anchor twice as render_changed" do
    expect(cause(second, second)).to eq(:render_changed)
  end

  it "reads a request on a branch the earlier one is not under as rewound" do
    third
    branch = say(first, "other")

    expect(cause(third, branch)).to eq(:rewound)
  end

  it "names an expired cache over a branch" do
    third
    branch = say(first, "other")
    later = shape(stamp: "2026-10-23T10:06:00Z")
    named = Lain::Friction::BreakCause.between(shape, later, from: third.head_digest, to: branch.head_digest, store:)

    expect(named).to eq(:ttl_expired)
  end

  it "names where the session rewound to, and which turn that was" do
    third
    branch = say(first, "other")
    point = Lain::Friction::BreakCause.rewind_point(third.head_digest, branch.head_digest, store)

    expect(point).to eq("rewound to #{Lain::Canonical.abbreviate(first.head_digest)}, turn 1")
  end

  it "says no common turn was found for anchors that share no ancestor" do
    other = say(root, "elsewhere")

    expect(Lain::Friction::BreakCause.rewind_point(second.head_digest, other.head_digest, store))
      .to eq("no common turn found")
  end

  it "answers history_edited for an anchor from another store" do
    foreign = say(Lain::Ext::Timeline.empty(store: Lain::Dag::Factory.store), "foreign")

    expect(cause(second, foreign)).to eq(:history_edited)
  end

  it "still reports a changed layer before it looks at history" do
    changed = Lain::Friction::BreakCause.between(shape, Lain::Friction::BreakCause.shape_of(
                                                          { "payload" => { "tools" => [], "system" => "t" } }
                                                        ), from: second.head_digest, to: third.head_digest, store:)

    expect(changed).to eq(:system_changed)
  end
end
