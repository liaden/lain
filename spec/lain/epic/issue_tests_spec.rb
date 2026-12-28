# frozen_string_literal: true

RSpec.describe Lain::Epic::IssueTests do
  let(:issue) do
    criteria = "```gherkin\nScenario: ships\n  Then a human looks at it\n```"
    Lain::Epic::Issue.new(id: "a", title: "A", level: "manual", criteria:)
  end

  it "resolves the tests of an issue with no runnable spec to Unscripted, judged by a human" do
    step = Lain::Epic::Acceptance.of_issue(issue).red_step(Object.new)

    expect(step).to equal(described_class::Unscripted)
    expect(step.call(nil, nil, since: "abc")).to eq(described_class::Manual.new(base: "abc"))
  end

  it "answers a manual red step's tip test without yielding" do
    manual = described_class::Manual.new(base: "abc")

    expect(manual.tip_tested("a", "def") { raise "ran" }).to have_attributes(ran: false, why: "judged by a human")
  end
end
