# frozen_string_literal: true

RSpec.describe Lain::Sandbox::CallSockets do
  # What a server's listener answers to the registry: nothing about sockets, so what is tested is the registry.
  let(:listener_class) do
    Class.new do
      attr_reader :path, :shut_count

      def initialize(path, settle: -> {})
        @path = path
        @settle = settle
        @closed = false
        @shut_count = 0
      end

      def closed? = @closed

      def shut
        @closed = true
        @shut_count += 1
      end

      def settle(_ends) = [*@settle.call, path]
    end
  end
  let(:call) { a_call(call_id: "call-1") }
  let(:slot) { -> { "/run/user/1" } }
  let(:sockets) do
    described_class.new(dir: slot, grace: 1, no_call: "no call here", unplaced: "no dir (%<error>s)",
                        closing: "closing this call")
  end

  def open_for(owner = call, **) = sockets.listen(owner) { listener_class.new(_1, **) }

  def listener_for(owner = call, **)
    made = nil
    sockets.listen(owner) { made = listener_class.new(_1, **) }
    made
  end

  describe "a call's name" do
    it "is the same until the call is closed and another after, and nothing is made by asking" do
      named = sockets.path(call)

      expect(sockets.path(call)).to eq(named)
      open_for
      sockets.close(call)
      expect(sockets.path(call)).not_to eq(named)
    end

    it "sits in the directory the slot answers at each ask, with a name that fits beneath it" do
      where = "/a"
      sockets = described_class.new(dir: -> { where }, grace: 1, no_call: "", unplaced: "%<error>s", closing: "")
      first = sockets.path(call)
      where = "/b"

      expect([File.dirname(first), File.dirname(sockets.path(a_call(call_id: "call-2")))]).to eq(%w[/a /b])
      expect(File.basename(first)).to match(/\A\h{16}\z/)
    end

    it "is forgotten for a call that was asked about and never listened" do
      named = sockets.path(call)
      sockets.close(call)

      expect(sockets.path(call)).not_to eq(named)
    end

    it "is never given to a call outside any dispatch" do
      none = Lain::CallContext::NONE

      expect { sockets.path(none) }.to raise_error(Lain::Error, "no call here")
      expect { open_for(none) }.to raise_error(Lain::Error, "no call here")
    end

    { "a refusal" => -> { raise Errno::EACCES }, "a bug" => -> { raise "x" }, "nothing" => -> {} }.each do |what, dir|
      it "is refused when the dir slot answers #{what}, in the server's own words" do
        sockets = described_class.new(dir:, grace: 1, no_call: "", unplaced: "no dir (%<error>s)", closing: "")

        expect { sockets.path(call) }.to raise_error(Lain::Error, /\Ano dir \(/)
      end
    end
  end

  describe "a call's listener" do
    it "is made once for the call, and the same however often it is listened for" do
      made = []
      2.times { sockets.listen(call) { |path| listener_class.new(path).tap { made << _1 } } }

      expect(made.size).to eq(1)
    end

    it "is made at the call's name, and answers its path" do
      expect(open_for).to eq(sockets.path(call))
    end

    it "is its own for each call" do
      expect([open_for, open_for(a_call(call_id: "call-2"))].uniq.size).to eq(2)
    end

    it "is not kept when making it raised, so the next listen makes it again" do
      expect { sockets.listen(call) { raise Lain::Error, "unbound" } }.to raise_error(Lain::Error, "unbound")
      expect(open_for).to eq(sockets.path(call))
    end

    it "is refused a new socket while a close of the call has begun and not ended, in the server's own words" do
      gate = Thread::Queue.new
      listener_for(settle: -> { gate.pop })
      ended = false
      Sync do |task|
        task.async do
          sockets.close(call)
          ended = true
        end.stop
      end

      expect(ended).to be(false)
      expect { open_for }.to raise_error(Lain::Error, "closing this call")
      gate << nil
      sockets.close(call)
      expect(open_for).to eq(sockets.path(call))
    end
  end

  describe "a close" do
    it "shuts the call's listener, answers what it settled, and forgets the call" do
      listener = listener_for(settle: -> { [:refused] })
      named = sockets.path(call)

      expect(sockets.close(call)).to eq([:refused, named])
      expect([listener.shut_count, sockets.path(call)]).to match([1, satisfy { _1 != named }])
    end

    it "leaves another call's listener alone" do
      mine = listener_for
      other = listener_for(a_call(call_id: "call-2"))
      sockets.close(call)

      expect([mine.closed?, other.closed?]).to eq([true, false])
    end

    it "answers nothing for a call it never listened for" do
      expect(sockets.close(call)).to eq([])
    end

    it "answers what a call settled once, since a call listened for again is a new one" do
      listener_for(settle: -> { [:refused] })

      expect([sockets.close(call).size, sockets.close(call).size]).to eq([2, 0])
    end

    it "is shut when it is cancelled while a thread holds the registry's lock" do
      listener = listener_for
      lock = sockets.instance_variable_get(:@lock)
      held = Thread::Queue.new
      holder = Thread.new { lock.synchronize { (held << true) && sleep(0.1) } }
      held.pop
      Sync { |task| task.async { sockets.close(call) }.stop }

      expect(listener.closed?).to be(true)
      holder.join
    end
  end

  describe "a stop" do
    it "shuts every call's listener, settles them, forgets the names and lets a call listen again" do
      one = listener_for
      two = listener_for(a_call(call_id: "call-2"))
      named = sockets.path(call)
      sockets.stop

      expect([one.closed?, two.closed?, sockets.path(call)]).to match([true, true, satisfy { _1 != named }])
      expect(open_for).to eq(sockets.path(call))
    end
  end

  describe "the lock" do
    it "holds a call's look up, adding and forgetting" do
      listener_for
      lock = sockets.instance_variable_get(:@lock)
      waiting = [-> { sockets.close(call) }, -> { sockets.stop }, -> { open_for(a_call(call_id: "call-2")) }]
      threads = lock.synchronize do
        waiting.map { |work| Thread.new(&work) }.each { expect(_1.join(0.05)).to be_nil }
      end

      threads.each { expect(_1.join(10)).to be(_1) }
    end

    it "is free when a call is looked up" do
      sockets.close(call)

      expect(sockets.instance_variable_get(:@lock)).not_to be_locked
    end

    it "is waited for without spinning a core" do
      listener = listener_for
      lock = sockets.instance_variable_get(:@lock)
      held, release = Array.new(2) { Thread::Queue.new }
      holder = Thread.new { lock.synchronize { (held << true) && release.pop } }
      held.pop
      passes = 0
      allow(Thread).to(receive(:pass).and_wrap_original { |pass| (passes += 1) && pass.call })
      closer = Thread.new { sockets.close(call) }
      expect(closer.join(0.2)).to be_nil
      release << true
      closer.join

      expect([passes, listener.closed?]).to match([be < 20, true])
    ensure
      holder&.join
    end
  end
end
