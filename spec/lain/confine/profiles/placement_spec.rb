# frozen_string_literal: true

RSpec.describe Lain::Confine::Profiles::Placement do
  let(:home) { File.realpath(Dir.mktmpdir("lain-placement")) }
  let(:mise) { File.join(home, ".local/share/mise/installs/ruby/4.0.6/bin") }

  after { FileUtils.rm_rf(home) }

  def stage(name, realpath: File.join(mise, name), klass: :user, **changes)
    Lain::Shell::Executable.new(name:, resolved: realpath, realpath:, chain: [], shadowed: [], anomalies: [],
                                klass:, fresh: false, run_files: [], wrappers: []).with(**changes)
  end

  def placed?(stage, **) = described_class.placed?(stage, home:, **)

  it "places a user or system program and refuses one resolved in the project or not at all" do
    planted = stage("bundle", realpath: File.join(home, "project/bin/bundle"), klass: :project)

    expect([stage("git", realpath: "/usr/bin/git", klass: :system), stage("bundle")].map { placed?(_1) })
      .to eq([true, true])
    expect([planted, Lain::Shell::Executable.unresolved("bundle")].map { placed?(_1) }).to eq([false, false])
  end

  it "refuses a program changed this lineage unless the caller says freshness does not gate" do
    changed = stage("bundle", fresh: true)

    expect([placed?(changed), placed?(changed, fresh_gates: false)]).to eq([false, true])
  end

  it "refuses a user program outside a mise install that shadows another of its name" do
    shadowing = stage("bundle", realpath: File.join(home, "bin/bundle"), shadowed: ["/usr/bin/bundle"])

    expect(placed?(shadowing)).to be(false)
  end

  it "places a mise install's program though it shadows /usr/bin's, since it is toolchain" do
    expect(placed?(stage("bundle", shadowed: ["/usr/bin/bundle"]))).to be(true)
  end

  describe "a rustup proxy, which shadows /usr/bin's program of its name" do
    let(:bin) { File.join(home, ".cargo/bin") }
    let(:elsewhere) { File.join(home, ".local/bin") }

    before { FileUtils.mkdir_p([bin, elsewhere]) }

    def proxy(name = "cargo", at: bin, **changes)
      stage(name, realpath: File.join(bin, "rustup"), resolved: File.join(at, name), shadowed: ["/usr/bin/#{name}"],
                  **changes)
    end

    it "is placed while unchanged this lineage" do
      expect(placed?(proxy)).to be(true)
    end

    it "is not placed once it changed, even where freshness does not gate the program" do
      expect(placed?(proxy(fresh: true), fresh_gates: false)).to be(false)
    end

    it "is not placed when it resolved outside ~/.cargo/bin" do
      expect(placed?(proxy(at: elsewhere))).to be(false)
    end

    it "is not placed when it is another program under a proxy's name, not a link to rustup" do
      other = stage("cargo", realpath: File.join(bin, "cargo"), resolved: File.join(bin, "cargo"),
                             shadowed: ["/usr/bin/cargo"])

      expect(placed?(other)).to be(false)
    end

    it "is not placed under a name rustup does not proxy, though it lands on rustup" do
      expect(placed?(proxy("frobnicate"))).to be(false)
    end
  end
end
