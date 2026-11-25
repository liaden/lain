# frozen_string_literal: true

RSpec.describe Lain::Shell::Named::OperandRoles do
  describe ".of" do
    it "reads a searcher's first operand as its pattern and the rest as files" do
      expect(described_class.of("grep", 3)).to eq(%i[pattern file file])
      expect(described_class.of("rg", 2)).to eq(%i[pattern file])
    end

    it "reads ag's and ack's first operand as their pattern" do
      expect(described_class.of("ag", 2)).to eq(%i[pattern file])
      expect(described_class.of("ack", 2)).to eq(%i[pattern file])
    end

    it "reads every operand of echo as text" do
      expect(described_class.of("echo", 3)).to eq(%i[text text text])
    end

    it "reads a script, a filter and a format before their files" do
      expect(described_class.of("sed", 2)).to eq(%i[script file])
      expect(described_class.of("awk", 2)).to eq(%i[script file])
      expect(described_class.of("jq", 2)).to eq(%i[filter file])
      expect(described_class.of("printf", 2)).to eq(%i[format file])
    end

    it "reads every operand as a file once an option carries the program's text" do
      expect(described_class.of("grep", 2, displaced: true)).to eq(%i[file file])
      expect(described_class.of("jq", 2, displaced: true)).to eq(%i[file file])
    end

    it "keeps a file role for a program it does not list" do
      expect(described_class.of("frobnicate", 2)).to eq(%i[file file])
    end

    it "names no role for no operands" do
      expect(described_class.of("grep", 0)).to eq([])
    end
  end

  describe ".displaced?" do
    def displaced?(program, words)
      described_class.displaced?(program, Lain::Shell::Named.const_get(:Argv).new(words, program))
    end

    it "is true when an option, short or long, carries the program's text" do
      expect(displaced?("grep", %w[-e abc f])).to be(true)
      expect(displaced?("grep", %w[-if pats f])).to be(true)
      expect(displaced?("grep", %w[--file=pats f])).to be(true)
      expect(displaced?("sed", %w[--expression s/a/b/ f])).to be(true)
      expect(displaced?("rg", %w[--files .])).to be(true)
      expect(displaced?("ack", %w[-f dir])).to be(true)
    end

    it "is true for an abbreviated long option, which GNU getopt accepts" do
      expect(displaced?("grep", %w[--reg=x f])).to be(true)
      expect(displaced?("sed", %w[--expr=s/a/b/ f])).to be(true)
    end

    it "is true for a jq option whose value Argv cannot separate" do
      expect(displaced?("jq", %w[-L lib .x b.json])).to be(true)
      expect(displaced?("jq", %w[--arg n v .x b.json])).to be(true)
    end

    it "is false for options that leave the text in the first operand" do
      expect(displaced?("grep", %w[-E -n abc f])).to be(false)
      expect(displaced?("grep", %w[--max-count=1 abc f])).to be(false)
      expect(displaced?("grep", %w[-- -e f])).to be(false)
      expect(displaced?("jq", %w[-r .x b.json])).to be(false)
    end

    it "is true for an ag or ack option whose value Argv cannot separate, or that names a file" do
      expect(displaced?("ag", %w[--path-to-ignore ign x f])).to be(true)
      expect(displaced?("ag", %w[-p ign x f])).to be(true)
      expect(displaced?("ag", %w[-g x f])).to be(true)
      expect(displaced?("ack", %w[--files-from list x f])).to be(true)
      expect(displaced?("ack", %w[-A x f])).to be(true)
      expect(displaced?("ag", %w[--agrc rc x f])).to be(true)
      expect(displaced?("ag", %w[--agrc=rc x f])).to be(true)
      expect(displaced?("ag", %w[--noagrc -i x f])).to be(false)
      expect(displaced?("ag", %w[--no-agrc -i x f])).to be(false)
      expect(displaced?("ack", %w[--noenv -i x f])).to be(false)
    end

    it "is true for ag and ack unless the call ignores the rc file that could turn the pattern into a path" do
      expect(displaced?("ag", %w[-i x f])).to be(true)
      expect(displaced?("ack", %w[-i x f])).to be(true)
    end

    it "is false for a program it does not list" do
      expect(displaced?("frobnicate", %w[-e x f])).to be(false)
    end
  end

  describe "a command, from the walk" do
    def named_words(command)
      Lain::Shell::Named.of(command, cwd: "/p", home: "/home/u").paths.map(&:word)
                        .reject { _1.empty? || _1.start_with?("-") || %w[grep log show].include?(_1) }
    end

    it "does not name a git grep alternation as a file, and keeps its revision and paths" do
      expect(named_words("git grep -n '885098\\|2aa269' spike/m0")).to eq(%w[spike/m0])
      expect(named_words("git grep -n needle HEAD -- lib src")).to eq(%w[HEAD lib src])
      expect(named_words("git grep --no-index needle lib")).to eq(%w[lib])
      expect(named_words("git -C sub grep -in needle lib")).to eq(%w[sub lib])
    end

    it "keeps every operand of a git grep a file once an option may carry the pattern or move a value" do
      expect(named_words("git grep -f pats lib")).to eq(%w[pats lib])
      expect(named_words("git grep --file=pats lib")).to eq(%w[lib])
      expect(named_words("git grep -e needle lib")).to eq(%w[needle lib])
      expect(named_words("git grep -c needle lib")).to eq(%w[needle lib])
      expect(named_words("git grep -- needle")).to eq(%w[needle])
    end

    it "keeps every operand of another git subcommand a file" do
      expect(named_words("git log HEAD lib")).to eq(%w[HEAD lib])
      expect(named_words("git show HEAD")).to eq(%w[HEAD])
    end

    it "does not name an ag or ack pattern once the call ignores the rc files, and keeps their files" do
      expect(named_words("ag --noagrc 'a\\|b' lib")).to eq(%w[lib])
      expect(named_words("ack --noenv needle lib")).to eq(%w[lib])
      expect(named_words("ag --noagrc --path-to-ignore ign needle lib")).to eq(%w[ign needle lib])
      expect(named_words("ag --noagrc -p ign needle lib")).to eq(%w[ign needle lib])
      expect(named_words("ag --noagrc --agrc rc needle lib")).to eq(%w[rc needle lib])
      expect(named_words("ack --noenv --files-from list needle lib")).to eq(%w[list needle lib])
    end

    it "names every operand of an ag or ack that reads its rc file, which may move the pattern" do
      expect(named_words("ag needle lib")).to eq(%w[needle lib])
      expect(named_words("ack needle lib")).to eq(%w[needle lib])
    end
  end

  describe "the park's unscanned list" do
    let(:scan) { ->(_path) { Lain::Approval::Disclosure::Scanner::Count.new(regions: 0, whole: false) } }

    def unscanned(command)
      parsed = Lain::Shell::Parse.new.call(command)
      named = Lain::Shell::Named.from(parsed, cwd: "/p", home: "/home/u")
      Lain::Approval::Disclosure.of(named, parsed.stages, cwd: "/p", scan:).unscanned
    end

    it "does not name a git grep alternation, and still names the path it searches" do
      listed = unscanned("git grep -n '885098\\|2aa269' spike/m0")
      expect(listed).to include("spike/m0")
      expect(listed.grep(/885098/)).to be_empty
    end
  end
end
