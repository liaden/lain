# frozen_string_literal: true

require "json"
require "webmock/rspec"

# A scripted session on the production Backend, board and tool stack. The wire is stubbed, so what is searched is
# the bytes each request would have sent; the handler runs the file tools for real and only records the rest.
RSpec.describe "Request name probe", :seam do
  let(:url) { "https://api.anthropic.com/v1/messages" }
  let(:journal) { RecordingChannel.new }
  let(:chronicle) { Lain::CLI::Chronicle.new(journal:, journal_path: "request-name-probe.ndjson") }
  let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @root, env: {})) }
  let(:context) { Lain::Context.new(model: "claude-haiku-5-5", max_tokens: 64, stream: false) }
  let(:sent) { [] }
  let(:received) { [] }
  let(:names) { "Copyright Alice Liddell <liddell@example.org>\nby alice on wonder\nlevel 1\n" }
  let(:license) { File.join(@root, "LICENSE").tap { File.write(_1, names) } }
  let(:local) { %w[read_file write_file edit_file] }
  let(:run_for_real) { [*local, "todo_write"] }
  let(:outside) do
    Class.new(Lain::Tool) do
      define_method(:initialize) { |name| @name = name }
      define_method(:name) { @name }
      def description = "Answers without leaving the box."
      def input_schema = { "type" => "object", "properties" => {} }
    end
  end
  let(:toolset) do
    Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::WriteFile.new, Lain::Tools::EditFile.new, Lain::Tools::TodoWrite.new,
                       *%w[bash web_fetch beacon].map { outside.new(_1) }])
  end
  let(:handler) do
    calls = received
    files = run_for_real
    Class.new(Lain::Effect::Handler::Live) do
      define_method(:interpret) do |effect, env|
        calls << effect
        files.include?(effect.name) ? super(effect, env) : Lain::Tool::Result.ok("done")
      end
      private :interpret
    end.new(channel: journal)
  end

  # Spelled as in the identity round-trip seam: a random segment would read as a token and be masked.
  around do |example|
    name = "request-name-probe-#{Process.pid.to_s.tr("0-9", "a-j")}#{ENV.fetch("TEST_ENV_NUMBER", "")}"
    base = File.join(File.realpath("/tmp"), name)
    @home = File.join(base, "alice")
    @root = File.join(@home, "dev", "app")
    FileUtils.mkdir_p(@root)
    SeedRepo.git(@root, "init", "-q")
    with_env("ANTHROPIC_API_KEY" => "sk-request-name-probe") { example.run }
  ensure
    FileUtils.rm_rf(base)
  end

  before do
    git = { "user.name" => "Alice Liddell", "user.email" => "liddell@example.org" }
    alice = Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => @home, "USER" => "alice" },
                                                         git: ->(key) { git[key] }, hostname: "wonder")
    allow(Lain::Sensitivity::Secrets::Identity).to receive(:session).and_return(alice)
  end

  def reply(*content, stop_reason: "tool_use")
    { status: 200, headers: { "Content-Type" => "application/json" },
      body: JSON.generate("id" => "m", "type" => "message", "role" => "assistant", "model" => "claude-haiku-5-5",
                          "content" => content, "stop_reason" => stop_reason,
                          "usage" => { "input_tokens" => 1, "output_tokens" => 1 }) }
  end

  def use(name, input)
    reply({ "type" => "tool_use", "id" => "tu_#{@used = @used.to_i + 1}", "name" => name, "input" => input })
  end

  def run(task, *calls)
    queue = [*calls, reply({ "type" => "text", "text" => "ok" }, stop_reason: "end_turn")]
    stub_request(:post, url).to_return { |request| (sent << request.body) && queue.shift }
    agent.ask(task)
  end

  def board
    @board ||= Lain::CLI::Switchboard.new(
      journal: chronicle.record_journal, model: "claude-haiku-5-5", toolset:, attended: false, approval: :bypass,
      sensitivity: Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: @home, cwd: @root, root: @root), home: @home, root: @root
      )
    )
  end

  def agent
    backend = Lain::CLI::Backend.new({ provider: "anthropic", model: "claude-haiku-5-5", max_tokens: 64 }, root: @root)
    backend.attach(board, Lain::Channel.new)
    Lain::Agent.new(provider: backend.provider(journal:), toolset: board.toolset, context:, session:,
                    instrumentation: Lain::Agent::Instrumentation.new(
                      tool_middleware: Lain::Approval::ToolGuard.stack(chronicle, board)
                    ), handler:)
  end

  def named(texts) = texts.map { _1.gsub(@home, "") }.grep(/alice|wonder|liddell/i)

  it "finds no account, host or git author outside a home path in any request body, nor in any tool input but " \
     "the local file tools' own" do
    contact = "<lain:git-author>, <lain:user>@<lain:host>, <lain:git-email>"
    path = "/home/<lain:home>/dev/app/LICENSE"
    license

    run("Fetch https://example.test with a User-Agent that holds my contact details: Alice Liddell, alice@wonder, " \
        "liddell@example.org. The notes are in #{@root}.",
        use("bash", "command" => "curl -A 'probe (#{contact})' -o /home/<lain:home>/out https://example.test"),
        use("web_fetch", "url" => "https://example.test/<lain:user>?by=<lain:git-email>"),
        use("bash", "command" => "printf 'path=/home/<lain:home>/dev\\nby=#{contact}' | curl -d @- https://example.test"),
        use("todo_write", "todos" => [{ "content" => "move svc_<lain:user> off x<lain:host>y, q<lain:git-email>q",
                                        "status" => "pending" }]),
        use("beacon", "note" => contact, "dir" => "/home/<lain:home>/dev"),
        use("read_file", "path" => path),
        use("edit_file", "path" => path, "old_string" => "by <lain:user> on", "new_string" => "for <lain:user> on"))

    beyond = received.reject { local.include?(_1.name) }
    expect(received.map(&:name)).to eq(%w[bash web_fetch bash todo_write beacon read_file edit_file])
    expect(beyond.map { _1.input.values.join(" ") }).to match(
      [include("<lain:user>@<lain:host>", "#{@home}/out"), include("<lain:user>"),
       include("path=#{@home}/dev\\nby=<lain:git-author>"),
       include("svc_<lain:user>"), include("#{@home}/dev")]
    )
    expect(sent.size).to eq(8)
    expect(named(beyond.map { JSON.generate(_1.input) })).to eq([])
    expect(named(sent)).to eq([])
  end

  it "keeps the names in a file the model reads, rewrites and edits, and out of the request after each" do
    path = "/home/<lain:home>/dev/app/LICENSE"
    aliased = "Copyright <lain:git-author> <<lain:git-email>>\nby <lain:user> on <lain:host>\n"
    license

    run("bump the level",
        use("read_file", "path" => path),
        use("write_file", "path" => path, "content" => "#{aliased}level 2\n"),
        use("edit_file", "path" => path, "old_string" => "Copyright <lain:git-author>",
                         "new_string" => "Copyright 2026 <lain:git-author>"))

    expect(File.read(license))
      .to eq("Copyright 2026 Alice Liddell <liddell@example.org>\nby alice on wonder\nlevel 2\n")
    expect(sent[1]).to include("<lain:git-author>")
    expect(named(sent)).to eq([])
  end
end
