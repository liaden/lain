# frozen_string_literal: true

# {ApprovalView} and {InboxView} each folded a long row the same way, in their
# own words, because the value belongs to neither of them and each wrote its
# own. This spec pins the ONE shared definition both now read, and the one
# place it has to agree with the runtime.
RSpec.describe Lain::Frontend::Neovim::Fold do
  describe ".lines" do
    it "elides a line longer than the fold width and indents its remainder" do
      long = "x" * (described_class::WIDTH + 40)

      lines = described_class.lines(long)

      expect(lines.first).to end_with(described_class::ELISION)
      expect(lines.first.length).to eq(described_class::WIDTH)
      expect(lines.drop(1)).not_to be_empty
      expect(lines.drop(1)).to all(start_with(described_class::INDENT))
    end

    it "leaves a line shorter than the fold width unchanged and unindented" do
      short = "a short row"

      lines = described_class.lines(short)

      expect(lines).to eq([short])
    end

    # The cut and the wrap are two INDEPENDENT renderings of the same text, not
    # a head/tail split -- the wrap re-covers the whole string from byte 0 (see
    # {ApprovalView::BODY}'s "the opened fold has the whole sentence either
    # way"). So the property each one buys is checked on its own, not by
    # reassembling the two into the original.
    it "wraps the whole input losslessly, once its indent is stripped back off" do
      long = ("call " * 40).strip

      wrapped = described_class.wrap(long)

      expect(wrapped.map { |line| line.delete_prefix(described_class::INDENT) }.join).to eq(long)
    end

    it "cuts a true prefix of the input, elision aside" do
      long = ("call " * 40).strip

      cut = described_class.cut(long)

      expect(long).to start_with(cut.delete_suffix(described_class::ELISION))
    end
  end

  describe ".middle after a run of backslashes" do
    it "finds the escape that follows the run, wherever its window starts" do
      whole = /\\(?:[\\"abefnrtv]|u\{\h+\})/
      offenders = (0..1).flat_map do |shift|
        (10..45).flat_map do |pairs|
          text = "#{"x" * shift}#{"\\" * ((2 * pairs) + 1)}u{1F600}#{"y" * 80}"
          (20..90).filter_map do |width|
            shown = described_class.middle(text, width, whole:)
            [shift, pairs, width, shown] if shown.match?(/\\u(?:\{\h*)?\[\+/) || shown.match?(/\]\h*\}/)
          end
        end
      end

      expect(offenders).to eq([])
    end
  end

  describe "a megabyte of backslashes" do
    let(:text) { "x#{"\\" * 1_000_000}y" }

    it "is read through a window of the same size as any other text's" do
      slices = [500_000, 500_001, 999_999].map { described_class.send(:window, text, _1).first.length }

      expect(slices).to all(be <= (described_class::SPAN * 2) + 1)
    end

    it "is looked at once, not character by character, to find where a cut may end" do
      probe = text.dup
      allow(probe).to receive(:[]).and_call_original

      described_class.even_end(probe, 900_001)

      expect(probe).to have_received(:[]).at_most(2).times
    end
  end

  describe ".even_end" do
    it "backs off one from an odd run of backslashes and leaves an even one" do
      expect(described_class.even_end("ab\\\\\\", 5)).to eq(4)
      expect(described_class.even_end("ab\\\\\\\\", 6)).to eq(6)
      expect(described_class.even_end("abc", 2)).to eq(2)
      expect(described_class.even_end("\\", 1)).to eq(0)
    end
  end

  describe ".middle" do
    let(:mark) { /\[\+(\d+)\]/ }

    it "never leaves its mark after a lone backslash, which would read as the escaped mark" do
      (20..60).each do |width|
        (0..1).each do |shift|
          shown = described_class.middle(("a" * shift) + ("\\" * 200) + ("z" * 30), width)

          expect(shown[/(\\*)\[\+\d+\]/, 1].length).to be_even
        end
      end
    end

    it "answers the text itself when it fits" do
      expect(described_class.middle("short", 9)).to eq("short")
    end

    it "keeps both ends, says in the middle how many characters it hid, and counts exactly" do
      text = (("a".."z").to_a * 40).join
      shown = described_class.middle(text, 30)

      expect(shown.length).to be <= 30
      expect(shown).to start_with(text[0, 5]).and end_with(text[-5..])
      expect(shown.sub(mark, "").length + shown[mark, 1].to_i).to eq(text.length)
    end

    it "weights the end when it is told to, for a path read from its end" do
      text = "lib/lain/frontend/neovim/approval_view/row.rb"

      expect(described_class.middle(text, 32, tail: 0.75)).to end_with("approval_view/row.rb")
    end

    it "holds the width, to a digit, over many lengths and widths" do
      random = Random.new(5)
      overs = Array.new(1000) do
        length = random.rand(10..3000)
        width = random.rand(9..110)
        described_class.middle("a" * length, width).length - width
      end

      expect(overs.max).to be <= 1
    end

    it "never splits a span it was told is whole, and counts what it dropped with it" do
      text = "#{"x" * 14}<redacted:1>#{"y" * 14}"

      (9..30).each do |width|
        shown = described_class.middle(text, width, whole: /<redacted:\d+>/)

        expect(shown.gsub(/<redacted:\d+>/, "").sub(mark, "")).not_to match(/[<>]|redacted/)
        next unless shown.match?(mark)

        expect(shown.sub(/<redacted:\d+>/, "").sub(mark,
                                                   "").length + shown[mark,
                                                                      1].to_i).to be >= text.length - 12
      end
    end

    it "looks only at a window around each cut, so a megabyte costs what a line does" do
      scanned = []
      allow(described_class).to receive(:window).and_wrap_original do |original, *args|
        original.call(*args).tap { |slice, _| scanned << slice.length }
      end

      described_class.middle("\\n" * 500_000, 40, whole: /\\n/)

      expect(scanned).not_to be_empty
      expect(scanned.max).to be <= described_class::SPAN * 2
      expect(scanned.sum).to be <= described_class::SPAN * 4
    end

    it "agrees with a reading of the whole text, wherever the cut falls" do
      reference = lambda do |text, width, whole, tail|
        keep = width - "[+#{text.length - width}]".length
        keep = width - "[+#{text.length - keep}]".length
        left = (keep * (1 - tail)).round
        spans = text.to_enum(:scan, whole).map { Regexp.last_match }
        head_end = spans.find { _1.begin(0) < left && left < _1.end(0) }&.begin(0) || left
        start = text.length - (keep - left)
        tail_start = spans.find { _1.begin(0) < start && start < _1.end(0) }&.end(0) || start
        "#{text[0, head_end]}[+#{tail_start - head_end}]#{text[tail_start..]}"
      end
      whole = /<redacted:\d+>|\\[n"\\]/
      random = Random.new(11)
      atoms = ["x", "yy", "<redacted:1>", "\\n", "\\\"", "\\\\", "ab"]

      mismatches = Array.new(600) do
        text = Array.new(random.rand(10..400)) { atoms.sample(random:) }.join
        width = random.rand(9..60)
        tail = [0.5, 0.75].sample(random:)
        [text, width, tail] if text.length > width && described_class.middle(text, width, whole:,
                                                                                          tail:) != reference.call(
                                                                                            text, width, whole, tail
                                                                                          )
      end.compact

      expect(mismatches).to eq([])
    end

    it "refuses a width one short of the least, and works at the least" do
      expect { described_class.middle("x" * 40, 8) }.to raise_error(ArgumentError)
      expect(described_class.middle("x" * 40, 9).length).to be <= 10
    end

    it "takes ASCII and refuses anything else, since a caller escapes first" do
      expect { described_class.middle("caf\u00e9 #{"x" * 40}", 20) }.to raise_error(ArgumentError, /ASCII/)
    end

    it "refuses a width with no room for a mark rather than dropping it" do
      expect { described_class.middle("x" * 40, described_class::MIDDLE - 1) }.to raise_error(ArgumentError, /room/)
    end
  end

  describe ".prose_wrap" do
    it "wraps at word boundaries and indents every row" do
      text = "id. #{"word " * 40}".strip

      rows = described_class.prose_wrap(text)

      expect(rows.size).to be > 1
      expect(rows).to all(start_with(described_class::INDENT))
      expect(rows.map(&:length).max).to be <= described_class::WIDTH
      expect(rows.map(&:strip).join(" ")).to eq(text)
    end

    it "leaves a short line as one indented row" do
      expect(described_class.prose_wrap("db. which db?")).to eq(["  db. which db?"])
    end
  end

  # A DRIFT GUARD, not a claim that anything folds -- that claim is
  # behavioural and belongs to `neovim_runtime_spec.rb`'s "folds" group,
  # against a real editor. This reads source on both sides because "the two
  # spellings are the same string" is a property of the source and of
  # nothing else.
  describe "the indent the runtime's boundary test agrees with" do
    def runtime_source(file) = File.read(File.join(Lain::Frontend::Neovim::RuntimeLoader::MODULES, file))

    it "marks a continuation with exactly the prefix 05_records.lua tests for" do
      pattern = runtime_source("05_records.lua")[/^local CONTINUATION = "\^([^"]*)"$/, 1]

      expect(pattern).to eq(described_class::INDENT)
    end
  end

  describe "one definition, read by both views" do
    it "is the only WIDTH, INDENT and ELISION the two views draw by" do
      expect(Lain::Frontend::Neovim::ApprovalView::WIDTH).to equal(described_class::WIDTH)
      expect(Lain::Frontend::Neovim::ApprovalView::INDENT).to equal(described_class::INDENT)
      expect(Lain::Frontend::Neovim::ApprovalView::ELISION).to equal(described_class::ELISION)
      expect(Lain::Frontend::Neovim::InboxView::WIDTH).to equal(described_class::WIDTH)
      expect(Lain::Frontend::Neovim::InboxView::INDENT).to equal(described_class::INDENT)
      expect(Lain::Frontend::Neovim::InboxView::ELISION).to equal(described_class::ELISION)
    end
  end
end
