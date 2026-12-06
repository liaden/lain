# frozen_string_literal: true

RSpec.describe Lain::Sandbox::JudgeCall do
  let(:call) { a_call(call_id: "call-1", root: "/work/app") }
  let(:asked) { [] }
  let(:judge) do
    lambda do |tool:, input:, place:|
      asked << [tool, input, place]
      :approve
    end
  end

  def ask(wait: 1, **) = described_class.call(judge, tool: "connect", input: { "host" => "a.example" }, call:, wait:)

  it "puts the question to the judge, told who asks and where, and answers its ruling" do
    expect(ask).to eq(:approve)

    expect(asked.sole.first(2)).to eq(["connect", { "host" => "a.example" }])
    expect(asked.sole.last).to have_attributes(root: "/work/app", cwd: "/work/app", requester: "agent", outside: [])
  end

  it "answers :fault for a judge that overruns the bound, from a thread that has no reactor" do
    slow = lambda do |**|
      sleep 0.3
      :approve
    end

    expect(Thread.new { described_class.call(slow, tool: "x", input: {}, call:, wait: 0.05) }.value).to eq(:fault)
  end
end
