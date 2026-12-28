# frozen_string_literal: true

require "stringio"
require "tmpdir"

RSpec.describe Lain::Sandbox::Grants::Subject do
  let(:crates) { described_class.new(kind: :host, name: "crates.io") }

  it "is written as its kind and name, as a hand-made subject was" do
    expect([crates.to_s, described_class.new(kind: "write", name: "/a:b").to_s]).to eq(["host:crates.io", "write:/a:b"])
  end

  it "parses a subject at its first colon, keeping the rest of the name whole" do
    expect(described_class.parse("write:/a:b")).to have_attributes(kind: :write, name: "/a:b")
  end

  it "parses back what it writes" do
    expect(described_class.parse(crates.to_s)).to eq(crates)
  end

  it "takes every kind the grants file holds, a leave's and the shim's and a package's" do
    expect(%w[danger device write install host gh package].map { described_class.parse("#{_1}:x").kind })
      .to eq(%i[danger device write install host gh package])
  end

  it "keeps bytes that are not text as they came, for the reader to refuse" do
    parsed = described_class.parse("read:/a\xFFb".b)

    expect([parsed.kind, parsed.name.valid_encoding?, parsed.name.bytes.last]).to eq([:read, false, "b".ord])
  end

  where(:what, :text) do
    [
      ["no colon", "crates.io"],
      ["nothing", ""],
      ["a kind with a capital", "Host:x"],
      ["a kind of 2 words", "a b:x"],
      ["an empty kind", ":x"]
    ]
  end
  with_them do
    it "refuses a subject with that defect" do
      expect { described_class.parse(text) }.to raise_error(ArgumentError, /subject/)
    end
  end

  it "refuses a name that is no text" do
    expect { described_class.new(kind: :host, name: 5) }.to raise_error(ArgumentError, /subject/)
  end

  it "is deeply frozen" do
    expect(Ractor.shareable?(described_class.parse(+"write:/opt/x"))).to be(true)
  end

  describe "written out" do
    around do |example|
      Dir.mktmpdir("lain-subject") do |dir|
        @base = File.realpath(dir)
        example.run
      end
    end

    let(:root) { FileUtils.mkdir_p(File.join(@base, "app")).first }
    let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(@base, "home") }) }
    let(:grants) { Lain::Sandbox::Grants.for(root:, paths:) }
    let(:journal) { [] }
    let(:policy) { Lain::Sandbox::Policy.new(grants:, human: Lain::Sandbox::Human.new(kind: :none), journal:) }
    let(:call) { Lain::CallContext.new(call_id: "call-1", tool_use_id: "tu", root:) }

    it "puts the bytes a hand-made host subject put in the grants file" do
      policy.grant(Lain::Sandbox::Leave.new(subject: crates, scope: :session), call)
      line = File.read(File.join(grants.dirs.last, Lain::Sandbox::Grants::FILE))

      fields = '"kind":"host","subject":"crates.io","requester":"agent"'
      written = /\A\{"id":"\h{8}",#{Regexp.escape(fields)},"at":"[^"]+","by":"human"\}\n\z/

      expect(line).to match(written)
    end

    it "puts the bytes a hand-made host subject put in a LeaveRequested record" do
      policy.refuse(crates, call:)

      expect(JSON.generate(journal.sole.to_journal)).to eq(
        '{"type":"leave_requested","tool_use_id":"tu","kind":"host","subject":"crates.io","refused":true,"told":""}'
      )
    end
  end
end
