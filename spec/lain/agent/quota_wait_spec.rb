# frozen_string_literal: true

RSpec.describe Lain::Agent::QuotaWait do
  let(:clock) do
    Class.new do
      attr_reader :now, :waits

      def initialize(now)
        @now = now
        @waits = []
      end

      def until(time)
        @waits << time
        @now = [time, @now].max
      end
    end.new(Time.utc(2026, 11, 24, 12))
  end
  let(:agent) do
    Class.new do
      attr_reader :resumed
      attr_accessor :failing

      def initialize = @resumed = []
      def timeline = Struct.new(:head_digest).new(nil)

      def resume(on_stream_started: nil)
        @resumed << on_stream_started
        raise failing if failing

        :resumed
      end
    end.new
  end

  def quota(headers = {})
    response = Struct.new(:status, :body, :headers).new(429, "", headers)
    Lain::Provider::HTTP::QuotaError.new(response, "limit")
  end

  def wait(**) = described_class.new(agent:, sleeper: clock, probe_limit: 2, **)

  it "answers the first try when it does not fail" do
    expect(wait.call { :answered }).to eq(:answered)
  end

  it "hands the stream callback to every resume" do
    callback = -> {}
    errors = [quota("retry-after" => "60")]

    wait(on_stream_started: callback).call { errors.empty? ? :ok : raise(errors.shift) }

    expect(agent.resumed).to eq([callback])
  end

  it "probes an undated limit up to the limit, then raises it" do
    agent.failing = quota

    expect { wait.call { raise agent.failing } }.to raise_error(Lain::Provider::HTTP::QuotaError)
    expect(clock.waits.size).to eq(2)
  end

  describe "a limit a child already waited out" do
    it "is not probed again when the provider gave no date" do
      error = quota.extend(described_class::Waited)

      expect { wait.call { raise error } }.to raise_error(Lain::Provider::HTTP::QuotaError)
      expect(clock.waits).to eq([])
    end

    it "is waited for when the provider dated it" do
      error = quota("retry-after" => "60").extend(described_class::Waited)
      calls = 0

      wait.call { (calls += 1) == 1 ? raise(error) : :ok }

      expect(clock.waits.size).to eq(1)
    end

    it "is marked as waited on when this wait gives up on it" do
      agent.failing = quota

      expect { wait.call { raise agent.failing } }.to raise_error(described_class::Waited)
    end
  end

  it "journals one pause, marked as a pause, however many waits it takes" do
    journal = []
    errors = [quota("retry-after" => "60"), quota("retry-after" => "60")]
    agent.define_singleton_method(:resume) { |**| errors.empty? ? :ok : raise(errors.shift) }

    wait(journal:).call { raise errors.shift }

    expect(journal.map { _1.to_h.slice(:reason, :paused) }).to eq([{ reason: :quota, paused: true }])
  end

  describe "giving up on a limit too far off to wait for" do
    let(:far) { quota("retry-after" => "21601") }

    it "journals the stop, unpaused, naming the spawn, the reason and the reset" do
      journal = []

      expect { wait(journal:, spawn: "blake3:#{"c" * 64}").call { raise far } }.to raise_error(StandardError)
      expect(journal.map { _1.to_h.slice(:reason, :reset_at, :spawn, :paused, :detail) })
        .to eq([{ reason: :quota, reset_at: "2026-11-24T18:00:01Z", spawn: "blake3:#{"c" * 64}", paused: false,
                  detail: "limit" }])
    end

    it "journals nothing for a run that belongs to no spawn, whose ask records its own stop" do
      journal = []

      expect { wait(journal:).call { raise far } }.to raise_error(StandardError)
      expect(journal).to eq([])
    end
  end

  describe ".note" do
    around { |example| with_env("TZ" => "America/New_York") { example.run } }

    it "names the zone beside the time" do
      error = quota("retry-after" => "60")

      expect(described_class.note(error, Time.utc(2026, 11, 24, 12, 10)))
        .to eq("paused: usage quota, resumes at 07:10 EST")
    end
  end
end
