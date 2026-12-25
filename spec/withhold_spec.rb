# frozen_string_literal: true

RSpec.describe "withhold", aggregate_failures: false do
  let(:secret) { "sk-live-0123456789" }
  let(:clean) { "the key was masked" }
  let(:nothing) { "" }
  let(:missing) { nil }
  let(:text) { "text" }

  it "passes on output that holds none of the secrets" do
    expect(clean).to withhold(secret)
  end

  it "fails on output that is empty, which would hide nothing" do
    expect { expect(nothing).to withhold(secret) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /output was empty/)
  end

  it "fails on a nil capture the same way" do
    expect { expect(missing).to withhold(secret) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /output was empty/)
  end

  it "fails on a blank secret, which every output contains" do
    expect { expect(text).to withhold("") }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError, /secret is blank/)
  end

  it "fails when a secret is in the output, showing the text around it and never the secret" do
    expect { expect("a header: #{secret} and more").to withhold(secret) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError) { |error|
        expect([error.message.include?(secret), error.message]).to match([false, /header: .*REDACTED.* and more/])
      }
  end

  it "redacts every secret it names, whether they sit apart or side by side" do
    other = "hunter2-hunter2"

    expect { expect("x #{secret}#{other} y").to withhold(secret, other) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError) { |error|
        expect([secret, other].map { error.message.include?(_1) }).to eq([false, false])
      }
  end

  it "reads a list of lines as a list, finding an element equal to the secret" do
    expect { expect(["fine", secret]).to withhold(secret) }
      .to raise_error(RSpec::Expectations::ExpectationNotMetError)
  end

  it "passes a secret held by none of several given" do
    expect(clean).to withhold(secret, "other-secret")
  end
end
