# frozen_string_literal: true

require "stringio"

RSpec.describe Lain::Sandbox::Parking do
  let(:journal_io) { StringIO.new }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io)) }
  let(:parking) { described_class.new }
  let(:requester) { Lain::Requester.of("agent") }
  let(:answers) { [] }

  def hold(on: queue, who: requester, &block)
    parking.hold(on, requester: who, kind: "grant", subject: "host:a.example", &block || lambda { |pending|
      answers << pending
    })
  end

  it "parks one decision no one awaits, however often it is asked while it waits" do
    expect(Array.new(3) { hold }).to all(eq(:held))

    expect(queue.to_a.sole).to have_attributes(kind: "grant", requester: "agent", tool_call?: false, decided?: false)
    expect(queue.to_a.sole.call_face).to include("host:a.example")
  end

  describe "#refused?" do
    it "is true for the requester and subject a human refused, and for no other" do
      hold
      queue.to_a.sole.deny(surface: "tty", authority: :human)

      other = Lain::Requester.of("other")

      expect([parking.refused?(requester:, subject: "host:a.example"),
              parking.refused?(requester: other, subject: "host:a.example")]).to eq([true, false])
      expect(parking.refused?(requester:, subject: "host:b.example")).to be(false)
    end

    it "is false for a postponement or a yes" do
      hold
      queue.to_a.sole.approve(surface: "tty", authority: :human)

      expect(parking.refused?(requester:, subject: "host:a.example")).to be(false)
    end
  end

  describe "the park record" do
    def park_record = journal_records(journal_io, "park").sole

    it "names the subject asked, the spawn that asked and whether the host was foreign" do
      parking.hold(queue, requester:, kind: "grant", subject: "host:a.example", spawn: "blake3:child",
                          foreign: true) { |pending| answers << pending }

      expect(park_record).to include("summary" => "grant", "grant_subject" => "host:a.example",
                                     "spawn" => "blake3:child", "foreign" => true)
    end

    it "leaves the new fields out for the main chat's park of a host the human named" do
      hold

      expect(park_record).to include("grant_subject" => "host:a.example")
      expect(park_record).not_to include("spawn", "foreign")
    end

    it "reads back as a Park carrying them" do
      parking.hold(queue, requester:, kind: "grant", subject: "host:a.example", spawn: "blake3:child",
                          foreign: true) { |pending| answers << pending }
      read = Lain::Telemetry.read(park_record)

      expect(read).to have_attributes(grant_subject: "host:a.example", spawn: "blake3:child", foreign: true)
    end

    it "masks the subject as the summary is masked" do
      secret = "ghp_#{"a1B2" * 9}"
      masked = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io),
                                                 mask: ->(text, _context) { text.gsub(secret, "[masked]") })
      parking.hold(masked, requester:, kind: "grant", subject: "host:#{secret}.example") do |pending|
        answers << pending
      end

      expect(park_record.fetch("grant_subject")).to eq("host:[masked].example")
    end

    it "masks the prompt the human was shown, so no secret host is journaled" do
      secret = "ghp_#{"a1B2" * 9}"
      masked = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io),
                                                 mask: ->(text, _context) { text.gsub(secret, "[masked]") })
      parking.hold(masked, requester:, kind: "grant", subject: "host:#{secret}.example") do |pending|
        answers << pending
      end

      expect(journal_io.string).not_to include(secret)
    end

    it "keeps a long host's subject byte for byte the key the proxy names" do
      host = "#{"a" * 60}.#{"b" * 60}.#{"c" * 60}.#{"d" * 60}.example"
      parking.hold(queue, requester:, kind: "grant", subject: "host:#{host}") { |pending| answers << pending }

      expect(park_record.fetch("grant_subject")).to eq("host:#{host}")
    end
  end

  it "runs the block on the answer, and parks the subject again afterwards" do
    hold
    queue.to_a.sole.approve(surface: "tty", authority: :human)

    expect(answers.sole).to be_approved
    expect(hold).to eq(:held)
    expect(queue.to_a.size).to eq(1)
  end

  it "answers :refused to a subject the human refused, parking nothing, until it is a different requester" do
    hold
    queue.to_a.sole.deny(surface: "tty", authority: :human)

    expect(hold).to eq(:refused)
    expect(queue.to_a).to be_empty
    expect(hold(who: Lain::Requester.of("dev"))).to eq(:held)
  end

  it "asks again after a postponement or an answer that was no human's" do
    hold
    queue.to_a.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

    expect(hold).to eq(:held)
  end

  it "withdraws a parked question, which closes it as abandoned and runs the block" do
    hold
    parking.withdraw(requester:, subject: "host:a.example")

    expect([queue.to_a, answers.sole.abandoned?, answers.sole.human?]).to eq([[], true, false])
    expect(hold).to eq(:held)
  end

  it "withdraws nothing for a subject that is not parked" do
    expect { parking.withdraw(requester:, subject: "host:none") }.not_to raise_error
  end

  it "answers :refused for a subject refused under another, by name" do
    parking.refuse(requester:, subject: "host:a.example")

    expect(hold).to eq(:refused)
  end

  it "answers :nobody for a queue that cannot hold a decision" do
    expect(hold(on: nil)).to eq(:nobody)
  end

  it "frees the subject when the queue refuses the park" do
    broken = instance_double(Lain::Approval::Parked::Queue)
    allow(broken).to receive(:hold_decision).and_raise(IOError)

    expect { hold(on: broken) }.to raise_error(IOError)
    expect(hold).to eq(:held)
  end
end
