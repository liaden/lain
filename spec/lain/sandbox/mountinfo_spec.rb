# frozen_string_literal: true

# Every example reads fixture text, so none depends on what is mounted on the box it runs on.
RSpec.describe Lain::Sandbox::Mountinfo do
  def line(id, parent, device, root, point, optional: " shared:1")
    "#{id} #{parent} #{device} #{root} #{point} rw,relatime#{optional} - ext4 /dev/disk rw\n"
  end

  def mounts(*rows) = described_class.new(rows.map { line(*_1) }.join)

  let(:rootfs) { [31, 2, "8:2", "/", "/"] }
  let(:disk) { [61, 31, "259:1", "/", "/mnt/disk"] }
  let(:home) { [210, 31, "259:1", "/me", "/home/me"] }
  let(:bound) { mounts(rootfs, disk, home) }

  describe "#holds?" do
    it "is true of the same directory reached through 2 mounts, and of what is above it" do
      expect([%w[/mnt/disk/me /home/me], %w[/mnt/disk /home/me], %w[/mnt/disk/me /home/me/dev]]
        .map { bound.holds?(*_1) }).to eq([true, true, true])
    end

    it "is false of what is below it, beside it, and of a name that only begins like it" do
      expect([%w[/mnt/disk/me/dev /home/me], %w[/mnt/disk/you /home/me], %w[/mnt/disk/m /home/me]]
        .map { bound.holds?(*_1) }).to eq([false, false, false])
    end

    it "is false of the same path inside another filesystem" do
      other = mounts(rootfs, home, [70, 31, "8:3", "/me", "/srv/me"])

      expect(other.holds?("/srv/me", "/home/me")).to be(false)
    end

    it "reads a bind mount of a subdirectory through the root field" do
      bind = mounts(rootfs, disk, home, [300, 31, "259:1", "/me/dev", "/srv/work"])

      expect([bind.holds?("/home/me/dev", "/srv/work/app"), bind.holds?("/srv/work", "/home/me/dev/app"),
              bind.holds?("/srv/work", "/home/me")]).to eq([true, true, false])
    end

    it "tells 2 btrfs subvolumes of 1 device apart, and sees both from the top of it" do
      btrfs = mounts([31, 1, "0:40", "/@", "/"], [32, 31, "0:40", "/@home", "/home"], [33, 31, "0:40", "/", "/srv/all"])

      expect([btrfs.holds?("/", "/home/me"), btrfs.holds?("/srv/all", "/home/me"),
              btrfs.holds?("/srv/all/@home", "/home/me"), btrfs.holds?("/srv/all/@", "/home/me")])
        .to eq([false, true, true, false])
    end

    it "takes the last mount made over 1 point" do
      over = mounts(rootfs, disk, home, [400, 210, "8:9", "/", "/home/me"])

      expect([over.holds?("/mnt/disk/me", "/home/me"), over.holds?("/mnt/disk/me", "/home/me/dev")])
        .to eq([false, false])
    end

    it "takes the later of 2 mounts of 1 parent at 1 point" do
      twice = mounts(rootfs, disk, [209, 31, "8:9", "/", "/home/me"], home)

      expect(twice.holds?("/mnt/disk/me", "/home/me")).to be(true)
    end

    it "reads past a mount that another 1, made above it, covers" do
      covered = mounts(rootfs, disk, home, [400, 31, "8:9", "/", "/home"])

      expect([covered.holds?("/mnt/disk/me", "/home/me"), covered.holds?("/home", "/home/me")]).to eq([false, true])
    end

    it "takes a mount over the root for the root" do
      stacked = mounts(rootfs, [32, 31, "8:9", "/", "/"], [33, 32, "8:9", "/me", "/srv/me"])

      expect(stacked.holds?("/srv/me", "/me")).to be(true)
    end

    it "takes the mount that is over the root for the root in whichever order the 2 are listed" do
      stacked = mounts([30, 31, "8:7", "/", "/"], [32, 31, "8:9", "/", "/"], rootfs, [33, 32, "8:9", "/me", "/srv/me"])

      expect(stacked.holds?("/srv/me", "/me")).to be(true)
    end

    it "takes no mount for 1 that a name only begins like" do
      made = mounts(rootfs, [61, 31, "259:1", "/", "/home/m"])

      expect([made.holds?("/home", "/home/me"), made.holds?("/home", "/home/m/x")]).to eq([true, false])
    end

    it "takes a root that is its own parent" do
      expect(mounts([1, 1, "0:2", "/", "/"], [2, 1, "0:2", "/a", "/b"]).holds?("/b", "/a/x")).to be(true)
    end

    it "reads dots and slashes as spelling" do
      expect(bound.holds?("/mnt//disk/./you/../me/", "/home/me/")).to be(true)
    end
  end

  describe "the escapes the kernel writes" do
    where(:escape, :name) do
      [
        ["\\040", "a b"],
        ["\\011", "a\tb"],
        ["\\012", "a\nb"],
        ["\\134", "a\\b"],
        ["\\043", "a#b"]
      ]
    end
    with_them do
      it "reads it in a root and mount point" do
        escaped = name.sub(/[ \t\n\\#]/) { escape }
        made = mounts(rootfs, [61, 31, "259:1", "/#{escaped}", "/srv/#{escaped}"], [62, 31, "259:1", "/", "/opt/d"])

        expect([made.holds?("/opt/d/#{name}", "/srv/#{name}/x"), made.holds?("/opt/d/#{name}", "/srv/ab")])
          .to eq([true, false])
      end
    end

    it "reads an escaped backslash before digits as those characters" do
      made = mounts(rootfs, [61, 31, "259:1", "/", "/srv/a\\134040"], [62, 31, "259:1", "/", "/opt/d"])

      expect(made.holds?("/opt/d", "/srv/a\\040/x")).to be(true)
    end

    it "reads names that are not text, whatever the encoding of the path asked about" do
      made = described_class.new(line(*rootfs) + line(61, 31, "259:1", "/", "/srv/caf\xE9") +
                                 line(62, 31, "259:1", "/", "/opt/d"))

      expect(["/srv/caf\xE9/x", "/srv/caf\xE9/x".b].map { made.holds?("/opt/d", _1) }).to eq([true, true])
      expect(mounts(rootfs, [61, 31, "8:9", "/", "/srv/café"]).holds?("/srv/café", "/srv/café/x".b))
        .to be(true)
    end

    it "reads a vertical tab, which the kernel does not escape, as a character of the name" do
      made = mounts(rootfs, [61, 31, "259:1", "/", "/srv/a\vb"], [62, 31, "259:1", "/", "/opt/d"])

      expect(made.holds?("/opt/d", "/srv/a\vb/x")).to be(true)
    end
  end

  describe "#shown" do
    it "names each path the files read at, the spelling asked about among them" do
      expect(bound.shown("/home/me")).to contain_exactly("/mnt/disk/me", "/home/me")
    end

    it "names the mount point of a bind of exactly them" do
      expect(mounts(rootfs, home, [300, 31, "259:1", "/me", "/srv/work"]).shown("/home/me"))
        .to contain_exactly("/home/me", "/srv/work")
    end

    it "names a path once when the same directory is mounted over itself" do
      expect(mounts(rootfs, home, [211, 210, "259:1", "/me", "/home/me"]).shown("/home/me")).to eq(["/home/me"])
    end

    it "answers in the encoding of a path from the filesystem, which a name that is not ASCII compares in" do
      made = mounts(rootfs, home, [300, 31, "259:1", "/me", "/srv/caf\u00e9"],
                    [301, 31, "259:1", "/me/dev", "/srv/\u00e9"])
      answered = made.shown("/home/me") + made.parts("/home/me")

      expect(answered.map(&:encoding)).to all(eq(Encoding.find("filesystem")))
      expect(answered.map(&:b)).to include("/srv/caf\u00e9".b, "/srv/\u00e9".b)
    end

    it "names no path that another mount covers" do
      covered = mounts(rootfs, disk, home, [400, 61, "8:9", "/", "/mnt/disk/me"])

      expect(covered.shown("/home/me")).to eq(["/home/me"])
    end

    it "names nothing in a mount that does not hold them, or in another filesystem" do
      expect(mounts(rootfs, home, [300, 31, "259:1", "/you", "/srv/you"], [301, 31, "8:9", "/", "/srv/o"])
        .shown("/home/me")).to eq(["/home/me"])
    end
  end

  describe "#parts" do
    it "names each mount of a directory below, and not of the directory itself" do
      made = mounts(rootfs, disk, home, [300, 31, "259:1", "/me/dev", "/srv/work"],
                    [301, 31, "259:1", "/me", "/srv/me"], [302, 31, "259:1", "/mel", "/srv/mel"],
                    [303, 31, "8:9", "/me/dev", "/srv/other"])

      expect(made.parts("/home/me")).to eq(["/srv/work"])
    end

    it "names no mount that another covers" do
      made = mounts(rootfs, home, [300, 31, "259:1", "/me/dev", "/srv/work"], [301, 31, "8:9", "/", "/srv"])

      expect(made.parts("/home/me")).to eq([])
    end
  end

  describe "a mount whose directory was deleted" do
    it "is named with the parts, where the kernel marks its root" do
      made = mounts(rootfs, home, [300, 31, "259:1", "/me/dev//deleted", "/srv/work"])

      expect([made.parts("/home/me"), made.shown("/home/me")]).to eq([["/srv/work"], ["/home/me"]])
    end
  end

  describe "#below" do
    it "names each mount point below a directory, whatever filesystem is there, and not its own" do
      made = mounts(rootfs, home, [300, 210, "8:9", "/", "/home/me/data"], [301, 210, "259:1", "/x", "/home/me/x"],
                    [302, 31, "8:9", "/", "/home/mel"], [303, 31, "8:9", "/", "/srv/data"])

      expect(["/home/me", "/home//me/"].map { made.below(_1) }).to all(eq(%w[/home/me/data /home/me/x]))
    end

    it "names no mount that another covers" do
      made = mounts(rootfs, home, [300, 210, "8:9", "/", "/home/me/a/data"], [301, 210, "8:7", "/", "/home/me/a"])

      expect(made.below("/home/me")).to eq(["/home/me/a"])
    end

    it "answers in the encoding of a path from the filesystem" do
      made = mounts(rootfs, home, [300, 210, "8:9", "/", "/home/me/caf\u00e9"])

      expect(made.below("/home/me").map { [_1.encoding, _1.b] })
        .to eq([[Encoding.find("filesystem"), "/home/me/caf\u00e9".b]])
    end
  end

  describe "text it cannot read" do
    it "names the line, counted from 1" do
      expect { described_class.new("#{line(*rootfs)}x\n#{line(*home)}") }
        .to raise_error(Lain::Error, /line 2 is not a mount/)
    end

    {
      "no line" => "", "a word" => "x\n", "a line cut short" => "31 2 8:2 / /",
      "a separator with no space after it" => "31 2 8:2 / / rw - ext4 d rw\n32 31 8:3 / /a rw -x\n",
      "no separator" => "31 2 8:2 / / rw ext4\n", "a last line with no end" => "31 2 8:2 / / rw - ext4 d r",
      "a backslash that begins no escape" => "31 2 8:2 / / rw - ext4 d rw\n32 31 8:3 / /a\\04 rw - ext4 d rw\n",
      "a device that is not 2 numbers" => "31 2 82 / / rw - ext4 d rw\n",
      "a mount point that is not absolute" => "31 2 8:2 / / rw - ext4 d rw\n32 31 8:3 / x rw - ext4 d rw\n",
      "no root mount" => "31 2 8:2 / /srv rw - ext4 d rw\n",
      "an escape past a byte" => "31 2 8:2 / / rw - ext4 d rw\n32 31 8:3 / /a\\777 rw - ext4 d rw\n",
      "1 id twice" => "31 2 8:2 / / rw - ext4 d rw\n31 2 8:3 / /a rw - ext4 d rw\n",
      "an empty line" => "31 2 8:2 / / rw - ext4 d rw\n\n"
    }.each do |what, text|
      it "is refused, naming the file: #{what}" do
        expect { described_class.new(text) }.to raise_error(Lain::Error, %r{/proc/self/mountinfo}) do |error|
          expect(error.message.lines.size).to eq(1)
        end
      end
    end

    where(:what, :options) do
      [
        ["a space", "rw,source=a b"],
        ["a backslash that begins no escape", "rw,dir=a\\x"],
        ["nothing", ""],
        ["a byte that is not text", "rw,dir=caf\xE9"],
        ["a carriage return", "rw,dir=a\rb"]
      ]
    end
    with_them do
      it "reads nothing past the separator, so the options of a filesystem may hold that text" do
        made = described_class.new("#{line(*rootfs)}32 31 8:3 / /a rw - ext4 /dev/d #{options}\n")

        expect(made.holds?("/a", "/a/x")).to be(true)
      end
    end

    it "takes a line with no optional field, with several, and with an empty source" do
      text = "31 2 8:2 / / rw - ext4 /dev/d rw\n32 31 8:3 / /a rw shared:1 master:2 - ext4  rw\n" \
             "33 31 0:4 net:[4026531840] /run/ns rw - nsfs nsfs rw\n"

      expect(described_class.new(text).holds?("/a", "/a/x")).to be(true)
    end
  end

  it "is frozen once it is read, and so is what it keeps" do
    kept = bound.instance_variables.map { bound.instance_variable_get(_1) }

    expect([bound, *kept]).to all(be_frozen)
  end

  it "names what is mounted below a name that is not ASCII, however it is spelled" do
    made = mounts(rootfs, [61, 31, "8:9", "/", "/srv/caf\u00e9"], [62, 61, "8:7", "/", "/srv/caf\u00e9/in"])

    expect(["/srv/caf\u00e9", "/srv/caf\u00e9".b, "/srv//caf\u00e9/"].map { made.below(_1).map(&:b) })
      .to all(eq(["/srv/caf\u00e9/in".b]))
  end

  describe ".read" do
    around { |example| Dir.mktmpdir("mountinfo") { |dir| (@file = File.join(dir, "mountinfo")) && example.run } }

    it "reads the file" do
      File.write(@file, line(*rootfs) + line(*disk) + line(*home))

      expect(described_class.read(path: @file, linux: true).holds?("/mnt/disk", "/home/me")).to be(true)
    end

    it "refuses on Linux when the file cannot be read, naming it and the reason" do
      expect { described_class.read(path: @file, linux: true) }
        .to raise_error(Lain::Error, /#{@file}.*No such file/)
    end

    it "names the file whose text it could not read" do
      File.write(@file, "x\n")

      expect { described_class.read(path: @file, linux: true) }.to raise_error(Lain::Error, /#{@file}/)
    end

    it "answers the identity of directories on a system with no such file" do
      expect(described_class.read(path: @file, linux: false)).to be(described_class::IDENTITY)
    end

    it "takes this system for what Ruby was built for" do
      expect(described_class::LINUX).to eq(RbConfig::CONFIG["host_os"].include?("linux"))
    end
  end

  describe "IDENTITY" do
    subject(:identity) { described_class::IDENTITY }

    around { |example| Dir.mktmpdir("identity") { |dir| (@dir = File.realpath(dir)) && example.run } }

    # What a bind mount is to stat: another spelling of the same device and inode.
    def same(spelled, real) = allow(File).to receive(:stat).with(spelled).and_return(File.stat(real))

    it "is true of 2 spellings of 1 directory, and of what holds it" do
      below = FileUtils.mkdir_p(File.join(@dir, "a", "b")).first
      allow(File).to receive(:stat).and_call_original
      same("/other", File.join(@dir, "a"))

      expect([identity.holds?("/other", File.join(@dir, "a")), identity.holds?("/other", below),
              identity.holds?(below, "/other"), identity.holds?(@dir, below)]).to eq([true, true, false, true])
    end

    it "is false of 2 directories, and of one that cannot be read" do
      made = %w[a b].map { FileUtils.mkdir_p(File.join(@dir, _1)).first }

      expect([identity.holds?(*made), identity.holds?(File.join(@dir, "none"), made.first),
              identity.holds?(File.join(@dir, "none"), File.join(@dir, "nope"))]).to eq([false, false, false])
    end

    it "knows no other path the same files read at" do
      expect([identity.shown(@dir), identity.parts(@dir), identity.below(@dir)]).to eq([[], [], []])
    end
  end
end
