# frozen_string_literal: true

RSpec.describe Lain::Approval::Held do
  let(:seatable) do
    Class.new do
      attr_reader :seatings

      def initialize = @seatings = []
      def rule(_effect, _context) = :board

      def holding(cell)
        @seatings << cell
        Struct.new(:cell) { def rule(*) = cell }.new(cell)
      end
    end.new
  end
  let(:slot) { Struct.new(:current).new(seatable) }

  it "asks the ladder in force with the agent's cell seated on it" do
    expect(described_class.new(slot, :mine).rule(:effect, nil)).to eq(:mine)
  end

  it "seats a ladder once, however often it is asked, and leaves the board's own ladder as it is" do
    held = described_class.new(slot, :mine)
    2.times { held.rule(:effect, nil) }

    expect([seatable.seatings, seatable.rule(:effect, nil)]).to eq([[:mine], :board])
  end

  it "answers a ladder that cannot be seated as it is" do
    plain = Struct.new(:current).new(Lain::Middleware::Gate::ApproveAll.new)

    expect(described_class.new(plain, :mine).call(:effect, nil)).to be(true)
  end
end
