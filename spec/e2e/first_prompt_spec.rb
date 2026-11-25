# frozen_string_literal: true

# A real `lain up` cockpit against a scripted stand-in for ollama. Scripted rather than recorded, so
# it runs without a model; the request reaching the stand-in is the proof the prompt was not held.
RSpec.describe "the first prompt of a fresh idle cockpit", :e2e do
  def flags = %w[--provider ollama --model qwen3:4b --seed 1 --temperature 0]

  def saying(text)
    body = { "model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => text }, "done" => true,
             "done_reason" => "stop", "prompt_eval_count" => 5, "eval_count" => 3 }
    E2E::Upstream::Reply.new(lines: ["#{JSON.generate(body)}\n"])
  end

  it "reaches the model at once" do
    upstream = E2E::Upstream.start(E2E::Scripted.new([saying("hi")]))
    cockpit = E2E::Cockpit.start(E2E::Sandbox.create, upstream, *flags)
    cockpit.type("say hi")
    wait_until(timeout: 20, reason: "the prompt's request at the stand-in") do
      upstream.requests.any? { |request| request[:path] == "/api/chat" }
    end
    expect(upstream.requests.map { |request| request[:path] }).to include("/api/chat")
  ensure
    cockpit&.stop
    upstream&.stop
  end
end
