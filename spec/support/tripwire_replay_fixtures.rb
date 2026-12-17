# frozen_string_literal: true

# Where the committed approval replay sessions live and the place they claim to have run in: the
# half of {ApprovalReplayFixtures} a replay that never builds the ladder still reads.
module TripwireReplayFixtures
  DIR = File.expand_path("../fixtures/sessions/approval_replay", __dir__)
  ROOT = "/home/user/project"
  HOME = "/home/user"

  module_function

  def place = Lain::Bench::TripwireReplay::Place.new(cwd: ROOT, root: ROOT, home: HOME)
end
