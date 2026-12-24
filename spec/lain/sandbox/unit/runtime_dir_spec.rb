# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Unit::RuntimeDir do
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

  def unit = @unit ||= new_unit

  def new_unit
    paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => @run,
                                   "XDG_STATE_HOME" => File.join(@run, "state") })
    Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester", mounts:)
  end

  def unit_dirs = Dir.glob(File.join(@run, "lain", "sandbox", "*"))

  it "keeps a socket-length limit on the directory beside a bounded one" do
    long = File.join("/tmp", "a" * 80, "sandbox", "x")

    expect { described_class.new(long, bounded: true).sibling.start }
      .to raise_error(Lain::Error, /too long/)
  end

  it "makes the directories above it for its user alone" do
    old = File.umask(0o022)
    unit.start

    expect(%w[lain lain/sandbox].map { File.stat(File.join(@run, _1)).mode & 0o777 }).to eq([0o700, 0o700])
  ensure
    File.umask(old)
  end

  it "tightens a directory of its own that others could write" do
    FileUtils.mkdir_p(File.join(@run, "lain", "sandbox"))
    File.chmod(0o777, File.join(@run, "lain", "sandbox"))
    unit.start

    expect(File.stat(File.join(@run, "lain", "sandbox")).mode & 0o777).to eq(0o700)
  end

  it "refuses a directory above it that is another user's" do
    FileUtils.mkdir_p(File.join(@run, "lain"))
    allow(Process).to receive(:euid).and_return(Process.euid + 1)

    expect { unit.start }.to raise_error(Lain::Error, /#{File.join(@run, "lain")} .*not yours/)
    expect(unit_dirs).to be_empty
  end

  it "refuses a link in its place, whoever owns where it leads" do
    FileUtils.mkdir_p([File.join(@run, "lain"), File.join(@run, "elsewhere")])
    File.symlink(File.join(@run, "elsewhere"), File.join(@run, "lain", "sandbox"))

    expect { unit.start }.to raise_error(Lain::Error, /sandbox/)
    expect(Dir.children(File.join(@run, "elsewhere"))).to be_empty
  end

  it "names the path and the reason when its directory cannot be made" do
    File.write(File.join(@run, "lain"), "a file")

    expect { unit.start }.to raise_error(Lain::Error, /#{File.join(@run, "lain")}/)
  end

  it "keeps the runtime dir in lain's state dir when there is no XDG_RUNTIME_DIR" do
    paths = Lain::Paths.new(env: { "HOME" => @run })
    dir = Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: @run,
                                       mounts:).runtime_dir

    expect(File.dirname(dir)).to eq(File.join(@run, ".local/state/lain/sandbox"))
  end

  it "refuses a state dir too long for a socket beneath it" do
    paths = Lain::Paths.new(env: { "HOME" => File.join(@run, "h" * 80) })
    long = Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: @run, mounts:)

    expect { long.start }.to raise_error(Lain::Error, /too long for a socket.*XDG_RUNTIME_DIR/)
  end

  describe "the length of its runtime dir" do
    def dir(bytes, bounded:)
      base = File.join(@run, "lain", "sandbox")
      described_class.new(File.join(base, "d" * (bytes - base.bytesize - 1)), bounded:)
    end

    # 107 bytes of sun_path, less 33 for a separator and a socket's name.
    it "is 74 bytes at most in lain's state dir, where a socket's name must still fit" do
      expect { dir(74, bounded: true).start }.not_to raise_error
      expect { dir(75, bounded: true).start }.to raise_error(Lain::Error, /75 bytes, and at most 74 fit/)
    end

    it "is the human's own choice under XDG_RUNTIME_DIR" do
      run = FileUtils.mkdir_p(File.join(@run, "r" * 80)).first
      paths = Lain::Paths.new(env: { "HOME" => "/home/tester", "XDG_RUNTIME_DIR" => run,
                                     "XDG_STATE_HOME" => File.join(@run, "state") })
      long = Lain::Sandbox::Unit.for_chat(sensitivity:, root: "/srv/app", paths:, journal:, home: "/home/tester",
                                          mounts:)

      expect { long.start }.not_to raise_error
    end
  end
end
