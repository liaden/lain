# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Unit::Apart do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/srv/app")) } }
  # 1 filesystem, so no example depends on what is mounted on the box it runs on.
  let(:mounts) { mountinfo }

  around do |example|
    Dir.mktmpdir("sandbox-unit", "/tmp") do |dir|
      @run = File.realpath(dir)
      example.run
    end
  end

  def mountinfo(*rows)
    lines = [[31, 2, "8:2", "/", "/"], *rows].map { |row| "#{row.join(" ")} rw - ext4 /dev/disk rw\n" }
    Lain::Sandbox::Mountinfo.new(lines.join)
  end

  describe "where a call could write them" do
    def build(root, state:, mounts: self.mounts)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                     "XDG_STATE_HOME" => state })
      Lain::Sandbox::Unit.for_chat(sensitivity:, root:, paths:, journal:, home: "/home/tester", mounts:)
    end

    def dir_of(state) = File.join(state, "lain", "grants")

    def made(*names) = FileUtils.mkdir_p(File.join(@run, *names)).first

    def expect_refused(root, state, dir: dir_of(state), landing: root, **)
      expect { build(root, state:, **) }
        .to raise_error(Lain::Error) { |error|
          expect([error.message.include?(landing), error.message.include?(dir), error.message.lines.size])
            .to eq([true, true, 1])
        }
    end

    it "are refused below the root, there yet or not, naming both" do
      app = made("app")
      expect_refused(app, File.join(app, ".state"))
      FileUtils.mkdir_p(dir_of(File.join(app, ".state")))
      expect_refused(app, File.join(app, ".state"))
    end

    it "are refused where the root is in their directory, or is it" do
      state = made("state")
      inner = FileUtils.mkdir_p(File.join(state, "lain", "grants", "app")).first
      allow(Digest::SHA256).to receive(:hexdigest).and_return("app")

      expect_refused(inner, state)
      expect_refused(FileUtils.mkdir_p(File.join(inner, "deep")).first, state)
    end

    it "are refused through a linked state home, and from a linked root" do
      app = made("app")
      state = made("app", "real")
      link = File.join(@run, "link").tap { File.symlink(state, _1) }
      expect_refused(app, link, dir: dir_of(state))
      root = File.join(@run, "approot").tap { File.symlink(app, _1) }
      expect_refused(root, state, dir: dir_of(state), landing: app)
    end

    it "are refused where they are mounted below the root under another name" do
      app = made("app")
      state = made("elsewhere")
      rows = [[61, 31, "259:1", "/w/app", app], [62, 31, "259:1", "/w/app/state", state]]

      expect_refused(app, state, mounts: mountinfo(*rows))
    end

    it "are refused where the root is mounted inside them under another name" do
      app = made("app")
      state = made("elsewhere")
      rows = [[61, 31, "259:1", "/w", state], [62, 31, "259:1", "/w/lain/grants/x", app]]

      expect_refused(app, state, mounts: mountinfo(*rows))
    end

    it "are refused below the root where what they are on is mounted there" do
      app = made("app")
      state = made("app", "state")

      expect_refused(app, state, mounts: mountinfo([61, 31, "259:9", "/", state]))
    end

    it "are refused where a link to nothing would put them below the root" do
      app = made("app")
      link = File.join(@run, "link").tap { File.symlink(File.join(app, "later"), _1) }

      expect_refused(app, link, dir: dir_of(File.join(app, "later")))
    end

    it "are refused where their directory lands nowhere, naming it" do
      app = made("app")
      allow(Lain::Landing).to receive(:eventual).and_call_original
      allow(Lain::Landing).to receive(:eventual).with(dir_of("/st"), anything)
                                                .and_raise(Lain::Landing::Dangling, "a link to nothing")

      expect { build(app, state: "/st") }.to raise_error(Lain::Error, /#{dir_of("/st")}.*a link to nothing/)
    end

    it "are refused where it cannot be told where they are" do
      app = made("app")
      loop = File.join(@run, "loop").tap { File.symlink(_1, _1) }

      expect { build(app, state: loop) }.to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
    end

    it "are refused where the root is another project's, or lies in it, or is the directory of all" do
      state = made("state")
      other = made("state", "lain", "grants", "0123456789ab")
      deep = made("state", "lain", "grants", "0123456789ab", "deep")

      [other, deep, File.dirname(other)].each do |root|
        expect { build(root, state:) }
          .to raise_error(Lain::Error) { expect(_1.message).to include(root, File.dirname(other)) }
      end
    end

    it "are refused where the project's own directory is a link below the root" do
      app = made("app")
      state = made("state")
      FileUtils.mkdir_p(dir_of(state))
      own = Lain::Paths.new(env: { "HOME" => "/home/tester" }).project_hash(app)
      File.symlink(made("app", "in"), File.join(dir_of(state), own))

      expect_refused(app, state, dir: File.join(app, "in"))
    end

    it "are judged for a unit built with any store, with no word from its builder" do
      app = made("app")
      dir = Lain::Sandbox::Unit::RuntimeDir.new(File.join(@run, "unit"))
      paths = Lain::Paths.new(env: { "HOME" => @run })
      built = lambda do |store|
        Lain::Sandbox::Unit.new(root: app, paths:, dir:, journal:, home: "/home/tester", mounts:, grants: -> { store })
      end
      inside = Lain::Sandbox::Grants.new(File.join(app, "grants", "x"))
      beside = Lain::Sandbox::Grants.new(File.join(@run, "kept", "x"))

      expect { built.call(inside) }.to raise_error(Lain::Error, /#{app}.*#{File.join(app, "grants")}/)
      expect([built.call(beside).grants, built.call(Lain::Sandbox::Grants::NONE).grants])
        .to eq([beside, Lain::Sandbox::Grants::NONE])
    end

    it "are created by neither the store nor the judging of it" do
      app = made("app")
      expect { build(app, state: File.join(app, ".state")) }.to raise_error(Lain::Error)
      build(app, state: File.join(@run, "kept"))

      expect([Dir.children(app), Dir.exist?(File.join(@run, "kept"))]).to eq([[], false])
    end

    it "are kept beside the root, and where a name only begins like it" do
      app = made("app")
      %w[state app2 ap].each do |name|
        expect(build(app, state: made(name)).grants).to be_a(Lain::Sandbox::Grants)
      end
    end
  end
end
