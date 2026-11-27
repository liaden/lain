# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Leave do
  it "carries one grant subject, split into its kind by the caller" do
    leave = described_class.new(kind: :write, subject: "write:/opt/x", scope: :session)

    expect([leave.kind, leave.subject, leave.scope]).to eq([:write, "write:/opt/x", :session])
  end

  it "defaults from_tool_output to false" do
    expect(described_class.new(kind: :danger, subject: "danger:git push", scope: :once).from_tool_output).to be(false)
  end

  it "is deeply frozen" do
    expect(Ractor.shareable?(described_class.new(kind: :host, subject: "host:a.io", scope: :session))).to be(true)
  end

  it "refuses a kind outside the closed list" do
    expect { described_class.new(kind: :other, subject: "x", scope: :once) }.to raise_error(ArgumentError, /kind/)
  end

  it "refuses a scope other than once or session" do
    expect { described_class.new(kind: :write, subject: "x", scope: :forever) }.to raise_error(ArgumentError, /scope/)
  end

  it "compares by value" do
    a = described_class.new(kind: :device, subject: "device:/dev/dri", scope: :session)
    b = described_class.new(kind: :device, subject: "device:/dev/dri", scope: :session)

    expect(a).to eq(b)
  end
end
