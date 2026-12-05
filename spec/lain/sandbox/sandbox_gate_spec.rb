# frozen_string_literal: true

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

    it "asks once per feature" do
      2.times { probe.supports?(:userns) }

      expect(ran.size).to eq(1)
    end
  end
end
