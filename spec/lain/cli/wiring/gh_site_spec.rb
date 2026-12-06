# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::CLI::Wiring::GhSite do
  around do |example|
    Dir.mktmpdir("lain-gh-site") do |dir|
      @base = File.realpath(dir)
      example.run
    end
  end

  let(:root) { File.join(@base, "app") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@base, "home"), "XDG_CONFIG_HOME" => File.join(@base, "cfg") }) }
  let(:site) { described_class.new(root:, paths:, notes: StringIO.new) }
  let(:found) do
    lambda do |name, path:, root:|
      @looked << [name, path, root]
      "/host/bin/#{name}"
    end
  end
  let(:env) { { "PATH" => "#{File.join(root, "bin")}:/host/bin", "GH_HOST" => nil } }
  let(:notes) { StringIO.new }

  before do
    FileUtils.mkdir_p(root)
    @looked = []
  end

  it "holds the one account, which is none when no config names one" do
    expect(site.account).to be(site.account)
    expect(site.account).to be_a(Lain::Forge::Gh::Account::None)
  end

  def built_site(**options)
    described_class.new(root:, paths:, notes:, env:, locate: found, **options)
  end

  it "hands the runner builder the account, the root and the gh and setpriv found outside the root" do
    built = []
    builder = ->(**options) { Object.new.tap { built << [options, _1] } }

    gh = with_env("LAIN_GH_ACCOUNT" => "octo") { built_site(runner: builder).sandbox_gh.fetch(:sandbox_gh) }

    expect(built.sole.first).to include(cwd: root, binary: "/host/bin/gh",
                                        guard: %w[/host/bin/setpriv --pdeathsig KILL])
    expect(@looked.map(&:first)).to eq(%w[gh setpriv])
    expect(@looked.map { _1[2] }.uniq).to eq([root])
    expect(gh).to include(gh_account: "octo")
    expect(gh.fetch(:gh_runner)).to equal(built.sole.last)
  end

  it "builds a Forge::Gh::Runner by default, run in the root" do
    with_env("LAIN_GH_ACCOUNT" => "octo") do
      gh = built_site.sandbox_gh.fetch(:sandbox_gh)

      expect(gh.fetch(:gh_runner)).to be_a(Lain::Forge::Gh::Runner).and(have_attributes(cwd: root))
      expect(gh.fetch(:gh_account)).to eq("octo")
    end
  end

  it "gives the sandbox no gh when no account is configured" do
    expect(built_site.sandbox_gh).to eq(sandbox_gh: {})
  end

  it "gives the sandbox no gh when gh is found only inside the checkout" do
    site = described_class.new(root:, paths:, notes:, env:, locate: ->(*, **) {})

    expect(with_env("LAIN_GH_ACCOUNT" => "octo") { site.sandbox_gh }).to eq(sandbox_gh: {})
  end

  it "gives the sandbox no gh for a host other than github.com, and says why" do
    site = described_class.new(root:, paths:, notes:, env: env.merge("GH_HOST" => "ghe.example"), locate: found)

    expect(with_env("LAIN_GH_ACCOUNT" => "octo") { site.sandbox_gh }).to eq(sandbox_gh: {})
    expect(notes.string).to include("github.com", "ghe.example")
  end

  it "takes github.com named outright" do
    site = described_class.new(root:, paths:, notes:, env: env.merge("GH_HOST" => "github.com"), locate: found)

    expect(with_env("LAIN_GH_ACCOUNT" => "octo") { site.sandbox_gh }.fetch(:sandbox_gh)).to include(gh_account: "octo")
  end
end
