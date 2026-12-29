# frozen_string_literal: true

RSpec.describe Lain::TransitionTable do
  subject(:table) do
    described_class.declare(initial: :pending) do
      state(:pending) { event :start, transitions_to: :in_flight }
      state(:in_flight) { event :finish, transitions_to: :done }
      state(:done)
    end
  end

  describe "#move" do
    it "answers the next state for a legal move" do
      expect(table.move(:pending, :start)).to eq(:in_flight)
    end

    it "raises IllegalMove naming the subject, the state, the event and where it was read" do
      expect { table.move(:done, :start, subject: "issue 3", at: "blake3:ab12") }
        .to raise_error(described_class::IllegalMove) { |error|
          expect([error.subject, error.state, error.event, error.to, error.at])
            .to eq(["issue 3", :done, :start, nil, "blake3:ab12"])
          expect(error.message).to include("issue 3", ":done", ":start", "blake3:ab12")
        }
    end
  end

  describe "#legal?" do
    it "tells a declared move from an undeclared one" do
      expect([table.legal?(:pending, :start), table.legal?(:done, :start)]).to eq([true, false])
    end
  end

  describe "#event_for" do
    it "finds an edge by its 2 ends" do
      expect(table.event_for(:pending, :in_flight)).to eq(:start)
    end

    it "raises IllegalMove naming both ends when no edge joins them" do
      expect { table.event_for(:done, :in_flight) }
        .to raise_error(described_class::IllegalMove) { |error|
          expect([error.state, error.event, error.to]).to eq([:done, nil, :in_flight])
          expect(error.message).to include(":done", ":in_flight")
        }
    end
  end

  describe "what a table answers about itself" do
    it "lists its initial state, its states and its edges" do
      expect([table.initial, table.states, table.edges])
        .to eq([:pending, %i[pending in_flight done], [%i[pending start in_flight], %i[in_flight finish done]]])
    end

    it "is fully frozen and shareable" do
      expect(Ractor.shareable?(table)).to be(true)
    end
  end

  describe ".declare" do
    it "refuses an event that names a state the spec never declares" do
      expect do
        described_class.declare(initial: :a) { state(:a) { event :go, transitions_to: :nowhere } }
      end.to raise_error(ArgumentError, /go.*nowhere/)
    end

    it "refuses a state declared twice rather than keeping only the 2nd block's events" do
      expect do
        described_class.declare(initial: :a) do
          state(:a) { event :go, transitions_to: :b }
          state(:b)
          state(:a) { event :back, transitions_to: :b }
        end
      end.to raise_error(ArgumentError, /:a/)
    end

    it "allows a state with no way in, whatever order the states are declared in" do
      built = described_class.declare(initial: :pending) do
        state(:abandoned)
        state(:pending)
      end

      expect([built.initial, built.states]).to eq([:pending, %i[abandoned pending]])
    end

    it "refuses an initial state the spec never declares" do
      expect { described_class.declare(initial: :nowhere) { state(:pending) } }
        .to raise_error(ArgumentError, /nowhere/)
    end

    def declaring(&) = -> { described_class.declare(initial: :a, &) }

    it "refuses the same event declared twice in one state rather than keeping one target" do
      expect(declaring do
        state(:a) do
          event :go, transitions_to: :a
          event :go, transitions_to: :b
        end
        state(:b)
      end).to raise_error(ArgumentError, /:a.*:go.*twice/)
    end

    it "refuses an event guarded by if:" do
      expect(declaring { state(:a) { event :go, transitions_to: :a, if: -> { true } } })
        .to raise_error(ArgumentError, /:a.*:go.*if/)
    end

    it "refuses an event carrying meta:" do
      expect(declaring { state(:a) { event :go, transitions_to: :a, meta: { effects: [] } } })
        .to raise_error(ArgumentError, /:a.*:go.*meta/)
    end

    it "refuses an event carrying an action block" do
      expect(declaring { state(:a) { event(:go, transitions_to: :a) { nil } } })
        .to raise_error(ArgumentError, /:a.*:go.*block/)
    end

    it "refuses an event with no transitions_to:" do
      expect(declaring { state(:a) { event :go } }).to raise_error(ArgumentError, /:a.*:go.*transitions_to/)
    end

    it "refuses an event declared outside any state" do
      expect(declaring { event :go, transitions_to: :a }).to raise_error(ArgumentError, /:go.*outside/)
    end

    it "refuses an event after a state's block has closed, rather than adding it to that state" do
      expect(declaring do
        state(:a)
        event :go, transitions_to: :a
      end).to raise_error(ArgumentError, /:go.*outside a state/)
    end

    it "refuses a state given the gem's positional meta hash" do
      expect(declaring { state(:a, { meta: {} }) }).to raise_error(ArgumentError, /:a.*meta/)
    end

    it "refuses a state given meta:" do
      expect(declaring { state(:a, meta: { colour: :red }) }).to raise_error(ArgumentError, /:a.*meta/)
    end

    it "refuses a state declared inside another state's block" do
      expect(declaring { state(:a) { state(:b) } })
        .to raise_error(ArgumentError, "state :b is declared inside state :a")
    end

    it "refuses an event option outside its allowlist" do
      expect(declaring { state(:a) { event :go, transitions_to: :a, effects: [:mark] } })
        .to raise_error(ArgumentError, /:a.*:go.*effects/)
    end

    it "refuses a misspelt event option" do
      expect(declaring { state(:a) { event :go, transition_too: :a } })
        .to raise_error(ArgumentError, /:a.*:go.*transition_too/)
    end

    it "refuses an event naming its target under both spellings" do
      expect(declaring { state(:a) { event :go, transitions_to: :a, transition_to: :a } })
        .to raise_error(ArgumentError, /:a.*:go.*transitions_to.*transition_to/)
    end

    it "refuses a declaration with no block" do
      expect { described_class.declare(initial: :a) }.to raise_error(ArgumentError, /block/)
    end

    it "refuses on_entry, naming the state" do
      expect(declaring { state(:a) { on_entry { nil } } }).to raise_error(ArgumentError, /on_entry.*:a/)
    end

    it "refuses on_exit, naming the state" do
      expect(declaring { state(:a) { on_exit { nil } } }).to raise_error(ArgumentError, /on_exit.*:a/)
    end

    %i[before_transition after_transition on_transition on_error].each do |hook|
      it "refuses #{hook}" do
        expect(declaring do
          state(:a)
          send(hook) { nil }
        end).to raise_error(ArgumentError, /#{hook}/)
      end
    end
  end

  describe "the edges a table does not hold" do
    it "raises IllegalMove from a state it never declared, and calls nothing legal there" do
      expect { table.move(:nowhere, :start) }.to raise_error(described_class::IllegalMove, /:nowhere/)
      expect(table.legal?(:nowhere, :x)).to be(false)
      expect { table.event_for(:nowhere, :done) }.to raise_error(described_class::IllegalMove)
    end

    it "answers the first declared event when 2 join the same ends" do
      built = described_class.declare(initial: :a) do
        state(:a) do
          event :first, transitions_to: :b
          event :second, transitions_to: :b
        end
        state(:b)
      end

      expect(built.event_for(:a, :b)).to eq(:first)
    end

    it "moves an event declared by a String name by its Symbol" do
      built = described_class.declare(initial: :a) { state(:a) { event "go", transitions_to: :a } }

      expect(built.move(:a, :go)).to eq(:a)
    end
  end

  describe "the gem's standalone Workflow::Specification constructor" do
    it "still reads each event's target from its declared state" do
      spec = Workflow::Specification.new do
        state(:pending) { event :start, transitions_to: :in_flight }
        state(:in_flight)
      end

      expect(spec.states.keys).to eq(%i[pending in_flight])
      expect(spec.states[:pending].events[:start].map(&:transitions_to)).to eq([:in_flight])
    end
  end
end
