# frozen_string_literal: true

# Every method the Rust timeline binds, called from Ruby the way a caller calls
# it. A binding registered at the wrong arity compiles and passes `cargo test`,
# which never crosses `mod ffi`; only a Ruby call finds it, so a binding with no
# call here fails the enumeration below rather than waiting for a caller to.
#
# The answer each binding gives over `left` and `right`, which share `root`,
# beside the answer it must give. `right` also folds `left` causally, so
# `right` has a path from `root` that bypasses `left`.
module TimelineBindingCalls
  BINDING_CALLS = {
    correlation: ->(left, _right, _root) { [left.correlation, left.to_a.first.digest] },
    empty?: ->(left, _right, _root) { [left.empty?, false] },
    head: ->(left, _right, _root) { [left.head.digest, left.head_digest] },
    head_digest: ->(left, _right, _root) { [left.head_digest.class, String] },
    store: ->(left, right, _root) { [left.store.equal?(right.store), true] },
    commit: ->(left, _right, _root) { [left.commit(role: :user, content: [], meta: { "k" => 1 }).length, 3] },
    fork: ->(left, _right, _root) { [left.fork, left] },
    checkout: ->(left, _right, root) { [left.checkout(root.head_digest), root] },
    rewind: ->(left, _right, root) { [[left.rewind, left.rewind(1)], [root, root]] },
    ancestors: ->(left, _right, _root) { [left.ancestors.map(&:digest), left.ancestor_digests] },
    ancestor_digests: ->(left, _right, root) { [left.ancestor_digests.last, root.head_digest] },
    to_a: ->(left, _right, _root) { [left.to_a.map(&:role), %w[user assistant]] },
    messages: ->(left, _right, root) { [left.messages(after: root.head_digest, onto: []).size, 1] },
    consumed: ->(left, right, _root) { [right.consumed([left.head_digest]), [left.head_digest]] },
    length: ->(left, _right, _root) { [left.length, 2] },
    include?: ->(left, _right, root) { [left.include?(root.head_digest), true] },
    ancestor_of?: ->(left, _right, root) { [root.ancestor_of?(left), true] },
    meet: ->(left, right, root) { [left.meet(right), root] },
    "&": ->(left, right, root) { [left & right, root] },
    diverge_at: ->(left, right, root) { [left.diverge_at(right).digest, root.head_digest] },
    dominator_meet: ->(left, right, root) { [left.dominator_meet(right), root] },
    dominates?: ->(left, right, root) { [[root.dominates?(right), left.dominates?(right)], [true, false]] },
    causal_meets: ->(left, right, _root) { [left.causal_meets(right), [left.head_digest]] },
    "==": ->(left, _right, root) { [[left == left.fork, left == root], [true, false]] },
    eql?: ->(left, _right, _root) { [left.eql?(left.fork), true] },
    hash: ->(left, _right, _root) { [left.hash, left.fork.hash] },
    to_s: ->(left, _right, _root) { [left.to_s.class, String] },
    inspect: ->(left, _right, _root) { [left.inspect.start_with?("#<Lain::Ext::Timeline "), true] }
  }.freeze
end

RSpec.describe Lain::Ext::Timeline, "binding coverage" do
  let(:store) { Lain::Ext::Store.new }
  let(:empty) { described_class.empty(store:) }
  let(:root) { empty.commit(role: :user, content: text("a")) }
  let(:left) { root.commit(role: :assistant, content: text("b")) }
  let(:right) { root.commit(role: :assistant, content: text("c"), causal_parents: [left.head_digest]) }

  def text(body) = [{ "type" => "text", "text" => body }]

  it "calls every method the timeline binds, and nothing it does not" do
    expect(TimelineBindingCalls::BINDING_CALLS.keys).to match_array(described_class.instance_methods(false))
  end

  TimelineBindingCalls::BINDING_CALLS.each do |binding, call|
    it "answers ##{binding} as bound" do
      answer, expected = call.call(left, right, root)

      expect(answer).to eq(expected)
    end
  end
end

RSpec.describe Lain::Ext::Regions, "binding coverage" do
  let(:set) { described_class.compile([["aws", "AKIA[0-9A-Z]{16}", false, []]]) }
  let(:scan) { set.scan("id AKIAABCDEFGHABCDEFGH") }

  it "calls every function and method the regions binding binds" do
    expect(described_class.singleton_methods(false)).to contain_exactly(:compile, :decider)
    expect(described_class::Set.instance_methods(false)).to contain_exactly(:scan)
    expect(described_class::Scan.instance_methods(false)).to contain_exactly(:matches, :matches_of, :over_masked)
    expect(described_class::Decider.instance_methods(false))
      .to contain_exactly(:decide, :high?, :hinted_each?, :predictable?, :secret_shaped_each?)
  end

  it "answers .compile, #scan, #matches and #over_masked as bound" do
    expect([set.class, scan.class]).to eq([described_class::Set, described_class::Scan])
    expect([scan.matches, scan.over_masked]).to eq([[[0, 3, 23, {}]], []])
  end

  it "answers .decider, #matches_of and the decider's methods as bound" do
    shapes = Lain::Sensitivity::RustShapes
    found = shapes.compiled.scan("id AKIAABCDEFGHABCDEFGH")
    aws = shapes.names.index("aws access key id")
    decider = shapes.decider

    expect([decider.class, decider.decide(found, []), found.matches_of([aws])])
      .to eq([described_class::Decider, [[3, 23, aws]], [[aws, 3, 23, {}]]])
    expect([decider.high?("Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E"), decider.predictable?("var/lib/app", false),
            decider.secret_shaped_each?(["'AKIAABCDEFGHABCDEFGH'"], [false], []),
            decider.hinted_each?(["Qm9vT2s3x9ZpL1aB"])])
      .to eq([true, true, [true], [true]])
  end
end

RSpec.describe Lain::Ext::Toml, "binding coverage" do
  it "calls every function the toml binding binds" do
    expect(described_class.singleton_methods(false)).to contain_exactly(:parse)
  end

  it "answers .parse as bound" do
    parsed = described_class.parse("a = 1\n[b]\nc = [true]\n")

    expect(parsed).to eq({ "a" => 1, "b" => { "c" => [true] } })
    expect(Ractor.shareable?(parsed)).to be(true)
  end
end
