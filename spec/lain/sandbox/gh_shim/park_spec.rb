# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

# The real queue and the real grants file; the shim's server thread calls this, and none of it waits on a human.
RSpec.describe Lain::Sandbox::GhShim::Park do
  around do |example|
    Dir.mktmpdir("lain-gh-park") do |dir|
      @base = File.realpath(dir)
      example.run
    end
  end

  let(:root) { File.join(@base, "app") }
  let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@base, "home"), "XDG_STATE_HOME" => File.join(@base, "state") }) }
  let(:grants) { Lain::Sandbox::Grants.for(root:, paths:) }
  let(:journal) { Lain::Journal.new(io: StringIO.new) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
  let(:board) { Struct.new(:approvals).new(queue) }
  let(:told) { [] }
  let(:park) { described_class.new(board: -> { board }, grants:, tell: ->(text:, **) { told << text }) }
  let(:call) { Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu", root:) }
  let(:read) do
    Lain::Sandbox::GhShim::Question.new(kind: :gh, subject: "read as octo", once: false, digest: "blake3:read",
                                        text: "gh pr view 12 (a read) as octo")
  end
  let(:write) do
    Lain::Sandbox::GhShim::Question.new(kind: :gh, subject: "pr merge 12 as octo", once: true,
                                        digest: "blake3:merge12", text: "gh pr merge 12 as octo")
  end

  def ask(question, from: park) = Thread.new { from.call(question, call:) }.value

  def parked = queue.to_a

  def stored = grants.map { [_1.kind, _1.subject, _1.by] }

  describe "a read the project has no grant for" do
    it "refuses at once, naming the grant and saying not to retry" do
      expect(ask(read)).to have_attributes(parked: true, reason: "gh read as octo needs a grant; the human has been " \
                                                                 "asked; do not retry until told")
    end

    it "parks a decision named for the grant, which no one awaits, once however often it is asked" do
      3.times { ask(read) }

      expect(parked.sole).to have_attributes(kind: "grant", tool_call?: false, decided?: false)
      expect(parked.sole.call_face).to include("gh:read as octo")
    end

    it "writes the grant on the human's yes and tells the model" do
      ask(read)
      parked.sole.approve(surface: "tty", authority: :human)

      expect(stored).to eq([[:gh, "read as octo", "human"]])
      expect(told.sole).to include("octo").and include("run again")
    end

    it "writes nothing on a no, and says it was refused" do
      ask(read)
      parked.sole.deny(surface: "tty", authority: :human)

      expect([stored, told.sole]).to match([[], a_string_including("refused")])
    end

    it "does not take a yes that is no human's" do
      ask(read)
      parked.sole.approve(surface: "judge", authority: :automatic)

      expect(stored).to eq([])
    end
  end

  describe "a write" do
    it "refuses at once, and parks a decision naming the verb and the account" do
      expect(ask(write)).to have_attributes(parked: true, reason: a_string_including("pr merge 12", "octo"))
      expect(parked.sole.call_face).to include("gh pr merge 12 as octo")
    end

    it "lets exactly that command run again once after a yes, and keeps no grant" do
      ask(write)
      parked.sole.approve(surface: "tty", authority: :human)

      expect([ask(write), ask(write)]).to match([:admit, have_attributes(parked: true)])
      expect(stored).to eq([])
    end

    it "does not let another command in on that yes" do
      ask(write)
      parked.sole.approve(surface: "tty", authority: :human)
      other = write.with(digest: "blake3:merge13", text: "gh pr merge 13 as octo")

      expect(ask(other)).to have_attributes(parked: true)
    end

    it "parks again for the next run after the one the yes allowed" do
      ask(write)
      parked.sole.approve(surface: "tty", authority: :human)
      ask(write)
      ask(write)

      expect(parked.size).to eq(1)
    end
  end

  describe "a no the human gave" do
    let(:child) do
      origin = Lain::CallContext::Origin.child(requester: "dev", spawn: "blake3:abc")
      Lain::CallContext.new(call_id: "call-2", tool_use_id: "tu2", root:, origin:)
    end

    def refuse(question)
      ask(question)
      parked.sole.deny(surface: "tty", authority: :human)
    end

    it "refuses the read again at once, saying so, and parks nothing more" do
      refuse(read)

      expect(ask(read)).to have_attributes(parked: false, reason: a_string_including("already refused", "do not retry"))
      expect(parked).to be_empty
    end

    it "is remembered for the requester that was refused, and another still asks" do
      refuse(read)

      expect(Thread.new { park.call(read, call: child) }.value).to have_attributes(parked: true)
    end

    it "refuses the write the human refused, by its digest, and still parks another" do
      refuse(write)

      expect(ask(write)).to have_attributes(parked: false, reason: a_string_including("already refused"))
      expect(ask(write.with(digest: "blake3:merge13", text: "gh pr merge 13 as octo"))).to have_attributes(parked: true)
    end

    it "is not kept for a postponement" do
      ask(read)
      parked.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

      expect(ask(read)).to have_attributes(parked: true)
    end

    it "is not kept for a no that is no human's" do
      ask(read)
      parked.sole.deny(surface: "judge", authority: :automatic)

      expect(ask(read)).to have_attributes(parked: true)
    end
  end

  it "refuses and says no human was asked when the board has no queue" do
    park = described_class.new(board: -> { Struct.new(:approvals).new(nil) }, grants:, tell: ->(**) {})

    expect(ask(read, from: park)).to have_attributes(parked: false, reason: a_string_including("no human"))
  end

  it "refuses rather than raises when there is no board yet" do
    park = described_class.new(board: -> { raise Lain::Error, "no board" }, grants:, tell: ->(**) {})

    expect(ask(read, from: park)).to have_attributes(parked: false, reason: a_string_including("no board"))
  end
end
