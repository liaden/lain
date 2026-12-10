# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

# A real wired agent (CLI::Wiring) over a canned provider: the gate, the middleware stack, the tool
# runner and the announcer are all production, so the line a person is shown is read off the display
# channel while the tool_result the model is sent is read off the provider's requests.
RSpec.describe "the failure line a person is shown", :seam do
  around do |example|
    with_short_runtime_dir do
      Dir.mktmpdir("failure-lines") do |dir|
        @state = File.join(File.realpath(dir), "state")
        @root = File.join(File.realpath(dir), "project")
        @cwd = File.join(@root, "services")
        FileUtils.mkdir_p([@state, @cwd])
        example.run
      end
    end
  end

  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: StringIO.new), journal_path: "p.ndjson")
  end
  let(:channel) { Lain::Channel.new }

  def backend_for(provider)
    Class.new(Lain::CLI::Backend) do
      def initialize(options, mock:, **)
        super(options, **)
        @mock = mock
      end

      def provider(**) = @mock
    end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: @root)
  end

  def wiring(approval, **options)
    Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal),
                          options: { grace: 5, approval:, **options }, chronicle:,
                          status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                          paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => @state, "HOME" => @state,
                                                        **short_runtime_env }),
                          project: Lain::Project.new(root: @root, cwd: @cwd, kind: :project, detected_by: :flag))
  end

  def drive(approval, responses, **options)
    provider = Lain::Provider::Mock.new(responses:)
    wired = wiring(approval, **options)
    recorder, session = wired.run_state(nil)
    agent = wired.wire_agent(channel:, recorder:, session:, backend: backend_for(provider))
    Sync { agent.ask("go") }
    channel.close
    [shown_outcomes, sent_results(provider)]
  end

  def shown_outcomes
    channel.drain.grep(Lain::Telemetry::ToolCalled).select { |event| event.phase == "end" }.map(&:outcome)
  end

  def sent_results(provider)
    provider.requests.flat_map { |request| request.messages.flat_map { |message| Array(message["content"]) } }
            .select { |block| block.is_a?(Hash) && block["type"] == "tool_result" }.uniq
  end

  it "shows 1 line for a call the judge denied, and sends the model its own text" do
    shown, sent = drive("auto", [tool_response(["tu_1", "bash", { "command" => "rm -rf build" }]),
                                 text_response("DENY"), text_response("settled")],
                        boundary: "ladder")

    expect(shown).to eq(["failed denied by the judge"])
    expect(sent.map { |block| block["content"] })
      .to eq([%(approval denied for tool "bash": #{Lain::Approval::Judged::DENIED_TOLD})])
  end

  it "shows 1 line for a read_file window over the ceiling, and sends the model its own text" do
    path = File.join(@cwd, "big.txt")
    File.write(path, "#{"x" * 99}\n" * 215)

    window = { "path" => path, "offset" => 1, "limit" => 215 }
    shown, sent = drive("bypass", [tool_response(["tu_1", "read_file", window]), text_response("settled")])

    expect(shown).to eq(["failed read_file refused: over 16 KB"])
    expect(sent.map { |block| block["content"] }).to match([include("the window over lines 1-")])
  end
end
