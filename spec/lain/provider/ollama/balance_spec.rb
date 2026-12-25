# frozen_string_literal: true

RSpec.describe Lain::Provider::Ollama::Balance do
  def window(percent, resets_at) = { "remaining_percent" => percent, "resets_at" => resets_at }

  def body(session:, weekly:)
    { "included" => { "session" => session, "weekly" => weekly }, "purchased" => { "balance_usd" => 0 } }
  end

  let(:session_reset) { "2026-11-24T16:00:00Z" }
  let(:weekly_reset) { "2026-11-30T00:00:00Z" }

  def reset_of(body) = described_class.new(body).exhausted_reset

  it "is the session reset when only the session is spent" do
    reset = reset_of(body(session: window(0, session_reset), weekly: window(67.87, weekly_reset)))

    expect(reset).to eq(Lain::Provider::HTTP::QuotaReset.new(window: "session", at: Time.utc(2026, 11, 24, 16)))
  end

  it "is the weekly reset when the week is the spent window" do
    reset = reset_of(body(session: window(40, session_reset), weekly: window(0, weekly_reset)))

    expect(reset).to eq(Lain::Provider::HTTP::QuotaReset.new(window: "weekly", at: Time.utc(2026, 11, 30)))
  end

  it "is the later reset when both windows are spent, since both must refill" do
    reset = reset_of(body(session: window(0, session_reset), weekly: window(0, weekly_reset)))

    expect(reset.window).to eq("weekly")
  end

  it "names no reset when no window is spent" do
    expect(reset_of(body(session: window(40, session_reset), weekly: window(60, weekly_reset)))).to be_nil
  end

  where(:bad) do
    [
      [nil],
      [""],
      [[]],
      [{}],
      [{ "included" => "x" }],
      [{ "included" => { "session" => { "remaining_percent" => 0, "resets_at" => "soon" } } }]
    ]
  end
  with_them do
    it "names no reset for that unreadable body" do
      expect(reset_of(bad)).to be_nil
    end
  end
end
