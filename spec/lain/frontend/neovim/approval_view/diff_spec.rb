# frozen_string_literal: true

# What an edit or a write draws beneath its row. The mask is the real one wherever a secret is the point, since a
# stub that withholds a constant proves only that the stub works.
RSpec.describe Lain::Frontend::Neovim::ApprovalView::Diff do
  let(:indent) { Lain::Frontend::Neovim::Fold::INDENT }
  let(:width) { Lain::Frontend::Neovim::Fold::WIDTH }
  let(:write) do
    lambda { |text|
      text.gsub(/[\\"]|[^\x20-\x7e]/) do |char|
        char.match?(/[\\"]/) ? "\\#{char}" : char.dump[1..-2]
      end
    }
  end
  let(:plain) { ->(text) { text } }
  let(:real) { ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: []) } }

  def diff(old, new, mask: plain, prepare: :itself.to_proc, guarded: false)
    described_class.new(old:, new:, write:, mask:, prepare:, label: "edit_file", guarded: -> { guarded }).lines
  end

  def body(lines) = lines.drop(1)

  def marked(lines, mark) = lines.select { _1.start_with?("#{indent}#{mark}") }

  it "shows the old text as removed lines and the new as added, beneath a header of its own" do
    lines = diff("a", "b")

    expect(lines.first).to start_with("#{indent}@@")
    expect(body(lines)).to eq(["#{indent}-a", "#{indent}+b"])
  end

  it "shows a write as added lines only" do
    expect(body(diff(nil, "one\ntwo\n"))).to eq(["#{indent}+one", "#{indent}+two"])
  end

  it "leaves out the lines both texts share at either end" do
    expect(body(diff("keep\nold\nkeep too", "keep\nnew\nkeep too"))).to eq(["#{indent}-old", "#{indent}+new"])
  end

  it "says so when nothing changes" do
    expect(diff("same", "same").join).to include("no change")
  end

  it "keeps a line that begins with -, + or the indent distinct from the marks" do
    lines = body(diff("-x\n+y\n  z", "-x2\n+y2\n  z2"))

    expect(lines).to eq(["#{indent}--x", "#{indent}-+y", "#{indent}-  z",
                         "#{indent}+-x2", "#{indent}++y2", "#{indent}+  z2"])
  end

  it "opens every line with the fold's indent, whatever the content holds" do
    lines = diff("a\r\n b\e\x00", "x\n@@ forged @@\n#{indent}#{indent}z\n\vq")

    expect(lines).to all(start_with(indent))
    expect(lines.grep(/[^\x20-\x7e]/)).to eq([])
  end

  it "cannot be made to draw a header or a mark of its own from content" do
    expect(marked(body(diff(nil, "@@ forged @@\n[+9]\n\\ No newline")), "+").size).to eq(3)
  end

  describe "the bound" do
    it "holds a long write to the lines it allows and says how many it did not draw" do
      lines = diff(nil, (1..100).map { "line #{_1}" }.join("\n"))

      expect(lines.size).to eq(described_class::MAX_LINES + 2)
      expect(lines.last).to eq("#{indent}@@ not shown: +#{100 - described_class::MAX_LINES} lines @@")
    end

    it "gives each side at least half the lines unless the other needs less, and counts each side's hidden lines" do
      lines = body(diff((1..100).map { "o#{_1}" }.join("\n"), (1..100).map { "n#{_1}" }.join("\n")))
      half = described_class::MAX_LINES / 2

      expect([marked(lines, "-").size, marked(lines, "+").size]).to eq([half, half])
      expect(lines.last).to eq("#{indent}@@ not shown: -#{100 - half} +#{100 - half} lines @@")
    end

    it "lets a side that needs less leave its room to the other" do
      lines = body(diff((1..100).map { "o#{_1}" }.join("\n"), "n"))

      expect(marked(lines, "+").size).to eq(1)
      expect(marked(lines, "-").size).to eq(described_class::MAX_LINES - 1)
    end

    it "bounds a long line by width and counts what it cut" do
      line = body(diff(nil, "x" * 10_000)).first

      expect(line).to eq("#{indent}+#{"x" * 83}[+9917]")
    end

    it "draws a text just under the limit in the same bound, masking it three times at most" do
      calls = 0
      counting = lambda do |text|
        calls += 1
        text
      end
      lines = diff("a\n" * 300, "b\n" * 300, mask: counting)

      expect(lines.size).to be <= (described_class::MAX_LINES * 2) + 4
      expect(calls).to eq(3)
    end

    it "reads nothing of a side over the limit and says what it is" do
      refusing = ->(_) { raise "masked a text that is too large" }
      big = "x\n" * (described_class::MAX_BYTES / 2)

      lines = (big.bytesize / 2) + 1
      bytes = 5 + big.bytesize + 1

      expect(diff("small", "#{big}y", mask: refusing))
        .to eq(["#{indent}@@ edit_file -1 +#{lines} lines, #{bytes} bytes: too large to show @@"])
    end

    it "writes out no more of a line than a window of it, wherever the difference lies" do
      seen = []
      recording = ->(text) { write.call(text).tap { seen << text.length } }
      far = "\u00e9" * 7_000
      described_class.new(old: "#{far}a", new: "#{far}b", write: recording, mask: plain, prepare: :itself.to_proc,
                          label: "edit_file").lines

      expect(seen).to eq([21, 21])
      described_class.new(old: nil, new: far, write: recording, mask: plain, prepare: :itself.to_proc,
                          label: "write_file").lines
      expect(seen.last).to eq(described_class::WINDOW)
    end

    it "counts the lines of a side that is not valid text" do
      line = diff("\xFF\n" * 200_000, "a", mask: ->(_) { raise "masked" }).first

      expect(line).to eq("#{indent}@@ edit_file -200000 +1 lines, 400001 bytes: too large to show @@")
    end

    it "has a cap on bytes as well as on lines" do
      line = "x" * (described_class::MAX_BYTES + 1)

      expect(diff("small", line, mask: ->(_) { raise "masked" }))
        .to eq(["#{indent}@@ edit_file -1 +1 lines, #{5 + line.bytesize} bytes: too large to show @@"])
    end

    it "has a cap on lines as well as on bytes" do
      lines = "x\n" * (described_class::MAX_SIDE_LINES + 1)

      expect(diff("small", lines)).to eq(["#{indent}@@ edit_file -1 +#{described_class::MAX_SIDE_LINES + 1} lines, " \
                                          "#{5 + lines.bytesize} bytes: too large to show @@"])
    end

    it "counts a write's lines the same way" do
      line = described_class.new(old: nil, new: "a\nb", write:, mask: plain, prepare: :itself.to_proc,
                                 label: "write_file")
                            .lines.first

      expect(line).to eq("#{indent}@@ write_file +2 @@")
    end
  end

  describe "the width" do
    it "never ends on a lone backslash before its mark, whatever the writer leaves in" do
      (60..120).each do |lead|
        line = described_class.new(old: nil, new: "#{"a" * lead}#{"\\" * 50}", write: plain, mask: plain,
                                   prepare: :itself.to_proc, label: "write_file").lines[1]

        expect(line[/(\\*)\[\+\d+\]\z/, 1].to_s.length).to be_even
      end
    end

    it "never cuts through an escape the row wrote" do
      line = body(diff(nil, ("x" * (width - 9)) + ("\e" * 40))).first

      expect(line).to match(/(?:\\e)*\[\+\d+\]\z/)
      expect(line).not_to include('\[+')
    end

    it "starts a pair of lines at their first difference when it lies past the width, marking both ends" do
      lines = body(diff("#{"x" * 150}A#{"y" * 100}", "#{"x" * 150}B#{"y" * 100}"))

      expect(lines.map { _1[/\A#{indent}.\[\+(\d+)\]/, 1] }).to eq(%w[130 130])
      expect(lines.map { _1[/A|B/] }).to eq(%w[A B])
      expect(lines).to all(match(/\[\+\d+\]\z/))
      expect(lines.map(&:length)).to all(be <= width)
    end

    it "starts a window outside a private-use character the row spelled out" do
      spelled = "#{[Lain::Frontend::Neovim::ApprovalView::Row::ESCAPED].pack("U")}041"
      lines = body(diff("#{"y" * 100}#{spelled}#{"z" * 18}A", "#{"y" * 100}#{spelled}#{"z" * 18}B"))

      expect(lines.map { _1[/\A#{indent}.\[\+(\d+)\]/, 1].to_i }).to all(eq(100))
    end

    it "shows a line's own start when the difference is within the width" do
      lines = body(diff("ab#{"y" * 200}", "cd#{"y" * 200}"))

      expect(lines.map { _1[indent.length + 1, 2] }).to eq(%w[ab cd])
    end
  end

  describe "line endings" do
    it "shows a change of line ending that no line's text carries" do
      expect(body(diff("a",
                       "a\n"))).to eq(["#{indent}-a", "#{indent}\\ No newline at the end of this text", "#{indent}+a"])
      expect(body(diff("a\r\n", "a\n"))).to eq(["#{indent}-a\\r", "#{indent}+a"])
      expect(body(diff("a\n", "a\n\n"))).to eq(["#{indent}+"])
    end

    it "says a write stops short of its last line, and not one that ends it" do
      expect(body(diff(nil, "a"))).to eq(["#{indent}+a", "#{indent}\\ No newline at the end of this text"])
      expect(body(diff(nil, "a\n"))).to eq(["#{indent}+a"])
    end

    it "says nothing of an unterminated last line when both sides have one" do
      expect(body(diff("a", "b"))).to eq(["#{indent}-a", "#{indent}+b"])
    end
  end

  describe "what the mask withholds" do
    let(:word) { "qwertzuiop7xk" }

    def drawn(old, new, mask: real) = diff(old, new, mask:).join("\n")

    it "draws no part of a secret that a line anchor finds only with the seam's line breaks" do
      expect(drawn("x", "db_password: #{word}\nrest")).to include("holds a secret")
      expect(drawn("db_password: #{word}", "y")).to include("holds a secret")
    end

    it "draws no part of a secret that the mask finds only in the text alone" do
      alone = ->(text) { text.include?(described_class::SEAM) ? text : text.gsub(word, "<redacted:1>") }

      expect(drawn("keep #{word}", "keep #{word} more", mask: alone)).not_to include(word)
    end

    it "says so, and draws nothing, when a mask takes the seam with it" do
      swallowing = ->(text) { text.gsub(/AB.*CD/m, "<redacted:1>") }

      expect(diff("k AB", "CD z",
                  mask: swallowing)).to eq(["#{indent}@@ edit_file not shown: what it changes holds a secret @@"])
    end

    it "withholds a block whenever the mask changes the joint text, the old text alone or the new text alone" do
      key = %w[qwertz uiop7xk].join
      found_only_in_new = ->(text) { text.include?("B") ? text.gsub(key, "<redacted:1>") : text }
      withheld = ["#{indent}@@ edit_file not shown: what it changes holds a secret @@"]

      expect(diff("SVC_KEY=#{key}xyz!", "SVC_KEY=#{key}B", mask: found_only_in_new)).to eq(withheld)
      expect(diff("SVC_KEY=#{key}xyz!", "SVC_KEY=#{key}B", mask: real)).to eq(withheld)
      expect(diff("SVC_KEY=#{key}B", "SVC_KEY=#{key}xyz!", mask: real)).to eq(withheld)
      expect(diff(nil, "SVC_KEY=#{key}B\n", mask: real)).to eq(withheld)
    end

    it "joins the texts on lines of their own, so a pattern over several lines sees across the seam" do
      across = ->(text) { text.gsub(/KEY\n.\nVALUE/, "<redacted:1>") }

      expect(diff("KEY", "VALUE", mask: across))
        .to eq(["#{indent}@@ edit_file not shown: what it changes holds a secret @@"])
    end

    it "draws a block the mask leaves exactly as it was" do
      expect(diff("a = 1\n", "a = 2\n", mask: real).size).to eq(3)
    end

    it "says no change for two texts that are equal once made ready, whatever their encodings" do
      ready = ->(text) { text.dup.force_encoding(Encoding::UTF_8) }

      expect(diff("a\u00e9", "a\u00e9".b, prepare: ready).join).to include("no change")
      expect(diff("a\u00e9".b, "a\u00e9", prepare: ready).join).to include("no change")
    end

    it "says so, and masks nothing, when the call's own masking withheld something" do
      expect(diff("a", "b", guarded: true, mask: ->(_) { raise "masked" }))
        .to eq(["#{indent}@@ edit_file not shown: what it changes holds a secret @@"])
      expect(diff("a", "b", guarded: false).size).to eq(3)
    end

    it "keeps clear of any secret across generated pairs" do
      random = Random.new(7)
      makers = [-> { "DB_PASSWORD=#{rand_word(random)}" }, -> { "export API_TOKEN=#{rand_word(random)}" },
                -> { "  password: #{rand_word(random)}" }, -> { "ghp_#{rand_word(random, 36)}" }]
      leaks = Array.new(300) do |at|
        line = makers[at % makers.size].call
        secret = line[/[A-Za-z0-9]{10,}\z/]
        text = [["pad", line], [line, "pad"], ["", line]].sample(random:).join("\n")
        pair = at.even? ? [text, "other"] : ["other", text]
        secret if drawn(*pair).include?(secret)
      end.compact

      expect(leaks).to eq([])
    end

    def rand_word(random, size = 14) = Array.new(size) { [*"a".."z", *"0".."9"].sample(random:) }.join
  end
end
