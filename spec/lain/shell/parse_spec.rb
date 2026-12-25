# frozen_string_literal: true

require "shellwords"

RSpec.describe Lain::Shell::Parse do
  subject(:parse) { described_class.new }

  def result_for(command) = parse.call(command)

  it "builds no Result that leaves out its heredocs or its assignments" do
    expect do
      described_class::Result.new(source: "", stages: [], kinds: [], separators: [], redirects: [], uncovered: [],
                                  breakages: [])
    end.to raise_error(ArgumentError, /heredocs, :assignments, :compounds/)
  end

  describe "a clean literal command" do
    let(:result) { result_for("git status --short") }

    it "reconstructs its argv" do
      expect(result.stages.map(&:argv)).to eq([%w[git status --short]])
    end

    it "reports nothing broken" do
      expect(result).not_to be_broken
      expect(result.breakages).to be_empty
    end

    it "accounts for every non-whitespace byte" do
      expect(result).to be_covered
      expect(result.uncovered).to be_empty
    end
  end

  describe "a pipeline" do
    let(:result) { result_for("grep -r foo . | wc -l") }

    it "reports its stages in source order" do
      expect(result.stages.map(&:argv)).to eq([%w[grep -r foo .], %w[wc -l]])
    end

    it "orders the stages by their byte ranges" do
      expect(result.stages.map { |stage| stage.byte_range.begin }).to eq([0, 16])
    end

    it "reports the pipe as a separator it understands, so the byte is covered" do
      expect(result.separators.map(&:text)).to eq(["|"])
      expect(result).to be_covered
    end
  end

  describe "an incomplete command" do
    let(:result) { result_for("if true; then") }

    it "is reported broken" do
      expect(result).to be_broken
    end

    # The specific signal, not merely a falsy answer: tree-sitter reports a
    # zero-width MISSING node here and NO ERROR node, which is exactly the case
    # `has_error()` alone lets through.
    it "names a MISSING node, and no ERROR node" do
      expect(result.breakages.map(&:kind)).to eq([:missing_node])
    end

    it "sees a MISSING node where the raw query does" do
      raw = Lain::Ext::TreeSitter.query("if true; then", "bash", "[(ERROR) @error (MISSING) @missing]")
      expect(raw.map { |capture| capture.fetch("name") }).to eq(["missing"])
    end
  end

  describe "a dangling operator" do
    let(:result) { result_for("a &&") }

    it "is reported broken by a MISSING node, not an ERROR node" do
      expect(result).to be_broken
      expect(result.breakages.map(&:kind)).to eq([:missing_node])
    end
  end

  describe "a genuinely malformed command" do
    let(:result) { result_for(")") }

    it "is reported broken by an ERROR node" do
      expect(result.breakages.map(&:kind)).to eq([:error_node])
    end
  end

  describe "a bare dollar" do
    let(:result) { result_for("myprog $") }

    it "is not reported broken -- the grammar accepts it" do
      expect(result).not_to be_broken
    end

    # The dollar is an anonymous token, so no named node covers it. Naming the
    # exact byte is what proves the coverage check ran, rather than something
    # unrelated returning false.
    it "reports the dollar's byte as uncovered" do
      expect(result).not_to be_covered
      expect(result.uncovered).to eq([7...8])
      expect(result.source.byteslice(7, 1)).to eq("$")
    end
  end

  # The grammar splits words on `\r`, `\f` and `\v`; bash does not, because they
  # are not in its default IFS. Counting them as blank therefore reconstructed a
  # DIFFERENT VALID argv rather than a broken one -- `rm tmp/build\f-rf\f/home`
  # came back as four terms where bash passes ONE. Reporting them as uncovered is
  # what keeps the two readings from silently disagreeing.
  describe "a whitespace byte bash does not split on" do
    where(:byte, :name) { [["\r", "carriage return"], ["\f", "form feed"], ["\v", "vertical tab"]] }
    with_them do
      it "reports that name as uncovered, since only IFS separates words" do
        result = result_for("echo a#{byte}b")
        expect(result).not_to be_broken
        expect(result).not_to be_covered
        expect(result.uncovered).to eq([6...7])
        expect(result.source.byteslice(6, 1)).to eq(byte)
      end
    end

    # bash passes this as ONE argument, `tmp/build\f-rf\f/home/joel`. Note that
    # `Shellwords` is NOT the oracle here -- it splits on Ruby's `\s`, so it
    # agrees with tree-sitter and not with the shell.
    it "reports the argument-splitting case, where the two readings disagree outright" do
      result = result_for("rm tmp/build\f-rf\f/home/joel")
      expect(result).not_to be_covered
      expect(result.stages.map(&:argv)).to eq([["rm", "tmp/build", "-rf", "/home/joel"]])
      expect(result.uncovered.size).to eq(2)
    end

    it "keeps the IFS bytes blank, so an ordinary command still covers" do
      expect(result_for("echo\ta \nb")).to be_covered
    end
  end

  # tree-sitter-bash#315: `$FOO/$BAR/` yields a corrupted `command_name`
  # ("$FOO/$") with ZERO ERROR and ZERO MISSING nodes. Byte coverage is the only
  # thing that catches it, which is why no container kind may count as coverage.
  describe "the corrupted-command_name grammar bug" do
    let(:result) { result_for("$FOO/$BAR/") }

    it "is not reported broken, because the grammar reports no error at all" do
      expect(result).not_to be_broken
    end

    it "still reports the swallowed dollar as uncovered" do
      expect(result).not_to be_covered
      expect(result.uncovered).to eq([5...6])
      expect(result.source.byteslice(5, 1)).to eq("$")
    end
  end

  describe "a numeric argument" do
    let(:result) { result_for("head -20 file") }

    it "is not silently dropped, even though it is a `number` node and not a `word`" do
      expect(result.stages.map(&:argv)).to eq([%w[head -20 file]])
    end

    it "is covered" do
      expect(result).to be_covered
    end
  end

  describe "the length cap" do
    let(:command) { "echo #{"a" * described_class::MAX_BYTES}" }
    let(:result) { result_for(command) }

    it "refuses rather than truncates" do
      expect(command.bytesize).to be > described_class::MAX_BYTES
      expect(result.breakages.map(&:kind)).to eq([:too_long])
    end

    it "issues no query at all" do
      allow(Lain::Ext::TreeSitter).to receive(:query).and_call_original
      result
      expect(Lain::Ext::TreeSitter).not_to have_received(:query)
    end

    it "claims no coverage, since nothing was parsed" do
      expect(result).not_to be_covered
      expect(result.stages).to be_empty
    end

    # The byte facts, not just the predicate: a refusal reports the WHOLE command
    # as unaccounted for, so `uncovered` stays honest even read on its own.
    it "reports every byte as unaccounted for" do
      expect(result.uncovered).to eq([0...command.bytesize])
    end

    it "accepts a command exactly at the cap" do
      exact = "echo #{"a" * (described_class::MAX_BYTES - 5)}"
      expect(exact.bytesize).to eq(described_class::MAX_BYTES)
      expect(result_for(exact)).not_to be_broken
    end
  end

  describe "invalid encoding" do
    let(:command) { (+"echo \xff\xfe").force_encoding(Encoding::UTF_8) }
    let(:result) { result_for(command) }

    it "is reported broken rather than raising" do
      expect { result }.not_to raise_error
      expect(result).to be_broken
    end

    it "names the encoding, and does not claim coverage" do
      expect(result.breakages.map(&:kind)).to eq([:unparseable])
      expect(result).not_to be_covered
    end

    # A parse that got as far as the query keeps the command it was given, so a
    # journal line can still say WHAT was refused. Only an argument that was
    # never usable as a source loses it.
    it "keeps the source it was handed" do
      expect(result.source).to eq(command)
      expect(result.uncovered).to eq([0...command.bytesize])
    end

    # A raise escaping this object becomes an agent-visible crash, so anything
    # the ext throws -- anticipated or not -- has to land as a breakage.
    it "reports an unanticipated ext failure as broken too" do
      allow(Lain::Ext::TreeSitter).to receive(:query).and_raise(RuntimeError, "abi drift")
      broken = result_for("ls")
      expect(broken.breakages.map(&:kind)).to eq([:unparseable])
      expect(broken).not_to be_covered
    end
  end

  # `#dup` and `#bytesize` are messages a non-String does not answer, and they
  # run before the query does -- so the rescue has to sit outside them too.
  describe "an argument that is not a String" do
    where(:argument) { [[nil], [42], [:ls], [[]], [{ a: 1 }]] }
    with_them do
      it "refuses that argument rather than raising" do
        result = nil
        expect { result = parse.call(argument) }.not_to raise_error
        expect(result.breakages.map(&:kind)).to eq([:unparseable])
        expect(result).not_to be_covered
        expect(result.stages).to be_empty
      end
    end

    # The one path where `uncovered` alone lies: there is no source, so there
    # are no bytes to report, and `uncovered.empty?` reads as "all accounted
    # for". `covered?` is the question to ask -- it consults the breakages.
    it "reports an EMPTY uncovered, which is why covered? is the predicate to trust" do
      result = parse.call(nil)
      expect(result.source).to eq("")
      expect(result.uncovered).to be_empty
      expect(result).not_to be_covered
    end
  end

  # Honest for a mechanism -- the grammar really does lex it as an ordinary word
  # -- and a hazard for whoever execs the result, since exec refuses a NUL.
  describe "a NUL byte" do
    it "parses clean into an ordinary argv term" do
      result = result_for("echo a\0b")
      expect(result).not_to be_broken
      expect(result).to be_covered
      expect(result.stages.map(&:argv)).to eq([["echo", "a\0b"]])
    end
  end

  describe "structural node kinds" do
    it "reports command substitution by kind, and covers its bytes" do
      result = result_for("echo $(id)")
      expect(result.kinds).to include("command_substitution")
      expect(result).to be_covered
    end

    it "reconstructs the substitution as ONE term, not its inner words" do
      expect(result_for("echo $(id)").stages.map(&:argv)).to eq([["echo", "$(id)"]])
    end

    it "reports expansion, redirection and assignment by kind" do
      expect(result_for("echo ${FOO}").kinds).to include("expansion")
      expect(result_for("cat < f").kinds).to include("file_redirect")
      expect(result_for("FOO=1 ls").kinds).to include("variable_assignment")
      expect(result_for("diff <(a) <(b)").kinds).to include("process_substitution")
    end

    it "reports the plain kinds a literal command is made of" do
      expect(result_for("ls -la").kinds).to include("command", "command_name", "word")
    end
  end

  # These keywords are anonymous tokens WHEN THEY LEAD, so a compound statement
  # written plainly cannot reach full coverage. That is the whole of the claim --
  # it is not a guarantee that compound syntax can never hide, and the kind
  # allowlist is NOT total. See `describe "the coverage signal's limit"` below:
  # a leading word the grammar does not model as a keyword degrades its tail to
  # ordinary `word` nodes, and `time if true; then ls; fi` is fully covered.
  describe "compound syntax, written plainly" do
    {
      "for f in a b; do echo x; done" => "for",
      "f() { ls; }" => "(",
      "! ls" => "!",
      "case x in a) ls;; esac" => "case"
    }.each do |command, keyword|
      it "leaves #{keyword.inspect} of #{command.inspect} uncovered" do
        result = result_for(command)
        expect(result).not_to be_covered
        uncovered_text = result.uncovered.map { |span| result.source.byteslice(span.begin, span.size) }
        expect(uncovered_text.join).to include(keyword)
      end
    end

    it "leaves a for loop's own do and done uncovered, where the loop reading expects them" do
      result = result_for("for f in a b; do echo x; done")
      expect(result.uncovered.map { result.source.byteslice(_1) }).to eq(%w[for f in do done])
    end
  end

  describe "a compound statement whose keywords the grammar places" do
    ["if a; then b; elif c; then d; else e; fi", "while read f; do wc; done < l", "until x; do y; done",
     "(cd sub && ls) ; cat a.txt", "{ cat a; } > o"].each do |command|
      it "covers every byte of #{command.inspect} and reads each inner command as a stage" do
        result = result_for(command)
        expect(result).to be_covered
        expect(result.stages).not_to be_empty
      end
    end

    it "does not count a keyword inside a command, where the grammar folded a compound into an argument" do
      expect(result_for("time (echo hi)")).not_to be_covered
    end

    it "reports each subshell, brace group, loop and if by its kind and span" do
      result = result_for("(cd x && ls); while true; do { cat a; }; done; if a; then b; fi")
      expect(result.compounds.map { [_1.kind, result.source.byteslice(_1.byte_range)] }).to eq(
        [["subshell", "(cd x && ls)"], ["while_statement", "while true; do { cat a; }; done"],
         ["compound_statement", "{ cat a; }"], ["if_statement", "if a; then b; fi"]]
      )
    end

    it "gives a redirect after a compound statement to no stage, since bash applies it to the whole" do
      ["(cat a) > o", "{ cat a; } > o", "while true; do cat a; done > o", "if a; then cat b; fi > o"].each do |command|
        result = result_for(command)
        expect(result.stages.flat_map(&:redirects)).to be_empty, command
        expect(result.redirects.map(&:target)).to eq(["o"]), command
      end
    end
  end

  # What the argv IS and is NOT, pinned so the object that runs it cannot be
  # surprised. Reconstruction is faithful to the tree, not to a shell: it does
  # the word splitting a shell does, and none of the interpretation.
  describe "argv reconstruction" do
    it "joins a concatenation into one term, as a shell passes it" do
      expect(result_for("find . -exec rm {} +").stages.map(&:argv))
        .to eq([["find", ".", "-exec", "rm", "{}", "+"]])
    end

    it "joins mixed quoting into one term rather than three" do
      expect(result_for(%(echo a"b"c)).stages.map(&:argv)).to eq([["echo", %(a"b"c)]])
    end

    it "does NOT strip quotes -- the term carries them exactly as written" do
      expect(result_for("echo 'a b'").stages.map(&:argv)).to eq([["echo", "'a b'"]])
      expect(result_for(%(echo "a b")).stages.map(&:argv)).to eq([["echo", %("a b")]])
    end

    # A redirection is a term when the command node encloses it and is dropped
    # when it does not -- and in the dropping case an ordinary WORD goes with it.
    # No reading of the argv alone recovers that; `kinds` is the only tell.
    it "keeps a leading redirection as a term" do
      result = result_for("> out echo hi")
      expect(result.stages.map(&:argv)).to eq([["> out", "echo", "hi"]])
      expect(result.kinds).to include("file_redirect")
    end

    it "silently drops the word after a trailing redirection" do
      result = result_for("echo a >b c")
      expect(result.stages.map(&:argv)).to eq([%w[echo a]])
      expect(result.kinds).to include("file_redirect", "redirected_statement")
    end

    it "drops both sides of a surrounding redirection" do
      result = result_for("cat < in > out")
      expect(result.stages.map(&:argv)).to eq([["cat"]])
      expect(result.kinds).to include("file_redirect")
    end

    # An empty argv is an ArgumentError in Open3, so it must not be reachable:
    # the `id` of `FOO=$(id)` is a command node nested in a terminal, which makes
    # it that terminal's innards rather than a stage of this command line.
    describe "a command swallowed by a terminal" do
      it "is not reported as a stage with an empty argv" do
        expect(result_for("FOO=$(id)").stages).to be_empty
        expect(result_for("cat < $(id)").stages.map(&:argv)).to eq([["cat"]])
      end

      it "still reports the kinds that say what happened" do
        expect(result_for("FOO=$(id)").kinds).to include("command_substitution", "variable_assignment")
      end
    end

    # Captures arrive flat and a query can report one node twice; the lookups
    # keyed by capture must not trip on two spans that compare equal.
    describe "a capture the query reports twice" do
      it "still reads the redirect's descriptor and target" do
        allow(Lain::Ext::TreeSitter).to receive(:query).and_wrap_original do |original, *args|
          captures = original.call(*args)
          repeated = captures.select { |capture| capture.fetch("name").start_with?("redirect_") }
          captures + repeated.map(&:dup)
        end
        result = result_for("echo hi 2>/dev/null")
        expect(result.breakages).to be_empty
        expect(result.redirects.map(&:descriptor)).to eq(["2"])
      end
    end

    # A terminal that starts where a command starts and runs past it holds that
    # command as its innards; one of the very same range does not.
    describe "a terminal beginning where a command does" do
      def stages_given(*captures)
        allow(Lain::Ext::TreeSitter).to receive(:query).and_return(captures.map do |name, from, to|
          { "name" => name, "start" => from, "end" => to, "text" => "ls -l".byteslice(from...to) }
        end)
        result_for("ls -l").stages.map(&:argv)
      end

      it "swallows the command when it runs longer" do
        expect(stages_given(["command", 0, 2], ["word", 0, 5])).to be_empty
      end

      it "leaves a command it exactly matches a stage" do
        expect(stages_given(["command", 0, 2], ["word", 0, 2])).to eq([["ls"]])
      end
    end

    it "never yields an empty argv, across a hostile corpus" do
      [
        "FOO=$(id)", "cat < $(id)", "FOO=1", "echo $(id)", "diff <(a) <(b)",
        "echo ${FOO:-$(id)}", "echo $((1+1))", "cat <<EOF\nhi\nEOF", "> out",
        "f() { ls; }", "(cd /tmp && ls)", "time { echo a; } | wc", "! ls", ""
      ].each do |command|
        argvs = result_for(command).stages.map(&:argv)
        expect(argvs).to all(satisfy { |argv| !argv.empty? }), "#{command.inspect} gave #{argvs.inspect}"
      end
    end

    it "matches Shellwords on the plain literal commands, where both apply" do
      ["git status --short", "ls -la", "head -20 file", "bundle exec rspec", "rm -rf tmp/build"].each do |command|
        expect(result_for(command).stages.map(&:argv)).to eq([Shellwords.split(command)]), command
      end
    end
  end

  # tree-sitter's own docs state that an `(ERROR)` query does not match MISSING
  # nodes, and `has_error()` alone was already measured letting `")"`, `"def"`,
  # `"1 +"` and `"[1,"` through as silent zero-matches. Both node types, one
  # query -- pinned here so a simplification has to break a spec.
  describe "the query" do
    it "asks for ERROR and MISSING together" do
      expect(described_class::QUERY).to include("(ERROR)").and include("(MISSING)")
    end

    it "binds one capture per reported kind, so a capture name IS the node kind" do
      described_class::KINDS.each { |kind| expect(described_class::QUERY).to include("(#{kind}) @#{kind}") }
    end
  end

  # The limit of the coverage signal, pinned so nobody re-derives a guarantee
  # from the code's silence. tree-sitter-bash does not model `time` as a keyword,
  # so a leading word the grammar does not know degrades its whole tail to plain
  # `word` nodes in an ordinary `command` -- full coverage, no breakage, and the
  # blandest kind set the grammar can produce. `time { echo PWNED; }` is the
  # command the plan singled out, and this object carries NO signal for it. The
  # answer is a name denylist one layer up, not a heuristic in here.
  describe "the coverage signal's limit -- a leading word the grammar does not model" do
    {
      "time { echo PWNED; }" => [["time", "{", "echo", "PWNED"], ["}"]],
      "time rm -rf /tmp/x" => [%w[time rm -rf /tmp/x]],
      "time if true; then ls; fi" => [%w[time if true], %w[then ls], %w[fi]]
    }.each do |command, argv|
      it "reports #{command.inspect} as neither broken nor uncovered" do
        result = result_for(command)
        expect(result).not_to be_broken
        expect(result).to be_covered
        expect(result.stages.map(&:argv)).to eq(argv)
      end

      it "reports only the blandest kinds for #{command.inspect}, so a kind allowlist cannot catch it" do
        expect(result_for(command).kinds - %w[program list pipeline command command_name word]).to be_empty
      end
    end

    it "catches a subshell only because its parentheses are still anonymous" do
      expect(result_for("time (echo hi)")).not_to be_covered
    end

    # `time` is not special; it is one of twelve reserved words that reach a
    # clean report as a leading token. `coproc` is the other one that matters,
    # because bash really does run its argument -- benign here only because no
    # `coproc` binary exists, unlike `/usr/bin/time`.
    it "reports the same clean result for every reserved word that leads" do
      ["}", "coproc", "do", "done", "elif", "else", "esac", "fi", "in", "then", "time", "]]"].each do |word|
        result = result_for("#{word} rm x")
        expect(result).not_to be_broken, word
        expect(result).to be_covered, word
      end
    end

    # The check a verdict builds on top of this MUST read every stage's head.
    # `time` reaches a later stage through `;`, `|` and `&&` alike, and reading
    # only `stages.first` misses all three.
    {
      "echo hi; time { rm x; }" => %w[echo time }],
      "ls | time rm x" => %w[ls time],
      "true && time rm -rf /tmp/x" => %w[true time]
    }.each do |command, heads|
      it "puts `time` in a NON-leading stage for #{command.inspect}" do
        result = result_for(command)
        expect(result).to be_covered
        expect(result.stages.map { |stage| stage.argv.first }).to eq(heads)
        expect(result.stages.first.argv.first).not_to eq("time")
      end
    end
  end

  describe "the reported kinds" do
    it "never leak the parser's own bookkeeping captures" do
      kinds = result_for("ls | wc; if true; then ls; fi").kinds
      expect(kinds).not_to include("error", "missing", "separator")
      expect(kinds - described_class::KINDS).to be_empty
    end
  end

  describe "the reported separators" do
    it "collects every operator it understands, in source order" do
      expect(result_for("a && b || c; d & e | f").separators.map(&:text)).to eq(["&&", "||", ";", "&", "|"])
    end

    # Counting cannot tell a caller which stage is downstream of a pipe: `ls &`
    # is one stage and one separator, and `time { echo a; } | wc` is THREE stages
    # against `[";", "|"]`. Only the byte ranges order the two lists.
    it "carries a byte range, so a caller can interleave them with the stages" do
      result = result_for("time { echo a; } | wc")
      expect(result.stages.size).to eq(3)
      expect(result.separators.map(&:text)).to eq([";", "|"])
      expect(result.separators.map { |sep| result.source.byteslice(sep.byte_range.begin, sep.byte_range.size) })
        .to eq([";", "|"])
    end

    it "places the pipe between the stages it joins" do
      result = result_for("grep foo . | wc -l")
      pipe = result.separators.first.byte_range.begin
      expect(result.stages.first.byte_range.end).to be <= pipe
      expect(result.stages.last.byte_range.begin).to be >= pipe
    end
  end

  describe "the result value" do
    # Every path, not just the two that used to be asserted -- the over-cap
    # Breakage is a shared CONSTANT, so an unfrozen detail on it is one `<<`
    # away from poisoning every later parse in the process.
    {
      "a clean parse" => "git status --short",
      "a MISSING node" => "if true; then",
      "an ERROR node" => ")",
      "incomplete coverage" => "myprog $",
      "an unparseable command" => (+"echo \xff\xfe").force_encoding(Encoding::UTF_8),
      "a non-String argument" => nil
    }.each do |label, command|
      it "is deeply frozen after #{label}" do
        expect(parse.call(command)).to be_deeply_frozen
      end
    end

    it "is deeply frozen after an over-cap refusal" do
      expect(result_for("echo #{"a" * described_class::MAX_BYTES}")).to be_deeply_frozen
    end

    it "freezes every breakage detail, including the shared over-cap constant" do
      expect(described_class::TOO_LONG.detail).to be_frozen
      ["if true; then", ")", "echo #{"a" * described_class::MAX_BYTES}"].each do |command|
        expect(result_for(command).breakages.map(&:detail)).to all(be_frozen)
      end
    end
  end

  # A redirect is reported with its parts apart, and on the stage it belongs to,
  # so a verdict can tell a discard from a write without re-reading the source.
  describe "redirects" do
    def redirect_of(command) = result_for(command).redirects.sole

    it "reports a descriptor, an operator and a target as separate parts" do
      expect(redirect_of("ls missing 2>/dev/null"))
        .to have_attributes(descriptor: "2", operator: ">", target: "/dev/null", extra_words: [])
    end

    it "reports an unwritten descriptor as empty" do
      expect(redirect_of("cat a >/dev/null")).to have_attributes(descriptor: "", operator: ">", target: "/dev/null")
    end

    it "reads &> as one operator, not as a separator" do
      result = result_for("ls missing &>/dev/null")
      expect(result.redirects.sole).to have_attributes(descriptor: "", operator: "&>", target: "/dev/null")
      expect(result.separators).to be_empty
    end

    it "reports a word after the target, which the argv drops" do
      result = result_for("echo a >/dev/null b")
      expect(result.redirects.sole).to have_attributes(target: "/dev/null", extra_words: ["b"])
      expect(result.stages.sole.argv).to eq(%w[echo a])
    end

    it "keeps a trailing redirect off the argv and on the stage it follows" do
      stage = result_for("ls missing 2>/dev/null").stages.sole
      expect(stage.argv).to eq(%w[ls missing])
      expect(stage.redirects.map(&:target)).to eq(["/dev/null"])
    end

    it "puts each redirect on its own stage of a pipeline" do
      stages = result_for("ls missing 2>/dev/null | wc -l").stages
      expect(stages.map { |stage| stage.redirects.map(&:descriptor) }).to eq([["2"], []])
    end

    it "gives no stage a redirect that follows an operator" do
      result = result_for("ls && 2>/dev/null\npwd")
      expect(result.stages.map(&:redirects)).to eq([[], []])
      expect(result.redirects.map(&:text)).to eq(["2>/dev/null"])
    end

    it "puts a leading redirect on the stage that encloses it" do
      stage = result_for(">/dev/null ls").stages.sole
      expect(stage.redirects.sole.byte_range.end).to be <= stage.byte_range.end
    end

    it "refuses to place redirects with no block to accept them, redirect or not" do
      expect(["ls", "ls 2>/dev/null"].map { |command| raises_without_block?(result_for(command)) }).to eq([true, true])
    end

    def raises_without_block?(result)
      result.redirects_placed?
      false
    rescue ArgumentError
      true
    end

    it "reports no redirects for a command without one" do
      result = result_for("ls -la")
      expect(result.redirects).to be_empty
      expect(result.stages.sole.redirects).to be_empty
    end
  end

  describe "an empty command" do
    it "is not broken and has no stages" do
      result = result_for("")
      expect(result).not_to be_broken
      expect(result).to be_covered
      expect(result.stages).to be_empty
    end
  end
end
