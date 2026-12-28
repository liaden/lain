# frozen_string_literal: true

RSpec.describe Lain::CLI::RunProfile do
  def typed(**options) = described_class.from_options(options)

  def recorded(**fields)
    header = Lain::SessionRecord.header(context: Lain::Context.new(model: fields.fetch(:model, "qwen3:4b"),
                                                                   max_tokens: 16, effort: fields[:effort]),
                                        toolset: Lain::Toolset.new,
                                        sections: SessionSections.complete(
                                          profile: typed(**fields.except(:model)).to_header
                                        ),
                                        writer: CoreGraph::NO_WRITER)
    described_class.from_header(JSON.parse(JSON.generate(header)))
  end

  describe "FIELDS" do
    it "is the member list without typed" do
      expect(described_class::FIELDS).to eq(described_class.members - %i[typed])
    end
  end

  describe "loading with fields the header does not account for", :seam do
    def load_copy(from, to)
      lib = File.expand_path("../../../lib", __dir__)
      source = File.read(File.join(lib, "lain/cli/run_profile.rb"))
      expect(source).to include(from)
      Dir.mktmpdir do |dir|
        copy = File.join(dir, "run_profile.rb")
        File.write(copy, source.sub(from, to))
        script = 'require "lain"; Lain::CLI.send(:remove_const, :RunProfile); load ARGV[0]'
        Open3.capture2e(RbConfig.ruby, "-I", lib, "-e", script, copy)
      end
    end

    it "loads as written" do
      output, status = load_copy(":effort, :typed)", ":effort, :typed)")

      expect(status).to be_success, output
    end

    it "refuses a new field that is neither recorded nor named as unrecorded" do
      output, status = load_copy(":effort, :typed)", ":effort, :stray, :typed)")

      expect(status).not_to be_success
      expect(output).to include("[:stray]", "Lain::Error")
    end

    it "refuses a recorded field that no profile field answers" do
      output, status = load_copy(":num_ctx, :num_batch,", ":num_ctx,")

      expect(status).not_to be_success
      expect(output).to include("[:num_batch]", "Lain::Error")
    end
  end

  describe ".from_options" do
    it "counts as typed exactly the fields the options carry a value for" do
      profile = typed(provider: "ollama", model: nil, num_batch: 2048, temperature: 0.2)

      expect(profile.typed).to eq(%i[provider num_batch])
      expect(profile.to_options).to eq(provider: "ollama", model: nil, api_base: nil, num_ctx: nil, num_batch: 2048,
                                       keep_alive: nil, effort: nil)
    end

    it "refuses a typed name that is not one of its fields" do
      expect do
        described_class.new(provider: nil, model: nil, api_base: nil, num_ctx: nil, num_batch: nil,
                            keep_alive: nil, typed: [:temperature])
      end.to raise_error(ArgumentError, /temperature/)
    end

    it "refuses a typed name by name, whatever the other fields hold" do
      expect { described_class.new(**described_class::FIELDS.to_h { [_1, nil] }, typed: [:colour]) }
        .to raise_error(ArgumentError, /colour/)
    end

    it "is deeply frozen, so it can be shared as a value" do
      expect(typed(provider: +"ollama", api_base: +"http://127.0.0.1:11434", keep_alive: +"-1")).to be_deeply_frozen
    end
  end

  describe "#with_defaults" do
    it "fills the fields nobody typed, and leaves a typed one alone" do
      profile = typed(provider: "ollama-cloud").with_defaults(provider: "ollama", model: "qwen3:4b", num_ctx: nil)

      expect(profile.provider).to eq("ollama-cloud")
      expect(profile.model).to eq("qwen3:4b")
      expect(profile.typed).to eq(%i[provider])
    end
  end

  describe "#over, the recorded layer" do
    let(:recording) { recorded(provider: "ollama", model: "qwen3:4b", api_base: "http://127.0.0.1:11434", num_batch: 2048) }

    it "takes every untyped field from the recording, over what the environment said" do
      profile = typed.with_defaults(provider: "anthropic", model: "env-model", api_base: nil).over(recording)

      expect(profile.to_options).to eq(provider: "ollama", model: "qwen3:4b", api_base: "http://127.0.0.1:11434",
                                       num_ctx: nil, num_batch: 2048, keep_alive: nil, effort: nil)
    end

    # The order is per field: a field the header did not record is not a
    # recorded value, so the environment still answers it.
    it "keeps the environment's answer for a field the recording left unset" do
      profile = typed.with_defaults(provider: "anthropic", num_ctx: 8192).over(recording)

      expect(profile).to have_attributes(provider: "ollama", num_ctx: 8192, num_batch: 2048)
    end

    # A resumed chat must not re-pin a model nobody flagged. The pin is SERVER
    # state that outlives the process -- ~18 GiB of VRAM for a 30B, held after
    # lain exits -- and replaying it buys nothing, since a request carrying no
    # keep_alive leaves an existing pin alone. So residency is the one knob a
    # header does not record and a resume does not inherit.
    it "never takes a residency from a recording, since a pin outlives the process" do
      pinned = recorded(provider: "ollama", model: "qwen3:4b", keep_alive: "-1")

      expect(pinned.keep_alive).to be_nil
      expect(typed.with_defaults(provider: "anthropic").over(pinned).keep_alive).to be_nil
    end

    # It is still a real field of the run, so a flag on THIS invocation answers.
    it "keeps the residency this invocation typed" do
      expect(typed(keep_alive: "0").over(recording).keep_alive).to eq("0")
    end

    it "keeps a typed field over the recording" do
      profile = typed(num_batch: 512).over(recording)

      expect(profile.num_batch).to eq(512)
      expect(profile.provider).to eq("ollama")
    end

    # A recorded model, endpoint and runner knobs belong to the recorded
    # provider: carried onto another one, an ollama model id reaches Anthropic.
    it "takes nothing from a recording made on a provider the human typed away from" do
      profile = typed(provider: "anthropic").with_defaults(model: nil, api_base: nil).over(recording)

      expect(profile.to_options).to eq(provider: "anthropic", model: nil, api_base: nil, num_ctx: nil,
                                       num_batch: nil, keep_alive: nil, effort: nil)
    end

    it "refuses a header that recorded no profile" do
      expect { described_class.from_header({ "model" => "m" }) }
        .to raise_error(Lain::Bench::Session::Corrupt, /provider/)
    end
  end

  describe "effort, which a resume keeps" do
    let(:recording) { recorded(provider: "anthropic", effort: "high") }

    it "takes the recorded effort when none was typed" do
      expect(typed.with_defaults(provider: "anthropic").over(recording).effort).to eq("high")
    end

    it "keeps a typed effort over the recorded one" do
      expect(typed(effort: "low").with_defaults(provider: "anthropic").over(recording).effort).to eq("low")
    end

    it "is nil when neither the flag nor the recording has one" do
      expect(typed.with_defaults(provider: "anthropic").over(recorded(provider: "anthropic")).effort).to be_nil
    end
  end

  describe "#to_header and .from_header" do
    it "writes the provider and the endpoint fields, and no key for an unset one" do
      expect(typed(provider: "ollama", model: "ignored", num_ctx: 8192, keep_alive: "-1").to_header)
        .to eq("provider" => "ollama", "num_ctx" => 8192)
    end

    it "reads the profile section the sections reader reads" do
      header = JSON.parse(JSON.generate(Lain::SessionRecord::Sections.new(
        profile: typed(provider: "ollama", num_ctx: 8192).to_header, provenance: { "provenance" => { "a" => "b" } }
      ).to_header))

      expect(described_class.from_header(header).to_header)
        .to eq(Lain::SessionRecord::Sections.from_header(header).profile)
    end

    it "reads the model back from the header's own model field" do
      expect(recorded(provider: "ollama", model: "qwen3:8b").model).to eq("qwen3:8b")
    end
  end
end
