# frozen_string_literal: true

require "timeout"

# The OS-signal installer that drives a Shutdown coordinator. INT/TERM/QUIT
# traps whose bodies are PUSH-ONLY -- each does exactly one `sink.signal(symbol)`,
# the single async-signal-safe pipe write Frontend::Ingress documents. The sink is
# swappable (a fresh coordinator per ask), and prior handlers are restored on
# teardown. Real signals are delivered to self, exactly as the shutdown spec's
# SIGUSR2 example does -- safe because OUR trap is installed for the delivery's
# whole duration, so the default action (which would kill the runner for
# TERM/QUIT) never runs.
RSpec.describe Lain::Frontend::Signals do
  # Records the symbols routed to it -- the coordinator's #signal duck, but with
  # no pipe behind it so an example needs no reactor.
  let(:sink) do
    Class.new do
      def initialize = @received = []
      attr_reader :received

      def signal(name) = @received << name

      # The sink's other answer: whether a stop put here would reach an ask.
      def ask_in_flight? = true
    end.new
  end

  # Save and restore the three real handlers around every example, independent of
  # the code under test, so a bug in install/uninstall can never leave the runner
  # with a broken INT/TERM/QUIT.
  around do |example|
    saved = described_class::MAP.keys.to_h { |name| [name, Signal.trap(name, "DEFAULT")] }
    example.run
  ensure
    saved.each { |name, handler| Signal.trap(name, handler) }
  end

  describe "the signal map" do
    it "maps INT/TERM/HUP/QUIT to the coordinator inputs, INT/TERM graceful and HUP/QUIT immediate" do
      expect(described_class::MAP).to eq("INT" => :sigint, "TERM" => :sigterm, "HUP" => :sigquit,
                                         "QUIT" => :sigquit)
    end
  end

  describe "delivering a real signal while installed" do
    it "routes each of INT/TERM/HUP/QUIT to the current sink as its mapped symbol" do
      signals = described_class.new(sink:).install

      %w[INT TERM HUP QUIT].each { |name| Process.kill(name, Process.pid) }
      # The VM runs deferred trap bodies at the next checkpoint; a bounded spin
      # keeps the example deterministic without a bare sleep.
      Timeout.timeout(2) { sleep(0.001) until sink.received.size == 4 }

      expect(sink.received).to contain_exactly(:sigint, :sigterm, :sigquit, :sigquit)
    ensure
      signals.uninstall
    end
  end

  describe "a map of its own" do
    it "traps the signals the given map names, sending the input it gives each" do
      signals = described_class.new(sink:, map: { "HUP" => :sigterm }).install

      Process.kill("HUP", Process.pid)
      Timeout.timeout(2) { sleep(0.001) until sink.received.size == 1 }

      expect(sink.received).to eq([:sigterm])
    ensure
      signals.uninstall
    end
  end

  describe "standing in for the sink it routes to" do
    it "forwards a signal on, so the rail routes here once and never again" do
      signals = described_class.new(sink:)

      signals.signal(:sigint)
      signals.route(sink.class.new).signal(:cancel)

      expect(sink.received).to eq([:sigint])
    end
  end

  # The rail asks this before it lifts a `/stop` off as a signal, so a line
  # typed while nothing is routed stays a line rather than vanishing.
  describe "whether a stop would reach an ask" do
    it "answers the routed sink's word, and false with nothing routed" do
      signals = described_class.new(sink:)

      routed = signals.ask_in_flight?

      expect([routed, described_class.new.ask_in_flight?, described_class::NULL.ask_in_flight?])
        .to eq([true, false, false])
    end
  end

  describe "a swappable sink (a fresh coordinator per ask)" do
    it "routes to whichever sink is currently in force" do
      other = sink.class.new
      signals = described_class.new(sink:).install

      signals.route(other)
      Process.kill("INT", Process.pid)
      Timeout.timeout(2) { sleep(0.001) until other.received.size == 1 }

      expect(other.received).to eq([:sigint])
      expect(sink.received).to be_empty
    ensure
      signals.uninstall
    end
  end

  describe "restoring prior handlers" do
    it "puts back exactly the handler that was installed before" do
      sentinel = ->(_signo) {}
      Signal.trap("INT", sentinel)

      signals = described_class.new(sink:).install
      restored = signals.uninstall

      expect(restored).to be(signals)
      # Trapping again returns the handler currently in force -- proof the
      # sentinel is back. Re-set it to the default so the assertion leaves no
      # trap behind for the around hook to reason about.
      expect(Signal.trap("INT", "DEFAULT")).to be(sentinel)
    end
  end

  describe "the block form" do
    it "installs for the block and restores afterward, even when the block raises" do
      sentinel = ->(_signo) {}
      Signal.trap("TERM", sentinel)

      expect do
        described_class.guarding(sink:) { raise "boom" }
      end.to raise_error("boom")

      expect(Signal.trap("TERM", "DEFAULT")).to be(sentinel)
    end

    it "yields the installer so the caller can swap the sink per ask" do
      described_class.guarding(sink:) do |signals|
        expect(signals).to be_a(described_class)
        signals.route(sink)
        Process.kill("QUIT", Process.pid)
        Timeout.timeout(2) { sleep(0.001) until sink.received.size == 1 }
      end

      expect(sink.received).to eq([:sigquit])
    end
  end

  # Process.kill on this process runs the trap before it returns, so a signal has arrived by the next line.
  describe "a hangup with nothing routed" do
    let(:signals) { described_class.new }
    let(:other) { sink.class.new }

    before { signals.install }
    after { signals.uninstall }

    def arrive(*names) = names.each { |name| Process.kill(name, Process.pid) }

    # Every step of the method a trap can land between.
    def each_step(method)
      steps = 0
      TracePoint.new(:line, :call, :c_call, :c_return, :return) do |point|
        yield(steps += 1) if point.path.end_with?("lain/frontend/signals.rb")
      end.enable(target_thread: Thread.current, &method)
      steps
    end

    it "is delivered once, to the next sink routed" do
      arrive("HUP")
      signals.route(described_class::NULL)
      signals.route(sink)
      signals.route(other)

      expect([sink.received, other.received]).to eq([[:sigquit], []])
    end

    it "is delivered once even to a sink whose hearing of it routes elsewhere" do
      hearer = sink
      rerouting = other
      hearer.define_singleton_method(:signal) { |name| super(name).tap { @reroute&.call } }
      hearer.instance_variable_set(:@reroute, -> { signals.route(rerouting) })
      arrive("HUP")
      signals.route(hearer)

      expect([hearer.received, rerouting.received]).to eq([[:sigquit], []])
    end

    it "is kept between asks too, once the sink has been taken away" do
      signals.route(other)
      signals.route(described_class::NULL)
      arrive("HUP")
      signals.route(sink)

      expect([sink.received, other.received]).to eq([[:sigquit], []])
    end

    it "is kept as one hangup however many arrived" do
      arrive("HUP", "HUP")
      signals.route(sink)

      expect(sink.received).to eq([:sigquit])
    end

    it "reaches the sink as the input its own map gives a hangup" do
      signals.uninstall
      mapped = described_class.new(map: { "HUP" => :sigterm }).install
      arrive("HUP")
      mapped.route(sink)

      expect(sink.received).to eq([:sigterm])
    ensure
      mapped.uninstall
    end

    it "is the only signal kept: an INT, TERM or QUIT is dropped, since a human can press it again" do
      arrive("INT", "TERM", "QUIT")
      signals.signal(:sigquit)
      signals.route(sink)

      expect(sink.received).to be_empty
    end

    it "is not kept when a sink was routed to hear it" do
      signals.route(sink)
      arrive("HUP")
      signals.route(other)

      expect([sink.received, other.received]).to eq([[:sigquit], []])
    end

    it "is delivered exactly once, at whichever step of a route it arrives" do
      heard = sink
      steps = each_step(-> { signals.route(heard) }) { nil }
      expect(steps).to be > 2

      deliveries = (1..steps).map do |at|
        signals.route(described_class::NULL)
        heard.received.clear
        each_step(-> { signals.route(heard) }) { |step| arrive("HUP") if step == at }
        signals.route(described_class::NULL)
        signals.route(other)
        [heard.received.dup, other.received.slice!(0..)].flatten
      end

      expect(deliveries).to all(eq([:sigquit]))
    end

    it "is dropped by uninstall, so no later run's sink hears it" do
      arrive("HUP")
      signals.uninstall
      signals.route(sink)

      expect(sink.received).to be_empty
    end

    it "is dropped by the end of a guarding that raised" do
      expect do
        signals.guarding do
          arrive("HUP")
          raise "boom"
        end
      end.to raise_error("boom")
      signals.route(sink)

      expect(sink.received).to be_empty
    end
  end

  describe "a listener for hangups" do
    let(:signals) { described_class.new }
    let(:heard) { [] }
    let(:listener) do
      into = heard
      Class.new { define_method(:hangup) { into << :hup } }.new
    end

    before { signals.install }
    after { signals.uninstall }

    def each_step(method)
      steps = 0
      TracePoint.new(:line, :call, :c_call, :c_return, :return) do |point|
        yield(steps += 1) if point.path.end_with?("lain/frontend/signals.rb")
      end.enable(target_thread: Thread.current, &method)
      steps
    end

    it "is told of a hangup beside the sink, which still hears it" do
      signals.route(sink)
      signals.listening(listener) { Process.kill("HUP", Process.pid) }

      expect(heard).to eq([:hup])
      expect(sink.received).to eq([:sigquit])
    end

    it "is told of no other signal" do
      signals.route(sink)
      signals.listening(listener) { Process.kill("INT", Process.pid) }

      expect(heard).to be_empty
    end

    it "is told at once of a hangup kept before it, which the next sink is still given exactly once" do
      Process.kill("HUP", Process.pid)

      signals.listening(listener) { expect(heard).to eq([:hup]) }
      signals.route(sink)

      expect(sink.received).to eq([:sigquit])
    end

    it "leaves the sink its one hearing of a hangup landing at any step of the listening" do
      steps = each_step(-> { signals.listening(listener) { nil } }) { nil }
      expect(steps).to be > 2

      deliveries = (1..steps).map do |at|
        signals.route(described_class::NULL)
        sink.received.clear
        each_step(-> { signals.listening(listener) { nil } }) { |step| Process.kill("HUP", Process.pid) if step == at }
        signals.route(sink)
        sink.received.dup
      end

      expect(deliveries).to all(eq([:sigquit]))
    end

    it "hears nothing once its block has ended, however it ended" do
      expect { signals.listening(listener) { raise "boom" } }.to raise_error("boom")
      Process.kill("HUP", Process.pid)

      expect(heard).to be_empty
    end
  end

  describe "the default sink" do
    it "drops signals silently when nothing is routed (between asks, no coordinator)" do
      signals = described_class.new.install

      expect { Process.kill("INT", Process.pid) }.not_to raise_error
      Timeout.timeout(2) { sleep(0.01) }
    ensure
      signals.uninstall
    end
  end
end
