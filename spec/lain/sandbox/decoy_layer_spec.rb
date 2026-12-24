# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::DecoyLayer do
  around do |example|
    Dir.mktmpdir("decoy-layer") do |dir|
      @base = File.realpath(dir)
      @root = File.join(@base, "lease")
      FileUtils.mkdir_p(File.join(@root, "keys"))
      File.chmod(0o750, File.join(@root, "keys"))
      example.run
    end
  end

  def build(files) = described_class.build(root: @root, files:, tmp: @base)

  it "holds each decoy read-only at its path in the lease, under directories of the lease's own mode" do
    layer = build([[File.join(@root, "keys", "server.pem"), "\n\n"], [File.join(@root, ".env.local"), ""]])
    dir = layer.words.last

    expect(layer.words.first).to eq("--overlay-src")
    expect(layer.masked).to eq(["keys/server.pem", ".env.local"])
    expect(File.binread(File.join(dir, "keys", "server.pem"))).to eq("\n\n")
    expect([File.stat(File.join(dir, "keys")).mode & 0o777, File.stat(File.join(dir, ".env.local")).mode & 0o777])
      .to eq([0o750, 0o400])
  ensure
    layer&.remove
  end

  it "serves only the bytes of a decoy that has any, so an empty file the call made is never taken for one" do
    layer = build([[File.join(@root, ".env.local"), ""], [File.join(@root, "keys", "server.pem"), "\n\n"],
                   [File.join(@root, ".env.production"), "\n\n"]])

    expect(layer.served).to eq(["\n\n"])
  ensure
    layer&.remove
  end

  it "removes itself whole, a directory the lease holds read-only included" do
    File.chmod(0o550, File.join(@root, "keys"))
    layer = build([[File.join(@root, "keys", "server.pem"), ""]])
    dir = layer.words.last

    layer.remove

    expect(File.exist?(dir)).to be(false)
  ensure
    File.chmod(0o750, File.join(@root, "keys"))
  end

  it "is no layer at all for a call with no file to decoy" do
    expect([build([]).words, build([]).masked]).to eq([[], []])
  end
end
