# frozen_string_literal: true

# The guard and the identity alias must stay on the llama-server arm: nothing
# but WebMock stands between the Backend and the HTTP stack here.
RSpec.describe Lain::CLI::Backend, "on llama-server" do
  in_tmpdir(:@root)
  let(:secret) { "spec-lent-secret-value-24" }
  let(:url) { "http://127.0.0.1:8099/v1/chat/completions" }
  let(:records) { [] }
  let(:denying) do
    Class.new do
      define_method(:asked) { @asked ||= [] }
      define_method(:ask_decision) { |decision, **| (asked << decision) && false }
    end.new
  end
  let(:identity) do
    Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => "/home/alice", "USER" => "alice" },
                                                 git: ->(_) {}, hostname: "wonder")
  end
  let(:reply) do
    { choices: [{ index: 0, finish_reason: "stop", message: { role: "assistant", content: "ok" } }],
      usage: { prompt_tokens: 3, completion_tokens: 1 } }
  end

  # Backend builds its literals over Identity.session, so that is the one seam to
  # lend an identity at; nothing on the backend is replaced.
  before { allow(Lain::Sensitivity::Secrets::Identity).to receive(:session).and_return(identity) }

  def backend_for(**options) = described_class.new({ provider: "llama-server", **options }, root: @root)

  def bind(backend, *refused)
    egress = Lain::Sensitivity::Secrets::Egress.new(refused:, flagged: [])
    source = Class.new { define_method(:egress) { |**| egress } }.new
    backend.egress_literals.bind(source, ledger: Lain::Sensitivity::Ledger.new)
    backend
  end

  def tool = { "name" => "read", "description" => "read a file", "input_schema" => { "type" => "object" } }

  def ask(text)
    Lain::Request.new(model: "qwen3.8:27b", max_tokens: 64, stream: false, system: "be brief", tools: [tool],
                      messages: [{ role: "user", content: text }])
  end

  def stub_server
    stub_request(:post, url).to_return(status: 200, body: JSON.generate(reply),
                                       headers: { "Content-Type" => "application/json" })
  end

  it "refuses a secret in a prompt before anything is sent" do
    chat = stub_server
    backend = bind(backend_for, secret)

    expect { backend.provider(journal: records).complete(ask("here: #{secret}")) }
      .to raise_error(Lain::Provider::HTTP::EgressGuard::Refused)
    expect(chat).not_to have_been_requested
    expect(records.map(&:to_journal))
      .to eq([{ "type" => "egress_refused", "host" => "127.0.0.1", "count" => 1, "turn" => 2 }])
  end

  it "refuses rather than sends when the literals were never bound" do
    chat = stub_server

    expect { backend_for.provider.complete(ask("hello")) }
      .to raise_error(Lain::Provider::HTTP::EgressGuard::Refused, /egress guard not ready/)
    expect(chat).not_to have_been_requested
  end

  it "aliases the home path in the body the server receives" do
    sent = []
    stub_request(:post, url).to_return do |request|
      sent << request.body
      { status: 200, body: JSON.generate(reply), headers: { "Content-Type" => "application/json" } }
    end

    bind(backend_for).provider.complete(ask("open /home/alice/dev/app/README.md"))

    expect(sent.sole).to include("/home/<lain:home>/dev/app/README.md")
    expect(sent.sole).not_to include("/home/alice")
  end

  it "guards the summarizer tier with the same literals, as the summarizer" do
    chat = stub_server
    backend = bind(backend_for(summarizer_provider: "llama-server", supervise_egress: "all"), secret)
    backend.egress_hold.bind(denying)
    summarizer = backend.summarizer_provider

    expect { summarizer.complete(ask(secret)) }
      .to raise_error(Lain::Provider::HTTP::EgressGuard::Refused, /known secret/)
    expect { summarizer.complete(ask("hello")) }
      .to raise_error(Lain::Provider::HTTP::EgressGuard::Refused, /egress denied/)
    expect(denying.asked.map { _1.requester.name }).to eq(%w[summarizer])
    expect(chat).not_to have_been_requested
  end

  it "asks the egress hold once under supervise-egress all, and sends nothing it denies" do
    chat = stub_server
    backend = bind(backend_for(supervise_egress: "all"))
    backend.egress_hold.bind(denying)

    expect { backend.provider.complete(ask("hello")) }
      .to raise_error(Lain::Provider::HTTP::EgressGuard::Refused, /egress denied/)
    expect(denying.asked.map(&:kind)).to eq(%w[egress])
    expect(chat).not_to have_been_requested
  end
end
