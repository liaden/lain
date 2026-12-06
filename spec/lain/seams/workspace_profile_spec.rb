# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# The fence's tests pass by skipping what the kernel cannot enforce, and CI runners have older kernels than a dev
# box. So a skip proves nothing unless its own line says the kernel's Landlock ABI is below what the test needs.
module FenceSkips
  ABI_GAP = /: needs Landlock ABI (\d+), this kernel release offers (\d+)\z/

  def self.unexplained(output) = output.scan(/SKIPPED.*/).reject { above_kernel?(_1) }

  def self.above_kernel?(line)
    gap = ABI_GAP.match(line)
    !gap.nil? && gap[1].to_i > gap[2].to_i
  end
end

RSpec.describe "FenceSkips.unexplained" do
  def skip_line(needs:, offers:)
    "SKIPPED Unix socket path rules: needs Landlock ABI #{needs}, this kernel release offers #{offers}\n"
  end

  it "allows a skip needing an ABI above the one the kernel offers" do
    output = "test result: ok.\n#{skip_line(needs: 9, offers: 8)}#{skip_line(needs: 6, offers: 5)}"

    expect(FenceSkips.unexplained(output)).to be_empty
  end

  it "refuses a skip needing the ABI the kernel already offers" do
    expect(FenceSkips.unexplained(skip_line(needs: 9, offers: 9))).to eq([skip_line(needs: 9, offers: 9).chomp])
  end

  it "refuses a skip with no ABI reason" do
    line = "SKIPPED exec limits: Landlock is not an active LSM (\"lockdown,capability\")"

    expect(FenceSkips.unexplained("#{line}\n")).to eq([line])
  end
end

# A project's own tests run inside the workspace profile: a throwaway copy of what this repo's own test
# runs read, the mise ruby and cargo, the real sandbox.
RSpec.describe "A project's own tests inside the workspace profile", :seam do
  around do |example|
    # Under /tmp, not TMPDIR: the fence test binds a Unix socket beneath the lease, and SUN_LEN is 108 bytes.
    Dir.mktmpdir("w", "/tmp") do |dir|
      @lease = File.realpath(dir)
      leased.each { |entry| FileUtils.cp_r(File.join(source, entry), @lease) }
      FileUtils.mkdir_p([File.join(@lease, "tmp"), File.join(@lease, "target")])
      example.run
    end
  end

  def source = File.expand_path("../../..", __dir__)

  # Only what the 2 nested runs read: copying the whole checkout took about 15s of the 60s budget on a
  # quiet box, nearly all of it 9GB of ignored build output under apps/. A missing Gemfile, lib, spec, ext
  # or crates fails loudly; Gemfile.lock, Cargo.lock and .ruby-version are the ones that go missing
  # silently. Never add .git: a linked worktree's .git is a pointer, and the specs would drive git
  # against the original's admin dir.
  def leased = %w[Gemfile Gemfile.lock lain.gemspec .rspec .ruby-version lib spec Cargo.toml Cargo.lock ext crates]

  let(:script) { File.join(source, "bin/workspace-run") }
  let(:fence) { Lain::Confine::Bwrap.fence_binary }
  # The target dir exists before the call because the profile runs only a target/ that is already there.
  let(:env) do
    ENV.to_h.merge("TMPDIR" => File.join(@lease, "tmp"), "CARGO_TARGET_DIR" => File.join(@lease, "target"),
                   "CARGO_NET_OFFLINE" => "true", "LAIN_ENV_PASS" => "CARGO_TARGET_DIR,CARGO_NET_OFFLINE",
                   "LAIN_BOOTSNAP_CACHE" => File.join(@lease, "tmp", "cache"))
  end

  before do
    skip("bwrap or strace is not installed") unless %w[/usr/bin/bwrap /usr/bin/strace].all? { File.executable?(_1) }
    skip("lain-fence is not built at #{fence} -- run `bundle exec rake compile`") unless File.executable?(fence)
  end

  # This ruby runs both, since a script's `env ruby` could reach a mise shim on some PATH.
  def confined(*argv) = Open3.capture3(env, RbConfig.ruby, script, "--root", @lease, "--", *argv, chdir: @lease)

  def unconfined_bundle(*args)
    Open3.capture3(env.except("BUNDLE_GEMFILE", "RUBYOPT"), RbConfig.ruby, Gem.bin_path("bundler", "bundle"), *args,
                   chdir: @lease)
  end

  def examples_in(output) = output[/(\d+) examples?, /, 1].to_i

  it "passes one spec file with the example count an unconfined run reports",
     budget: 60, starvable: "a nested bundler run takes minutes on a box under memory pressure" do
    argv = %w[bundle exec rspec spec/lain/price_spec.rb]
    out, err, status = confined(*argv)
    plain, = unconfined_bundle(*argv.drop(1))

    expect([status.exitstatus, examples_in(out)]).to eq([0, examples_in(plain)]), err
    expect(examples_in(out)).to be_positive
  end

  # The one UDP test binds a datagram socket, which the profile refuses on purpose.
  it "passes the fence crate's tests, skipping only what the kernel's Landlock ABI cannot enforce",
     budget: 60, starvable: "a cargo test build takes minutes on a box under memory pressure" do
    out, err, status = confined(*%w[cargo test -p lain-fence --test fence --offline --
                                    --skip a_udp_send_to_a_loopback_listener_is_refused])

    expect(status.exitstatus).to eq(0), out + err
    expect(FenceSkips.unexplained(out + err)).to be_empty, out + err
    expect(out[/test result: ok\. (\d+) passed/, 1].to_i).to be_positive
  end
end

# A command the shell verdict abstains on runs on the string arm, where a shell decides what runs. An automatic
# allow still runs it under the workspace profile, which grants the programs the parsed stages resolved to.
RSpec.describe "A string-arm call allowed automatically, inside the workspace profile", :seam do
  around do |example|
    Dir.mktmpdir("w") do |dir|
      @root = File.realpath(dir)
      FileUtils.mkdir_p(File.join(@root, "tmp"))
      example.run
    end
  end

  let(:fence) { Lain::Confine::Bwrap.fence_binary }
  let(:journal) { RecordingChannel.new }
  # A chat reads its lineage's writes; one begun with this example writes nothing to a toolchain.
  let(:fresh) { Lain::Shell::Executable::Fresh.for_lineage([]) }
  let(:tool) do
    probe = Lain::Confine::Probe.new(fence:, journal:)
    policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: Dir.home, cwd: @root))
    masks = Lain::Confine::MaskList.new(root: @root, policy: -> { policy })
    sandbox = Lain::Confine::Sandbox.new(root: @root, home: Dir.home, masks:, probe:, fence:, journal:,
                                         workspace: true, tmpdir: File.join(@root, "tmp"), fresh:)
    exec = sandbox.wrap(Lain::Exec::Local.new, requirer: "spec")
    sandbox.prime
    resolver = Lain::Shell::Executable::Resolver.new(root: @root, fresh:)
    Lain::Tools::Bash.new(exec:, journal:, resolver:)
  end

  before do
    skip("bwrap or strace is not installed") unless %w[/usr/bin/bwrap /usr/bin/strace].all? { File.executable?(_1) }
    skip("lain-fence is not built at #{fence} -- run `bundle exec rake compile`") unless File.executable?(fence)
  end

  # The spec runs under bundler, whose env would point the call at this checkout's Gemfile.
  def worker_env(path: ENV.fetch("PATH"))
    scrubbed = %w[BUNDLE_GEMFILE RUBYOPT BUNDLER_SETUP BUNDLE_BIN_PATH RUBYLIB].to_h { [_1, nil] }
    Lain::WorkerEnv.new(cwd: @root, env: ENV.to_h.merge(scrubbed, "PATH" => path), checkout: @root)
  end

  def call(command, rung:, path: ENV.fetch("PATH"))
    ruling = Lain::Approval::Escalation::Ruling.allow(rung:, because: "allowed automatically")
    context = Lain::Middleware::WithholdAutomaticOutput::Carried.new(Lain::Session.new(worker_env: worker_env(path:)),
                                                                     barred: false)
    tool.call({ command: }, Lain::Tool::Invocation.new(tool_use_id: "tu_w", context: context.ruled(ruling),
                                                       channel: Lain::Channel::Null.instance))
  end

  it "runs a bundler command the judge allowed, and the sandbox record names the granted programs" do
    File.write(File.join(@root, "Gemfile"), "source \"https://rubygems.org\"\n")

    result = call("bundle exec ruby -e 'puts 42'", rung: Lain::Approval::Judged::NAME)

    expect(result.content).to start_with("exit status: 0").and(include("42")), result.content
    sandbox = journal.events.grep(Lain::Telemetry::Exec).sole.plan
    expect(sandbox.values_at("profile", "granted")).to match(["workspace", include(end_with("/bundle"))])
  end

  it "runs a command a rule allowed every time it is called" do
    File.write(File.join(@root, "hello.rb"), "puts :hello\n")

    results = Array.new(3) { call("ruby hello.rb", rung: Lain::Approval::Escalation::Rules::NAME) }

    expect(results.map(&:content)).to all(start_with("exit status: 0").and(include("hello")))
    expect(journal.events.grep(Lain::Telemetry::Exec).map { _1.plan["profile"] }).to eq(%w[workspace] * 3)
  end

  it "runs a rustup proxy linked in ~/.cargo/bin though a later PATH entry holds another of its name" do
    proxy = File.join(Dir.home, ".cargo/bin/rustfmt")
    linked = File.symlink?(proxy) && File.basename(File.realpath(proxy)) == "rustup"
    skip("#{proxy} is not a link to rustup") unless linked

    Dir.mktmpdir("lain-sysbin") do |sysbin|
      File.write(File.join(sysbin, "rustfmt"), "#!/bin/sh\necho shadowed\n")
      File.chmod(0o755, File.join(sysbin, "rustfmt"))
      result = call("rustfmt --version", rung: Lain::Approval::Judged::NAME,
                                         path: "#{File.dirname(proxy)}:#{sysbin}:/usr/bin:/bin")

      expect(result.content).to start_with("exit status: 0").and(include("rustfmt ")), result.content
    end
  end
end
