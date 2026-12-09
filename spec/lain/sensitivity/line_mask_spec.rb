# frozen_string_literal: true

RSpec.describe Lain::Sensitivity::LineMask do
  let(:root) { "/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes" }
  let(:known) { Lain::Sensitivity::KnownPaths.new([], root:) }
  let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }

  it "masks a credential in a line" do
    expect(described_class.new.text("curl #{token}", nil)).to eq("curl <redacted:1>")
  end

  it "masks a literal the session's secrets know" do
    secrets = double("secrets", for: ["hunter2-plain"]) # rubocop:disable RSpec/VerifiedDoubles

    expect(described_class.new(secrets:).text("login hunter2-plain", nil)).to eq("login <redacted:1>")
  end

  it "asks the secrets about the call's own context" do
    context = Object.new
    secrets = double("secrets") # rubocop:disable RSpec/VerifiedDoubles
    allow(secrets).to receive(:for).with(context).and_return(["hunter2-plain"])

    expect(described_class.new(secrets:).text("login hunter2-plain", context)).to eq("login <redacted:1>")
  end

  it "masks part of a path through the project root when no root is known" do
    expect(described_class.new.text("#{root}/SPEC.md", nil)).to eq("<redacted:1>.md")
  end

  it "shows a path through the project root it is told of" do
    expect(described_class.new(known_paths: known).text("#{root}/SPEC.md", nil)).to eq("#{root}/SPEC.md")
  end

  it "still masks a token inside that path" do
    expect(described_class.new(known_paths: known).text("#{root}/#{token}", nil)).not_to include(token)
  end

  it "is a frozen value, equal to another over the same members" do
    expect([described_class.new(known_paths: known).frozen?, described_class.new]).to eq([true, described_class.new])
  end
end
