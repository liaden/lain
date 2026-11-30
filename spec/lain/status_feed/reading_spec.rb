# frozen_string_literal: true

require "json"
require "tmpdir"
require "time"

# The one reader of the published state struct, and the one renderer of the HUD
# line every surface shows. Before this object there were three Ruby readers
# that each parsed the file (or the live feed), compared `cache_deadline`
# against a clock and drew their own glyph, plus two copies of a jq program that
# did the same in a shell -- and `cli/command/status.rb`'s own comment admitted
# the duplication rather than resolving it.
#
# Both halves are pure functions over a Hash, which is why every example here
# runs without a file, a tmux server or a jq binary. The file-reading half gets
# its own describe, because "absence is not an error" is the contract every
# caller leans on at a prompt.
RSpec.describe Lain::StatusFeed::Reading do
  let(:now) { Time.utc(2026, 9, 13, 12, 0, 0) }

  def reading(**state) = described_class.new(PublishedFeedState.build(state))

  describe "warmth" do
    it "reports warm while the published deadline is still ahead of the clock" do
      expect(reading(cache_deadline: (now + 300).iso8601).warmth(now:)).to eq(:warm)
    end

    it "reports cold once the published deadline has passed" do
      expect(reading(cache_deadline: (now - 1).iso8601).warmth(now:)).to eq(:cold)
    end

    # Neither warm nor cold: nothing has published a deadline, and a caller that
    # renders "cold" for that is asserting a cache went stale when none was ever
    # written. Every caller distinguishes the two -- the prompt renders nothing,
    # `/status` says so in words.
    it "reports nothing at all when no deadline has been published" do
      expect(reading(fleet: []).warmth(now:)).to eq(:unpublished)
    end

    it "reports nothing rather than raising on a deadline that is not a timestamp" do
      expect(reading(cache_deadline: "half past").warmth(now:)).to eq(:unpublished)
    end
  end

  describe "a deadline that is not a String" do
    it "reports nothing rather than raising" do
      expect(reading(cache_deadline: 5).warmth(now:)).to eq(:unpublished)
    end
  end

  describe "reading a published file" do
    around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

    def path = File.join(@dir, "state.json")

    def written(body)
      File.write(path, body)
      described_class.at(path)
    end

    it "takes the struct a publish left on disk" do
      taken = written(JSON.generate({ "cache_deadline" => (now + 300).iso8601, "fleet" => %w[a b],
                                      "inbox_count" => 3 }))

      expect(taken.warmth(now:)).to eq(:warm)
      expect(taken.fleet_size).to eq(2)
      expect(taken.inbox_count).to eq(3)
    end

    it "reports nothing, and does not raise, when no file has been published" do
      taken = nil

      expect { taken = described_class.at(File.join(@dir, "never", "written.json")) }.not_to raise_error
      expect(taken.warmth(now:)).to eq(:unpublished)
      expect(taken.fleet_size).to eq(0)
    end

    it "reports nothing, and does not raise, on bytes that are not JSON" do
      expect { written("{half a jso") }.not_to raise_error
      expect(written("{half a jso").warmth(now:)).to eq(:unpublished)
    end

    # A syntactically valid file that is not a struct at all. Checked rather
    # than rescued: `["cache_deadline"]` on an Array raises TypeError and on
    # `null` raises NoMethodError, and two rescues for one wrong shape is a
    # guard wearing a handler's clothes.
    it "reports nothing on valid JSON that is not an object" do
      expect(written("[1, 2, 3]").warmth(now:)).to eq(:unpublished)
      expect(written("null").warmth(now:)).to eq(:unpublished)
    end
  end

  # The line the tmux status bar, `lain up`'s status-right and the editor plugin
  # all show. It is rendered HERE, once, and published as a field -- which is
  # what lets every one of those read a string instead of carrying a copy of the
  # derivation.
  describe "the HUD line" do
    def hud(**state) = reading(**state).hud(now:)

    def warm(**overrides)
      { cache_deadline: (now + 300).iso8601, fleet: %w[a b], inbox_count: 3 }.merge(overrides)
    end

    it "opens with the warm marker and names the fleet and the inbox" do
      expect(hud(**warm)).to eq("🔥 agents 2 · inbox 3 ")
    end

    it "reads as words, with the fullest child beside the context and the spend abbreviated" do
      state = warm(cache_deadline: nil, fleet: %w[a], inbox_count: 0, approvals_pending: 1, run_tokens: 20_900_000,
                   fleet_tree: [{ "state" => "running", "occupancy" => 0.09 }])

      expect(hud(**state)).to eq("❄ agents 1 · ctx max 9% · inbox 0 · approve 1 · tokens 20.9M ")
    end

    it "names the flags not yet looked at, after the approvals, only when there are some" do
      expect(hud(**warm(approvals_pending: 1,
                        egress_flagged: 1))).to eq("🔥 agents 2 · inbox 3 · approve 1 · flagged 1 ")
      expect(hud(**warm(egress_flagged: 0))).to eq("🔥 agents 2 · inbox 3 ")
      expect(hud(**warm(egress_flagged: nil))).to eq("🔥 agents 2 · inbox 3 ")
    end

    it "shows the main context beside the fullest child" do
      state = warm(occupancy: 0.5, fleet_tree: [{ "state" => "running", "occupancy" => 0.09 }])

      expect(hud(**state)).to eq("🔥 agents 2 · ctx 50% max 9% · inbox 3 ")
    end

    it "opens with the cold marker once the deadline has passed" do
      expect(hud(**warm(cache_deadline: (now - 300).iso8601))).to eq("❄ agents 2 · inbox 3 ")
    end

    it "opens with the cold marker when nothing has published a deadline" do
      expect(hud(**warm(cache_deadline: nil))).to eq("❄ agents 2 · inbox 3 ")
    end

    it "names a parked approval and the context occupancy" do
      expect(hud(**warm(approvals_pending: 1, occupancy: 0.34))).to eq("🔥 agents 2 · ctx 34% · inbox 3 · approve 1 ")
    end

    # A state written before these fields existed (an older `lain`, or the
    # pre-first-turn publish where occupancy is genuinely absent) renders the
    # line it always did -- "approve:0 ctx:--" on every quiet chat is noise.
    it "says nothing about a segment whose key the state carries as nil" do
      expect(hud(**warm(approvals_pending: nil, occupancy: nil, run_tokens: nil, mode_lighter: nil)))
        .to eq("🔥 agents 2 · inbox 3 ")
    end

    it "says nothing about an approval queue that is empty, and does name an empty context" do
      expect(hud(**warm(approvals_pending: 0, occupancy: 0.0))).to eq("🔥 agents 2 · ctx 0% · inbox 3 ")
    end

    # {Lain::ContextWindow.default} answers an unmatched model -- every Ollama
    # id -- with a conservative 8,192, so a real 32k local window publishes 4.0.
    # The published number stays honest; the bar is where nonsense gets trimmed,
    # because a pegged 100% reads as "full", which a human can act on.
    it "floors 99.5% full to 99 rather than rounding up to a full window" do
      expect(hud(**warm(occupancy: 0.995))).to eq("🔥 agents 2 · ctx 99% · inbox 3 ")
    end

    it "reads a ratio of 3.7 as 100%" do
      expect(hud(**warm(occupancy: 3.7))).to eq("🔥 agents 2 · ctx 100% · inbox 3 ")
    end

    describe "agents finished and unseen" do
      def agents(*states)
        rows = states.each_with_index.map { |state, at| { "id" => "a#{at}", "state" => state, "what" => nil } }
        { "rollup" => "done", "rows" => rows }
      end

      it "ends with the count of done agents" do
        expect(hud(**warm(agents: agents("done", "working")))).to end_with(" done 1 ")
      end

      it "names the count after every other segment" do
        expect(hud(**warm(approvals_pending: 1, occupancy: 0.34, agents: agents("done", "done"))))
          .to eq("🔥 agents 2 · ctx 34% · inbox 3 · approve 1 · done 2 ")
      end

      it "carries none of the characters a bar cannot render" do
        expect(hud(**warm(agents: agents("done")))).not_to match(Lain::StatusFeed::Reading::UNRENDERABLE)
      end

      it "is unchanged when no agent is done" do
        expect(hud(**warm(agents: agents("working", "idle")))).to eq(hud(**warm))
      end

      it "is unchanged when the rows are not hashes" do
        expect(hud(**warm(agents: { "rows" => [1, nil] }))).to eq(hud(**warm))
      end

      it "is unchanged for a state published before agents existed" do
        expect(hud(**warm(agents: nil))).to eq("🔥 agents 2 · inbox 3 ")
      end
    end

    describe ".percent" do
      it "floors and clamps to 0..100" do
        expect([0.995, 3.7, 0.384, -0.2].map { |r| described_class.percent(r) }).to eq([99, 100, 38, 0])
      end
    end

    it "clamps the occupancy percentage at 100" do
      expect(hud(**warm(occupancy: 2.44))).to eq("🔥 agents 2 · ctx 100% · inbox 3 ")
    end

    # A guessed window is a floor somebody picked, so a percentage divided by
    # it can read 61% on a context 15% full. The number stays; the mark says
    # nobody vouched for its denominator.
    it "marks an occupancy measured against a guessed window" do
      expect(hud(**warm(occupancy: 0.61, window_guessed: true))).to eq("🔥 agents 2 · ctx ~61% · inbox 3 ")
    end

    it "leaves an occupancy against a vouched window unmarked" do
      expect(hud(**warm(occupancy: 0.61, window_guessed: false))).to eq("🔥 agents 2 · ctx 61% · inbox 3 ")
    end

    it "picks the unit after rounding, so a spend just under a million reads as 1M and not 1000k" do
      expect(hud(**warm(run_tokens: 999_950))).to include("tokens 1M ")
      expect(hud(**warm(run_tokens: 999_949))).to include("tokens 999.9k ")
      expect(hud(**warm(run_tokens: 999))).to include("tokens 999 ")
    end

    it "names the run's token spend, abbreviated" do
      expect(hud(**warm(run_tokens: 27_997))).to eq("🔥 agents 2 · inbox 3 · tokens 28k ")
    end

    # A genuinely zero spend is a real reading, not an absence -- the same
    # distinction the occupancy segment draws, and only ABSENCE is silent. A
    # `positive?` guard here would read as "quiet until the first turn", which
    # is what a nil already says and what a measured zero must not.
    it "renders a zero spend, since only ABSENCE is silent" do
      expect(hud(**warm(run_tokens: 0))).to eq("🔥 agents 2 · inbox 3 · tokens 0 ")
    end

    # The lighter arrives ALREADY COMPOSED (the posture's plus every active
    # layer's, empty under the silent default posture), so this renderer carries
    # no copy of the mode ladder.
    it "names the composed mode lighter, and nothing when it is empty" do
      expect(hud(**warm(mode_lighter: "MAN AA"))).to eq("🔥 agents 2 · inbox 3 · MAN AA ")
      expect(hud(**warm(mode_lighter: ""))).to eq("🔥 agents 2 · inbox 3 ")
    end

    it "renders every optional segment in one line, in the published order" do
      expect(hud(**warm(approvals_pending: 2, occupancy: 0.5, run_tokens: 120, mode_lighter: "AUTO")))
        .to eq("🔥 agents 2 · ctx 50% · inbox 3 · approve 2 · tokens 120 · AUTO ")
    end

    # The trailing space is the LAST thing appended, whatever the optional
    # segments did, so the last segment never sits hard against the right edge
    # of a status bar.
    it "always ends with exactly one space" do
      expect(hud(**warm)).to end_with(" ")
      expect(hud(**warm)).not_to end_with("  ")
    end

    # {Lain::StatusFeed::ModeState} calls `mode_lighter` the first FREE-FORM
    # string this feed publishes -- a degradation path can put a foreign
    # journal's raw posture name in it -- so "the vocabulary is closed" is not
    # something this renderer may assume. tmux reads `#` as the start of its own
    # format syntax, and a `"` or a `\` ends the field early for the shell that
    # extracts it back out of the JSON. Every other segment is a count or a
    # clamped percentage and can carry none of the three.
    it "strips what a status bar and a shell extract cannot survive out of a free-form lighter" do
      expect(hud(**warm(mode_lighter: "ODD\"\\#NAME"))).to eq("🔥 agents 2 · inbox 3 · ODDNAME ")
    end

    # hud.txt is read with `cat`, so a newline or an escape in a lighter would reach the status bar raw.
    it "strips control characters out of a free-form lighter" do
      expect(hud(**warm(mode_lighter: "A\nB\e[31mC\u0007D"))).to eq("🔥 agents 2 · inbox 3 · AB[31mCD ")
    end

    it "composes nothing a multiplexer would read as its own format syntax" do
      expect(hud(**warm(approvals_pending: 9, occupancy: 0.99, run_tokens: 1, mode_lighter: "a#b\"c")))
        .not_to include("#")
    end

    describe "work in flight" do
      def flight(kind, since: now - 7, tools: [])
        { in_flight: { "kind" => kind, "since" => since.iso8601, "tools" => tools } }
      end

      it "names a model call with the seconds elapsed since it began" do
        expect(hud(**warm(**flight("model")))).to eq("🔥 agents 2 · inbox 3 · model 7s ")
      end

      it "names the tools in flight" do
        expect(hud(**warm(**flight("tool", tools: %w[grep])))).to eq("🔥 agents 2 · inbox 3 · tool grep ")
      end

      it "names the model call without seconds when asked for the form a file carries" do
        expect(reading(**warm(**flight("model"))).hud(now:, timed: false)).to eq("🔥 agents 2 · inbox 3 · model ")
      end

      it "strips what would break a status bar out of a tool name, and drops a name left empty" do
        line = hud(**warm(**flight("tool", tools: ["x\"#y", "#", "ok"])))

        expect(line).to eq("🔥 agents 2 · inbox 3 · tool xy,ok ")
      end

      it "strips control characters from a tool name" do
        expect(hud(**warm(**flight("tool",
                                   tools: ["x\e]0;pwn\a\ny", "\e"])))).to eq("🔥 agents 2 · inbox 3 · tool x]0;pwny ")
      end

      it "omits the tool segment when no names remain" do
        expect(hud(**warm(**flight("tool", tools: ["#"])))).to eq("🔥 agents 2 · inbox 3 ")
      end

      it "never reads a negative duration off a clock that stepped back" do
        expect(hud(**warm(**flight("model", since: now + 30)))).to include(" model 0s")
      end

      it "says nothing for an idle agent, a nil slot, or a slot it cannot read" do
        [{}, { in_flight: nil }, { in_flight: { "kind" => "model", "since" => "never" } }].each do |idle|
          expect(hud(**warm(**idle))).to eq("🔥 agents 2 · inbox 3 ")
        end
      end
    end
  end

  # The live feed's own struct, read by the same object that reads the file --
  # `prompt_composer.rb`'s RunState takes these two and makes its own judgment
  # about the second, which stays there because a threshold is not a reading.
  describe "the fields a prompt reads" do
    it "counts an absent fleet as empty rather than raising" do
      expect(reading(inbox_count: 0).fleet_size).to eq(0)
    end

    it "reads a refusal streak" do
      expect(reading(derivation_refusal_streak: 3).derivation_refusal_streak).to eq(3)
    end

    it "refuses a state that lacks a field every publish writes" do
      %i[inbox_count derivation_refusal_streak window_guessed?].each do |field|
        expect { described_class.new({}).public_send(field) }.to raise_error(KeyError, /#{field.to_s.delete("?")}/)
      end
    end
  end
end
