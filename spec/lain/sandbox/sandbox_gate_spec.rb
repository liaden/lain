# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"

RSpec.describe SandboxGate do
  let(:missing) { instance_double(SandboxGate::Probe, supports?: false) }
  let(:host) do
    Class.new do
      attr_reader :skipped

      def skip(message) = @skipped = message
    end.new
  end

  def gate(feature = :userns, probe: missing) = described_class.require!(feature, probe:, example: host)

  describe ".require!" do
    context "when only LAIN_REQUIRE_SANDBOX is set" do
      before do
        stub_const("SandboxGate::REQUIRED", true)
        stub_const("BinaryGate::REQUIRED", false)
      end

      it "fails the example naming the missing feature" do
        expect { gate }.to raise_error(RuntimeError, /bwrap cannot make a user namespace on this host/)
      end

      it "names the overlay when that is what is missing" do
        expect { gate(:overlay) }.to raise_error(RuntimeError, /bwrap cannot make an overlay on this host/)
      end

      it "does not skip" do
        begin
          gate
        rescue RuntimeError
          nil
        end

        expect(host.skipped).to be_nil
      end
    end

    context "when only LAIN_REQUIRE_BINARIES is set" do
      before do
        stub_const("SandboxGate::REQUIRED", false)
        stub_const("BinaryGate::REQUIRED", true)
      end

      it "still fails, as the inline probes did" do
        expect { gate }.to raise_error(RuntimeError, /user namespace/)
      end
    end

    context "when neither switch is set" do
      before do
        stub_const("SandboxGate::REQUIRED", false)
        stub_const("BinaryGate::REQUIRED", false)
      end

      it "skips the example with the same reason" do
        gate

        expect(host.skipped).to eq("bwrap cannot make a user namespace on this host")
      end
    end

    it "does nothing when the box offers the feature, whatever the switch" do
      stub_const("SandboxGate::REQUIRED", true)

      expect(gate(:overlay, probe: instance_double(SandboxGate::Probe, supports?: true))).to be_nil
    end

    it "skips an optional feature even where a switch requires the sandbox" do
      stub_const("SandboxGate::REQUIRED", true)
      gate(:strace)

      expect(host.skipped).to eq("bwrap, strace or lain-fence is not installed")
    end

    context "with :confined, which asks the example's own box" do
      let(:box) { Struct.new(:confined) { alias_method :confined?, :confined } }
      let(:confining) { box.new(true) }
      let(:bare) { box.new(false) }
      let(:other_host) { host.class.new }

      it "runs the example whose box confines and skips the one whose box does not, reusing neither answer" do
        described_class.require!(:confined, probe: confining, example: host)
        described_class.require!(:confined, probe: bare, example: other_host)
        described_class.require!(:confined, probe: confining, example: host)

        expect([host.skipped, other_host.skipped]).to eq([nil, "the box cannot confine a call here"])
      end

      it "skips even where a switch requires the sandbox" do
        stub_const("SandboxGate::REQUIRED", true)
        described_class.require!(:confined, probe: bare, example: host)

        expect(host.skipped).to eq("the box cannot confine a call here")
      end
    end

    it "refuses a feature it has no name for" do
      expect { gate(:wormhole) }.to raise_error(KeyError, /wormhole/)
    end
  end

  describe SandboxGate::Probe do
    let(:ran) { [] }
    let(:answer) { ["", true] }
    let(:probe) do
      described_class.new(runner: lambda { |argv|
        ran << argv
        answer
      })
    end

    it "asks for a user namespace in the argv a sandbox builds" do
      probe.supports?(:userns)

      expect(ran.last).to eq(
        %w[/usr/bin/bwrap --unshare-user --disable-userns --unshare-net --unshare-pid --unshare-ipc --unshare-uts
           --die-with-parent --clearenv --ro-bind / / --dev /dev --proc /proc -- /usr/bin/true]
      )
    end

    it "asks for the overlay a lease mounts, over directories that exist while it asks" do
      seen = nil
      asker = described_class.new(runner: lambda { |argv|
        ran << argv
        words = argv.each_cons(6).find { |run| run.first(3) == %w[--overlay-src /usr --overlay] }
        seen = words.values_at(3, 4).map { File.directory?(_1) }
        ["", true]
      })

      asker.supports?(:overlay)

      expect(ran.last.each_cons(6)).to include(
        ["--overlay-src", "/usr", "--overlay", a_string_matching(%r{/upper\z}), a_string_matching(%r{/work\z}), "/usr"]
      )
      expect(seen).to eq([true, true])
    end

    it "leaves no overlay directory behind" do
      work = nil
      described_class.new(runner: lambda { |argv|
        work = argv[argv.index("--overlay") + 2]
        ["", true]
      }).supports?(:overlay)

      expect(File.exist?(work)).to be(false)
    end

    it "answers false when the runner reports failure" do
      expect(described_class.new(runner: ->(_) { ["Creating new namespace failed", false] }).supports?(:userns))
        .to be(false)
    end

    it "answers false when the runner cannot start bwrap" do
      expect(described_class.new(runner: ->(_) { raise Errno::ENOENT }).supports?(:overlay)).to be(false)
    end

    describe "for strace, which it answers from the files and runs nothing" do
      let(:fence) { Lain::Confine::Bwrap.fence_binary }
      let(:needed) { ["/usr/bin/bwrap", "/usr/bin/strace", fence] }

      def present_except(missing)
        allow(File).to receive(:executable?).and_call_original
        needed.each { |path| allow(File).to receive(:executable?).with(path).and_return(path != missing) }
      end

      it "answers true when bwrap, strace and the fence are all there" do
        present_except(nil)

        expect([probe.supports?(:strace), ran]).to eq([true, []])
      end

      it "answers false when any one of them is missing" do
        answers = needed.map do |path|
          present_except(path)
          described_class.new(runner: ->(_) { ["", true] }).supports?(:strace)
        end

        expect(answers).to eq([false, false, false])
      end
    end

    it "refuses a feature it cannot probe, :confined among them" do
      expect { probe.supports?(:confined) }.to raise_error(KeyError, /confined/)
    end

    it "asks once per feature" do
      2.times { probe.supports?(:userns) }

      expect(ran.size).to eq(1)
    end
  end

  describe "the part specs that need bwrap", :seam do
    let(:files) do
      %w[spec/lain/sandbox/gh_shim_spec.rb spec/lain/sandbox/git_dir_spec.rb spec/lain/sandbox/git_identity_spec.rb
         spec/lain/sandbox/run_later_binds_spec.rb spec/lain/bench/boundary_compare/planted_spec.rb]
    end
    let(:root) { File.expand_path("../../..", __dir__) }
    let(:no_userns) do
      <<~RUBY
        require "spec_helper"
        SandboxGate::PROBE.define_singleton_method(:supports?) { |_feature| false }
      RUBY
    end

    def run_children
      in_tmpdir(prefix: "sandbox-gate") do |dir|
        helper = File.join(dir, "no_userns.rb")
        File.write(helper, no_userns)
        report = File.join(dir, "report.json")
        env = { "LAIN_REQUIRE_SANDBOX" => "1", "LAIN_REQUIRE_BINARIES" => nil }
        Open3.capture2e(env, "bundle", "exec", "rspec", "--require", helper, "--format", "json", "--out", report,
                        *files, chdir: root)
        JSON.parse(File.read(report)).fetch("examples")
      end
    end

    it "fails each example that needs bwrap by name where the gate's probe answers no, and skips none" do
      examples = run_children
      failed = examples.select { _1["status"] == "failed" }
      unnamed = failed.reject { _1.dig("exception", "message").include?(SandboxGate::REASONS.fetch(:userns).text) }

      expect([examples.count { _1["status"] == "pending" }, failed.map { _1["file_path"] }.uniq.size, unnamed])
        .to eq([0, files.size, []])
    end
  end
end
