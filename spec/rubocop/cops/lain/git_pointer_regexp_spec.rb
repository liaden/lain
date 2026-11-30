# frozen_string_literal: true

require "rubocop"
require "rubocop/rspec/cop_helper"
require "rubocop/rspec/expect_offense"
require_relative "../../../../.rubocop/lain"

# CopHelper and ExpectOffense are included in this group alone: rubocop/rspec/support
# includes them in every group of whichever parallel worker loads this file.
RSpec.describe RuboCop::Cop::Lain::GitPointerRegexp do
  include CopHelper
  include RuboCop::RSpec::ExpectOffense

  let(:config) { RuboCop::Config.new("AllCops" => { "DisplayCopNames" => false }) }
  let(:ruby_version) { 3.2 }
  let(:cop) { described_class.new(config) }

  it "flags a regexp literal anchored on a gitdir line, and says where the reader lives" do
    offenses = expect_offense(<<~'RUBY', "lib/x.rb")
      line =~ /\Agitdir: (.+)$/
              ^^^^^^^^^^^^^^^^^ A `.git` pointer file is read through `Isolation::GitPointer`; [...]
    RUBY

    expect(offenses.map(&:message)).to all(include("Isolation::GitPointer"))
  end

  it "flags the multiline, whitespace-tolerant spelling too" do
    expect_offense(<<~'RUBY')
      text[/\Agitdir:\s*(.+?)\s*\z/m, 1]
           ^^^^^^^^^^^^^^^^^^^^^^^^^ A `.git` pointer file is read through `Isolation::GitPointer`; [...]
    RUBY
  end

  it "ignores other regexps" do
    expect_no_offenses(<<~'RUBY')
      name.match?(/\Agit_/)
      name.match?(/gitdir/)
      name.match?(/\Agitconfig/)
    RUBY
  end
end
