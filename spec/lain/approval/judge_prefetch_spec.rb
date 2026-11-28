# frozen_string_literal: true

require "async"
require "async/variable"
require "stringio"

RSpec.describe Lain::Approval::JudgePrefetch do
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:auto) { true }
  let(:started) { [] }
  let(:cancelled) { [] }
  let(:verdict) { [:approve, nil, { "prompt_digest" => "d" }] }

  # Answers once released, so a spec can see what had started before any answer came.
  def waiting(key, released)
    described_class::Inquiry.new(key:, call: "bash(#{key})", ask: lambda {
      started << key
      released.wait
      verdict
    })
  end

  # Never answers; a stop shows up in `cancelled`.
  def hanging(key)
    described_class::Inquiry.new(key:, call: "bash(#{key})", ask: lambda do
      started << key
      Async::Variable.new.wait
    ensure
      cancelled << key
    end)
  end

  def prefetch(inquiries, auto: self.auto)
    described_class.new(inquire: ->(effect, _context) { inquiries[effect.tool_use_id] }, auto: -> { auto }, journal:)
  end

  def calls(*ids) = ids.map { Lain::Effect::ToolCall.new(tool_use_id: _1, name: "bash", input: { "command" => _1 }) }

  def records = journal_records(journal_io, "judge_prefetch").map { _1.except("ts") }

  describe "#start" do
    it "begins every eligible request before the first one answers" do
      Sync do
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })

        subject.start(calls("a", "b"), context: nil)

        expect(started).to eq(%w[ka kb])
        released.resolve(true)
      end
    end

    it "asks each request inside the call context minted for its call" do
      Sync do
        seen = {}
        asking = lambda do |id|
          described_class::Inquiry.new(key: "k#{id}", call: "bash(#{id})",
                                       ask: lambda {
                                         seen[id] = Lain::CallContext.current
                                         verdict
                                       })
        end
        minted = %w[a b].to_h do |id|
          [id, Lain::CallContext.mint(turn: "blake3:turn", index: id.ord, tool_use_id: id)]
        end

        prefetch({ "a" => asking.call("a"), "b" => asking.call("b") })
          .start(calls("a", "b"), context: nil, call_contexts: minted)

        expect(seen).to eq(minted)
      end
    end

    it "refuses contexts that do not name a call it would ask about, before starting any request" do
      Sync do
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })
        minted = { "a" => Lain::CallContext.mint(turn: "blake3:turn", index: 0, tool_use_id: "a") }

        expect { subject.start(calls("a", "b"), context: nil, call_contexts: minted) }.to raise_error(KeyError, /b/)
        expect(started).to be_empty
        released.resolve(true)
      end
    end

    it "begins them for calls handed over as a lazy walk too" do
      Sync do
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })

        subject.start(calls("a", "b").lazy.map { _1 }, context: nil)

        expect(started).to eq(%w[ka kb])
        released.resolve(true)
      end
    end

    it "fetches nothing outside auto" do
      Sync do
        subject = prefetch({ "a" => waiting("ka", Async::Variable.new), "b" => waiting("kb", Async::Variable.new) },
                           auto: false)

        subject.start(calls("a", "b"), context: nil)

        expect(started).to be_empty
      end
    end

    it "fetches nothing for a turn with a single gated call" do
      Sync do
        subject = prefetch({ "a" => waiting("ka", Async::Variable.new) })

        subject.start(calls("a"), context: nil)

        expect(started).to be_empty
      end
    end

    it "fetches nothing outside a reactor" do
      subject = prefetch({ "a" => waiting("ka", Async::Variable.new), "b" => waiting("kb", Async::Variable.new) })

      subject.start(calls("a", "b"), context: nil)

      expect(started).to be_empty
    end

    it "skips a call the judge need not be asked, and a call repeating another's request" do
      Sync do
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => nil, "c" => waiting("ka", released) })

        subject.start(calls("a", "b", "c"), context: nil)

        expect(started).to eq(%w[ka])
        released.resolve(true)
      end
    end

    it "describes each call inside the call it will be asked in" do
      seen = []
      subject = described_class.new(inquire: lambda { |_effect, _context|
        seen << Lain::CallContext.current.origin.name
        nil
      }, auto: -> { auto }, journal:)
      children = calls("a", "b").to_h { [_1.tool_use_id, a_child_call(requester: "test_engineer")] }

      Sync { subject.start(calls("a", "b"), context: nil, call_contexts: children) }

      expect(seen).to eq(%w[test_engineer test_engineer])
    end

    # Through a real Judged, so the request the prefetch builds is the one the call's turn is asked for.
    describe "a child's prefetched request, through a real judge", :seam do
      let(:provider) do
        Class.new do
          attr_reader :prompts

          def initialize = @prompts = []

          def complete(request, **)
            @prompts << request.messages.sole.fetch("content")
            Lain::Response.new(content: [{ "type" => "text", "text" => "approve" }], stop_reason: :end_turn)
          end
        end.new
      end
      let(:root) { "/home/tester/project" }
      let(:context) do
        Data.define(:worker_env) { def automatic_approval_barred? = false }
            .new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {}))
      end

      it "names the child, so the turn takes the prefetch and asks the judge nothing more" do
        policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: root,
                                                                                  root:),
                                               home: "/home/tester", root:)
        holder = []
        fetching = described_class.new(inquire: ->(effect, ctx) { holder.first.inquiry(effect, ctx) },
                                       auto: -> { true }, journal:)
        judge = Lain::Approval::Judge.new(provider:, model: "m", slots: Lain::Prompt::Slots.new(fills: {}))
        holder << Lain::Approval::Judged.new(judge:, policy:, asking: ->(*) { false }, journal:, prefetch: fetching)
        children = calls("a", "b").to_h { [_1.tool_use_id, a_child_call(requester: "test_engineer")] }

        Sync do
          fetching.start(calls("a", "b"), context:, call_contexts: children)
          Lain::CallContext.within(children.fetch("a")) { holder.first.call(calls("a").first, context) }
        end

        expect(provider.prompts.size).to eq(2)
        expect(provider.prompts).to all(include('requester: "test_engineer"'))
      end
    end

    it "keeps a call whose request cannot be computed from costing the turn" do
      Sync do
        subject = described_class.new(inquire: ->(_effect, _context) { raise "facts broke" }, auto: -> { auto },
                                      journal:)

        expect { subject.start(calls("a", "b"), context: nil) }.not_to raise_error
      end
    end
  end

  describe "#take" do
    it "awaits the verdict of the request it was keyed by, and journals it used" do
      Sync do |task|
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })
        subject.start(calls("a", "b"), context: nil)
        task.async { released.resolve(true) }

        expect(subject.take("kb", "b")).to eq(verdict)
      end
      expect(records).to eq([{ "type" => "judge_prefetch", "call" => "bash(kb)", "used" => true }])
    end

    it "hands a verdict over once" do
      Sync do |task|
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })
        subject.start(calls("a", "b"), context: nil)
        task.async { released.resolve(true) }

        expect([subject.take("ka", "a"), subject.take("ka", "a")]).to eq([verdict, nil])
      end
    end

    it "answers nothing for a request it never started" do
      Sync do
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => waiting("kb", released) })
        subject.start(calls("a", "b"), context: nil)

        expect(subject.take("moved", "zz")).to be_nil
        released.resolve(true)
      end
    end

    it "misses a fetch whose request raised, silently, and journals it unused once" do
      raising = described_class::Inquiry.new(key: "ka", call: "bash(ka)", ask: -> { raise ArgumentError, "x" })
      subject = prefetch({ "a" => raising, "b" => waiting("kb", Async::Variable.new) })

      expect do
        Sync do |task|
          turn = subject.start(calls("a", "b"), context: nil)
          task.yield
          expect(subject.take("ka", "a")).to be_nil
          turn.finish
        end
      end.not_to output.to_stderr_from_any_process
      expect(records.select { _1["call"] == "bash(ka)" }).to eq([{ "type" => "judge_prefetch", "call" => "bash(ka)",
                                                                   "used" => false }])
    end

    it "stops the fetch a call made when it asks for another request, before any later request starts" do
      Sync do |task|
        subject = prefetch({ "a" => hanging("ka"), "b" => hanging("kb") })
        turn = subject.start(calls("a", "b"), context: nil)

        expect(subject.take("moved", "a")).to be_nil
        task.yield

        expect(cancelled).to eq(%w[ka])
        turn.cancel
      end
      expect(records).to eq([{ "type" => "judge_prefetch", "call" => "bash(ka)", "used" => false }])
    end

    it "is told nothing by the unfetching prefetch" do
      expect(described_class::NONE.take("ka", "a")).to be_nil
    end
  end

  describe "the handle #start returns" do
    it "journals each request the turn never used, and stops one still in flight, when it finishes" do
      Sync do |task|
        released = Async::Variable.new
        subject = prefetch({ "a" => waiting("ka", released), "b" => hanging("kb") })
        turn = subject.start(calls("a", "b"), context: nil)
        task.async { released.resolve(true) }
        subject.take("ka", "a")

        turn.finish

        expect(cancelled).to eq(%w[kb])
      end
      expect(records).to contain_exactly({ "type" => "judge_prefetch", "call" => "bash(ka)", "used" => true },
                                         { "type" => "judge_prefetch", "call" => "bash(kb)", "used" => false })
    end

    it "stops what is in flight and journals nothing when it is cancelled" do
      Sync do
        subject = prefetch({ "a" => hanging("ka"), "b" => hanging("kb") })
        turn = subject.start(calls("a", "b"), context: nil)

        turn.cancel

        expect(cancelled).to eq(%w[ka kb])
      end
      expect(records).to be_empty
    end

    it "answers a request it cancelled with nothing" do
      Sync do
        subject = prefetch({ "a" => hanging("ka"), "b" => hanging("kb") })
        subject.start(calls("a", "b"), context: nil).cancel

        expect(subject.take("ka", "a")).to be_nil
      end
    end

    it "is idle for a turn that fetched nothing" do
      turn = described_class::NONE.start(calls("a", "b"), context: nil)

      expect { [turn.finish, turn.cancel] }.not_to raise_error
    end
  end
end
