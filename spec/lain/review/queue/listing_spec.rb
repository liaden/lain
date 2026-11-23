# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Review::Queue::Listing, :seam do
  subject(:listing) { described_class.new(notes: StringIO.new, shell_out_factory: Lain::Shell::Out.public_method(:new)) }

  around do |example|
    Dir.mktmpdir("lain-queue-listing") do |base|
      @base = File.realpath(base)
      @repo = File.join(@base, "repo")
      @elsewhere = File.join(@base, "elsewhere")
      FileUtils.mkdir_p([File.join(@repo, "pkg"), @elsewhere])
      SeedRepo.git(@repo, "init", "-q")
      example.run
    end
  end

  describe "#top_of" do
    it "names the top of the work tree a directory belongs to" do
      expect(listing.top_of(File.join(@repo, "pkg"))).to eq(@repo)
    end

    it "names the project's own top when core.worktree points elsewhere" do
      SeedRepo.git(@repo, "config", "core.worktree", @elsewhere)

      expect([listing.top_of(@repo), listing.top_of(File.join(@repo, "pkg"))]).to eq([@repo, @repo])
    end

    it "names the project's own top when core.bare is true" do
      SeedRepo.git(@repo, "config", "core.bare", "true")

      expect(listing.top_of(@repo)).to eq(@repo)
    end
  end
end
