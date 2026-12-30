# frozen_string_literal: true

RSpec.describe Lain::IoSelector do
  let(:selectors) { Module.new }

  def with(*names) = names.each { |name| selectors.const_set(name, Class.new) }

  describe ".pin" do
    it "swaps the URing selector for EPoll where both exist" do
      with(:URing, :EPoll)
      env = { "IO_EVENT_SELECTOR" => "URing" }

      described_class.pin(env, selectors:)

      expect(env).to eq("IO_EVENT_SELECTOR" => "EPoll")
    end

    it "pins EPoll when nothing was chosen and URing would be the default" do
      with(:URing, :EPoll)
      env = {}

      described_class.pin(env, selectors:)

      expect(env).to eq("IO_EVENT_SELECTOR" => "EPoll")
    end

    it "leaves a platform without URing alone" do
      with(:KQueue)
      env = {}

      described_class.pin(env, selectors:)

      expect(env).to eq({})
    end

    it "leaves a platform with EPoll but no URing alone" do
      with(:EPoll)
      env = {}

      described_class.pin(env, selectors:)

      expect(env).to eq({})
    end

    it "leaves a deliberate other choice alone" do
      with(:URing, :EPoll, :Select)
      env = { "IO_EVENT_SELECTOR" => "Select" }

      described_class.pin(env, selectors:)

      expect(env).to eq("IO_EVENT_SELECTOR" => "Select")
    end
  end

  it "is in force for the process that loaded lain" do
    # By name, since an io-event built without liburing defines no URing to compare with.
    expect(IO::Event::Selector.default.name).not_to end_with("URing")
  end
end
