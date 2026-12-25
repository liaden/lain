# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::LlamaRdna::VramGate do
  subject(:gate) { described_class.new(sysfs:) }

  let(:sysfs) { Dir.mktmpdir("llama-rdna-vram") }

  after { FileUtils.remove_entry(sysfs) }

  def add_card(name, used:, total:)
    dir = File.join(sysfs, name, "device")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "mem_info_vram_used"), "#{used * 1024 * 1024}\n")
    File.write(File.join(dir, "mem_info_vram_total"), "#{total * 1024 * 1024}\n")
  end

  it "returns the used MiB on a free card" do
    add_card("card1", used: 1900, total: 24_560)

    expect(gate.check!).to eq(1900)
  end

  it "refuses a held card with the numbers" do
    add_card("card1", used: 21_000, total: 24_560)

    expect { gate.check! }.to raise_error(
      described_class::VramHeld, /21000.*4096.*24560/m
    )
  end

  it "reads the card with the largest total, not the integrated one" do
    add_card("card0", used: 300, total: 512)
    add_card("card1", used: 21_000, total: 24_560)

    expect(gate.used_mib).to eq(21_000)
  end

  it "refuses when no card exposes mem_info files" do
    FileUtils.mkdir_p(File.join(sysfs, "card0", "device"))

    expect { gate.check! }.to raise_error(described_class::NoGpu)
  end

  it "refuses when the sysfs root is absent" do
    expect { described_class.new(sysfs: File.join(sysfs, "none")).check! }
      .to raise_error(described_class::NoGpu)
  end

  it "takes the limit as a keyword" do
    add_card("card1", used: 6000, total: 24_560)

    expect(gate.check!(limit_mib: 8192)).to eq(6000)
  end

  it "passes exactly at the limit" do
    add_card("card1", used: 4096, total: 24_560)

    expect(gate.check!).to eq(4096)
  end

  it "defaults to a 4096 MiB limit" do
    expect(described_class::DEFAULT_LIMIT_MIB).to eq(4096)
  end

  def write_counter(card, name, content)
    dir = File.join(sysfs, card, "device")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, name), content)
  end

  def add_raw_card(name, used:, total:)
    write_counter(name, "mem_info_vram_used", used)
    write_counter(name, "mem_info_vram_total", total)
  end

  it "counts the held card when two cards tie on total" do
    add_card("card0", used: 100, total: 24_560)
    add_card("card1", used: 21_000, total: 24_560)

    expect { gate.check! }.to raise_error(described_class::VramHeld)
  end

  it "ties break the same way whichever card is listed first" do
    add_card("card1", used: 100, total: 24_560)
    add_card("card0", used: 21_000, total: 24_560)

    expect(gate.used_mib).to eq(21_000)
  end

  where(:label, :used, :total) do
    [
      ["a zero total", "0\n", "0\n"],
      ["used above total", "200\n", "100\n"],
      ["a negative used", "-5\n", "100\n"],
      ["a negative total", "5\n", "-100\n"]
    ]
  end
  with_them do
    it "finds no GPU reading in those counters, naming the card" do
      add_raw_card("card0", used:, total:)

      expect { gate.check! }.to raise_error(described_class::NoGpu, /card0/)
    end
  end

  where(:label, :junk) do
    [
      ["empty", ""],
      ["garbage", "abc\n"],
      ["hex", "0x10\n"],
      ["a trailing word", "123 bytes\n"],
      ["two lines", "1\n2\n"],
      ["a plus sign", "+5\n"],
      ["underscored digits", "1_000\n"]
    ]
  end
  with_them do
    it "raises NoGpu naming the path when used is that value" do
      add_raw_card("card0", used: junk, total: "#{24_560 * 1024 * 1024}\n")

      expect { gate.check! }.to raise_error(described_class::NoGpu, %r{card0/device/mem_info_vram_used})
    end
  end

  it "reads a counter with no trailing newline" do
    add_raw_card("card0", used: (10 * 1024 * 1024).to_s, total: (100 * 1024 * 1024).to_s)

    expect(gate.used_mib).to eq(10)
  end

  it "raises NoGpu for a card with only one counter instead of skipping it" do
    add_card("card0", used: 100, total: 512)
    write_counter("card1", "mem_info_vram_total", "#{24_560 * 1024 * 1024}\n")

    expect { gate.check! }.to raise_error(described_class::NoGpu, /card1/)
  end

  it "raises NoGpu for a larger card whose used counter is garbage, not the smaller card" do
    add_card("card0", used: 100, total: 512)
    add_raw_card("card1", used: "junk", total: "#{24_560 * 1024 * 1024}\n")

    expect { gate.check! }.to raise_error(described_class::NoGpu, /card1/)
  end

  it "skips a card with neither counter" do
    FileUtils.mkdir_p(File.join(sysfs, "card0", "device"))
    add_card("card1", used: 1900, total: 24_560)

    expect(gate.check!).to eq(1900)
  end

  it "raises NoGpu for an unreadable counter (mode 000)" do
    skip "root reads mode 000 files" if Process.uid.zero?
    add_card("card0", used: 100, total: 24_560)
    File.chmod(0o000, File.join(sysfs, "card0", "device", "mem_info_vram_used"))

    expect { gate.check! }.to raise_error(described_class::NoGpu, /card0/)
  end

  it "ignores connectors and render nodes" do
    add_card("card0-DP-1", used: 21_000, total: 24_560)
    add_card("renderD128", used: 21_000, total: 24_560)
    add_card("card1", used: 1900, total: 24_560)

    expect(gate.check!).to eq(1900)
  end

  it "follows a symlinked card directory" do
    real = Dir.mktmpdir("llama-rdna-real")
    FileUtils.mkdir_p(File.join(real, "device"))
    File.write(File.join(real, "device", "mem_info_vram_used"), "#{21_000 * 1024 * 1024}\n")
    File.write(File.join(real, "device", "mem_info_vram_total"), "#{24_560 * 1024 * 1024}\n")
    File.symlink(real, File.join(sysfs, "card1"))

    expect(gate.used_mib).to eq(21_000)
  ensure
    FileUtils.remove_entry(real)
  end

  it "refuses one byte over the limit" do
    add_raw_card("card0", used: "#{(4096 * 1024 * 1024) + 1}\n", total: "#{24_560 * 1024 * 1024}\n")

    expect { gate.check! }.to raise_error(described_class::VramHeld)
  end

  it "never prints a used figure equal to the limit when refusing" do
    add_raw_card("card0", used: "#{(4096 * 1024 * 1024) + 1}\n", total: "#{24_560 * 1024 * 1024}\n")

    expect { gate.check! }.to raise_error(described_class::VramHeld, /4097 MiB used/)
  end

  it "judges one snapshot of the counters" do
    add_card("card0", used: 100, total: 24_560)
    reads = 0
    allow(File).to receive(:read).and_wrap_original do |orig, path, *rest|
      reads += 1
      orig.call(path, *rest)
    end

    gate.check!

    expect(reads).to eq(2)
  end
end
