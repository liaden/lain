# frozen_string_literal: true

# Defines LainCLI (and Thor) without starting it; the flags are parsed by the real command.
load File.expand_path("../../../../exe/lain", __dir__)

RSpec.describe Lain::CLI::Wiring::JudgeSource do
  in_tmpdir(:@root)
  let(:question) { { tool: "bash", input: { "command" => "rm -rf build" }, place: } }
  let(:place) { Lain::Approval::Judge::Place.new(root: "/p", cwd: "/p", requester: "main", outside: []) }
  let(:judge) { instance_double(Lain::Approval::Judge, call: :approve) }
  let(:slots) { Lain::Prompt::Slots.new(fills: {}) }
  let(:journal) { [] }
  let(:provider) { Lain::Provider::Mock.new(responses: [text_response("APPROVE")]) }

  def judge_config = instance_double(Lain::Config, judge_timeout: 30)

  def judge_keys(**keys) = Lain::Config::JudgeKeys.new(model: nil, think: nil, max_tokens: nil, **keys)

  def source(provider: -> { self.provider }, timeout: 30)
    described_class.new(provider:, model: "judge-model", slots:, timeout:)
  end

  it "names the model the judge asks, as a judge does, without building the provider" do
    builds = 0
    named = source(provider: -> { builds += 1 })

    expect([named.model, builds]).to eq(["judge-model", 0])
  end

  it "builds the provider at the first judged call, not when it is built" do
    builds = 0
    source(provider: -> { builds += 1 })

    expect(builds).to eq(0)
  end

  it "builds the judge with the timeout the project configured" do
    allow(Lain::Approval::Judge).to receive(:new).and_return(judge)

    source(timeout: 90).call(**question)

    expect(Lain::Approval::Judge).to have_received(:new)
      .with(provider:, model: "judge-model", extra: {}, slots:, timeout: 90, max_tokens: 4096,
            history: Lain::Approval::Judge::History::Off)
  end

  it "builds the judge once across two judged calls, and answers its verdict" do
    allow(Lain::Approval::Judge).to receive(:new).and_return(judge)
    built = source

    expect(Array.new(2) { built.call(**question) }).to eq(%i[approve approve])
    expect(Lain::Approval::Judge).to have_received(:new).once
  end

  # A judge that cannot be built is a fault like any other the judge has.
  it "answers :fault and tells the fault callback when the judge cannot be built" do
    faults = []

    verdict = source(provider: -> { raise IOError, "no provider" }).call(**question) { |why| faults << why }

    expect([verdict, faults]).to eq([:fault, ["IOError: no provider"]])
  end

  it "gives the prompt the judge it builds will send, so a rung can digest what was asked" do
    asked = Lain::Approval::Judge.new(provider:, model: "judge-model", slots:)

    expect(source.prompt(**question)).to eq(asked.prompt(**question))
  end

  it "builds the judge once across a prompt and the call that follows it" do
    allow(Lain::Approval::Judge).to receive(:new).and_return(judge)
    allow(judge).to receive(:prompt).and_return("asked")
    built = source

    built.prompt(**question)
    built.call(**question)

    expect(Lain::Approval::Judge).to have_received(:new).once
  end

  it "gives no prompt where the judge cannot be built, for the call after it to fault on" do
    expect(source(provider: -> { raise IOError, "no provider" }).prompt(**question)).to be_nil
  end

  it "forwards the place to the judge" do
    allow(Lain::Approval::Judge).to receive(:new).and_return(judge)

    source.call(**question)

    expect(judge).to have_received(:call).with(**question)
  end

  it "answers :fault with no callback given" do
    expect(source(provider: -> { raise IOError, "no provider" }).call(**question)).to eq(:fault)
  end

  it "rules in one request to the provider it builds" do
    verdict = source.call(**question)

    expect([verdict, provider.requests.size, provider.requests.sole.tools]).to eq([:approve, 1, []])
  end

  describe "a judge built through .for on an ollama chat" do
    let(:backend) do
      Lain::CLI::Backend.new({ provider: "ollama", model: "qwen3:4b", num_batch: 1024, num_ctx: 8192 }, root: @root)
                        .tap { |built| allow(built).to receive(:provider).and_return(provider) }
    end
    let(:model_switch) { Lain::Context::ModelSwitch.new("qwen3:4b", journal: instance_double(Lain::Journal, record: nil)) }
    let(:board) do
      egress = Lain::Sensitivity::Secrets::Egress.new(refused: [], flagged: [])
      secrets = Class.new { define_method(:egress) { |**| egress } }.new
      Struct.new(:guard_inputs, :approvals, :ledger, :sensitivity, :model_switch)
            .new(Struct.new(:secrets, :paths).new(secrets, Lain::Paths.new), nil,
                 Lain::Sensitivity::Ledger.new, Lain::Sensitivity::Policy::Null.instance, model_switch)
    end
    let(:judged) { {} }
    let(:built) { described_class.for(backend, config: judge_config, keys: -> { judge_keys(**judged) }) }

    it "sends the chat's num_batch and num_ctx" do
      built.call(**question)

      expect(provider.requests.sole.extra).to include("num_batch" => 1024, "num_ctx" => 8192)
    end

    def levelled(levels, asked: [])
      provider.define_singleton_method(:thinking_levels) { |model| (asked << model) && levels }
      asked
    end

    it "asks with think false when the model reports thinking levels that include false" do
      levelled([false, true])
      built.call(**question)

      expect(provider.requests.sole.extra).to include("think" => false, "num_batch" => 1024)
    end

    it "asks with think off when the model lists only on and off, as a llama-server's template does" do
      levelled(%w[on off])
      built.call(**question)

      expect(provider.requests.sole.extra).to include("think" => "off")
    end

    it "still prefers false over off, and the lowest graded name over neither" do
      levelled([false, "low", "high"])
      built.call(**question)

      expect(provider.requests.sole.extra).to include("think" => false)
    end

    it "asks with the lowest level a model lists when none of them is off" do
      levelled(%w[high low medium])
      built.call(**question)

      expect(provider.requests.sole.extra).to include("think" => "low")
    end

    it "sends no think field when the levels mix graded names with one it does not know" do
      levelled(%w[low medium high max])
      built.call(**question)

      expect(provider.requests.sole.extra).not_to have_key("think")
    end

    # Each list is what a local model's /api/show reported, in its own types.
    {
      "gemma4 and laguna" => [[false, true], { "think" => false }],
      "a model that only thinks" => [[true], nil],
      "lfm2.5" => [[false], { "think" => false }],
      "muse-glimmer, whose list ends in max" => [[false, "low", "medium", "high", "max"], { "think" => false }]
    }.each do |kind, (values, expected)|
      it "answers #{kind} through the production provider" do
        body = { "thinking" => { "values" => values } }
        transport = Class.new { define_method(:model_details) { |_| Struct.new(:body).new(body) } }.new
        provider.define_singleton_method(:thinking_levels) do |model|
          Lain::Provider::Ollama.new(transport:).thinking_levels(model)
        end
        built.call(**question)

        expect(provider.requests.sole.extra.slice("think")).to eq(expected || {})
      end
    end

    it "pins the trimmed real body of a levelled model to think false" do
      body = JSON.parse(File.read(File.expand_path("../../../fixtures/ollama/show/graded_with_max.json", __dir__)))
      transport = Class.new { define_method(:model_details) { |_| Struct.new(:body).new(body) } }.new
      provider.define_singleton_method(:thinking_levels) do |model|
        Lain::Provider::Ollama.new(transport:).thinking_levels(model)
      end
      built.call(**question)

      expect(provider.requests.sole.extra).to include("think" => false)
    end

    it "sends no think field when the model reports no thinking levels" do
      levelled(nil)
      built.call(**question)

      expect(provider.requests.sole.extra).not_to have_key("think")
    end

    it "sends no think field when the model reports an empty list of levels" do
      levelled([])
      built.call(**question)

      expect(provider.requests.sole.extra).not_to have_key("think")
    end

    it "sends no think field from a provider that cannot list levels" do
      built.call(**question)

      expect(provider.requests.sole.extra).not_to have_key("think")
    end

    it "probes through one provider across judged calls, though the backend builds a fresh one on each ask" do
      builds = 0
      allow(backend).to receive(:provider) do
        builds += 1
        Lain::Provider::Mock.new(responses: Array.new(2) { text_response("APPROVE") }).tap do |fresh|
          fresh.define_singleton_method(:thinking_levels) { |_model| %w[on off] }
        end
      end
      2.times { built.call(**question) }

      expect(builds).to eq(1)
    end

    it "records exactly one request_sent per judged call" do
      backend.journal_slot.bind(journal)
      built.call(**question)

      expect(journal.map { _1.to_journal.fetch("type") }.tally.fetch("request_sent")).to eq(1)
    end

    it "asks through its Tier, which journals the request and its payment once, as auto_approver's" do
      backend.journal_slot.bind(journal)
      built.call(**question)

      expect(journal.map { _1.to_journal.values_at("type", "requester") })
        .to eq([%w[request_sent auto_approver], %w[turn_usage auto_approver]])
    end

    it "names the chat's model before any judged call" do
      expect(built.model).to eq("qwen3:4b")
    end

    describe "with the judge keys configured" do
      def levelled(levels) = provider.define_singleton_method(:thinking_levels) { |_model| levels }

      it "asks the configured model instead of the chat's" do
        judged[:model] = "qwen3:4b-judge"
        built.call(**question)

        expect(provider.requests.sole.model).to eq("qwen3:4b-judge")
      end

      it "names the configured model" do
        judged[:model] = "qwen3:4b-judge"

        expect(built.model).to eq("qwen3:4b-judge")
      end

      it "sends the configured level though the model lists false" do
        judged[:think] = "low"
        levelled([false, "low", "high"])
        built.call(**question)

        expect(provider.requests.sole.extra).to include("think" => "low")
      end

      it "refuses a level the model does not list, naming the ones it lists" do
        judged[:think] = "extreme"
        levelled([false, "low", "high"])
        faults = []

        verdict = built.call(**question) { |why| faults << why }

        expect([verdict, provider.requests.size, faults.sole])
          .to match([:fault, 0, /extreme.*accepts false, low, high/])
      end

      it "refuses a level when the model lists none" do
        judged[:think] = "low"
        faults = []
        built.call(**question) { |why| faults << why }

        expect(faults.sole).to include("cannot be checked")
      end

      it "sends the configured output cap" do
        judged[:max_tokens] = 8192
        built.call(**question)

        expect(provider.requests.sole.max_tokens).to eq(8192)
      end

      it "sends 4096 when no cap is configured" do
        built.call(**question)

        expect(provider.requests.sole.max_tokens).to eq(4096)
      end
    end

    describe "with a Config built from the user's config.rb" do
      around do |example|
        Dir.mktmpdir("lain-judge-source") { |tmp| (@tmp = tmp) && example.run }
      end

      let(:paths) do
        Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                               "XDG_STATE_HOME" => File.join(@tmp, "state") })
      end
      let(:built) do
        FileUtils.mkdir_p(File.dirname(paths.user_config))
        File.write(paths.user_config,
                   "approval judge_model: \"qwen3:4b-judge\", judge_think: \"low\", judge_max_tokens: 8192\n")
        Lain::Project::Trust.for_user(paths:).grant!
        described_class.for(backend, config: Lain::Config.load(root: @tmp, paths:),
                                     keys: -> { Lain::Config.judge(paths:) })
      end

      it "reaches the request as model, level and cap" do
        provider.define_singleton_method(:thinking_levels) { |_model| [false, "low"] }
        built.call(**question)

        request = provider.requests.sole
        expect([request.model, request.extra["think"], request.max_tokens]).to eq(["qwen3:4b-judge", "low", 8192])
      end

      context "when the file's bytes are not trusted" do
        let(:built) do
          FileUtils.mkdir_p(File.dirname(paths.user_config))
          File.write(paths.user_config, "approval judge_model: \"qwen3:4b-judge\"\n")
          described_class.for(backend, config: Lain::Config.load(root: @tmp, paths:),
                                       keys: -> { Lain::Config.judge(paths:) })
        end

        it "builds without raising, so a launch that never judges is not refused" do
          expect { built }.not_to raise_error
        end

        it "faults at the first judged call, naming the untrusted config, with no request sent" do
          faults = []
          verdict = built.call(**question) { |why| faults << why }

          expect([verdict, provider.requests.size, faults.sole]).to match([:fault, 0, /lain trust --user/])
        end
      end
    end

    it "asks the model /model switched to, after the judge was first built" do
      backend.attach(board, [])
      built.call(**question)
      model_switch.switch("qwen3-coder:30b", surface: :spec)
      built.call(**question)

      expect(provider.requests.map(&:model)).to eq(%w[qwen3:4b qwen3-coder:30b])
      expect(provider.requests.last.extra).to include("num_batch" => 1024)
    end
  end

  describe ".for" do
    def parse(*argv) = Thor::Options.new(LainCLI.commands.fetch("chat").options).parse(argv)

    def judge_model(backend)
      model = nil
      allow(Lain::Approval::Judge).to receive(:new) { |**built| (model = built[:model].call) && judge }
      described_class.for(backend, config: judge_config, keys: -> { judge_keys }).call(**question)
      model
    end

    def contextless_backend(argv)
      Lain::CLI::Backend.new(parse(*argv), root: @root).tap do |backend|
        allow(backend).to receive(:provider).and_return(provider)
        allow(backend).to receive(:context).and_raise("a whole Context was built just to read a model name")
      end
    end

    where(:argv) do
      [
        [["--provider", "anthropic"]], # the default anthropic model
        [["--provider", "anthropic", "--model", "claude-opus-4-6"]], # an explicit anthropic model
        [["--provider", "ollama"]], # the default ollama model
        [["--provider", "ollama", "--model", "qwen3-coder:30b"]] # an explicit ollama model
      ]
    end
    with_them do
      it "reads the chat's model without a Context" do
        chat_model = Lain::CLI::Backend.new(parse(*argv), root: @root).context.model

        expect(judge_model(contextless_backend(argv))).to eq(chat_model)
      end
    end
  end
end
