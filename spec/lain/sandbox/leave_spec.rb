# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Leave do
  def subject_of(kind, name) = Lain::Sandbox::Grants::Subject.new(kind:, name:)

  it "carries one grant subject, and takes its kind from it" do
    leave = described_class.new(subject: subject_of(:write, "/opt/x"), scope: :session)

    expect([leave.kind, leave.subject.to_s, leave.scope]).to eq([:write, "write:/opt/x", :session])
  end

  it "says whether it is asked every time, which no held grant answers" do
    expect([described_class.new(subject: subject_of(:danger, "git push"), scope: :once).once?,
            described_class.new(subject: subject_of(:write, "/x"), scope: :session).once?]).to eq([true, false])
  end

  it "defaults from_tool_output to false" do
    expect(described_class.new(subject: subject_of(:danger, "git push"), scope: :once).from_tool_output).to be(false)
  end

  it "is deeply frozen" do
    expect(Ractor.shareable?(described_class.new(subject: subject_of(:host, "a.io"), scope: :session))).to be(true)
  end

  it "refuses a kind outside the closed list" do
    expect { described_class.new(subject: subject_of(:gh, "x"), scope: :once) }.to raise_error(ArgumentError, /kind/)
  end

  it "refuses a subject given as text, or one whose kind is not its own" do
    expect { described_class.new(subject: "write:/opt/x", scope: :session) }.to raise_error(ArgumentError, /subject/)
    expect { described_class.new(kind: :device, subject: subject_of(:write, "/x"), scope: :session) }
      .to raise_error(ArgumentError, /kind/)
  end

  it "refuses a scope other than once or session" do
    expect { described_class.new(subject: subject_of(:write, "x"), scope: :forever) }
      .to raise_error(ArgumentError, /scope/)
  end

  it "compares by value, and survives a with" do
    a = described_class.new(subject: subject_of(:device, "/dev/dri"), scope: :session)
    b = described_class.new(subject: subject_of(:device, "/dev/dri"), scope: :session)

    expect([a, a.with(scope: :session)]).to eq([b, b])
  end
end
