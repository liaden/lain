# frozen_string_literal: true

require "rubocop"
require "rubocop/rspec/cop_helper"
require "rubocop/rspec/expect_offense"
require_relative "../../../../.rubocop/lain"

# CopHelper and ExpectOffense are included in this group alone: rubocop/rspec/support
# includes them in every group of whichever parallel worker loads this file.
RSpec.describe RuboCop::Cop::Lain::DigestPrefix do
  include CopHelper
  include RuboCop::RSpec::ExpectOffense

  let(:config) { RuboCop::Config.new("AllCops" => { "DisplayCopNames" => false }) }
  let(:ruby_version) { 3.2 }
  let(:cop) { described_class.new(config) }

  it "flags the hand-rolled scheme strip on delete_prefix, and names the helper" do
    offenses = expect_offense(<<~RUBY)
      digest.delete_prefix("blake3:").start_with?(prefix)
             ^^^^^^^^^^^^^ A typed digest prefix goes through `Lain::DigestPrefix`; [...]
    RUBY

    expect(offenses.map(&:message)).to all(include("Lain::DigestPrefix"))
  end

  it "flags a start_with? on the scheme literal" do
    expect_offense(<<~RUBY)
      id.start_with?("blake3:")
         ^^^^^^^^^^^ A typed digest prefix goes through `Lain::DigestPrefix`; [...]
    RUBY
  end

  it "accepts the helper" do
    expect_no_offenses(<<~RUBY)
      Lain::DigestPrefix.bare(digest).start_with?(prefix)
    RUBY
  end

  it "accepts a scheme literal that is not stripped or matched, and other prefixes" do
    expect_no_offenses(<<~RUBY)
      DIGEST = "blake3:abc"
      name.delete_prefix("fork-")
      name.start_with?("git:")
    RUBY
  end
end
