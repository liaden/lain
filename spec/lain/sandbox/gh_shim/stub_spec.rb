# frozen_string_literal: true

RSpec.describe Lain::Sandbox::GhShim::Stub do
  around do |example|
    socket_tmpdir("lain-gh-stub") do |dir|
      @dir = dir
      example.run
    end
  end

  let(:stub) { described_class.new(dir: -> { @dir }, port: 4242) }

  it "names its path without making it" do
    expect([File.dirname(stub.path), File.exist?(stub.path)]).to eq([@dir, false])
  end

  it "writes the stub for its port, executable, and keeps no placeholder" do
    stub.write

    text = File.read(stub.path)
    expect(text).to include("/dev/tcp/127.0.0.1/4242").and(satisfy { !_1.include?("__PORT__") })
    expect(File.executable?(stub.path)).to be(true)
  end

  it "writes again after the file is gone, as a unit's directory is made again" do
    stub.write
    File.delete(stub.path)

    stub.write

    expect(File.exist?(stub.path)).to be(true)
  end

  it "is not writable by anyone else" do
    stub.write

    expect(File.stat(stub.path).mode & 0o022).to eq(0)
  end
end
