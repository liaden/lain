# frozen_string_literal: true

require "prism"
require "tmpdir"

# Shell::Out spawns with the whole parent environment unless the caller passes
# `environment:`, so a spawn that names none inherits the provider key. The scan
# cannot prove an env is scrubbed; it makes a spawn without one a named decision.
module SpawnEnvScan
  RECEIVER = /\A(@?(shell_out(_factory)?|shell|git)|Shell::Out)\z/

  # file#method => reason. A site that forwards an options splat is unknown to
  # the scan, so it is listed by name; only the scrub-* entries get an
  # environment through that splat, the lain-tmux ones pass none.
  ALLOWLIST = {
    "lain/bench/hot_paths.rb#history_repo" => "lambda-scrubs-via-system",
    "lain/cli/daemon_command.rb#uptime" => "read-only-ps",
    "lain/cli/herdr_link.rb#herdr" => "human-step",
    "lain/cli/tmux_surface.rb#run" => "lain-tmux-no-env",
    "lain/cli/up.rb#run" => "lain-tmux-no-env",
    "lain/forge/gh/runner.rb#token_reader" => "human-step",
    "lain/isolation/checkout.rb#spawned" => "scrub-splat",
    "lain/review/source/local_branch.rb#at_head?" => "scrub-from-WalkedCheckout",
    "lain/review/source/local_branch.rb#clean?" => "scrub-from-WalkedCheckout",
    "lain/sensitivity/secrets/identity.rb#asked" => "not-a-spawn-config-lookup",
    "lain/sensitivity/history_literals.rb#initialize" => "scrub-from-Checkout#spawned",
    "lain/isolation/db_index.rb#run" => "human-config"
  }.freeze

  class Visitor < Prism::Visitor
    attr_reader :sites

    def initialize(file)
      super()
      @file = file
      @sites = []
      @methods = []
    end

    def visit_def_node(node)
      @methods.push(node.name)
      super
    ensure
      @methods.pop
    end

    def visit_call_node(node)
      @sites << "#{@file}##{@methods.last || "(class body)"}" if spawn?(node) && !environment?(node)
      super
    end

    private

    def spawn?(node)
      %i[new call].include?(node.name) && RECEIVER.match?(node.receiver&.slice.to_s)
    end

    def environment?(node)
      args = node.arguments ? node.arguments.arguments : []
      args.grep(Prism::KeywordHashNode).flat_map(&:elements).any? { |opt| environment_key?(opt) }
    end

    def environment_key?(assoc)
      assoc.respond_to?(:key) && assoc.key.is_a?(Prism::SymbolNode) && assoc.key.unescaped == "environment"
    end
  end

  module_function

  def sites(root)
    Dir.glob(File.join(root, "**/*.rb")).flat_map do |path|
      visitor = Visitor.new(path.delete_prefix("#{root}/"))
      Prism.parse_file(path).value.accept(visitor)
      visitor.sites
    end.uniq
  end
end

RSpec.describe "Shell::Out spawn sites" do
  let(:lib_sites) { SpawnEnvScan.sites(Lain::LOADER.dirs.first.to_s) }

  it "passes an environment at every spawn in lib, or names the site in the allowlist" do
    expect(lib_sites - SpawnEnvScan::ALLOWLIST.keys).to be_empty
  end

  it "keeps the allowlist free of sites that now pass an environment" do
    expect(SpawnEnvScan::ALLOWLIST.keys - lib_sites).to be_empty
  end

  it "reports a planted spawn with no environment" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "planted.rb"), <<~RUBY)
        class Planted
          def run = Shell::Out.new("git", "log").run_command
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to eq(["planted.rb#run"])
    end
  end

  it "reports an env-less spawn through each widened receiver" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "widened.rb"), <<~RUBY)
        class Widened
          def a = @shell.call("git", "log")
          def b = git.new("git", "log")
          def c = @shell_out.new("git", "log")
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to eq(%w[widened.rb#a widened.rb#b widened.rb#c])
    end
  end

  it "does not report a widened receiver that passes an environment" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "clean.rb"), <<~RUBY)
        class Clean
          def run(git) = git.new("git", environment: {})
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to be_empty
    end
  end

  it "does not report a spawn that passes an environment" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "clean.rb"), <<~RUBY)
        class Clean
          def run = Shell::Out.new("git", "log", environment: {}).run_command
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to be_empty
    end
  end
end
