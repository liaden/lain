# frozen_string_literal: true

RSpec.describe BwrapArgv do
  let(:argv) do
    %w[/usr/bin/bwrap --unshare-user --tmpfs /tmp --ro-bind /h/.cargo /h/.cargo --bind /w /w --setenv A b -- true]
  end

  describe ".decode" do
    it "reads every mount in argv order, past flags of other widths" do
      expect(described_class.decode(argv).map { [_1.kind, _1.dest] })
        .to eq([[:own, "/tmp"], [:readonly, "/h/.cargo"], [:writable, "/w"]])
    end

    it "refuses a flag Pinning::Words cannot place, naming it" do
      expect { described_class.decode(%w[/usr/bin/bwrap --wormhole /x]) }
        .to raise_error(Lain::Sandbox::Pinning::Unreadable, /--wormhole/)
    end

    it "does not ask the disk whether a source exists" do
      expect(described_class.decode(%w[bwrap --ro-bind /nowhere/at/all /in]).first.lost).to be(false)
    end
  end

  describe ".targets" do
    it "lists the destinations of the mounts a flag's kind made, in order" do
      expect(described_class.targets(argv, "--ro-bind", "--bind")).to eq(%w[/h/.cargo /w])
    end

    it "reads the words of a part, which hold no bwrap" do
      expect(described_class.targets(%w[--tmpfs /a --bind /b /b], "--tmpfs")).to eq(%w[/a])
    end
  end

  describe "include_bwrap_mount", aggregate_failures: false do
    it "finds a mount after a flag with 1 operand, in place" do
      expect(argv).to include_bwrap_mount("--ro-bind", "/h/.cargo", "/h/.cargo")
    end

    it "finds a mount that has only a destination" do
      expect(argv).to include_bwrap_mount("--tmpfs", "/tmp")
    end

    it "fails against an argv without the mount, naming the mounts at that destination" do
      expect { expect(argv).to include_bwrap_mount("--bind", "/h/.cargo", "/h/.cargo") }
        .to raise_error(RSpec::Expectations::ExpectationNotMetError, %r{at /h/\.cargo are: readonly /h/\.cargo})
    end

    it "matches the flag that was passed, not any flag of the same kind" do
      tried = %w[bwrap --bind-try /d /d]

      expect(tried).to include_bwrap_mount("--bind-try", "/d", "/d")
      expect(tried).not_to include_bwrap_mount("--dev-bind-try", "/d", "/d")
      expect(tried).not_to include_bwrap_mount("--bind", "/d", "/d")
    end

    it "matches a mount by its kind, so a read-only bind is not a writable one" do
      expect(argv).not_to include_bwrap_mount("--bind", "/h/.cargo", "/h/.cargo")
    end
  end
end
