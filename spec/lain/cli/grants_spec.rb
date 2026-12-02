# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Lain::CLI::Grants do
  around do |example|
    Dir.mktmpdir("lain-cli-grants") do |dir|
      @repo = File.realpath(dir)
      FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", @repo)
      Dir.mktmpdir("lain-cli-grants-state") do |state|
        Dir.mktmpdir("lain-cli-grants-home") do |home|
          with_env("XDG_STATE_HOME" => state, "HOME" => File.realpath(home)) do
            raise "HOME is not the made directory" unless Dir.home == File.realpath(home)

            example.run
          end
        end
      end
    end
  end

  let(:store) { Lain::Sandbox::Grants.for(root: @repo, paths: Lain::Paths.new) }

  def grant(subject, requester: Lain::Requester.main, by: "human", kind: :host)
    store.grant(kind:, subject:, requester:, by:)
  end

  # A real run, with Thor's own exit, so a refusal's status is what a shell sees.
  def run(*argv, dir: @repo)
    out = StringIO.new
    err = StringIO.new
    saved = [$stdout, $stderr]
    $stdout = out
    $stderr = err
    Dir.chdir(dir) { described_class.start(argv) }
    [0, out.string, err.string]
  rescue SystemExit => e
    [e.status, out.string, err.string]
  ensure
    $stdout, $stderr = saved
  end

  describe "list of what the config declared" do
    it "shows each declared grant with the file it came from, beside the file's own" do
      row = grant("crates.io")
      declared = [Lain::Config::Grants::Row.new(kind: :host, subject: "static.rust-lang.org", source: "user file")]
      store = Lain::Sandbox::Grants.for(root: @repo, paths: Lain::Paths.new, declared:)

      expect(described_class.listing(store).lines.map(&:chomp))
        .to eq([[row.id, "host", "crates.io", "agent", "human"].join("\t"),
                ["-", "host", "static.rust-lang.org", "everyone", "user file"].join("\t")])
    end

    it "lists a host a made user config declares, from a lain grants run" do
      Dir.mktmpdir("lain-cli-grants-config") do |config|
        with_env("XDG_CONFIG_HOME" => File.realpath(config)) do
          paths = Lain::Paths.new
          unless File.dirname(paths.user_config).start_with?(File.realpath(config))
            raise "config home is not the made directory"
          end

          FileUtils.mkdir_p(File.dirname(paths.user_config))
          File.write(paths.user_config, "grants hosts: %w[crates.io]\n")
          Lain::Project::Trust.for_user(paths:).grant!

          expect(run("list")).to eq([0, "#{["-", "host", "crates.io", "everyone", "user file"].join("\t")}\n", ""])
        end
      end
    end
  end

  describe "list" do
    it "prints a row of id, kind, subject, requester and who answered for each live grant, and none revoked" do
      kept = grant("crates.io", by: "judge")
      gone = grant("rubygems.org")
      store.revoke(gone.id)

      expect(run("list")).to eq([0, "#{[kept.id, "host", "crates.io", "agent", "judge"].join("\t")}\n", ""])
    end

    it "is what a bare lain grants prints" do
      row = grant("crates.io")

      expect(run).to eq([0, "#{[row.id, "host", "crates.io", "agent", "human"].join("\t")}\n", ""])
    end

    it "lists the project's grants from a directory below its root" do
      row = grant("crates.io")
      below = File.join(@repo, "deep", "er").tap { FileUtils.mkdir_p(_1) }

      expect(run("list", dir: below)).to match([0, a_string_starting_with(row.id), ""])
    end

    it "says so when the project holds no grant, and creates nothing" do
      expect([run("list"), Dir.exist?(store.dirs.last)]).to eq([[0, "no grants\n", ""], false])
    end

    it "names a grants file it cannot read as 1 line, with no backtrace" do
      grant("crates.io")
      File.write(File.join(store.dirs.last, "grants.ndjson"), "not json\n")

      status, out, err = run("list")

      expect([status, out, err.lines.size, err]).to match([1, "", 1, /cannot read the grants.*line 1 is damaged/])
    end
  end

  describe "revoke" do
    it "revokes the grant and every twin of it, and says what went" do
      first = grant("crates.io")
      grant("crates.io")
      grant("rubygems.org")

      expect([run("revoke", first.id), store.map(&:subject)])
        .to eq([[0, "revoked host crates.io for agent\n", ""], ["rubygems.org"]])
    end

    it "refuses an id that is not live as 1 plain line, with a failing status and no backtrace" do
      status, out, err = run("revoke", "deadbeef")

      expect([status, out, err]).to eq([1, "", "no live grant has the id \"deadbeef\"\n"])
    end

    it "refuses a second revoke of the same id" do
      row = grant("crates.io")
      run("revoke", row.id)

      expect(run("revoke", row.id)[0]).to eq(1)
    end

    it "refuses a revoke with no id" do
      expect(run("revoke")[0]).to eq(1)
    end
  end

  it "refuses an unknown switch" do
    expect(run("list", "--bogus")[0]).to eq(1)
  end

  it "reaches a live chat: a grant the chat holds is first contact again after a revoke from a terminal", :seam do
    row = grant("crates.io")
    chat = Lain::Sandbox::Grants.for(root: @repo, paths: Lain::Paths.new)
    proxy = ->(host) { chat.granted?(:host, host, requester: Lain::Requester.main) ? :passes : :first_contact }
    before = proxy.call("crates.io")

    run("revoke", row.id)

    expect([before, proxy.call("crates.io"), chat.revoked?(:host, "crates.io", Lain::Requester.main)])
      .to eq([:passes, :first_contact, true])
  end
end
