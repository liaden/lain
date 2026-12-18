# frozen_string_literal: true

# Where the committed ladder-era sessions live and the place they claim to have run in, which the
# comparisons and the tripwire replay read.
module TripwireReplayFixtures
  DIR = File.expand_path("../fixtures/sessions/approval_replay", __dir__)
  ROOT = "/home/user/project"
  HOME = "/home/user"

  module_function

  def place = Lain::Bench::TripwireReplay::Place.new(cwd: ROOT, root: ROOT, home: HOME)
end
