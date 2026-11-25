# frozen_string_literal: true

RSpec.describe Lain::Frontend::Decorators::StepChanged do
  let(:theme) { Lain::Frontend::Theme.new(pastel: Pastel.new(enabled: false), tokens: Lain::Frontend::Theme::DEFAULT_TOKENS) }

  def rendered(**over)
    described_class.new(Lain::Telemetry::StepChanged.new(step: "write the scaffold tests", **over)).render(theme)
  end

  it "leads a child's step with the child's name" do
    expect(rendered(who: "test_engineer")).to eq("test_engineer · write the scaffold tests")
  end

  it "shows main's step bare" do
    expect(rendered).to eq("write the scaffold tests")
  end

  it "is a stamped line, and the table finds it by its event" do
    event = Lain::Telemetry::StepChanged.new(step: "x")

    expect(Lain::Frontend::Decorators::Table::BY_TYPE.fetch(event.class).new(event))
      .to have_attributes(line_shaped?: true, stamped?: true)
  end
end
