# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Grants::Entry do
  def entry(**given)
    described_class.new(id: "a1", kind: :host, subject: "crates.io", requester: "agent",
                        at: "2026-11-30T00:00:00.000000Z", by: "human", **given)
  end

  it "reads back the fields it writes" do
    expect(described_class.read(JSON.parse(JSON.generate(entry.to_journal)))).to eq(entry)
  end

  it "shares a grant with an entry of its kind, subject and requester, whatever its id" do
    others = [{ id: "b2" }, { kind: :gh }, { subject: "ghcr.io" }, { requester: "researcher" }].map { entry(**_1) }

    expect(others.map { entry.same_grant?(_1) }).to eq([true, false, false, false])
  end

  # What sits above every child is compared by name, so no child may be wired to that name.
  it "takes the chat's name from no role a child is spawned as" do
    expect(Lain::Role::Catalog.names.map(&:to_s)).not_to include(Lain::Requester.main.name)
  end

  it "is deeply frozen" do
    expect(Ractor.shareable?(entry)).to be(true)
  end

  it "covers its own kind and subject and no other" do
    asked = [[:host, "crates.io"], ["host", "crates.io"], [:device, "crates.io"], [:host, "static.crates.io"]]

    expect(asked.map { |kind, subject| entry.covers?(kind, subject, "agent") }).to eq([true, true, false, false])
  end

  it "covers every requester when the chat's own agent asked" do
    expect(%w[agent researcher].map { entry.covers?(:host, "crates.io", _1) }).to eq([true, true])
  end

  it "covers the child that asked, and neither another child nor the chat, when a child asked" do
    asked = %w[researcher reviewer agent].map { entry(requester: "researcher").covers?(:host, "crates.io", _1) }

    expect(asked).to eq([true, false, false])
  end

  it "knows a requester by its name, whatever label the model gave it" do
    labelled = Lain::Requester.new(name: "researcher", label: "agent")
    by_child = entry(requester: labelled)

    expect(by_child.covers?(:host, "crates.io", Lain::Requester.new(name: "researcher", label: "other"))).to be(true)
    expect(by_child.covers?(:host, "crates.io", Lain::Requester.main)).to be(false)
  end

  it "holds as text what a socket tagged as bytes" do
    read = entry(kind: :write, subject: "/caf\u00e9".b)

    expect(read).to eq(described_class.read(JSON.parse(JSON.generate(read.to_journal))))
  end

  describe "a host" do
    { "Crates.IO" => "crates.io", "crates.io." => "crates.io", "CRATES.IO:443" => "crates.io:443",
      "xn--e1afmkfd.com" => "xn--e1afmkfd.com", "localhost" => "localhost", "10.0.0.1:80" => "10.0.0.1:80",
      "a.io:1" => "a.io:1", "a.io:9999" => "a.io:9999", "a.io:59999" => "a.io:59999", "a.io:64999" => "a.io:64999",
      "a.io:65499" => "a.io:65499", "a.io:65529" => "a.io:65529", "a.io:65535" => "a.io:65535",
      "my_host-1.io" => "my_host-1.io", "crates.io".b => "crates.io" }.each do |given, held|
      it "is held as #{held} when it is spelled #{given.inspect}" do
        expect(entry(subject: given).subject).to eq(held)
        expect(entry(subject: given)).to eq(entry(subject: held))
      end
    end

    it "covers the spellings of it, and no other port" do
      held = entry(subject: "crates.io")
      asked = ["crates.io", "CRATES.IO", "crates.io.", "crates.io".b, "crates.io:443", "crates.io..", "crates.iO\xFF"]

      expect(asked.map { held.covers?(:host, _1, "agent") }).to eq([true, true, true, true, false, false, false])
      expect(entry(subject: "crates.io:443").covers?("host", "Crates.io:443", "agent")).to be(true)
    end

    it "is asked after in bytes, so no other letter folds to 1 of it" do
      expect(entry(subject: "kernel.org").covers?(:host, "\u212Aernel.org", "agent")).to be(false)
    end

    ["*.io", "*", "me@crates.io", "[::1]", "::1", "a b", " crates.io", "crates.io ", "crates.io\t", "a\u202Eb",
     "a\u200Bb", "a\u2028b", "caf\u00e9.example", "\u212Aernel.org", "crates.io..", ".crates.io", "a..b", ".", "",
     "crates.io:", "crates.io:x", "crates.io:0", "crates.io:0443", "crates.io:65536", "crates.io:70000",
     "crates.io:99999", "crates.io:443.", "crates.io.:443", "crates.io:123456", "crates.io/x", "http://crates.io",
     "crates.io\n", "host:80:80"].each do |given|
      it "is refused as #{given.inspect}" do
        expect { entry(subject: given) }.to raise_error(ArgumentError)
      end
    end
  end

  it "keeps the case of what is no host" do
    held = entry(kind: :write, subject: "/Src/A.")

    expect(held.subject).to eq("/Src/A.")
    expect(["/Src/A.", "/src/a.", "/Src/A"].map { held.covers?(:write, _1, "agent") }).to eq([true, false, false])
  end

  where(:given) do
    [
      ["a\u202Eb"],
      ["a\u200Bb"],
      ["a\uFEFFb"],
      ["a\u2028b"],
      ["a\u2029b"],
      ["a\u00A0b"],
      ["a\u3000b"],
      ["a\tb"],
      ["a\u0085b"],
      [" a"],
      ["a "],
      [" "]
    ]
  end
  with_them do
    it "refuses that text in what is no host, since it shows as something else" do
      expect { entry(kind: :write, subject: given) }.to raise_error(ArgumentError)
    end
  end

  # Each beside a character near it, or like it, that shows as what it is.
  { "an unassigned character" => [0x378, 0x377], "a noncharacter" => [0xFFFE, 0xFFFC],
    "a private one" => [0xE000, 0xFA0E], "a private one of plane 15" => [0xF0000, 0x2F800],
    "a grapheme joiner" => [0x34F, 0x34E], "a Hangul filler" => [0x115F, 0x115E],
    "the other Hangul filler" => [0x1160, 0x1161], "a Khmer inherent vowel" => [0x17B4, 0x17B6],
    "the other Khmer inherent vowel" => [0x17B5, 0x17B3], "a Mongolian selector" => [0x180B, 0x180A],
    "the last Mongolian selector" => [0x180F, 0x1810], "a compatibility Hangul filler" => [0x3164, 0x3163],
    "a variation selector" => [0xFE00, 0xFE10], "the emoji selector" => [0xFE0F, 0x2764],
    "a halfwidth Hangul filler" => [0xFFA0, 0xFFA1], "a supplementary selector" => [0xE0100, 0x1F600],
    "the last supplementary selector" => [0xE01EF, 0x1F9FF], "a tag" => [0xE0041, 0x41],
    "an invisible operator" => [0x2062, 0xD7], "a braille blank" => [0x2800, 0x2801],
    "a no-break space" => [0xA0, 0x20], "a line separator" => [0x2028, 0x2027],
    "a right-to-left override" => [0x202E, 0x5D0], "a zero width space" => [0x200B, 0x2010],
    "a format character that is drawn" => [0x600, 0x606], "a control" => [0x85, 0xA1] }.each do |what, (refused, held)|
    it "refuses #{what} in what is no host, and holds U+#{held.to_s(16)}" do
      expect { entry(kind: :write, subject: "/a#{[refused].pack("U")}b") }.to raise_error(ArgumentError)
      expect(entry(kind: :write, subject: "/a#{[held].pack("U")}b").subject).to eq("/a#{[held].pack("U")}b")
    end
  end

  { "2 spaces in a row" => ["/a  b", "/a b c"], "2 of them later" => ["/a b  c", "/a b c d"],
    "a leading space" => [" /ab", "/a b"], "a trailing space" => ["/ab ", "/ab c"],
    "5 marks in a row" => ["/e#{"\u0301" * 5}", "/e#{"\u0301" * 4}"],
    "5 marks of 3 kinds" => ["/e\u0301\u20DD\u0301\u0903\u0301", "/e\u0301\u20DD\u0301\u0903e\u0301"] }
    .each do |what, (refused, held)|
      it "refuses #{what} in what is no host, and holds #{held.dump}" do
        expect { entry(kind: :write, subject: refused) }.to raise_error(ArgumentError)
        expect(entry(kind: :write, subject: held).subject).to eq(held)
      end
    end

  ["/my files/a", "/\u00E9", "/e\u0301", "/\u65E5\u672C\u8A9E", "/\uD55C\uAE00", "/\u{1F600}",
   "/\u0928\u092E"].each do |held|
    it "holds #{held.dump}" do
      expect(entry(kind: :write, subject: held).subject).to eq(held)
    end
  end

  where(:encoding) { [["ISO-8859-1"], ["Windows-1252"], ["Shift_JIS"], ["UTF-16LE"]] }
  with_them do
    it "refuses it by name, never as text" do
      named = Encoding.find(encoding)
      mistagged = "/\u00C3\u00A9".encode(Encoding::ISO_8859_1).force_encoding(named)

      expect { entry(kind: :write, subject: mistagged) }.to raise_error(ArgumentError, /#{encoding}/)
      expect { entry(subject: (+"crates.io").force_encoding(named)) }.to raise_error(ArgumentError, /#{encoding}/)
    end
  end

  it "refuses US-ASCII that is not, and holds what is" do
    expect { entry(kind: :write, subject: (+"/\u00E9").force_encoding(Encoding::US_ASCII)) }
      .to raise_error(ArgumentError, /US-ASCII/)
    expect(entry(kind: :write, subject: (+"/a").force_encoding(Encoding::US_ASCII)).subject.encoding)
      .to eq(Encoding::UTF_8)
  end

  it "is of exactly its kind, subject and requester, so a grant to the chat is not 1 to a child" do
    labelled = Lain::Requester.new(name: "agent", label: "other")
    asked = [[:host, "Crates.io.", "agent"], ["host", "crates.io", Lain::Requester.main],
             [:host, "crates.io", labelled],
             [:host, "crates.io", "researcher"], [:gh, "crates.io", "agent"], [:host, "ghcr.io", "agent"],
             [:host, nil, "agent"], [:host, :"crates.io", "agent"]]

    expect(asked.map { entry.of?(*_1) }).to eq([true, true, true, false, false, false, false, false])
  end

  it "covers no subject that is no String" do
    asked = [nil, :"crates.io", 5, ["crates.io"]]

    expect(asked.map { entry.covers?(:host, _1, "agent") }).to eq([false] * 4)
  end

  it "allows a space inside what is no host, which a path may have" do
    expect(entry(kind: :write, subject: "/my files/a").subject).to eq("/my files/a")
  end

  it "reads a grant that has more in it than it knows" do
    expect(described_class.read(JSON.parse(JSON.generate(entry.to_journal.merge(later: 1))))).to eq(entry)
  end

  it "holds a subject that only begins like its kind, or names it later" do
    expect(["write", "writer:/a", "/a/write:b"].map { entry(kind: :write, subject: _1).subject })
      .to eq(["write", "writer:/a", "/a/write:b"])
  end

  it "names no grant by what ends a line, or is no word" do
    expect(["a1", "a1\n", "", "a b", nil, 5].map { described_class.id?(_1) })
      .to eq([true, false, false, false, false, false])
  end

  { "a kind with a capital" => { kind: "Host" }, "a kind with a digit" => { kind: "host2" },
    "a kind with a hyphen" => { kind: "a-b" }, "a kind ending a line" => { kind: "host\n" },
    "an id ending a line" => { id: "a1\n" }, "an answerer ending a line" => { by: "human\n" },
    "an answerer of 2 words" => { by: "a b" }, "a nil time" => { at: nil }, "a time of 2 lines" => { at: "a\nb" },
    "a time ending a line" => { at: "now\n" }, "a numeric time" => { at: 5 }, "an empty time" => { at: "" },
    "another kind's subject that repeats it" => { kind: :write, subject: "write:/a" },
    "a symbol for an id" => { id: :a1 }, "a symbol for a subject" => { subject: :"crates.io" },
    "a kind of 2 words" => { kind: "host x" }, "a subject of 2 lines" => { subject: "a\nb" },
    "an empty subject" => { subject: "" }, "a subject that is not text" => { subject: "a\xFF" },
    "a subject of bytes that are not text" => { subject: "a\xFF".b }, "UTF-16" => { subject: "a".encode("UTF-16LE") },
    "a subject that repeats its kind" => { subject: "host:crates.io" }, "an id of 2 words" => { id: "a b" },
    "a nil answerer" => { by: nil }, "a requester of 2 words" => { requester: "a b" },
    "a numeric subject" => { subject: 5 } }.each do |what, given|
    it "refuses #{what}" do
      expect { entry(**given) }.to raise_error(ArgumentError)
    end
  end

  where(:fields) do
    [
      [{}],
      [{ "revoke" => "a1" }],
      [{ "id" => "a1", "kind" => "host" }],
      [{ "id" => 1, "kind" => "host", "subject" => "x" }]
    ]
  end
  with_them do
    it "reads nothing from those fields" do
      expect(described_class.read(fields)).to be_nil
    end
  end
end
