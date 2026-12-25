# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::Decision do
  home = "/home/h"
  root = "/work/app"

  def leaves(command, root: "/work/app", home: "/home/h")
    described_class.leaves(Lain::Shell::Parse.new.call(command), root:, home:)
  end

  def named(leaves) = leaves.map { [_1.subject.to_s, _1.scope] }

  def with_env(overrides)
    saved = ENV.to_h.slice(*overrides.keys)
    ENV.update(overrides)
    yield
  ensure
    overrides.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
  end

  # Command, the root it is read from, and every leave it needs, in order.
  [
    ["cargo build", root, []],
    ["git push origin main", root, [["danger:git push", :once]]],
    ['git push origin "$BRANCH"', root, [["danger:git push", :once]]],
    ["git push && touch /opt/x", root, [["danger:git push", :once], ["write:/opt/x", :session]]],
    ["cp out.bin /opt/tools/out.bin", root, [["write:/opt/tools/out.bin", :session]]],
    ["touch /opt/lain-1 /opt/lain-2", root, [["write:/opt/lain-1", :session], ["write:/opt/lain-2", :session]]],
    ["touch /work/app/notes.txt", "/leases/7/app", [["write:/work/app/notes.txt", :session]]],
    ["touch /work/app/notes.txt", root, []],
    ["touch /work/app2/x", root, [["write:/work/app2/x", :session]]],
    ["cat /etc/hosts", root, []],
    ["touch #{home}/.cargo/registry/index", root, []],
    ["touch #{home}/.bundle/cache/x", root, []],
    ["touch /tmp/scratch", root, []],
    ["cp build.log /dev/null", root, []],
    ["touch $HOME/x", root, []],
    ["cp x #{home}/.rustup/toolchains/stable/bin/x", root,
     [["install:#{home}/.rustup/toolchains", :session], ["write:#{home}/.rustup/toolchains/stable/bin/x", :session]]],
    ["cat #{home}/.rustup/toolchains/x", root, []],
    ["clinfo /dev/dri/renderD128", root, [["device:/dev/dri", :session]]],
    ["clinfo /dev/dri/card0 /dev/dri/renderD128", root, [["device:/dev/dri", :session]]],
    ["probe /dev/nvidia0", root, [["device:/dev/nvidia", :session]]],
    ["probe /dev/nvidiactl", root, [["device:/dev/nvidia", :session]]],
    ["probe /dev/kfd", root, [["device:/dev/kfd", :session]]],
    ["cat /dev/null /dev/drift", root, []]
  ].each do |command, from, expected|
    it "answers #{command.inspect} from #{from} with #{expected.map(&:first).join(", ").presence || "no leave"}" do
      expect(named(leaves(command, root: from))).to eq(expected)
    end
  end

  it "reads the danger once, whether or not the command's words can be placed" do
    allow(Lain::Sandbox::Danger).to receive(:of).and_call_original

    found = leaves('git push origin "$BRANCH"')

    expect(Lain::Sandbox::Danger).to have_received(:of).once
    expect(found.sole).to have_attributes(kind: :danger, scope: :once)
  end

  it "keeps a write to cargo's mutate lock inside, as the box mounts it" do
    in_tmpdir(prefix: "lain-decision-home") do |made|
      cargo = File.join(made, ".cargo")
      FileUtils.mkdir_p(cargo)
      FileUtils.touch(File.join(cargo, ".package-cache-mutate"))

      expect(leaves("touch #{cargo}/.package-cache-mutate", home: made)).to eq([])
    end
  end

  it "spells a home reached through a link as given, since a bash path resolves without landing" do
    in_tmpdir(prefix: "lain-decision-home") do |made|
      FileUtils.mkdir_p(File.join(made, "real", ".cargo", "registry"))
      File.symlink(File.join(made, "real"), linked = File.join(made, "linked"))

      expect(leaves("touch #{linked}/.cargo/registry/index", home: linked)).to eq([])
      expect(named(leaves("cp x #{linked}/.rustup/toolchains/stable/x", home: linked)).first)
        .to eq(["install:#{linked}/.rustup/toolchains", :session])
    end
  end

  it "decides the same under two TMPDIR values" do
    Dir.mktmpdir do |first|
      Dir.mktmpdir do |second|
        answers = [first, second].map { |tmp| with_env("TMPDIR" => tmp) { leaves("touch #{first}/x") } }

        expect(answers.uniq.size).to eq(1)
      end
    end
  end

  it "answers the same for the same command parsed twice" do
    expect(leaves("touch /opt/y && git push")).to eq(leaves("touch /opt/y && git push"))
  end

  it "defaults home to the process's home" do
    Dir.mktmpdir("lain-decision-home") do |made|
      answers = with_env("HOME" => made) do
        ["touch #{made}/.cargo/registry/index", "cp x #{made}/.rustup/toolchains/s/x"]
          .map { named(described_class.leaves(Lain::Shell::Parse.new.call(_1), root:)).first }
      end

      expect(answers).to eq([nil, ["install:#{made}/.rustup/toolchains", :session]])
    end
  end
end
