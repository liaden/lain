# frozen_string_literal: true

require "pathname"

# The gates a human holds are folded once, by Lain::Epic::HeldGates, which the agenda steps as records
# arrive and the inbox reads afresh. A reader that asks `Signoff.from_journal(...).held_items` itself
# is a second fold of the same records, and 2 folds are how the phone and the inbox come to disagree.
#
# A text scan, like gate_decision_fold_discipline: every lib/ file that calls `held_items` is named here
# with its reason, and a new one fails until somebody rules on it. Whole-line comments are skipped.
module HeldGateFoldDiscipline
  HELD_ITEMS = /\.held_items\b/

  READERS = {
    "lain/epic/signoff.rb" => "defines held_items, the partition views' held digests",
    "lain/epic/signoff_desk.rb" => "the review's own rows carry the held item's evidence, its fold of the " \
                                   "whole journal, which HeldGates does not hold"
  }.freeze

  module_function

  def lib_root = Pathname(__dir__).join("..", "lib").expand_path

  def readers
    files = lib_root.glob("**/*.rb").select do |file|
      file.read.lines.grep_v(/\A\s*#/).any? { _1.match?(HELD_ITEMS) || _1.match?(/def held_items\b/) }
    end
    files.map { _1.relative_path_from(lib_root).to_s }.sort
  end
end

RSpec.describe "held gate fold discipline" do
  it "has no reader of held_items that is not named, with its reason" do
    unruled = HeldGateFoldDiscipline.readers - HeldGateFoldDiscipline::READERS.keys

    expect(unruled).to be_empty,
                       "#{unruled.join(", ")} call held_items. Which gates a human holds is " \
                       "Lain::Epic::HeldGates' answer: read it. If the file needs the Signoff view for its own " \
                       "reason, add it to HeldGateFoldDiscipline::READERS."
  end

  it "names no file that no longer reads it, so the list stays the ruling" do
    expect(HeldGateFoldDiscipline::READERS.keys - HeldGateFoldDiscipline.readers).to be_empty
  end
end
