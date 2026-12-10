# frozen_string_literal: true

RSpec.describe Lain::CLI::BoundaryPin do
  let(:sandbox) { Lain::CLI::Arms::DEFAULT.with(boundary: :sandbox) }
  let(:typed_none) { Lain::CLI::Arms::UNSET }

  def pinned(arms = sandbox, exec: nil, **options) = described_class.over(arms, exec:, **options)

  describe "a container backend" do
    it "keeps the ladder whatever the arm says" do
      expect(pinned(exec: "docker").boundary).to eq(:ladder)
    end

    it "refuses a typed sandbox, saying the sandbox does not wrap a container backend" do
      typed = Lain::CLI::Arms.from({ boundary: "sandbox" }, typed_none)

      expect { pinned(typed:, exec: "docker") }
        .to raise_error(Lain::CLI::Arms::Unknown,
                        /--exec docker.*--boundary sandbox.*does not wrap a container backend/)
    end

    it "accepts a typed ladder" do
      typed = Lain::CLI::Arms.from({ boundary: "ladder" }, typed_none)

      expect(pinned(typed:, exec: "docker").boundary).to eq(:ladder)
    end
  end

  describe "a local backend" do
    it "leaves the arm as it was" do
      expect(pinned(exec: "local").boundary).to eq(:sandbox)
      expect(pinned(exec: nil).boundary).to eq(:sandbox)
    end
  end

  describe "a native macOS platform" do
    it "keeps the ladder, where there is no bwrap" do
      expect(pinned(platform: "arm64-darwin25").boundary).to eq(:ladder)
    end

    it "refuses a typed sandbox, saying a Mac without the Lima guest has no bwrap" do
      typed = Lain::CLI::Arms.from({ boundary: "sandbox" }, typed_none)

      expect { pinned(typed:, platform: "arm64-darwin25") }
        .to raise_error(Lain::CLI::Arms::Unknown, /Lima guest has no bwrap.*--boundary ladder/)
    end

    it "leaves a Linux platform's boundary untouched" do
      expect(pinned(platform: "x86_64-linux").boundary).to eq(:sandbox)
    end
  end

  it "changes only the boundary arm" do
    expect(pinned(exec: "docker")).to eq(sandbox.with(boundary: :ladder))
  end
end
