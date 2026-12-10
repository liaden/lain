# frozen_string_literal: true

# A real `lain chat` under the sandbox boundary against a scripted stand-in for ollama, which no
# journey step asks for a model turn: when the unit's runtime dir appears and that the chat's exit removes it.
RSpec.describe "the sandbox unit of a chat, from launch to exit", :e2e do
  def flags
    %w[--provider ollama --model qwen3:4b --seed 1 --temperature 0 --boundary sandbox --exec local --no-nvim]
  end

  def units(sandbox) = Dir.glob(sandbox.dir.join("run", "lain", "sandbox", "*").to_s)

  it "is created before the model is called and removed when the chat quits" do
    upstream = E2E::Upstream.start(E2E::Scripted.new([]))
    sandbox = E2E::Sandbox.create
    chat = E2E::PlainChat.start(sandbox, upstream.url, *flags)

    expect(units(sandbox).size).to eq(1)
    expect(upstream.requests.map { |request| request[:path] }).not_to include("/api/chat")
    chat.quit
    expect(units(sandbox)).to be_empty
  ensure
    upstream&.stop
  end

  def line(message, **rest) = "#{JSON.generate({ model: "qwen3:4b", message:, done: false, **rest })}\n"

  def done
    JSON.generate(model: "qwen3:4b", message: { role: "assistant", content: "" }, done: true, done_reason: "stop",
                  prompt_eval_count: 1, eval_count: 1)
  end

  def calling(**arguments)
    function = { index: 0, name: "bash", arguments: }
    asked = { role: "assistant", content: "", tool_calls: [{ id: "call_1", function: }] }
    E2E::Upstream::Reply.new(lines: [line(asked), "#{done}\n"])
  end

  def saying(text) = E2E::Upstream::Reply.new(lines: [line({ role: "assistant", content: text }), "#{done}\n"])

  it "refuses a call from a directory the sandbox hides, so a sweep there leaves the checkout alone" do
    sandbox = E2E::Sandbox.create(files: { "victim.tmp" => "v" })
    other = FileUtils.mkdir_p(sandbox.dir.join("home", "other")).first.to_s
    sweep = calling(command: "touch #{sandbox.project}/ran; find . -name victim.tmp -delete", cwd: other)
    upstream = E2E::Upstream.start(E2E::Scripted.new([sweep, saying("settled")]))
    chat = E2E::PlainChat.start(sandbox, upstream.url, *flags, "--approval", "bypass")

    chat.type("sweep")
    # Where the call runs is outside the checkout, so even bypass asks a person; the yes is not what holds it.
    chat.answer("y")
    chat.session.wait_for("turn_usage", timeout: 20) { |record| record["stop_reason"] == "end_turn" }

    expect(%w[victim.tmp ran].map { |name| sandbox.project.join(name).exist? }).to eq([true, false])
    expect(chat.session.records("exec").size).to eq(1)
    chat.quit
  ensure
    upstream&.stop
  end

  # Every place a launch keeps state, with each directory, since an empty one is left behind too.
  def state(sandbox)
    %w[state run config home proj tmp].flat_map do |name|
      Dir.glob(sandbox.dir.join(name, "**", "*").to_s, File::FNM_DOTMATCH)
    end
  end

  # The root is the made home, so that a sandbox started by mistake could show only what is planted there.
  it "refuses a root that is the home on 1 line, and leaves nothing behind" do
    sandbox = E2E::Sandbox.create
    home = sandbox.dir.join("home").to_s
    File.write(File.join(home, "planted"), "planted")
    before = state(sandbox)
    upstream = E2E::Upstream.start(E2E::Scripted.new([]))

    expect { E2E::PlainChat.start(sandbox, upstream.url, *flags, "--root", home) }
      .to raise_error(RuntimeError) { |error|
        expect(error.message).to include("exit 1", "--boundary ladder")
        expect(error.message).not_to match(/\.rb:\d+/)
      }
    expect(state(sandbox) - before).to eq([])
    expect(upstream.requests.map { |request| request[:path] }).not_to include("/api/chat")
  ensure
    upstream&.stop
  end

  it "starts at that root under the ladder, as it did" do
    sandbox = E2E::Sandbox.create
    upstream = E2E::Upstream.start(E2E::Scripted.new([]))
    ladder = flags.map { _1 == "sandbox" ? "ladder" : _1 }
    chat = E2E::PlainChat.start(sandbox, upstream.url, *ladder, "--root", sandbox.dir.join("home").to_s)

    expect(units(sandbox)).to be_empty
    chat.quit
  ensure
    upstream&.stop
  end

  it "refuses to start, on 1 line naming the path, when the unit's directory cannot be made" do
    sandbox = E2E::Sandbox.create
    FileUtils.mkdir_p(sandbox.dir.join("run", "lain"), mode: 0o700)
    File.write(sandbox.dir.join("run", "lain", "sandbox"), "a file")
    upstream = E2E::Upstream.start(E2E::Scripted.new([]))

    expect { E2E::PlainChat.start(sandbox, upstream.url, *flags) }.to raise_error(RuntimeError) { |error|
      expect(error.message).to include("exit 1", "run/lain/sandbox")
      expect(error.message).not_to match(/\.rb:\d+/)
    }
  ensure
    upstream&.stop
  end
end
