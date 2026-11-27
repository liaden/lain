# frozen_string_literal: true

require "open3"

RSpec.describe Lain::Sandbox::Home, :seam do
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:call) { Data.define(:checkout).new(checkout: :rw) }

  before do
    absent_binary("bwrap cannot make a user namespace on this host") unless
      system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true", %i[out err] => File::NULL)
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @home = File.join(File.realpath(dir), "home")
      FileUtils.mkdir_p([checkout, File.join(@home, ".ssh"), File.join(@home, ".config", "gh")])
      File.write(File.join(@home, ".ssh", "id_ed25519"), "key\n")
      example.run
    end
  end

  def run(script, call: self.call, before: [], **)
    argv = Lain::Sandbox::Argv.for([*before, described_class.new(root: checkout)], call,
                                   term: ["/bin/sh", "-c", script], home: @home, **)
    out, err, status = Open3.capture3(*argv)
    [out, err, status.success?]
  end

  it "shows only the checkout's parent chain in the home, with ~/.ssh and ~/.config absent" do
    out, = run("ls -A #{@home}; ls -A #{@home}/dev; for p in .ssh .config; do test -e #{@home}/$p || echo no $p; done")

    expect(out.lines(chomp: true)).to eq(["dev", "app", "no .ssh", "no .config"])
  end

  it "keeps a bind under the home from a part folded before Home" do
    tools = File.join(@home, ".local", "bin").tap { FileUtils.mkdir_p(_1) }
    toolchain = Class.new do
      include Lain::Sandbox::Part

      define_method(:binds) { |_call| ["--ro-bind", tools, tools] }
    end.new

    expect(run("test -d #{tools} && echo visible", before: [toolchain]).first).to eq("visible\n")
  end

  it "lets a read-write call write the checkout" do
    run("cd #{checkout} && touch new_file")

    expect(File).to exist(File.join(checkout, "new_file"))
  end

  it "refuses a write to the checkout when the call's checkout is :ro" do
    _, err, ok = run("cd #{checkout} && touch new_file", call: call.with(checkout: :ro))

    expect([ok, err, File.exist?(File.join(checkout, "new_file"))]).to match([false, /Read-only file system/, false])
  end

  it "refuses a nested user namespace" do
    _, err, ok = run("unshare -Ur true")

    expect([ok, err]).to match([false, /No space left on device/])
  end

  it "allows a nested user namespace for the profile that keeps them" do
    expect(run("unshare -Ur true", nested_userns: true).last).to be(true)
  end
end
