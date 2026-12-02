# frozen_string_literal: true

RSpec.describe Lain::Isolation::Changes do
  let(:head) { "1" * 40 }
  let(:staged) { "2" * 40 }

  def line(status: ".M", modes: "100644 100644 100644", blobs: "#{head} #{head}", kind: "1", sub: "N...")
    "#{kind} #{status} #{sub} #{modes} #{blobs} f\0"
  end

  it "reads a file whose content alone differs, in the working copy alone" do
    expect(described_class.entries(line))
      .to eq([described_class::Entry.new(name: "f", mode: "100644", blob: head)])
  end

  {
    "a staged edit put back in the working copy" => { status: "MM", blobs: "#{"1" * 40} #{"2" * 40}" },
    "a staged edit" => { status: "M.", blobs: "#{"1" * 40} #{"2" * 40}" },
    "a staged mode" => { status: "MM", modes: "100644 100755 100644" },
    "a mode staged and kept" => { status: "M.", modes: "100644 100755 100755" },
    "a mode in the working copy" => { modes: "100644 100644 100755" },
    "a file that became a link" => { status: ".T", modes: "100644 100644 120000" },
    "a file that is gone" => { status: ".D", modes: "100644 100644 000000" },
    "a file meant to be added" => { status: ".A", modes: "000000 000000 100644" },
    "a submodule" => { sub: "S.M.", modes: "160000 160000 160000" },
    "an unmerged file" => { kind: "u", status: "UU" }
  }.each do |what, fields|
    it("reads #{what} as no such file") { expect(described_class.entries(line(**fields))).to eq([]) }
  end

  it "reads an untracked file as no such file" do
    expect(described_class.entries("? f\0")).to eq([])
  end
end
