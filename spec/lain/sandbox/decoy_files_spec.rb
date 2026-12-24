# frozen_string_literal: true

RSpec.describe Lain::Sandbox::DecoyFiles do
  around do |example|
    Dir.mktmpdir { |dir| (@dir = File.join(File.realpath(dir), "decoys")) && example.run }
  end

  let(:files) { described_class.new(dir: @dir) }

  it "holds the bytes in a read-only file" do
    path = files.path_for("decoy")

    expect([File.read(path), File.stat(path).mode & 0o777]).to eq(["decoy", 0o400])
  end

  it "names one file for the same bytes and another for other bytes" do
    first = files.path_for("a")

    expect(files.path_for("a")).to eq(first)
    expect(files.path_for("b")).not_to eq(first)
  end

  it "makes a file again where one is gone" do
    path = files.path_for("")
    File.delete(path)

    expect(File.exist?(files.path_for(""))).to be(true)
  end

  it "replaces a link planted at the digest name rather than binding what it points at" do
    target = File.join(File.dirname(@dir), "real-secret").tap { File.write(_1, "TOKEN=SECRET\n") }
    path = files.path_for("decoy")
    File.delete(path)
    File.symlink(target, path)

    again = files.path_for("decoy")

    expect([File.symlink?(again), File.read(again), File.read(target)]).to eq([false, "decoy", "TOKEN=SECRET\n"])
  end

  it "replaces a file whose bytes are not the decoy's" do
    path = files.path_for("decoy")
    File.chmod(0o600, path)
    File.write(path, "other")

    expect(File.read(files.path_for("decoy"))).to eq("decoy")
  end

  it "sweeps what is more than a day old when the directory is first used, a crash's leftovers included" do
    FileUtils.mkdir_p(@dir)
    old = File.join(@dir, "old.123.abcd").tap { File.write(_1, "x") }
    fresh = File.join(@dir, "fresh").tap { File.write(_1, "x") }
    File.utime(Time.now - (2 * 86_400), Time.now - (2 * 86_400), old)

    files.path_for("decoy")

    expect([File.exist?(old), File.exist?(fresh)]).to eq([false, true])
  end

  it "binds a file entry read-only from the file holding its bytes, and a directory as a read-only tmpfs" do
    words = files.binds([["/srv/app/.env", "decoy"], ["/srv/app/secrets", nil]])

    expect(words).to eq(["--ro-bind", files.path_for("decoy"), "/srv/app/.env",
                         "--tmpfs", "/srv/app/secrets", "--remount-ro", "/srv/app/secrets"])
  end
end
