# frozen_string_literal: true

require "rubocop"
require "rubocop/rspec/cop_helper"
require "rubocop/rspec/expect_offense"
require_relative "../../../../.rubocop/lain"

# CopHelper and ExpectOffense are included in this group alone: rubocop/rspec/support
# includes them in every group of whichever parallel worker loads this file.
RSpec.describe RuboCop::Cop::Lain::GitEnvScrub do
  include CopHelper
  include RuboCop::RSpec::ExpectOffense

  let(:config) { RuboCop::Config.new("AllCops" => { "DisplayCopNames" => false }) }
  let(:ruby_version) { 3.2 }
  let(:cop) { described_class.new(config) }

  it "flags a blanket GIT_ regexp, and says to use GitEnv" do
    offenses = expect_offense(<<~RUBY, "lib/lain/x.rb")
      ENV.keys.grep(/\\AGIT_/)
                    ^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY

    expect(offenses.map(&:message)).to all(include("GitEnv"))
  end

  it "flags a hash literal that unsets 2 or more repository-redirecting variables" do
    expect_offense(<<~RUBY)
      { "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags a single variable unset to nil" do
    expect_offense(<<~RUBY)
      { "GIT_DIR" => nil }
      ^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags an except or an ENV delete of repository-redirecting variables" do
    expect_offense(<<~RUBY)
      env.except("GIT_DIR", "GIT_INDEX_FILE")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
      ENV.delete("GIT_DIR")
      ^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags a hash that unsets any GIT_ names, not only the redirecting ones" do
    expect_offense(<<~RUBY)
      { "GIT_AUTHOR_NAME" => nil, "GIT_COMMITTER_NAME" => nil }
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
      { "GIT_PREFIX" => nil }
      ^^^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags a start_with GIT_ filter" do
    expect_offense(<<~RUBY)
      ENV.to_h.reject { _1.start_with?("GIT_") }
                        ^^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags a regexp anchored at the start before GIT_" do
    expect_offense(<<~RUBY)
      name.match?(/^GIT_/)
                  ^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags a delete of a GIT_ name on any receiver" do
    expect_offense(<<~RUBY)
      e = ENV.to_h
      e.delete("GIT_DIR")
      ^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "flags an except of a single GIT_ name" do
    expect_offense(<<~RUBY)
      env.except("GIT_DIR")
      ^^^^^^^^^^^^^^^^^^^^^ A hand-built git scrub drifts from the one list; take the env from `GitEnv` [...]
    RUBY
  end

  it "accepts a merge that sets a GIT_ name to a path" do
    expect_no_offenses(<<~RUBY)
      env.merge("GIT_DIR" => path)
    RUBY
  end

  it "accepts a hash that points git at a repository" do
    expect_no_offenses(<<~RUBY)
      { "GIT_DIR" => path }
      env.merge("GIT_DIR" => git, "GIT_COMMON_DIR" => git, "GIT_WORK_TREE" => clone)
    RUBY
  end

  it "accepts one deliberate variable, merged over the spawn env" do
    expect_no_offenses(<<~RUBY)
      GitEnv::SPAWN.merge("GIT_INDEX_FILE" => path)
      { "GIT_INDEX_FILE" => File.join(scratch, "index") }
      { "GIT_DIR" => git, "GIT_AUTHOR_NAME" => "x" }
    RUBY
  end

  it "ignores a regexp that is not the blanket GIT_ prefix" do
    expect_no_offenses(<<~RUBY)
      name.match?(/\\AGITHUB_/)
      name.match?(/GIT_/)
    RUBY
  end

  it "does not autocorrect" do
    expect(described_class.support_autocorrect?).to be(false)
  end
end
