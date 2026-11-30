# frozen_string_literal: true

require "stringio"

RSpec.describe Lain::Frontend::TTY::HangupSafe do
  let(:failure) { Errno::EIO }
  let(:tty) { true }
  let(:stream) do
    kind = failure
    on_a_tty = tty
    Class.new(StringIO) do
      attr_accessor :failing, :reached

      # A pty whose other end is closed is no terminal to isatty.
      define_method(:tty?) { on_a_tty && !failing }

      def winsize = [24, 80]

      %i[print puts write flush].each do |name|
        define_method(name) do |*args|
          self.reached = reached.to_i + 1 if failing
          raise kind if failing

          super(*args)
        end
      end
    end.new
  end
  let!(:safe) { described_class.new(stream) }

  it "passes bytes through while the terminal is there" do
    safe.print("a")
    safe.puts("b")
    safe.write("c")
    safe.flush

    expect(stream.string).to eq("ab\nc")
  end

  it "lets exactly one write reach the stream after it fails, then does nothing" do
    stream.failing = true

    5.times { safe.print("x") }
    safe.puts("y")
    safe.flush

    expect(stream.reached).to eq(1)
    expect(safe).to be_gone
  end

  it "answers what the stream would, once gone" do
    stream.failing = true
    safe.print("x")

    expect([safe.print("x"), safe.puts("x"), safe.write("ab", "c"), safe.flush]).to eq([nil, nil, 3, safe])
  end

  it "keeps answering tty? as it did before the hangup" do
    stream.failing = true
    safe.print("x")

    expect(safe.tty?).to be(true)
  end

  it "delegates winsize and raises on a message it does not know" do
    expect(safe.winsize).to eq([24, 80])
    expect { safe.fileno }.to raise_error(NoMethodError)
  end

  [Errno::EPIPE, Errno::ENXIO, Errno::EBADF].each do |kind|
    context "with #{kind}" do
      let(:failure) { kind }

      it "counts as a hangup on a terminal" do
        stream.failing = true

        expect { safe.print("x") }.not_to raise_error
        expect(safe).to be_gone
      end

      context "with a pipe for output" do
        let(:tty) { false }

        it "surfaces, as it does for a plain stream" do
          stream.failing = true

          expect { safe.print("x") }.to raise_error(kind)
          expect(safe).not_to be_gone
        end
      end
    end
  end

  context "with EIO on a stream that is not a terminal" do
    let(:tty) { false }

    it "surfaces, since a disk's EIO is not a hangup" do
      stream.failing = true

      expect { safe.print("x") }.to raise_error(Errno::EIO)
      expect(safe).not_to be_gone
    end
  end

  context "with ENOSPC" do
    let(:failure) { Errno::ENOSPC }

    it "always surfaces" do
      stream.failing = true

      expect { safe.print("x") }.to raise_error(Errno::ENOSPC)
      expect(safe).not_to be_gone
    end
  end

  it "lets many threads write while one finds it gone, and none raises" do
    stream.failing = true
    errors = Queue.new
    threads = Array.new(8) do
      Thread.new do
        20.times { safe.print("x") }
      rescue StandardError => e
        errors << e
      end
    end
    threads.each(&:join)

    expect(errors).to be_empty
    expect(safe).to be_gone
  end

  describe "under the writers that draw on its own thread" do
    it "lets an indicator drawn at the hangup stop without raising" do
      indicator = Lain::Frontend::TTY::Indicator.new(output: safe, theme: Lain::Frontend::Theme.new(pastel: Pastel.new),
                                                     interval: 0.01, tty: true)
      indicator.start("working")
      wait_until(timeout: 5, reason: "the indicator drew") { stream.string.include?("working") }
      stream.failing = true

      expect { indicator.stop }.not_to raise_error
    end
  end
end
