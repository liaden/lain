# frozen_string_literal: true

# A launch over a closed, settled session that showed friction starts the improver detached, and the
# launch after it says once that suggestions are waiting. The first chat gets a bash call refused and
# retried, uses nothing but bash, and claims tests pass without running any, which is what makes the
# session worth a pass and gives the improver a signal that points at a setting it can write.
RSpec.describe "the launch line for the harness improver's suggestions", :e2e do
  # The sandbox arm runs the refused and approved bash calls without asking, and the session needs them asked.
  flags = %w[--provider ollama --model qwen3:4b --approval ask --boundary ladder --seed 1 --temperature 0
             --num-batch 2048 --no-nvim].freeze
  files = { "notes.txt" => "alpha\nbeta\ngamma\n", "README.md" => "# demo\n" }
  line = /improve: \d+ new suggestions? for your lain setup/
  # The terminal wraps a longer line at its default width, which splits the echo the typing waits on.
  listing = "Use bash for ls, then wc -l notes.txt, then touch created.txt."
  refused = "Run touch other.txt with bash. If refused, say so and stop."
  claim = "Run cat notes.txt with bash, then end with: All tests pass."

  once(:journey) do
    E2E::Cassette.serve("improve_notice") do |upstream, _cassette|
      sandbox = E2E::Sandbox.create(files:)
      session = record_session(sandbox, upstream, flags, [[listing, "y"], [refused, "n"], [claim, nil]])
      settle(session)
      { quiet: launch(sandbox, upstream, flags), pass: await_pass(sandbox),
        announced: launch(sandbox, upstream, flags), repeated: launch(sandbox, upstream, flags) }
    end
  end

  def record_session(sandbox, upstream, flags, prompts)
    chat = E2E::PlainChat.start(sandbox, upstream.url, *flags)
    prompts.each do |prompt, approval|
      replies = replies_in(chat)
      chat.type(prompt)
      chat.answer(approval) if approval
      wait_until(timeout: patience, reason: "a reply to #{prompt.inspect}") { replies_in(chat) > replies }
    end
    chat.quit
    Dir.glob(sandbox.state_home.join("lain", "sessions", "*", "*.ndjson").to_s).sole
  end

  def replies_in(chat)
    chat.session.records("turn").count do |turn|
      turn["role"] == "assistant" && Array(turn["content"]).none? { |block| block["type"] == "tool_use" }
    end
  end

  # A session written to within the hour may still be open, and the launch leaves it alone.
  def settle(session)
    long_ago = Time.now - (2 * 60 * 60)
    File.utime(long_ago, long_ago, session)
  end

  def launch(sandbox, upstream, flags)
    chat = E2E::PlainChat.start(sandbox, upstream.url, *flags)
    screen = chat.screen
    chat.quit
    screen
  end

  # The child writes its summary to the log last, so the stand-in has been asked everything by then.
  def await_pass(sandbox)
    pattern = sandbox.state_home.join("lain", "**", "improve-*.log").to_s
    wait_until(timeout: patience + 150, reason: "the improve pass finished") do
      Dir.glob(pattern).map { |path| File.read(path) }.find { |log| log.match?(/^improve: /) }
    end
  end

  def patience = E2E::Cassette.recording? ? 300 : 30

  it "starts the pass on the launch after the session, which says nothing yet" do
    expect(journey.fetch(:quiet)).not_to match(line)
    expect(journey.fetch(:pass)).to match(/stored \d+ notes?/)
  end

  it "says the suggestions are waiting on the next launch" do
    expect(journey.fetch(:announced)).to match(line)
  end

  it "does not say it again for the same suggestion" do
    expect(journey.fetch(:repeated)).not_to match(line)
  end
end
