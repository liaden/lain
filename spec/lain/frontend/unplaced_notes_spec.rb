# frozen_string_literal: true

RSpec.describe Lain::Frontend::UnplacedNotes do
  let(:store) { Lain::Dag::Factory.store }
  let(:timeline) { Lain::Dag::Factory.timeline(store:).commit(role: :user, content: [{ "type" => "text", "text" => "go" }]) }

  it "declines every line, has nothing pending, and lends the agent no inbox" do
    expect([described_class.take?("prefer Syncthing"), described_class.pending?(timeline), described_class.mailbox])
      .to eq([false, false, Lain::Context::Mailbox::Null])
  end
end
