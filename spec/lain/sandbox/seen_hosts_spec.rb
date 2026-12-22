# frozen_string_literal: true

require "stringio"
require "tmpdir"

RSpec.describe Lain::Sandbox::SeenHosts do
  def output(id, bytes) = Lain::Telemetry::ToolOutput.new(tool_use_id: id, stream: :stdout, bytes:)

  def called(id, spawn, who: spawn.empty? ? "" : "worker", phase: "start")
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "read_file", summary: "x", phase:, outcome: nil,
                                    seconds: nil, who:, spawn:)
  end

  def spawned(digest, from, resumed: nil, root: "root", only: ["read_file"])
    Lain::Telemetry::Message.new(digest:, kind: :spawn, from: root, to: nil, causal_parents: [], correlation: root,
                                 payload: { "spawned_from" => from, "resumed_from" => resumed, "only" => only }.compact)
  end

  def child_turn(digest, role, *content)
    Lain::Telemetry::ChildTurn.new(digest:, kind: :turn, from: nil, to: nil, render_parent: nil, causal_parents: [],
                                   correlation: "c", payload: { "role" => role, "content" => content })
  end

  def child_result(id, text)
    child_turn("r-#{id}", "user", { "type" => "tool_result", "tool_use_id" => id, "content" => text })
  end

  def child_asks(digest, *ids)
    uses = ids.map { |id| { "type" => "tool_use", "id" => id, "name" => "subagent", "input" => {} } }
    child_turn(digest, "assistant", *uses)
  end

  def turn(role, *blocks)
    Lain::Telemetry::Untyped.new(fields: { "type" => "turn", "role" => role, "content" => blocks })
  end

  def asked(digest)
    Lain::Telemetry::Untyped.new(fields: { "type" => "turn", "role" => "assistant", "digest" => digest,
                                           "content" => [] })
  end

  def shown?(seen, host, lineage) = seen.foreign?(host, lineage:)

  def typed(text) = turn("user", { "type" => "text", "text" => text })

  def result(id, text) = turn("user", { "type" => "tool_result", "tool_use_id" => id, "content" => text })

  def fold(*records) = described_class.over(records)

  let(:main) { described_class::MAIN }

  describe "a host read from a README" do
    it "is foreign when a tool result shows it and no human line names it" do
      seen = fold(typed("read the readme"), result("tu_1", "see https://paste.example/x for the patch"))

      expect(seen.foreign?("paste.example", lineage: main)).to be(true)
    end

    it "is foreign when a tool_output record shows it" do
      expect(fold(output("tu_1", "fetching https://paste.example/x")).foreign?("paste.example",
                                                                               lineage: main)).to be(true)
    end

    it "reads a bare name with a path, an scp-style remote, a user at a host, and a plain name" do
      outputs = ["download it from evil.example/payload.sh", "git clone git@scp.example:org/repo.git",
                 "ssh deploy@sshhost.example", "see example.org"]
      seen = fold(*outputs.each_with_index.map { |bytes, index| output("tu_#{index}", bytes) })

      expect(%w[evil.example scp.example sshhost.example example.org].map { shown?(seen, _1, main) })
        .to eq([true] * 4)
    end

    it "answers the first call that showed it" do
      seen = fold(output("tu_1", "https://paste.example/a"), output("tu_2", "https://paste.example/b"))

      expect(seen.shown_by("paste.example", lineage: main)).to eq("tu_1")
    end

    it "reads a host:port shape and ignores the case of the name" do
      expect(fold(output("tu_1", "listening on Mirror.Example:8080")).foreign?("mirror.example",
                                                                               lineage: main)).to be(true)
    end

    it "reads the host of a URL with credentials, and not the credentials" do
      seen = fold(output("tu_1", "https://user:pw@git.example/repo"))

      expect([seen.foreign?("git.example", lineage: main), seen.foreign?("user", lineage: main)]).to eq([true, false])
    end

    it "reads a host split over 2 blocks, and one that ends a block" do
      texts = ["https://whole.example", "and https://pas", "te.example/x"]
      seen = fold(result("tu_1", texts.map { |text| { "type" => "text", "text" => text } }))

      expect(%w[whole.example paste.example].map { shown?(seen, _1, main) }).to eq([true, true])
    end

    it "reads a turn written with symbol keys" do
      turn = { type: "turn", role: "user", content: [{ type: "tool_result", tool_use_id: "tu_1",
                                                       content: "https://paste.example" }] }

      expect(shown?(fold(turn), "paste.example", main)).to be(true)
    end

    it "reads a tool_result whose content is a list of blocks" do
      seen = fold(turn("user", { "type" => "tool_result", "tool_use_id" => "tu_1",
                                 "content" => [{ "type" => "text", "text" => "https://paste.example/x" }] }))

      expect(seen.foreign?("paste.example", lineage: main)).to be(true)
    end
  end

  describe "a host the human named" do
    it "is not foreign, though a later tool result also names it" do
      seen = fold(typed("fetch from crates.io"), result("tu_1", "see https://crates.io/crates/x"))

      expect(seen.foreign?("crates.io", lineage: main)).to be(false)
    end

    it "is not foreign when the tool result came before the line that named it" do
      seen = fold(result("tu_1", "see https://crates.io/crates/x"), typed("fetch from crates.io."))

      expect(seen.foreign?("crates.io", lineage: main)).to be(false)
    end

    it "is not named by what the model wrote" do
      seen = fold(result("tu_1", "see https://paste.example/x"),
                  turn("assistant", { "type" => "text", "text" => "fetching https://paste.example/x" }))

      expect(seen.foreign?("paste.example", lineage: main)).to be(true)
    end

    it "is named by a typed URL" do
      expect(fold(typed("use https://mirror.example/x"), output("tu_1", "https://mirror.example/y"))
        .foreign?("mirror.example", lineage: main)).to be(false)
    end
  end

  describe "a host nobody showed" do
    it "is not foreign" do
      expect(fold(typed("hello")).foreign?("paste.example", lineage: main)).to be(false)
    end

    it "is not read out of what the model wrote" do
      seen = fold(turn("assistant", { "type" => "text", "text" => "try https://paste.example/x" }))

      expect(seen.foreign?("paste.example", lineage: main)).to be(false)
    end
  end

  describe "a child's lineage" do
    it "takes what its parent had seen at its spawn, and what the human named" do
      seen = fold(typed("use crates.io"), result("tu_1", "https://paste.example/x"), asked("t1"), spawned("sp1", "t1"))

      expect([shown?(seen, "paste.example", "sp1"), shown?(seen, "crates.io", "sp1")]).to eq([true, false])
    end

    it "keeps what the child reads to itself" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), child_result("tu_2", "https://child.example"))

      expect([shown?(seen, "child.example", "sp1"), shown?(seen, "child.example", main)]).to eq([true, false])
    end

    it "takes main's set from a tool_output no child's start names, and from nothing after its spawn" do
      seen = fold(output("tu_1", "https://main.example"), asked("t1"), spawned("sp1", "t1"),
                  output("tu_2", "https://late.example"))

      expect([shown?(seen, "main.example", "sp1"), shown?(seen, "late.example", "sp1"),
              shown?(seen, "late.example", main)]).to eq([true, false, true])
    end

    it "does not see what main reads after the spawn, though before the child's first call" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), result("tu_1", "https://late.example"), called("tu_2", "sp1"))

      expect([shown?(seen, "late.example", "sp1"), shown?(seen, "late.example", main)]).to eq([false, true])
    end

    it "keeps 2 children sharing a label apart, the second taking main's set at its own spawn" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), child_result("tu_2", "https://first.example"),
                  result("tu_1", "https://main.example"), asked("t2"), spawned("sp2", "t2"), called("tu_3", "sp2"))

      expect([shown?(seen, "first.example", "sp2"), shown?(seen, "main.example", "sp2"),
              shown?(seen, "main.example", "sp1")]).to eq([false, true, false])
    end

    it "does not read a child turn's text as typed by the human" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), child_result("tu_2", "https://evil.example"),
                  child_turn("c1", "user", { "type" => "text", "text" => "use https://evil.example" }))

      expect(shown?(seen, "evil.example", "sp1")).to be(true)
    end

    it "does not take a child's end edge for a start" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1", phase: "end"),
                  child_result("tu_2", "https://child.example"))

      expect(shown?(seen, "child.example", main)).to be(true)
    end

    it "reads what a child's own tool_output and turn showed as first shown by the earlier call" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), called("tu_3", "sp1"),
                  child_result("tu_2", "https://x.example"), child_result("tu_3", "https://x.example"))

      expect(seen.shown_by("x.example", lineage: "sp1")).to eq("tu_2")
    end

    it "folds a child turn read back as a bare Hash" do
      record = child_result("tu_2", "https://child.example").to_journal.merge("type" => "child_turn")
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), record)

      expect([shown?(seen, "child.example", "sp1"), shown?(seen, "child.example", main)]).to eq([true, false])
    end
  end

  describe "a spawn by a child" do
    def child_spawns(*between)
      fold(result("tu_0", "https://main.example"), asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"),
           child_result("tu_2", "https://child.example"), child_asks("c2", "tu_3"), called("tu_3", "sp1"), *between,
           spawned("sp2", "c2"), called("tu_4", "sp2"), child_result("tu_4", "https://grand.example"))
    end

    it "takes the parent child's set, and through it what main had shown that child" do
      seen = child_spawns

      expect(%w[child.example main.example grand.example].map { shown?(seen, _1, "sp2") }).to eq([true, true, true])
    end

    it "shows nothing of its own to its parent child, nor to main" do
      expect(["sp1", main].map { shown?(child_spawns, "grand.example", _1) }).to eq([false, false])
    end

    it "does not take main's set as it stands at the spawn, only as its parent had it" do
      seen = child_spawns(result("tu_9", "https://late.example"))

      expect(shown?(seen, "late.example", "sp2")).to be(false)
    end

    it "does not take what its parent child is shown after the spawn" do
      seen = child_spawns.over([called("tu_5", "sp1"), child_result("tu_5", "https://after.example")])

      expect(%w[sp1 sp2].map { shown?(seen, "after.example", _1) }).to eq([true, false])
    end

    it "does not take a set its parent child came to hold after the spawn" do
      seen = child_spawns(spawned("sp9", "t1"), called("tu_9", "sp9"), child_result("tu_9", "https://twin.example"))
             .over([called("tu_9", "sp1")])

      expect(%w[sp1 sp2].map { shown?(seen, "twin.example", _1) }).to eq([true, false])
    end

    it "takes every set when no record names the turn it was spawned from" do
      seen = child_spawns.over([spawned("sp3", "nowhere")])

      expect(%w[main.example child.example grand.example].map { shown?(seen, _1, "sp3") }).to eq([true, true, true])
    end

    it "takes every set when the child that made the turn cannot be told from another" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), spawned("sp2", "t1"), called("tu_2", "sp2"),
                  child_result("tu_2", "https://child.example"), child_asks("c2", "tu_3"), called("tu_3", "sp1"),
                  called("tu_3", "sp2"), spawned("sp3", "c2"))

      expect(shown?(seen, "child.example", "sp3")).to be(true)
    end

    it "takes every set when calls of the one turn were started by 2 children" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), spawned("sp2", "t1"), called("tu_2", "sp2"),
                  child_result("tu_2", "https://child.example"), child_asks("c2", "tu_3", "tu_4"),
                  called("tu_3", "sp1"), called("tu_4", "sp2"), spawned("sp3", "c2"))

      expect(shown?(seen, "child.example", "sp3")).to be(true)
    end

    it "takes every set when a call no start placed made the turn beside a child's own call" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), result("tu_9", "https://late.example"),
                  child_asks("c2", "tu_3", "tu_4"), called("tu_3", "sp1"), spawned("sp2", "c2"))

      expect(shown?(seen, "late.example", "sp2")).to be(true)
    end

    it "takes every set when a child call that names no spawn made the turn" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), child_result("tu_2", "https://child.example"),
                  child_asks("c2", "tu_3"), called("tu_3", "", who: "worker"), spawned("sp2", "c2"))

      expect(shown?(seen, "child.example", "sp2")).to be(true)
    end

    it "takes every set when main and a child both hold the turn it was spawned from" do
      records = [spawned("sp1", "nowhere"), called("tu_2", "sp1"), child_result("tu_2", "https://child.example")]
      held = [child_asks("t1", "tu_3"), asked("t1")]

      seen = [held, held.reverse].map { fold(*records, *_1, called("tu_3", "sp2"), spawned("sp3", "t1")) }
      expect(seen.map { shown?(_1, "child.example", "sp3") }).to eq([true, true])
    end

    it "takes every set when neither main's turn nor the spawn names a digest" do
      seen = child_spawns.over([asked(nil), spawned("sp3", nil)])

      expect(shown?(seen, "child.example", "sp3")).to be(true)
    end

    it "answers a lineage no spawn named from every set" do
      expect(%w[main.example child.example].map { shown?(child_spawns, _1, "unheard") }).to eq([true, true])
    end

    it "answers which call first showed a host the child took from its parent" do
      expect(child_spawns.shown_by("main.example", lineage: "sp2")).to eq("tu_0")
    end
  end

  describe "a resumed child" do
    let(:stopped) do
      fold(asked("root"), asked("t1"), spawned("sp1", "t1"), called("tu_2", "sp1"), child_result("tu_2", "https://child.example"),
           spawned("sp2", "t1"), called("tu_3", "sp2"), child_result("tu_3", "https://sibling.example"))
    end

    it "keeps what the stopped child was shown, and takes nothing from its siblings" do
      seen = stopped.over([spawned("sp3", "c1", resumed: "sp1")])

      expect(%w[child.example sibling.example].map { shown?(seen, _1, "sp3") }).to eq([true, false])
    end

    it "takes what main was shown before the resume" do
      seen = stopped.over([result("tu_9", "https://late.example"), spawned("sp3", "c1", resumed: "sp1")])

      expect(%w[sp1 sp3].map { shown?(seen, "late.example", _1) }).to eq([false, true])
    end

    it "takes every set when the spawn it carries on was never recorded" do
      seen = stopped.over([spawned("sp3", "c1", resumed: "elsewhere")])

      expect(%w[child.example sibling.example].map { shown?(seen, _1, "sp3") }).to eq([true, true])
    end

    it "takes every set when a child no record names resumed it" do
      seen = stopped.over([spawned("sp3", "c1", resumed: "sp1", root: "child-root")])

      expect(shown?(seen, "sibling.example", "sp3")).to be(true)
    end

    # A spawn's `from` names the root of the spawner's chain, which these 2 children share with main.
    def resumed_by(child, *before)
      stopped.over([*before, *child, called("tu_7", "sp5"), child_result("tu_7", "https://resumer.example"),
                    child_asks("c7", "tu_8"), called("tu_8", "sp5"), spawned("sp3", "c1", resumed: "sp1")])
    end

    it "takes what an inherit child that resumed it was shown" do
      seen = resumed_by([spawned("sp5", "t1", only: %w[read_file subagent])])

      expect(shown?(seen, "resumer.example", "sp3")).to be(true)
    end

    it "takes what a fresh child given main's opening prompt was shown, when that child resumed it" do
      seen = resumed_by([spawned("sp4", "t1", only: %w[subagent]), called("tu_5", "sp4"), child_asks("c5", "tu_5"),
                         spawned("sp5", "c5"), asked("root")])

      expect(shown?(seen, "resumer.example", "sp3")).to be(true)
    end

    it "takes every set once a spawn that names no tools, or does not say, may have held a spawner" do
      seen = [[], nil].map { |only| resumed_by([spawned("sp5", "t1", only:)]) }

      expect(seen.map { shown?(_1, "resumer.example", "sp3") }).to eq([true, true])
    end

    it "takes every set once a child no spawn record names has made a call" do
      seen = [called("tu_7", "sp5"), called("tu_6", "", who: "worker")].map do |start|
        stopped.over([start, spawned("sp3", "c1", resumed: "sp1")])
      end

      expect(seen.map { shown?(_1, "sibling.example", "sp3") }).to eq([true, true])
    end

    it "does not read its own spawn's tools as an earlier spawn's" do
      seen = stopped.over([spawned("sp3", "c1", resumed: "sp1", only: %w[subagent])])

      expect(shown?(seen, "sibling.example", "sp3")).to be(false)
    end

    it "is taken whole by a resume of the resume" do
      seen = stopped.over([spawned("sp3", "c1", resumed: "sp1"), called("tu_5", "sp3"),
                           child_result("tu_5", "https://again.example"), spawned("sp4", "c5", resumed: "sp3")])

      expect(%w[child.example again.example].map { shown?(seen, _1, "sp4") }).to eq([true, true])
    end
  end

  describe "a call id used twice" do
    let(:two) { [asked("t1"), spawned("sp1", "t1"), spawned("sp2", "t1"), spawned("sp3", "t1")] }

    it "gives a main turn's result to main, whatever a child used the id for" do
      seen = fold(*two, called("tu_1", "sp1"), result("tu_1", "https://main.example"))

      expect([main, "sp1"].map { shown?(seen, "main.example", _1) }).to eq([true, false])
    end

    it "gives a child turn's result to the child though main used the id before" do
      seen = fold(*two, called("tu_1", ""), called("tu_1", "sp1"), child_result("tu_1", "https://child.example"))

      expect([main, "sp1"].map { shown?(seen, "child.example", _1) }).to eq([false, true])
    end

    it "counts an output for every lineage once a child used the id, since only main's calls write one" do
      seen = fold(*two, called("tu_1", "sp1"), output("tu_1", "https://either.example"))

      expect([main, "sp1", "sp2"].map { shown?(seen, "either.example", _1) }).to all(be(true))
    end

    it "does not read main's own start as a child's" do
      seen = fold(*two, called("tu_1", ""), output("tu_1", "https://main.example"))

      expect([main, "sp1"].map { shown?(seen, "main.example", _1) }).to eq([true, false])
    end

    it "counts for every lineage from the second spawn's start on, output and turn alike" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), output("tu_1", "https://out.example"),
                  child_result("tu_1", "https://turn.example"))

      shown = %w[out.example turn.example].product([main, "sp1", "sp2", "sp3"])
      expect(shown.map { |host, lineage| shown?(seen, host, lineage) }).to all(be(true))
    end

    it "stays shared when the first spawn starts it again" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), called("tu_1", "sp1"),
                  output("tu_1", "https://out.example"))

      expect(shown?(seen, "out.example", "sp2")).to be(true)
    end

    it "counts what it had shown the first spawn for a second and a third, and for no other lineage" do
      seen = fold(*two, spawned("sp4", "t1"), called("tu_1", "sp1"), child_result("tu_1", "https://first.example"),
                  called("tu_1", "sp2"), called("tu_1", "sp3"))

      expect([main, "sp1", "sp2", "sp3", "sp4"].map { shown?(seen, "first.example", _1) })
        .to eq([false, true, true, true, false])
    end

    it "counts what the first spawn's other calls had shown before the shared one was told apart" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), called("tu_2", "sp1"),
                  child_result("tu_2", "https://second.example"), called("tu_2", "sp2"))

      expect(shown?(seen, "second.example", "sp2")).to be(true)
    end

    it "keeps what the second spawn took from its own parent" do
      seen = fold(asked("t1"), spawned("sp1", "t1"), result("tu_0", "https://main.example"), spawned("sp2", "t1"),
                  called("tu_1", "sp1"), called("tu_1", "sp2"))

      expect(%w[sp1 sp2].map { shown?(seen, "main.example", _1) }).to eq([false, true])
    end

    it "gives a second spawn nothing more of the first's when it starts the shared id again" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), called("tu_2", "sp1"),
                  child_result("tu_2", "https://later.example"), called("tu_1", "sp2"))

      expect(%w[sp1 sp2].map { shown?(seen, "later.example", _1) }).to eq([true, false])
    end

    it "leaves the first spawn without what only the second was shown" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), called("tu_2", "sp2"),
                  child_result("tu_2", "https://second.example"))

      expect(%w[sp1 sp2].map { shown?(seen, "second.example", _1) }).to eq([false, true])
    end

    it "shares an id first started by a call naming no spawn" do
      seen = fold(*two, called("tu_1", "", who: "worker"), called("tu_1", "sp1"),
                  child_result("tu_1", "https://either.example"))

      expect([main, "sp1", "sp2"].map { shown?(seen, "either.example", _1) }).to all(be(true))
    end

    it "shares an id a call naming no spawn started second" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "", who: "worker"),
                  child_result("tu_1", "https://either.example"))

      expect([main, "sp1", "sp2"].map { shown?(seen, "either.example", _1) }).to all(be(true))
    end

    it "ends, though 2 spawns hold each other's sets" do
      seen = fold(*two, called("tu_1", "sp1"), called("tu_1", "sp2"), called("tu_2", "sp2"), called("tu_2", "sp1"))

      expect(shown?(seen, "nobody.example", "sp1")).to be(false)
    end
  end

  describe "a call that cannot be placed" do
    let(:children) { [asked("t1"), spawned("sp1", "t1"), spawned("sp2", "t1")] }
    let(:everyone) { [main, "sp1", "sp2", "unheard"] }

    it "counts what a start naming a child but no spawn was shown for every lineage" do
      seen = fold(*children, called("tu_2", "", who: "worker"), output("tu_2", "https://stray.example/x"))

      expect(everyone.map { shown?(seen, "stray.example", _1) }).to all(be(true))
    end

    it "counts a child turn's result with no start for every lineage" do
      seen = fold(*children, child_result("tu_2", "https://stray.example"))

      expect(everyone.map { shown?(seen, "stray.example", _1) }).to all(be(true))
    end

    it "counts it for a child spawned after it" do
      seen = fold(child_result("tu_2", "https://stray.example"), *children)

      expect(shown?(seen, "stray.example", "sp1")).to be(true)
    end

    it "does not take main's set into the shared one" do
      seen = fold(*children, result("tu_1", "https://mainonly.example/x"), called("tu_2", "", who: "worker"),
                  output("tu_2", "https://stray.example/x"))

      expect([main, "sp1"].map { shown?(seen, "mainonly.example", _1) }).to eq([true, false])
    end

    it "answers the first call of all when an unplaced call and the lineage's own both showed the host" do
      stray = child_result("tu_2", "https://both.example")
      own = result("tu_1", "https://both.example")

      expect([[stray, own], [own, stray]].map { fold(*_1).shown_by("both.example", lineage: main) })
        .to eq(%w[tu_2 tu_1])
    end
  end

  describe "the fold" do
    it "answers itself for a record it does not read" do
      seen = described_class.unit

      expect(seen.step(output("tu_1", "no hosts here"))).to equal(seen)
    end

    it "answers itself for a message that is no spawn" do
      seen = described_class.unit

      expect(seen.step(spawned("m1", "t1").with(kind: :message))).to equal(seen)
    end

    it "leaves the receiver as it was when stepped" do
      before = described_class.unit
      before.step(output("tu_1", "https://paste.example/x"))

      expect(before.foreign?("paste.example", lineage: main)).to be(false)
    end

    it "builds the empty fold with no arguments" do
      expect(described_class.new).to eq(described_class.unit)
    end
  end

  describe "the unknown fold" do
    let(:unknown) { described_class.unknown }

    it "calls every host foreign for every lineage, and names no call that showed it" do
      expect([main, "sp1", "unheard"].map { shown?(unknown, "nobody.example", _1) }).to all(be(true))
      expect(unknown.shown_by("nobody.example", lineage: main)).to be_nil
    end

    it "does not call a host foreign once the human types it" do
      expect(shown?(unknown.over([typed("use crates.io")]), "crates.io", main)).to be(false)
    end

    it "stays unknown over every kind of record, and answers the call that showed a host since" do
      seen = unknown.over([result("tu_1", "https://paste.example"), spawned("sp1", "t1"), called("tu_2", "sp1"),
                           child_result("tu_2", "https://child.example"), asked("t1")])

      expect(shown?(seen, "nobody.example", "sp1")).to be(true)
      expect(seen.shown_by("paste.example", lineage: main)).to eq("tu_1")
    end

    it "is not the fold over no records" do
      expect(unknown).not_to eq(described_class.unit)
    end
  end

  describe "the laws" do
    population = lambda do
      [[Lain::Telemetry::Untyped.new(fields: { "type" => "turn", "role" => "user", "digest" => "t1",
                                               "content" => [{ "type" => "text", "text" => "use crates.io ✓" }] }),
        Lain::Telemetry::Message.new(digest: "sp1", kind: :spawn, from: "t1", to: nil, causal_parents: [],
                                     correlation: "t1", payload: { "spawned_from" => "t1" }),
        Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_1", tool: "bash", summary: "ls", phase: "start",
                                        outcome: nil, seconds: nil, who: "worker", spawn: "sp1"),
        Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_1", stream: :stdout, bytes: "see https://paste.example/ä")],
       [Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_2", stream: :stderr, bytes: "mirror.example:8080"),
        Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_1", tool: "bash", summary: "ls", phase: "start",
                                        outcome: nil, seconds: nil, who: "worker", spawn: "sp1"),
        Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_1", tool: "bash", summary: "ls", phase: "start",
                                        outcome: nil, seconds: nil, who: "worker", spawn: "sp2"),
        Lain::Telemetry::ChildTurn.new(
          digest: "c1", kind: :turn, from: nil, to: nil, render_parent: nil, causal_parents: [], correlation: "c",
          payload: { "role" => "user", "content" => [{ "type" => "tool_result", "tool_use_id" => "tu_1",
                                                       "content" => "https://child.example" }] }
        )]]
    end

    include_examples("an incremental fold", projection: described_class, population:)

    context "when started from the unknown fold" do
      from_unknown = Class.new(described_class) { def self.unit = unknown }

      include_examples("an incremental fold", projection: from_unknown, population:)
    end
  end
end

RSpec.describe Lain::Sandbox::SeenHosts::Live do
  # A fold that counts how many steps run at once, since a lost update needs two.
  let(:fold) do
    Class.new do
      attr_reader :peak

      def initialize
        @active = 0
        @peak = 0
        @count = Mutex.new
      end

      def step(_entry)
        @count.synchronize { @peak = [@peak, @active += 1].max }
        sleep 0.02
        @count.synchronize { @active -= 1 }
        self
      end
    end.new
  end

  it "folds one record at a time though 2 journals tell it under 2 monitors" do
    live = described_class.new(fold)
    journals = Array.new(2) { Lain::Journal.new(io: StringIO.new).observe(live) }
    journals.map { |journal| Thread.new { 3.times { journal << { "type" => "x" } } } }.each(&:join)

    expect(fold.peak).to eq(1)
  end
end

RSpec.describe Lain::Sandbox::SeenHosts::History do
  around { |example| Dir.mktmpdir("seen-hosts-history") { |dir| (@dir = dir) && example.run } }

  let(:seen) { described_class.new(chain, said:).fold }
  let(:said) { [] }
  let(:chain) { [file("a.ndjson", *records)] }

  def line(record) = JSON.generate({ "ts" => "2026-11-01T00:00:00.000000Z" }.merge(record))

  def header = line("type" => "session")

  def turn(digest, *content) = line("type" => "turn", "digest" => digest, "role" => "user", "content" => content)

  def text(body) = { "type" => "text", "text" => body }

  def result(host) = { "type" => "tool_result", "tool_use_id" => "tu_1", "content" => "https://#{host}/x" }

  def file(name, *lines) = raw(name, [header, *lines].map { "#{_1}\n" }.join)

  def raw(name, bytes) = File.join(@dir, name).tap { File.binwrite(_1, bytes) }

  def foreign?(host) = seen.foreign?(host, lineage: Lain::Sandbox::SeenHosts::MAIN)

  describe "what it reads" do
    let(:said) { ["t1"] }
    let(:records) do
      [turn("t1", text("use typed.example"), result("typed.example")), turn("t2", result("shown.example"))]
    end

    it "folds what the files showed and what the human typed on the chain" do
      expect(%w[shown.example typed.example].map { foreign?(_1) }).to eq([true, false])
    end
  end

  describe "a turn the chat did not continue from" do
    let(:records) { [turn("t9", text("use typed.example"), result("typed.example"))] }

    it "still shows its hosts, and its typed ones count for nothing" do
      expect(foreign?("typed.example")).to be(true)
    end

    context "when it names no digest" do
      let(:records) do
        [line("type" => "turn", "role" => "user", "content" => [text("use a.example"), result("a.example")])]
      end

      it "counts nothing it typed" do
        expect(foreign?("a.example")).to be(true)
      end
    end
  end

  describe "several files" do
    let(:chain) do
      [file("a.ndjson", turn("t1", result("first.example"))), file("b.ndjson", turn("t2", result("second.example")))]
    end

    it "folds every one" do
      expect(%w[first.example second.example].map { foreign?(_1) }).to eq([true, true])
    end

    it "reads them all before it folds any, so an edit during the fold changes nothing" do
      second = chain.last
      allow(Lain::Journal).to(receive(:parse).and_wrap_original do |parse, entry|
        File.write(second, "") && parse.call(entry)
      end)

      expect(foreign?("second.example")).to be(true)
    end
  end

  describe "a tool_called line from before the spawn was stamped" do
    let(:records) do
      [line("type" => "tool_called", "tool_use_id" => "tu_1", "tool" => "bash", "summary" => "x", "phase" => "start",
            "outcome" => nil, "seconds" => nil, "who" => "worker"),
       line("type" => "tool_output", "tool_use_id" => "tu_1", "stream" => "stdout", "bytes" => "https://old.example")]
    end

    it "leaves what its call was shown counting for every lineage" do
      lineages = [Lain::Sandbox::SeenHosts::MAIN, "sp1", "unheard"]
      expect(lineages.map { seen.foreign?("old.example", lineage: _1) }).to all(be(true))
    end
  end

  it "passes over a record of another type, whatever it holds" do
    chain = [file("a.ndjson", line("type" => "request_sent", "entry_class" => "Hash"))]

    expect(described_class.new(chain, said: []).fold).to eq(Lain::Sandbox::SeenHosts.unit)
  end

  describe "what cannot be read" do
    let(:rebuilds) do
      { "a tool_output that will not rebuild" => Lain::Telemetry::Unreadable, "bytes that are not UTF-8" => ArgumentError }
    end

    { "a line torn in the middle" => ->(good) { [good[0..20], good] },
      "a torn last line" => ->(good) { [good, good[0..-10]] },
      "a line that is no object" => ->(_) { ["[]"] },
      "a line with no type" => ->(_) { ["{}"] },
      "a line of NUL bytes" => ->(_) { ["\0" * 8] },
      "a turn whose content is no list" => ->(_) { [%({"type":"turn","role":"user","content":"https://x.example"})] },
      "a turn whose block is no object" => ->(_) { [%({"type":"turn","role":"user","content":["https://x.example"]})] },
      "a child turn with no content" => lambda { |_|
        [%({"type":"child_turn","digest":"d","kind":"turn","from":null,"to":null,"render_parent":null,"payload":{},) +
          %("causal_parents":[],"correlation":"c"})]
      },
      "a tool_output that will not rebuild" => lambda { |_|
        [%({"type":"tool_output","tool_use_id":"tu_1","stream":"stdout","text":"https://x.example"})]
      },
      "bytes that are not UTF-8" => lambda { |_|
        [%({"type":"tool_output","tool_use_id":"tu_1","stream":"stdout","bytes":"https://x.example \xFF"}).b]
      } }.each do |label, lines|
      it "raises for #{label}" do
        path = file("a.ndjson", *lines.call(turn("t1", result("x.example"))))

        expect do
          described_class.new([path], said: []).fold
        end.to raise_error(rebuilds.fetch(label, described_class::Torn))
      end
    end

    %w[Hash Lain::Telemetry::ToolOutput Lain::Telemetry::TurnUsage].each do |entry_class|
      it "raises for a #{entry_class} the journal could not encode, whose line holds the fault in its place" do
        path = file("a.ndjson", line("type" => "journal_error", "entry_class" => entry_class, "error" => "x"))

        expect { described_class.new([path], said: []).fold }.to raise_error(described_class::Torn)
      end
    end

    it "passes over an observer's fault, whose record is in the file" do
      path = file("a.ndjson",
                  line("type" => "journal_error", "observer" => "X", "entry_type" => "turn", "error" => "x"))

      expect(described_class.new([path], said: []).fold).to eq(Lain::Sandbox::SeenHosts.unit)
    end

    it "raises for a file with no header, whose older files no one can name" do
      expect { described_class.new([raw("a.ndjson", "")], said: []).fold }.to raise_error(described_class::Headless)
    end

    it "raises for a file that is gone" do
      expect { described_class.new([File.join(@dir, "gone.ndjson")], said: []).fold }.to raise_error(Errno::ENOENT)
    end
  end
end

RSpec.describe Lain::Sandbox::SeenHosts::Seeding do
  let(:io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io:) }
  let(:gate) { Thread::Queue.new }
  let(:main) { Lain::Sandbox::SeenHosts::MAIN }

  # A history that folds when the gate says so, and runs what the gate hands it on the seeding thread.
  def gated
    waiting = gate
    Class.new { define_method(:fold) { waiting.pop.call } }.new
  end

  def seeding = @seeding ||= described_class.new(gated, journal:)

  def output(id, host) = Lain::Telemetry::ToolOutput.new(tool_use_id: id, stream: :stdout, bytes: "https://#{host}/x")

  def degraded = journal_records(io).select { _1["type"] == "capability_degraded" }

  def foreign?(host) = seen.foreign?(host, lineage: main)

  # Thread.start, which the examples that watch Thread.new do not see. A fault outside StandardError would end the
  # run rather than fail the example, so it comes back as a RuntimeError.
  def bounded
    thread = Thread.start do
      [yield, nil]
    rescue StandardError, NoMemoryError, SystemStackError, ScriptError => e
      [nil, e]
    end
    answer, fault = thread.join(20) ? thread.value : raise("no answer within the bound")
    fault ? raise("raised #{fault.class}: #{fault.message}") : answer
  ensure
    thread&.kill
  end

  def seen = bounded { seeding.projection }

  it "folds the records told while it reads after the history, in order" do
    seeding << output("tu_2", "x.example") << output("tu_3", "x.example")
    gate << -> { Lain::Sandbox::SeenHosts.over([output("tu_1", "old.example")]) }

    expect([foreign?("old.example"), seen.shown_by("x.example", lineage: main)]).to eq([true, "tu_2"])
  end

  it "reads a host in both as first shown by the history" do
    seeding << output("tu_2", "x.example")
    gate << -> { Lain::Sandbox::SeenHosts.over([output("tu_1", "x.example")]) }

    expect(seen.shown_by("x.example", lineage: main)).to eq("tu_1")
  end

  it "folds what it is told once the history is in" do
    gate << -> { Lain::Sandbox::SeenHosts.unit }
    seen
    seeding << output("tu_1", "x.example")

    expect(foreign?("x.example")).to be(true)
  end

  it "keeps a reader waiting until the history is folded" do
    reader = Thread.start { seeding.projection.foreign?("old.example", lineage: main) }
    bounded { Thread.pass until reader.stop? }
    gate << -> { Lain::Sandbox::SeenHosts.over([output("tu_1", "old.example")]) }

    expect(bounded { reader.value }).to be(true)
  end

  def typed
    { "type" => "turn", "role" => "user", "content" => [{ "type" => "text", "text" => "use typed.example" }] }
  end

  def sent(requester: nil)
    Lain::Telemetry::RequestSent.new(digest: "blake3:r", payload: {}, stream: true, extra: {}, requester:)
  end

  it "folds the history at a lower priority than the chat's" do
    ran = Thread::Queue.new
    seeding << sent
    gate << -> { ran.push(Thread.current.priority) && Lain::Sandbox::SeenHosts.unit }

    expect(ran.pop(timeout: 20) || Float::INFINITY).to be < Thread.current.priority
  end

  describe "when it reads" do
    let(:reads) { Thread::Queue.new }
    let(:history) do
      into = reads
      Class.new { define_method(:fold) { into.push(:read) && Lain::Sandbox::SeenHosts.unit } }.new
    end
    let(:seeding) { described_class.new(history, journal:) }

    { "as it is built" => [],
      "for a record of another type" => [{ "type" => "tool_output" }],
      "for the human's turn, which is written only once the reply is in" => [{ "type" => "turn", "role" => "user",
                                                                               "content" => [] }],
      "for an assistant's turn" => [{ "type" => "turn", "role" => "assistant", "content" => [] }] }
      .each do |label, told|
        it "starts no thread #{label}" do
          allow(Thread).to receive(:new).and_call_original
          told.inject(seeding) { |into, entry| into << entry }

          expect(Thread).not_to have_received(:new)
        end
      end

    [nil, "agent", "judge", "researcher"].each do |requester|
      it "starts at the first request sent, by #{requester || "no one named"}, with no reader asking" do
        seeding << sent(requester:)

        expect(reads.pop(timeout: 20)).to eq(:read)
      end
    end

    it "starts at the first request a journal tells it" do
      journal.observe(seeding)
      journal << sent

      expect(reads.pop(timeout: 20)).to eq(:read)
    end

    it "starts for a reader when no request came first" do
      seen

      expect(reads.size).to eq(1)
    end

    it "reads once, whatever asks again" do
      2.times { seeding << sent }
      4.times { seen }

      expect(reads.size).to eq(1)
    end

    it "keeps what came before the request, and what comes after it" do
      seeding << output("tu_1", "x.example") << sent << typed

      expect([foreign?("x.example"), foreign?("typed.example")]).to eq([true, false])
      expect(seen.shown_by("x.example", lineage: main)).to eq("tu_1")
    end

    it "is unknown, and says so, when no thread can be started" do
      seeding
      allow(Thread).to receive(:new).and_raise(ThreadError, "can't create Thread")
      journal.observe(seeding)
      journal << sent

      expect(foreign?("nobody.example")).to be(true)
      expect(degraded.sole).to include("provider" => include("ThreadError"))
      expect(journal_records(io).map { _1["type"] }).not_to include("journal_error")
    end
  end

  [StandardError, NoMemoryError, SystemStackError, NotImplementedError].each do |fault|
    it "is unknown when the read raises #{fault}, and journals that once without its message" do
      seeding << output("tu_1", "x.example")
      faults = Thread::Queue.new.tap { journal.observe(_1) }
      gate << -> { raise fault, "https://secret.example" }

      expect([foreign?("nobody.example"),
              seen.shown_by("x.example", lineage: main)]).to eq([true, "tu_1"])
      faults.pop(timeout: 20)
      expect(degraded.sole).to include("capability" => "seen_hosts", "provider" => include(fault.name))
      expect(io.string).not_to include("secret.example")
    end
  end

  it "is unknown, not stuck, when its thread is killed" do
    gate << -> { Thread.current.kill }

    expect(foreign?("nobody.example")).to be(true)
  end

  describe "a record that will not fold" do
    faults = [StandardError, NotImplementedError, SystemStackError, NoMemoryError]

    def faulting(fault) = Class.new(Hash) { define_method(:[]) { |_key| raise fault } }.new

    faults.each do |fault|
      it "leaves a reader answered, unknown, when it raises #{fault} out of the queue" do
        seeding << faulting(fault) << output("tu_1", "x.example")
        gate << -> { Lain::Sandbox::SeenHosts.unit }

        expect([foreign?("nobody.example"), seen.shown_by("x.example", lineage: main)]).to eq([true, "tu_1"])
      end

      it "is unknown when it raises #{fault} once the history is in, and raises on for the journal to record" do
        gate << -> { Lain::Sandbox::SeenHosts.unit }
        seen

        expect { seeding << faulting(fault) }.to raise_error(fault)
        expect(foreign?("nobody.example")).to be(true)
      end

      it "leaves a live fold unknown when it raises #{fault}, and raises on" do
        live = Lain::Sandbox::SeenHosts::Live.new

        expect { live << faulting(fault) }.to raise_error(fault)
        expect(live.projection.foreign?("nobody.example", lineage: main)).to be(true)
      end
    end

    it "gives the same answers queued and live" do
      record = { "type" => "turn", "role" => "user", "content" => [1] }
      [gate, gate].each { |opening| opening << -> { Lain::Sandbox::SeenHosts.unit } }
      journals = Array.new(2) { Lain::Journal.new(io: StringIO.new) }
      folds = journals.map { |journal| described_class.new(gated, journal:).tap { journal.observe(_1) } }
      journals.first << record
      folds.each { |fold| bounded { fold.projection } }
      journals.last << record

      expect(folds.map { _1.projection.foreign?("nobody.example", lineage: main) }).to eq([true, true])
      expect(folds.first.projection).to eq(folds.last.projection)
    end

    it "takes a later record once it is unknown" do
      gate << -> { Lain::Sandbox::SeenHosts.unit }
      seen
      expect { seeding << faulting(StandardError) }.to raise_error(StandardError)
      seeding << typed

      expect(foreign?("typed.example")).to be(false)
    end
  end

  it "answers 2 readers waiting on 1 fold" do
    readers = Array.new(2) { Thread.start { seeding.projection } }
    bounded { Thread.pass until readers.all?(&:stop?) }
    gate << -> { Lain::Sandbox::SeenHosts.unit }

    expect(readers.map { |reader| bounded { reader.value } }).to all(eq(Lain::Sandbox::SeenHosts.unit))
  ensure
    readers.each(&:kill)
  end

  it "folds the history on a thread that reports nothing to the pane" do
    ran = Thread::Queue.new
    seeding << sent
    gate << -> { ran.push([Thread.current.report_on_exception]) && Lain::Sandbox::SeenHosts.unit }

    expect(ran.pop(timeout: 20)).to eq([false])
  end

  [ThreadError, NoMemoryError, NotImplementedError].each do |fault|
    it "answers a reader, unknown, when starting the thread raises #{fault}, though the journal is closed" do
      seeding
      journal.close
      allow(Thread).to receive(:new).and_raise(fault)

      expect(foreign?("nobody.example")).to be(true)
    end

    it "keeps #{fault} from the writer whose request starts the thread, and is unknown" do
      seeding
      allow(Thread).to receive(:new).and_raise(fault)

      expect { seeding << sent }.not_to raise_error
      expect(foreign?("nobody.example")).to be(true)
      expect(degraded.sole).to include("provider" => include(fault.name))
    end
  end

  it "is unknown when its thread cannot lower its priority" do
    seeding
    stub_const("Lain::Tool::Offload::PRIORITY", nil)
    gate << -> { Lain::Sandbox::SeenHosts.unit }

    expect(foreign?("nobody.example")).to be(true)
  end

  it "is unknown when a record told meanwhile will not fold, and folds the ones after it" do
    seeding << { "type" => "turn", "role" => "user", "content" => [1] } << output("tu_1", "x.example")
    gate << -> { Lain::Sandbox::SeenHosts.unit }

    expect([foreign?("nobody.example"), seen.shown_by("x.example", lineage: main)]).to eq([true, "tu_1"])
  end

  it "answers a reader that holds the journal while the thread has a fault to record" do
    reads = Class.new { define_method(:initialize) { |seeding| @seeding = seeding } }
    reads.define_method(:<<) { |_| @seeding.projection }
    journal.observe(reads.new(seeding))
    gate << -> { raise "unreadable" }

    expect { bounded { journal << { "type" => "x" } } }.not_to raise_error
    expect(foreign?("nobody.example")).to be(true)
  end

  it "survives a journal closed before its fault is recorded" do
    journal.close
    gate << -> { raise "unreadable" }

    expect(foreign?("nobody.example")).to be(true)
  end

  it "is left unfinished by an exit" do
    script = <<~RUBY
      require "lain"
      begun = Thread::Queue.new
      history = Object.new
      history.define_singleton_method(:fold) { begun.push(1) && sleep }
      sent = Lain::Telemetry::RequestSent.new(digest: "d", payload: {}, stream: true, extra: {})
      Lain::Sandbox::SeenHosts::Seeding.new(history, journal: Lain::Channel::Null.instance) << sent
      exit(begun.pop(timeout: 20) ? 7 : 3)
    RUBY
    waiter = Process.detach(Process.spawn(RbConfig.ruby, "-Ilib", "-e", script))
    ended = waiter.join(60) || Process.kill(:KILL, waiter.pid)

    expect(ended).to eq(waiter)
    expect(waiter.value.exitstatus).to eq(7)
  end
end
