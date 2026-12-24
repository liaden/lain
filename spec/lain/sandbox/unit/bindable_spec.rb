# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Unit::Bindable do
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

  describe "a root that would show what the sandbox hides" do
    let(:home) { FileUtils.mkdir_p(File.join(@run, "users", "me")).first }

    # Only ever built: no example starts bwrap over one of these.
    def build(root, home: self.home)
      paths = Lain::Paths.new(env: { "HOME" => home, "XDG_RUNTIME_DIR" => @run })
      Lain::Sandbox::Unit.for_chat(sensitivity:, root:, paths:, journal:, home:, mounts:)
    end

    def linked(target) = File.join(@run, "link#{target.hash}").tap { File.symlink(target, _1) }

    %w[/ /home /tmp /mnt /run /root /dev /proc].each do |root|
      it "refuses #{root}, and a link to it" do
        expect { build(root) }.to raise_error(Lain::Error, /root #{Regexp.escape(root)}, /)
        expect { build(linked(root)) }.to raise_error(Lain::Error, /root #{Regexp.escape(root)}, /)
      end
    end

    it "refuses the home and what holds it, linked or not, and spelled with a slash or dots" do
      [home, File.dirname(home)].flat_map { [_1, linked(_1), "#{_1}/", "#{_1}/../#{File.basename(_1)}"] }.each do |root|
        expect { build(root) }.to raise_error(Lain::Error, /would show/)
      end
    end

    it "refuses where a linked home lands, and what holds that" do
      Dir.mktmpdir("sandbox-root", "/var/tmp") do |dir|
        real = FileUtils.mkdir_p(File.join(File.realpath(dir), "users", "me")).first
        link = linked(real)

        [real, File.dirname(real), link].each do |root|
          expect { build(root, home: link) }.to raise_error(Lain::Error, /would show/)
        end
      end
    end

    it "reads dots past a directory that is not there" do
      expect { build("/nope/../home") }.to raise_error(Lain::Error, %r{root /home,})
    end

    it "refuses where a tmpfs root lands" do
      real = FileUtils.mkdir_p(File.join(@run, "var", "roothome")).first
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [linked(real)])

      expect { build(real) }.to raise_error(Lain::Error, /would show/)
    end

    it "refuses what holds only a linked home's own name" do
      Dir.mktmpdir("sandbox-root", "/var/tmp") do |dir|
        names, real = %w[names real].map { FileUtils.mkdir_p(File.join(File.realpath(dir), _1)).first }
        link = File.join(names, "me").tap { File.symlink(real, _1) }

        expect { build(names, home: link) }.to raise_error(Lain::Error, /root #{names}, .*would show #{link},/)
      end
    end

    it "refuses what holds only a linked tmpfs root's own name" do
      names, real = %w[names real].map { FileUtils.mkdir_p(File.join(@run, _1)).first }
      link = File.join(names, "tmp").tap { File.symlink(real, _1) }
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [link])

      expect { build(names) }.to raise_error(Lain::Error, /would show #{link},/)
    end

    it "keeps the case a root is spelled in" do
      [File.join(@run, "users", "ME"), File.join(@run, "USERS")].each { |root| expect(build(root).root).to eq(root) }
    end

    it "binds a root whose name a hidden 1 only begins with" do
      expect(build(home.chop).root).to eq(home.chop)
    end

    %w[/proc/1 /proc/self /proc/sys /dev/shm /dev/shm/app /dev/pts /sys /sys/fs/cgroup].each do |root|
      it "refuses #{root}, which is the kernel's" do
        allow(Lain::Landing).to receive(:real) { |path| path }

        expect { build(root) }.to raise_error(Lain::Error, /root #{root}, /)
      end
    end

    it "refuses what is mounted below one of the kernel's" do
      rows = [[70, 31, "0:8", "/", "/dev"], [71, 70, "0:9", "/", "/dev/shm"]]

      expect { Lain::Sandbox::Unit.bindable("/dev/shm/app", "/users/me", mounts: mountinfo(*rows)) }
        .to raise_error(Lain::Error, %r{root /dev/shm/app, })
    end

    it "compares bytes where files of a home that is not ASCII are mounted elsewhere" do
      rows = [[61, 31, "8:2", "/srv/caf\u00e9/me/dev", "/data/caf\u00e9"]]
      bound = ["/srv/caf\u00e9/me", "/srv/caf\u00e9/me".b].map do |spelled|
        Lain::Sandbox::Unit.bindable("/srv/app", spelled, mounts: mountinfo(*rows))
      end

      expect(bound).to eq(%w[/srv/app /srv/app])
    end

    it "binds what only begins like one of the kernel's" do
      %w[/system /procs/app /devel/app].each { |root| expect(build(root).root).to eq(root) }
    end

    [["a root of 2 encodings", "/srv/caf\u00e9".b, "/srv/caf\u00e9/me"],
     ["a home of 2 encodings", "/srv/caf\u00e9", "/srv/caf\u00e9/me".b],
     ["bytes that are not text", "/srv/caf\xE9", "/srv/caf\xE9/me".b]].each do |what, root, spelled|
      it "compares bytes: #{what}" do
        expect { Lain::Sandbox::Unit.bindable(root, spelled, mounts:) }.to raise_error(Lain::Error, /would show/)
      end
    end

    [["a NUL in the home", "/srv/app", "/srv/a\0b"], ["a NUL in the root", "/srv/a\0b", "/home/tester"],
     ["a home that is not absolute", "/srv/app", "~nobody"], ["a root that is not absolute", "app", "/home/tester"],
     ["a root of a user", "~root", "/home/tester"], ["a home of UTF-16", "/srv/app", "/me".encode("UTF-16LE")],
     ["a root of UTF-16", "/srv/app".encode("UTF-16LE"), "/home/tester"]].each do |what, root, spelled|
      it "refuses, on 1 line, what it cannot compare: #{what}" do
        expect { Lain::Sandbox::Unit.bindable(root, spelled, mounts:) }
          .to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
      end
    end

    [["root", "/srv/a\0b", "/home/tester"], ["home", "/srv/app", "/srv/a\0b"]].each do |what, root, spelled|
      it "cannot compare a #{what} holding a NUL" do
        expect { described_class.new(root, spelled, mounts:) }
          .to raise_error(described_class::Uncompared)
      end
    end

    describe "by mount" do
      let(:rows) { [[61, 31, "259:1", "/", "/data/disk"], [210, 31, "259:1", "/me", "/users/me"]] }

      # Only the rule is asked, and no path it is asked about is on the disk: no unit is built.
      def bindable(root, *more, home: "/users/me")
        Lain::Sandbox::Unit.bindable(root, home, mounts: mountinfo(*rows, *more))
      end

      it "refuses the home under its other name, and what holds it there" do
        %w[/data/disk/me /data/disk].each do |root|
          expect { bindable(root) }.to raise_error(Lain::Error, %r{root #{root}, .*would show /users/me,})
        end
      end

      it "binds a checkout beside the home there, and one inside it" do
        %w[/data/disk/work/app /data/disk/me/dev/app /data/disk/mel].each { |root| expect(bindable(root)).to eq(root) }
      end

      it "refuses a tmpfs root, /dev and /proc under another name" do
        more = [[70, 31, "0:9", "/", "/proc"], [71, 31, "0:9", "/", "/data/proc"], [72, 31, "0:8", "/", "/dev"],
                [73, 31, "0:8", "/", "/data/dev"], [74, 31, "0:7", "/", "/run"], [75, 31, "0:7", "/", "/data/run"]]
        %w[/data/proc /data/dev /data/run].each do |root|
          expect { bindable(root, *more) }.to raise_error(Lain::Error, /root #{root}, /)
        end
      end

      it "refuses what lies under the kernel's under another name" do
        more = [[70, 31, "0:9", "/", "/proc"], [71, 31, "0:9", "/", "/data/proc"]]

        expect { bindable("/data/proc/1", *more) }.to raise_error(Lain::Error, %r{root /data/proc/1, })
      end

      it "refuses a root that holds another mount of the home" do
        expect { bindable("/data") }.to raise_error(Lain::Error, %r{root /data, .*would show /users/me,})
      end

      it "refuses a root whose filesystem holds the home, where a mount covers it there" do
        expect { bindable("/data/disk", [400, 61, "8:9", "/", "/data/disk/me"]) }
          .to raise_error(Lain::Error, %r{root /data/disk, })
      end

      it "refuses a root that holds a mount of some of the home's files, naming where" do
        expect { bindable("/srv/app", [300, 31, "259:1", "/me/keys", "/srv/app/keys"]) }
          .to raise_error(Lain::Error, %r{root /srv/app, .*would show /srv/app/keys,})
      end

      it "binds a root over a mount of its own files" do
        own = [300, 31, "259:1", "/me/dev/app/lib", "/users/me/dev/app/vendor"]
        whole = [301, 31, "259:1", "/me/dev/app", "/srv/app"]

        expect([bindable("/users/me/dev/app", own), bindable("/srv/app", whole)])
          .to eq(%w[/users/me/dev/app /srv/app])
      end

      describe "a filesystem mounted below the home and again elsewhere" do
        let(:rows) do
          [[210, 31, "259:1", "/me", "/users/me"], [300, 210, "8:9", "/s", "/users/me/keys"],
           [301, 31, "8:9", "/s", "/data/keys"], [302, 31, "8:9", "/", "/srv/disk"]]
        end

        it "is refused as a root, where it reads and above" do
          %w[/data/keys /data /srv/disk /srv/disk/s].each do |root|
            expect { bindable(root) }.to raise_error(Lain::Error, %r{root #{root}, .*would show /})
          end
        end

        it "is refused in a root of the home that another mount of it is made in" do
          expect { bindable("/users/me/dev/app", [303, 210, "8:9", "/s", "/users/me/dev/app/keys"]) }
            .to raise_error(Lain::Error, %r{would show /users/me/dev/app/keys,})
        end

        it "leaves a checkout there bound, beside it, and below it" do
          %w[/data/keys/app /srv/disk/t /users/me/keys /users/me/keys/app].each do |root|
            expect(bindable(root)).to eq(root)
          end
        end

        it "leaves one of 2 mounts of it below the home bound" do
          expect(bindable("/users/me/keys", [304, 210, "8:9", "/s", "/users/me/again"])).to eq("/users/me/keys")
        end

        it "leaves a checkout bound that holds a mount of its own" do
          expect(bindable("/users/me/dev/app", [303, 210, "0:50", "/", "/users/me/dev/app/target"]))
            .to eq("/users/me/dev/app")
        end

        it "leaves a checkout bound where what is mounted below the home is the system's" do
          more = [[303, 210, "8:2", "/", "/users/me/rootfs"], [304, 210, "8:2", "/etc/ssl", "/users/me/ssl"]]

          expect(bindable("/srv/app", *more)).to eq("/srv/app")
        end
      end

      it "refuses where a linked home lands under another name" do
        real = FileUtils.mkdir_p(File.join(@run, "real")).first
        link = linked(real)

        expect { bindable("/data/home", [300, 31, "8:2", real, "/data/home"], home: link) }
          .to raise_error(Lain::Error, %r{root /data/home, })
      end
    end

    it "asks the mounts of the box when it is given none, and refuses when they cannot be read" do
      allow(Lain::Sandbox::Mountinfo).to receive(:read).and_raise(Lain::Error, "cannot read /proc/self/mountinfo")

      expect { Lain::Sandbox::Unit.bindable("/srv/app", "/home/tester") }.to raise_error(Lain::Error, /mountinfo/)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      expect { Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester") }
        .to raise_error(Lain::Error, /mountinfo/)
    end

    it "reads the mounts once for a unit, however many calls it is asked about" do
      allow(Lain::Sandbox::Mountinfo).to receive(:read).and_return(mounts)
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run })
      made = Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester")
      2.times { [made.parts, made.masks, made.hidden] }

      expect(Lain::Sandbox::Mountinfo).to have_received(:read).once
    end

    describe "on a system with no mountinfo" do
      let(:identity) { Lain::Sandbox::Mountinfo::IDENTITY }

      it "refuses another spelling of the home, of what holds it and of the kernel's" do
        allow(File).to receive(:stat).and_call_original
        { "/firm/home" => home, "/firm/users" => File.dirname(home), "/firm/proc" => "/proc" }.each do |spelled, real|
          allow(File).to receive(:stat).with(spelled).and_return(File.stat(real))
          expect { Lain::Sandbox::Unit.bindable(spelled, home, mounts: identity) }
            .to raise_error(Lain::Error, /root #{spelled}, /)
        end
        expect { Lain::Sandbox::Unit.bindable("/firm/proc/1", home, mounts: identity) }.to raise_error(Lain::Error)
      end

      it "binds a checkout, and refuses by string as it did" do
        app = FileUtils.mkdir_p(File.join(home, "dev", "app")).first

        expect(Lain::Sandbox::Unit.bindable(app, home, mounts: identity)).to eq(app)
        expect { Lain::Sandbox::Unit.bindable(home, home, mounts: identity) }.to raise_error(Lain::Error)
      end
    end

    it "says what the root would show, and offers a project directory or the ladder" do
      expect { build(home) }
        .to raise_error(Lain::Error, /root #{home}, .*would show #{home}.*project directory.*--boundary ladder/)
    end

    it "says it on 1 line" do
      expect { build("/") }.to raise_error(Lain::Error) { expect(_1.message.lines.size).to eq(1) }
    end

    it "binds a checkout below one, and one whose name only begins like one" do
      ["/mnt/x/checkout", "/tmp/x/checkout", File.join(home, "dev", "app"), "#{home}2", "/srv/app"].each do |root|
        expect(build(root).root).to eq(root)
      end
    end

    it "starts a unit for a checkout under /mnt and under /tmp" do
      %w[/mnt/x/checkout /tmp/x/checkout].each do |root|
        started = build(root)
        started.start
        expect(File).to exist(started.runtime_dir)
        started.stop
      end
    end
  end

  describe "another mount of the home's files" do
    around { |example| Dir.mktmpdir("sandbox-masks", "/var/tmp") { |dir| (@out = File.realpath(dir)) && example.run } }

    def made(*names) = names.map { FileUtils.mkdir_p(File.join(@out, _1)).first }

    def built(*rows, root: "/srv/app")
      paths = Lain::Paths.new(env: { "HOME" => "/users/me", "XDG_RUNTIME_DIR" => @run })
      home = [210, 31, "259:1", "/me", "/users/me"]
      Lain::Sandbox::Unit.for_chat(sensitivity:, root:, paths:, journal:, home: "/users/me",
                                   mounts: mountinfo(home, *rows))
    end

    it "is emptied where the home reads there, and nothing else of that mount is" do
      disk, = made("disk/me", "disk/you")

      expect(built([61, 31, "259:1", "/", File.dirname(disk)]).masks).to eq([disk])
    end

    it "is emptied where only some of them read" do
      dev, = made("dev")

      expect(built([61, 31, "259:1", "/me/dev", dev]).masks).to eq([dev])
    end

    it "is left to the directory the sandbox already empties above it" do
      rows = %w[/mnt/disk /home/disk /tmp/disk /run/disk /root/disk /dev/disk /proc/disk /users/me/dev]
             .each_with_index.map { |point, index| [60 + index, 31, "259:1", "/me/dev", point] }

      expect(built(*rows).masks).to eq([])
    end

    it "is emptied where its name only begins like an emptied one's" do
      dev, = made("dev")
      stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [dev.chop])

      expect(built([61, 31, "259:1", "/me/dev", dev]).masks).to eq([dev])
    end

    it "is emptied once where a filesystem mounted below the home reads, whole or in part" do
      data, part, above = made("data", "part", "disk/s")
      unit = built([300, 210, "8:9", "/s", "/users/me/data"], [301, 31, "8:9", "/s", data],
                   [302, 31, "8:9", "/s/in", part], [303, 31, "8:9", "/", File.dirname(above)],
                   [304, 210, "8:9", "/s", "/users/me/again"])

      expect(unit.masks).to contain_exactly(data, part, above)
    end

    it "is emptied with every directory above it, a file among what it holds" do
      data, = made("data")
      File.write(File.join(data, "rc"), "planted")

      expect(built([300, 210, "259:1", "/me/rc", "/users/me/.netrc"], [301, 31, "259:1", "/me", data]).masks)
        .to eq([data])
    end

    it "is emptied with every directory above it, whatever its name is written in" do
      above, below = made("caf\u00e9", "caf\u00e9/in")

      expect(built([300, 31, "259:1", "/me/a", above], [301, 300, "259:1", "/me/b", below]).masks).to eq([above])
    end

    it "is named once where the home's own filesystem and a mount below the home both lead there" do
      data, = made("data")

      expect(built([300, 210, "259:1", "/me/a", "/users/me/b"], [301, 31, "259:1", "/me/a", data]).masks).to eq([data])
    end

    it "is refused where it is a file of a filesystem mounted below the home, outside /etc" do
      File.write(File.join(@out, "key"), "planted")

      expect { built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/key", File.join(@out, "key")]) }
        .to raise_error(Lain::Error, %r{#{@out}/key})
    end

    it "is refused on 1 line, whatever its name holds" do
      File.write(File.join(@out, "a\nb"), "planted")

      expect { built([300, 31, "259:1", "/me/key", "#{@out}/a\\012b"]) }
        .to raise_error(Lain::Error, /mounted at/) { expect(_1.message.lines.size).to eq(1) }
    end

    it "is refused where it is a file beside a directory that is emptied" do
      data, = made("data")
      File.write(File.join(@out, "data.rc"), "planted")

      expect { built([301, 31, "259:1", "/me/d", data], [302, 31, "259:1", "/me/rc", "#{data}.rc"]) }
        .to raise_error(Lain::Error, /#{data}\.rc/)
    end

    describe "where the system's are" do
      def stated(path, like) = allow(File).to receive(:lstat).with(path).and_return(File.lstat(like))

      before do
        allow(File).to receive(:lstat).and_call_original
        stub_const("Lain::Sandbox::Hidden::OWN", [])
      end

      %w[/proc /dev /sys /usr /bin /sbin /lib /lib64 /etc].each do |system|
        it "is left at #{system}, at what is below it but for /etc, and at what holds it" do
          [system, *("#{system}/local" unless system == "/etc")].each do |point|
            stated(point, @out)
            expect(built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", point]).masks).to eq([])
          end
        end

        it "leaves what is mounted of a filesystem that holds #{system}" do
          data, = made("data")
          rows = [[300, 210, "8:9", "/", "/users/me/d"], [301, 31, "8:9", "/v", data]]

          expect([built(*rows), built(*rows, [302, 31, "8:9", "/s", system])].map(&:masks)).to eq([[data], []])
        end

        it "empties all of a filesystem that holds #{system}, where that reads elsewhere" do
          data, = made("data")
          rows = [[300, 210, "8:9", "/", "/users/me/d"], [301, 31, "8:9", "/s", system], [302, 31, "8:9", "/", data]]

          expect(built(*rows).masks).to eq([data])
        end
      end

      it "is left at the root, and at what holds one of them" do
        stub_const("Lain::Sandbox::Unit::Bindable::SYSTEM", [File.join(@out, "a", "b")])
        above, = made("a")
        rows = [[300, 210, "8:2", "/", "/users/me/r"], [301, 210, "8:9", "/", "/users/me/x"],
                [302, 31, "8:9", "/", above]]

        expect(built(*rows).masks).to eq([])
      end

      it "is emptied where a name only begins like one of them" do
        %w[/usr2 /lib32 /etcetera].each do |point|
          stated(point, @out)
          expect(built([300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", point]).masks).to eq([point])
        end
      end

      it "is emptied at a btrfs top level mounted below the home and again, which holds the home and /usr" do
        data, = made("data")

        expect(built([300, 31, "259:1", "/@/usr", "/usr"], [301, 210, "259:1", "/", "/users/me/top"],
                     [302, 31, "259:1", "/", data]).masks).to eq([data])
      end

      it "is emptied at a directory below /etc, of its own filesystem or of the root's" do
        %w[/etc/vault /etc/ssl].each { stated(_1, @out) }

        expect(built([300, 210, "8:9", "/", "/users/me/vault"], [301, 31, "8:9", "/", "/etc/vault"],
                     [302, 210, "8:2", "/etc/ssl", "/users/me/ssl"]).masks).to contain_exactly("/etc/vault", "/etc/ssl")
      end

      it "is left at a file below /etc, as a container's hosts is" do
        file = File.join(@out, "file").tap { File.write(_1, "") }
        %w[/etc/hosts /etc/resolv.conf].each { stated(_1, file) }

        expect(built([300, 210, "8:9", "/", "/users/me/host"], [301, 31, "8:9", "/d/hosts", "/etc/hosts"],
                     [302, 31, "8:9", "/d/resolv.conf", "/etc/resolv.conf"]).masks).to eq([])
      end

      it "is refused below /etc where it cannot be told what it is" do
        allow(File).to receive(:lstat).with("/etc/vault").and_raise(Errno::EIO)

        expect { built([300, 210, "8:9", "/", "/users/me/v"], [301, 31, "8:9", "/", "/etc/vault"]) }
          .to raise_error(Lain::Error, %r{/etc/vault})
      end

      it "is emptied at /var, where the root and what is mounted there are bound below the home" do
        stated("/var", @out)
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [])

        expect(built([300, 31, "8:5", "/", "/var"], [301, 210, "8:2", "/", "/users/me/r"],
                     [302, 301, "8:5", "/", "/users/me/r/var"]).masks).to eq(["/var"])
      end

      it "is emptied there where the home's own filesystem is what is mounted" do
        stated("/usr/local/me", @out)

        expect(built([300, 31, "259:1", "/me/dev", "/usr/local/me"]).masks).to eq(["/usr/local/me"])
      end

      it "refuses a root there that holds it" do
        rows = [[300, 210, "8:9", "/", "/users/me/x"], [301, 31, "8:9", "/", "/usr/src/app/x"]]

        expect { built(*rows, root: "/usr/src/app") }.to raise_error(Lain::Error, %r{would show /usr/src/app/x,})
      end
    end

    it "compares no more paths for each mount, however many there are" do
      asked = [20, 40].map do |count|
        calls = 0
        counted = ->(real, *paths) { (calls += 1) && real.call(*paths) }
        allow(Lain::Landing).to receive(:under?).and_wrap_original(&counted)
        built(*Array.new(count) { [300 + _1, 210, "0:#{50 + _1}", "/", "/users/me/d#{_1}"] })
        calls
      end

      expect(asked.last).to be <= asked.first * 2
    end

    it "is named by the judge's list, and is shown to no call" do
      dev, = made("dev")
      unit = built([61, 31, "259:1", "/me/dev", dev])

      expect([unit.hidden.hidden.include?(dev), unit.hidden.hides?(dev), unit.hidden.hides?(@out)])
        .to eq([true, true, false])
    end

    it "leaves the checkout bound over it" do
      dev, app = made("dev", "dev/app")
      unit = built([61, 31, "259:1", "/me/dev", dev], root: app)

      expect([unit.masks, unit.root, unit.hidden.hides?(app), unit.hidden.hides?(dev)]).to eq([[dev], app, false, true])
    end

    it "is left where it is the checkout's own, or the checkout itself" do
      app, vendor = made("app", "app/vendor")
      unit = built([61, 31, "259:1", "/me/app", app], [62, 61, "259:1", "/me/app/lib", vendor], root: app)

      expect([unit.masks, unit.hidden.hides?(vendor)]).to eq([[], false])
    end

    it "is refused where it is a file, which no directory can be mounted over, naming it" do
      File.write(File.join(@out, "key"), "planted")

      expect { built([61, 31, "259:1", "/me/key", File.join(@out, "key")]) }
        .to raise_error(Lain::Error, %r{#{@out}/key}) { expect(_1.message.lines.size).to eq(1) }
    end

    it "is passed over where it is not there, or this user cannot reach it" do
      shut, = made("shut/in")
      rows = [[61, 31, "259:1", "/me/a", shut], [62, 31, "259:1", "/me/b", File.join(@out, "none")]]
      File.chmod(0o000, File.dirname(shut))

      expect(built(*rows).masks).to eq([])
    ensure
      File.chmod(0o700, File.dirname(shut))
    end

    it "is refused where it cannot be told what it is" do
      dev, = made("dev")
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(dev).and_raise(Errno::EIO)

      expect { built([61, 31, "259:1", "/me/dev", dev]) }.to raise_error(Lain::Error, /#{dev}/)
    end

    it "is refused by the rule itself, before a unit is built" do
      File.write(File.join(@out, "key"), "planted")
      rows = [[210, 31, "259:1", "/me", "/users/me"], [61, 31, "259:1", "/me/key", File.join(@out, "key")]]

      expect { Lain::Sandbox::Unit.bindable("/srv/app", "/users/me", mounts: mountinfo(*rows)) }
        .to raise_error(Lain::Error, /#{@out}/)
    end
  end
end
