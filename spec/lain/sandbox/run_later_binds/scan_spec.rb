# frozen_string_literal: true

RSpec.describe Lain::Sandbox::RunLaterBinds::Scan do
  around do |example|
    Dir.mktmpdir("scan") do |dir|
      @root = File.join(File.realpath(dir), "app")
      FileUtils.mkdir_p(@root)
      example.run
    end
  end

  let(:scan) { Lain::Sandbox::RunLaterBinds::Scan::EMPTY.with(root_id: File.stat(@root).then { [_1.dev, _1.ino] }) }

  it "is not moved while its root leads to the directory it was made in" do
    expect(scan.moved?(@root)).to be(false)
  end

  it "is moved when its root leads nowhere, or to another directory" do
    expect([scan.moved?(File.join(@root, "gone")), scan.moved?(File.dirname(@root))]).to eq([true, true])
  end

  it "is not moved when it recorded no root" do
    expect(Lain::Sandbox::RunLaterBinds::Scan::EMPTY.moved?(File.join(@root, "gone"))).to be(false)
  end
end
