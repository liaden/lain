# frozen_string_literal: true

RSpec.describe Lain::CLI::Wiring::EditorSeams do
  let(:store) { Object.new }
  let(:agent) { instance_double(Lain::Agent, timeline: instance_double(Lain::Ext::Timeline, store:)) }
  let(:feed) { instance_double(Lain::StatusFeed, bind_store: nil) }
  let(:mount) { instance_double(Lain::CLI::EpicMount, homes: :homes) }
  let(:forks) { -> { {} } }
  let(:hangups) { Object.new }
  let(:nvim) { { socket_path: "/run/nvim.sock" } }
  let(:seams) do
    described_class.new(nvim:, agent:, session: :session, epic: :epic, mount:, feed:, forks:, hangups:)
  end

  it "names what the editor is built from, under the keywords Repl#run takes" do
    expect(seams.to_h).to eq(nvim: { socket_path: "/run/nvim.sock", hangups: }, store:, session: :session,
                             epic: :epic, epic_docs: :homes, forks:)
  end

  it "builds no editor's options for a chat with no editor" do
    expect(described_class.new(nvim: nil, agent:, session: :session, epic: :epic, mount:, feed:, forks:, hangups:)
                          .to_h).to include(nvim: nil)
  end

  it "binds the run's store to the HUD feed, which is why it is read from the agent here" do
    seams.to_h

    expect(feed).to have_received(:bind_store).with(store)
  end
end
