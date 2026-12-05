# frozen_string_literal: true

# What one parked call draws. {Lain::Frontend::Neovim::ApprovalView}'s own spec reaches it through a real queue;
# this one holds what a view cannot arrange: pairs of calls a closed row must tell apart, and each element of the
# row on its own.
RSpec.describe Lain::Frontend::Neovim::ApprovalView::Row do
  let(:mark) { /\[\+(\d+)\]/ }
  let(:fold) { Lain::Frontend::Neovim::Fold }
  let(:queue) { Lain::Approval::Parked::Queue }
  let(:box) { Lain::Confine::Sandbox::Containment }

  def pending(tool: "bash", input: {}, who: nil, containment: box::NONE, notes: [], outstanding: queue::Outstanding::NONE,
              mask: nil, cwd: Dir.pwd, label: nil)
    call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: tool, input:)
    identity = who ? Lain::Requester.new(name: who) : Lain::Requester.main
    identity = called(identity, label) if label
    extras = mask ? { mask: } : {}
    queue::Pending.new(effect: call, identity:, clock: -> { 0.0 }, wall: -> { Time.at(0).utc }, containment:, notes:,
                       outstanding:, cwd:, **extras)
  end

  # A requester whose label is whatever the example needs, which a real one's name never can be.
  def called(identity, label)
    SimpleDelegator.new(identity).tap { |named| named.define_singleton_method(:to_s) { label } }
  end

  def row(**options)
    held = pending(**options)
    described_class.new(held, held.call_face)
  end

  def bash(command, **) = pending(input: { "command" => command }, **)

  # The first line as a window of that many columns shows it.
  def seen(held, columns) = described_class.new(held, held.call_face).lines.first[0, columns]

  it "draws a short row as the one line that is the whole of it" do
    lines = row(tool: "write", input: { "path" => "a.rb" }).lines

    expect(lines.size).to eq(1)
    expect(lines.first).to start_with("agent  ").and include("write(")
  end

  it "keeps the whole row beneath a digested first line, byte for byte" do
    long = row(input: { "command" => "echo #{"x" * 200}" })
    rebuilt = long.lines.drop(1).map { |line| line.delete_prefix(fold::INDENT) }.join

    expect(long.lines.first.length).to be <= fold::WIDTH
    expect(rebuilt).to eq(long.summary)
  end

  it "reads only a window around each cut of a command of a megabyte of escapes" do
    seen = []
    allow(fold).to receive(:window).and_wrap_original do |original, *args|
      original.call(*args).tap { |slice, _| seen << slice.length }
    end

    row(input: { "command" => "\e" * 500_000 }).head

    expect(seen).not_to be_empty
    expect(seen.max).to be <= fold::SPAN * 2
  end

  it "writes the whole of a 4 KB row beneath its digest, not a cut of it" do
    long = row(input: { "command" => "#{"ab" * 1000}END", "timeout" => 5 })
    rebuilt = long.lines.drop(1).map { |line| line.delete_prefix(fold::INDENT) }.join

    expect(long.summary.length).to be > 2000
    expect(rebuilt).to eq(long.summary)
    expect(rebuilt).to include("END")
  end

  it "puts what y does before the release, and the release before the call, so nothing that can grow comes first" do
    path = "/srv/app/config/a.env"
    head = row(tool: "read_file", input: { "path" => path }, containment: box::ABLE,
               outstanding: queue::Outstanding.new(path:, regions: [1])).head

    expect(head.index("y runs it contained")).to be < head.index("1 region")
    expect(head.index("1 region")).to be < head.index("read_file")
  end

  describe "a pair of calls a closed row must tell apart" do
    box = Lain::Confine::Sandbox::Containment
    deep = "cd /srv/app/packages/backend/src && "
    env = "FOO=1 BAR=2 BAZ=3 QUX=4 QUUX=5 CORGE=6 GRAULT=7 "
    long_who = "implementer-of-the-billing-webhook-retry-queue"
    deep_path = "/home/u/dev/company/monorepo/packages/backend/services/billing/config/production/a.env"

    pairs = {
      "a comment and a newline" => [{ input: { "command" => "echo ok # rm -rf lib" } },
                                    { input: { "command" => "echo ok #\nrm -rf lib" } }],
      "two redirects" => [{ input: { "command" => "sh < ./safe.sh 2>&1 | tee a.log | tail" } },
                          { input: { "command" => "sh < ./wipe.sh 2>&1 | tee a.log | tail" } }],
      "two sql files" => [{ input: { "command" => "psql mydb < seeds/a.sql && echo finished" } },
                          { input: { "command" => "psql mydb < drop/all.sql && echo finished" } }],
      "a comparison" => [{ input: { "command" => "awk '$1 < 5' a.txt; echo ok and then some" } },
                         { input: { "command" => "awk '$1 < 5' a.txt; rm -rf a.txt and more" } }],
      "a shared deep prefix" => [{ input: { "command" => "#{deep}git status" } },
                                 { input: { "command" => "#{deep}rm -rf .env" } }],
      "two working directories" => [{ input: { "command" => "rm -rf build", "cwd" => "/a/p" } },
                                    { input: { "command" => "rm -rf build", "cwd" => "/a" } }],
      "two paths" => [{ tool: "write_file", input: { "path" => "lib/lain/frontend/a.rb", "content" => "x" * 50 } },
                      { tool: "write_file", input: { "path" => "lib/lain/frontend/b.rb", "content" => "x" * 50 } }],
      "two bash inputs with no command" => [{ input: { "cmd" => "a" } }, { input: { "cmd" => "rm -rf x" } }],
      "long env prefixes" => [{ input: { "command" => "#{env}npm test" } },
                              { input: { "command" => "#{env}npm publish" } }],
      "two sudo users" => [{ input: { "command" => "sudo -u deploy rm -rf /srv/app/cache" } },
                           { input: { "command" => "sudo -u root rm -rf /srv/app/cache" } }],
      "two quotings" => [{ input: { "command" => %(echo "a b" > out) } },
                         { input: { "command" => "echo 'a b' > out" } }],
      "a lookalike letter" => [{ input: { "command" => "cat а.env" } }, { input: { "command" => "cat a.env" } }],
      "a tab and a space" => [{ input: { "command" => "echo a\tb" } }, { input: { "command" => "echo a b" } }],
      "a carriage return" => [{ input: { "command" => "echo ok\rrm -rf x" } },
                              { input: { "command" => "echo ok rm -rf x" } }],
      "an escape" => [{ input: { "command" => "echo \e[2K" } }, { input: { "command" => "echo [2K" } }],
      "4 KB differing in the middle" => [{ input: { "command" => "#{"a" * 2000}X#{"b" * 2000}" } },
                                         { input: { "command" => "#{"a" * 2000}Y#{"b" * 2000}" } }],
      "two deep reads" => [{ tool: "read_file", input: { "path" => deep_path } },
                           { tool: "read_file", input: { "path" => deep_path.sub("a.env", "b.env") } }],
      "two tools on one path" => [{ tool: "edit_file", input: { "path" => "lib/a.rb" } },
                                  { tool: "write_file", input: { "path" => "lib/a.rb" } }],
      "two long requesters" => [{ who: long_who, input: { "command" => "rm -rf .env" } },
                                { who: long_who.sub("queue", "quote"), input: { "command" => "rm -rf .env" } }],
      "two region counts on a deep path" => [
        { tool: "read_file", input: { "path" => deep_path },
          outstanding: Lain::Approval::Parked::Queue::Outstanding.new(path: deep_path, regions: [1, 2]) },
        { tool: "read_file", input: { "path" => deep_path },
          outstanding: Lain::Approval::Parked::Queue::Outstanding.new(path: deep_path, regions: [1]) }
      ],
      "a plain call and a ported one" => [{ input: { "command" => "cargo fetch" }, containment: box::ABLE },
                                          { input: { "command" => "cargo fetch" },
                                            containment: box::ABLE.with(ports: [443]) }],
      "contained, off and unable" => [{ input: { "command" => "cat .env" }, containment: box::OFF },
                                      { input: { "command" => "cat .env" }, containment: box.unable("no bwrap") }],
      "two short reasons" => [{ input: { "command" => "ls" }, notes: ["one"] },
                              { input: { "command" => "ls" }, notes: ["two"] }],
      "a long reason after the command" => [{ input: { "command" => "rm -rf a" }, notes: ["r" * 80] },
                                            { input: { "command" => "rm -rf b" }, notes: ["r" * 80] }],
      "two reads of one secret file" => [{ input: { "command" => "cat .env" }, containment: box::ABLE },
                                         { input: { "command" => "rm -rf .env" }, containment: box::ABLE }]
    }

    # A closed row shows its first line, so two calls that part must part there, or the row must say at the place
    # it is hidden that something is, and how much.
    widths = [80, 110]

    it "parts, or marks the place and the count that it hides, in the first 80 and 110 columns" do
      verdicts = pairs.flat_map do |name, (one, other)|
        widths.map do |columns|
          heads = [one, other].map { seen(pending(**_1), columns) }
          marked = heads.all? { |head| marked?(head) }
          [name, columns, heads.uniq.size == 2 || marked]
        end
      end

      expect(verdicts.reject(&:last)).to eq([])
    end

    it "shows what y does in every closed row, at both widths" do
      pairs.each do |name, (one, _)|
        held = pending(**one)
        expected = Lain::Frontend::ApprovalPolicy.short_choice(held)
        next unless expected

        widths.each { |columns| expect(seen(held, columns)).to include(expected), "#{name} at #{columns}" }
      end
    end
  end

  describe "#glimpse" do
    it "quotes the command, elides its middle so the tail shows, and counts what it hid" do
      shown = row(input: { "command" => "#{"a" * 200}TAIL" }).glimpse(40)

      expect(shown.length).to be <= 40
      expect(shown).to start_with('bash "a').and end_with('aTAIL"')
      inner = shown[/\Abash "(.*)"( \[\+\d+\])?\z/m, 1]
      expect(inner.sub(mark, "").length + inner[mark, 1].to_i).to eq(204)
    end

    it "draws a newline, a tab, a carriage return and an escape each as its own visible mark" do
      shown = row(input: { "command" => "a\nb\tc\rd\ee" }).glimpse(60)

      expect(shown).to eq('bash "a\nb\tc\rd\ee"')
    end

    it "draws a non-ASCII letter as an escape, so a lookalike is not read as the letter it imitates" do
      expect(row(input: { "command" => "cat \u0430" }).glimpse(60)).to eq('bash "cat \u0430"')
    end

    it "escapes the backslash, so no typed text draws as an escape" do
      typed = row(input: { "command" => 'echo \n \u0430 \x01' }).glimpse(60)
      real = row(input: { "command" => "echo \n \u0430 \u0001" }).glimpse(60)

      expect(typed).to eq('bash "echo \\\\n \\\\u0430 \\\\x01"')
      expect(typed).not_to eq(real)
    end

    it "escapes the quote and the opening of a mark, so neither can be typed" do
      expect(row(input: { "command" => 'say "hi" [+3]' }).glimpse(60)).to eq('bash "say \\"hi\\" \\[+3]"')
    end

    it "keeps a typed cwd lookalike apart from the working directory the input names" do
      typed = row(input: { "command" => 'rm x in "/a"' }).glimpse(60)
      named = row(input: { "command" => "rm x", "cwd" => "/a" }).glimpse(60)

      expect(typed).not_to eq(named)
      expect(named).to eq('bash "rm x" in "/a"')
    end

    it "keeps shell text with a less-than sign whole" do
      expect(row(input: { "command" => "psql db < seeds.sql" }).glimpse(60)).to eq('bash "psql db < seeds.sql"')
    end

    it "keeps lain's placeholder whole at a cut, or drops it, and never splits it" do
      token = "ghp_#{"Q" * 36}"
      masking = ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: [token]) }

      (24..44).each do |width|
        shown = row(input: { "command" => "#{"x" * 10}#{token}#{"y" * 10}" }, mask: masking).glimpse(width)

        expect(shown.gsub(/<redacted:\d+>/, "").gsub(/\[\+\d+\]/, "")).not_to match(/[<>]|redacted|:\d/)
      end
    end

    it "never draws a command or a working directory the mask would withhold" do
      token = "ghp_#{"Q" * 36}"
      masking = ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: [token]) }
      held = row(input: { "command" => "echo #{token}", "cwd" => "/srv/#{token}", "env" => "K=#{token}" },
                 mask: masking)

      expect(held.glimpse(80)).not_to include(token)
      expect(held.glimpse(80)).to include("<redacted")
      expect(held.head).not_to include(token)
    end

    it "names the working directory an input carries, and counts it as hidden when the room has none" do
      call = row(input: { "command" => "rm -rf build", "cwd" => "/a/p" })

      expect(call.glimpse(60)).to eq('bash "rm -rf build" in "/a/p"')
      expect(call.glimpse(60, cwd: false)).to eq('bash "rm -rf build" [+4]')
    end

    it "shows a bash input with no command as the input" do
      expect(row(input: { "cmd" => "rm -rf x" }).glimpse(60)).to include("cmd", "rm -rf x")
    end

    it "counts every other key of the input, whatever it is called: N is the characters of its key and value" do
      shown = row(tool: "write_file", input: { "path" => "a.rb", "content" => "z" * 99, "mode" => 7 }).glimpse(60)

      expect(shown).to eq(%(write_file "a.rb" [+#{7 + 99 + 4 + "7".length}]))
    end

    it "counts a bash timeout the command does not carry" do
      expect(row(input: { "command" => "ls", "timeout" => 600 }).glimpse(60)).to eq('bash "ls" [+10]')
    end

    it "gives a tool that names a path its tail rather than the input" do
      shown = row(tool: "write_file", input: { "path" => "lib/lain/frontend/a.rb" }).glimpse(40)

      expect(shown).to start_with('write_file "').and end_with('frontend/a.rb"')
    end

    it "draws the session's own directory when the input names none and it is not the chat's, so worktrees differ" do
      one = row(input: { "command" => "rm x" }, cwd: "/wt/one")
      two = row(input: { "command" => "rm x" }, cwd: "/wt/two")
      here = row(input: { "command" => "rm x" }, cwd: Dir.pwd)

      expect(one.glimpse(60)).to eq('bash "rm x" in "/wt/one"')
      expect(one.head).not_to eq(two.head)
      expect(here.glimpse(60)).to eq('bash "rm x"')
    end

    it "draws the session's directory only for a call that names a relative path there" do
      expect(row(input: { "command" => "pwd" }, cwd: "/wt/one").glimpse(60)).to eq('bash "pwd"')
    end

    it "draws the session's directory for a relative path of another tool, and for a path that is not valid text" do
      relative = row(tool: "write_file", input: { "path" => "lib/a.rb" }, cwd: "/wt/one").glimpse(60)
      invalid = described_class.new(pending(tool: "write_file", input: { "path" => "a\xFF.rb" }, cwd: "/wt/one"), "x")

      expect(relative).to eq('write_file "lib/a.rb" in "/wt/one"')
      expect(invalid.glimpse(60)).to eq('write_file "a\\xFF.rb" in "/wt/one"')
    end

    it "counts the session's directory when the room has none for it" do
      expect(row(input: { "command" => "rm x" }, cwd: "/wt/one").glimpse(60, cwd: false)).to eq('bash "rm x" [+7]')
    end

    it "spells a private-use character out, so it is not read as the byte it shares a code with" do
      typed = row(input: { "command" => "a\u{F00AB}b" }).glimpse(60)
      byte = row(input: { "command" => "a\xABb" }).glimpse(60)
      other = row(input: { "command" => "a\u{F0100}b" }).glimpse(60)

      expect([typed, byte, other]).to eq(['bash "a\\u{F00AB}b"', 'bash "a\\xABb"', 'bash "a\\u{F0100}b"'])
    end

    it "draws a UTF-16 command, and an invalid byte in a path, without raising" do
      wide = row(input: { "command" => "ls /tmp".encode(Encoding::UTF_16LE) }).glimpse(60)
      held = pending(tool: "write_file", input: { "path" => "a\xFF.rb" })
      path = described_class.new(held, "write_file(...)").glimpse(60)

      expect([wide, path]).to eq(['bash "ls /tmp"', 'write_file "a\\xFF.rb"'])
    end

    it "counts an input key that is empty" do
      expect(row(input: { "command" => "ls", "" => "xyz" }).glimpse(60)).to eq('bash "ls" [+3]')
    end

    it "draws a command held as bytes that are valid text, and one whose keys are symbols" do
      binary = row(input: { "command" => "ls \xE2\x82\xAC".b }).glimpse(60)
      symbols = row(input: { command: "ls", cwd: "/a" }).glimpse(60)

      expect([binary, symbols]).to eq(['bash "ls \\u20AC"', 'bash "ls" in "/a"'])
    end

    it "shows an input whose command is not text as the input" do
      expect(row(input: { "command" => 5 }).glimpse(60)).to eq('bash "{\\"command\\" => 5}"')
    end

    it "elides a path from its middle with the end kept longer, so the file shows" do
      shown = row(tool: "write_file", input: { "path" => "lib/lain/frontend/neovim/approval_view/row.rb" }).glimpse(46)

      expect(shown).to end_with('approval_view/row.rb"')
    end

    it "gives a working directory a share of the room, leaving the command its start and its end" do
      shown = row(input: { "command" => "rm -rf build", "cwd" => "/home/u/dev/company/monorepo/packages" }).glimpse(60)

      expect(shown.length).to be <= 60
      expect(shown).to start_with('bash "rm -rf build" in "/h').and match(mark)
    end

    it "draws a target that fits even where the room is less than the least it would be elided to" do
      expect(row(input: { "command" => "pwd" }).glimpse(12)).to eq('bash "pwd"')
    end

    it "writes the tool's name and the requester's label with their controls and quotes escaped" do
      odd = row(tool: "we\nird", label: "a\"b\nc", input: { "x" => "y" })

      expect(odd.glimpse(60)).to start_with('we\nird ')
      expect(odd.requester).to eq('a\\"b\nc')
    end

    it "counts what a value would have drawn masked, not what it was" do
      token = "ghp_#{"Q" * 36}"
      masking = ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: [token]) }
      shown = row(input: { "command" => "ls", "env" => token }, mask: masking).glimpse(60)

      expect(shown).to eq(%(bash "ls" [+#{3 + "<redacted:1>".length}]))
    end

    it "answers nothing when the room cannot hold a marked target, and never drops the mark" do
      long = row(input: { "command" => "x" * 300, "timeout" => 5 })

      expect(long.glimpse(14)).to be_nil
      expect(long.glimpse(30)).to match(mark)
    end

    it "writes each byte of text that is not valid, and never raises on it" do
      shown = row(input: { "command" => "ls \xFF\xFEx" }).glimpse(60)

      expect(shown).to eq('bash "ls \xFF\xFEx"')
    end
  end

  describe "#summary and #head" do
    it "never open with the indent, which the runtime reads as a continuation, for a requester named nothing" do
      nameless = row(label: "", input: { "command" => "ls -la /tmp/#{"x" * 90}" })

      expect([nameless.summary, nameless.head, nameless.lines.first]).to all(satisfy { !_1.start_with?(" ") })
    end

    it "ends with the deadline the closed row has to meet" do
      expect(row(input: { "command" => "ls" }).head).to match(/left, auto-denies at \d\d:\d\d:\d\d\z/)
    end

    it "keeps the requester as wide as it can while the tool's name gives way first" do
      tool = "mcp__company_internal_tools__delete_record"
      head = row(tool:, who: "implementer-of-the-billing-webhook", input: { "id" => "record-1" },
                 containment: box::ABLE).head

      expect(head.split("  ").first.length).to eq(described_class::WHO)
      expect(head).to match(/ mc\[\+\d+\]rd "/)
      expect(head).not_to include(tool)
    end

    it "keeps what y does, the release and the open note when nothing else fits, with the requester at its least" do
      path = "/srv/app/config/a.env"
      held = row(tool: "read_file", input: { "path" => path, "x" => "z" * 99 }, who: "implementer-of-billing-webhook",
                 containment: box::ABLE.with(ports: [443]),
                 outstanding: queue::Outstanding.new(path:, regions: [1]))

      expect(held.head).to include("build tool may reach network", "1 region in", "(open the row)")
      expect(held.head.split("  ").first.length).to eq(described_class::SMALL)
    end
  end

  describe "#requester" do
    it "elides a long requester in the middle so its tail shows" do
      shown = row(who: "implementer-of-the-billing-webhook-retry-queue").requester(16)

      expect(shown.length).to be <= 16
      expect(shown).to end_with("queue").and match(mark)
    end
  end

  describe "#release" do
    it "is empty for a call that releases nothing" do
      expect(row.release).to eq("")
    end

    it "keeps the region count and shows the tail of a long path" do
      path = "/home/u/dev/company/monorepo/packages/backend/services/billing/config/production/a.env"
      shown = row(tool: "read_file", input: { "path" => path },
                  outstanding: queue::Outstanding.new(path:, regions: [1, 2])).release

      expect(shown).to include("2 regions in").and end_with("a.env: ")
      expect(shown.length).to be <= 44
    end
  end

  describe "#head" do
    it "names the note before the reasons, and what y does before both" do
      head = row(input: { "command" => "cat .env" }, containment: box.unable("no bwrap"), notes: ["why"]).head

      expect(head.index("y runs it unconfined")).to be < head.index("lain cannot contain it here")
      expect(head.index("lain cannot contain it here")).to be < head.index("why")
    end

    it "says on a ported call that the build tool may reach the network" do
      head = row(input: { "command" => "cargo fetch" }, containment: box::ABLE.with(ports: [443])).head

      expect(head).to include("build tool may reach network")
    end
  end

  # A mark the row drew, not one a typed `\[+3]` spells: the escapes come out first.
  def marked?(line)
    bare = line.gsub(/\\(?:\\|"|\[\+)/, "")
    bare.match?(/\[\+[1-9]\d*\]/) || bare.include?("(open the row)")
  end

  # The review's generator, fixed: pairs one character apart, over every containment, at both widths. A pair the
  # row cannot tell apart must carry a mark where the difference is hidden.
  describe "1200 generated pairs one character apart" do
    atoms = ["rm -rf ", "cat ", "&& ", "| ", "; ", "> ", "< ", "\n", "\t", "'", '"', "\\", "\\n", "$(", ")", "`", "#",
             "\u00e9", "\u6f22", "\u0430", "\u200b", "\u202e", "\u{1F600}", "[+3]", "<redacted:1>", ".env", "src/", "a",
             "b", "0", " "].freeze
    swaps = ["a", "b", "\n", " ", "\\", "'", '"', "<", ">", "|", "&", "\u00e9", "\u0430", "\t", "#", "$", "\u6f22",
             "\e"].freeze
    tools = %w[bash bash bash write_file edit_file read_file mcp__srv__do_thing].freeze
    containments = [Lain::Confine::Sandbox::Containment::NONE, Lain::Confine::Sandbox::Containment::OFF,
                    Lain::Confine::Sandbox::Containment::ABLE,
                    Lain::Confine::Sandbox::Containment::ABLE.with(ports: [443]),
                    Lain::Confine::Sandbox::Containment.unable("no bwrap")].freeze
    sizes = [8, 30, 90, 400].freeze

    def generated(random, atoms, swaps, tools, sizes)
      text = +""
      size = sizes.sample(random:)
      text << atoms.sample(random:) while text.length < size
      text = text[0, size]
      other = text.dup
      at = random.rand(size)
      other[at] = (swaps - [text[at]]).sample(random:)
      tool = tools.sample(random:)
      cwd = [nil, "/srv/app", "/home/u/dev/company/monorepo/packages"].sample(random:)
      [tool, cwd, text, other]
    end

    def input_for(tool, cwd, value)
      case tool
      when "bash" then { "command" => value, "cwd" => cwd }.compact
      when "read_file" then { "path" => value }
      when "mcp__srv__do_thing" then { "id" => value }
      else { "path" => "lib/a.rb", "content" => value }
      end
    end

    it "tells each pair apart, or marks the place it hides the difference, at 80 and at 110 columns" do
      random = Random.new(20)
      offenders = Array.new(1200) do
        tool, cwd, one, other = generated(random, atoms, swaps, tools, sizes)
        held = containments.sample(random:)
        session = [Dir.pwd, "/wt/one", "/wt/two"].sample(random:)
        seen = [one, other].map do |value|
          pending(tool:, input: input_for(tool, cwd, value), containment: held, cwd: session)
        end
        [80, 110].filter_map do |columns|
          rows = seen.map { |call| described_class.new(call, call.call_face).lines.first[0, columns] }
          honest = rows.uniq.size == 2 || rows.all? { |line| marked?(line) }
          [tool, columns, one[0, 40], other[0, 40], rows.first] unless honest
        end
      end.flatten(1)

      expect(offenders).to eq([])
    end
  end

  describe "what an edit or a write shows beneath its row" do
    let(:indent) { fold::INDENT }

    def edit(old, new, **)
      pending(tool: "edit_file", input: { "path" => "a.rb", "old_string" => old, "new_string" => new }, **)
    end

    def write_of(content, **) = pending(tool: "write_file", input: { "path" => "a.rb", "content" => content }, **)

    def drawn(held) = described_class.new(held, held.call_face).lines

    # The row as it was drawn before a block could follow it.
    def row_lines(held)
      row = described_class.new(held, held.call_face)
      row.summary.length <= described_class::NARROW ? [row.summary] : [fold.cut(row.head)] + fold.wrap(row.summary)
    end

    def generated_secret(random, at)
      word = Array.new(13) { [*"a".."z"].sample(random:) }.join << "7q"
      token = Array.new(36) { [*"a".."z", *"A".."Z", *"0".."9"].sample(random:) }.join
      [["password=#{word}", word], ["password:\n  password: #{word}", word], ["ghp_#{token}", token],
       ["SVC_KEY=#{word}xyz", word], ["API_TOKEN=#{word}", word]][at % 5]
    end

    def block_of(held) = drawn(held).drop(row_lines(held).size)

    it "adds the diff after the row and leaves the row's own lines as they were" do
      held = edit("a", "b")

      expect(drawn(held).first(row_lines(held).size)).to eq(row_lines(held))
      expect(block_of(held)).to eq(["#{indent}@@ edit_file -1 +1 @@", "#{indent}-a", "#{indent}+b"])
    end

    it "keeps a wrapped row's first line and whole row beneath it" do
      held = edit("a", "b", who: "x" * 90)
      row = described_class.new(held, held.call_face)
      lines = drawn(held).first(row_lines(held).size)

      expect(lines.first).to eq(fold.cut(row.head))
      expect(lines.drop(1).map { _1.delete_prefix(indent) }.join).to eq(row.summary)
    end

    it "shows a write's content as added lines" do
      expect(block_of(write_of("one\ntwo\n"))).to eq(["#{indent}@@ write_file +2 @@", "#{indent}+one", "#{indent}+two"])
    end

    it "draws nothing more for a call that is neither" do
      [bash("echo hi"), pending(tool: "read_file", input: { "path" => "a.rb", "content" => "z" })].each do |held|
        expect(block_of(held)).to eq([])
      end
    end

    it "says so when the input is not the text it expects" do
      odd = pending(tool: "edit_file", input: { "path" => "a.rb", "old_string" => 1, "new_string" => nil })

      expect(block_of(odd)).to eq(["#{indent}@@ edit_file not shown: its input is not text @@"])
      expect(block_of(pending(tool: "write_file",
                              input: "garbage"))).to eq(["#{indent}@@ write_file not shown: its input is not text @@"])
    end

    it "draws nothing when the row masks anything of the call, even where the texts are plain" do
      real = ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: []) }
      token = "ghp_#{%w[Xk3mQ9 vLpT7w ZcR2nB 8yHf5s Dg1JaE u6Vo4i].join}"
      held = pending(tool: "write_file", input: { "path" => "d/#{token}", "content" => "plain\n" }, mask: real)

      expect(real.call("plain\n")).to eq("plain\n")
      expect(block_of(held)).to eq(["#{indent}@@ write_file not shown: what it changes holds a secret @@"])
    end

    it "says so when only one of an edit's texts is text" do
      [["a", nil], [1, "b"]].each do |old, new|
        held = pending(tool: "edit_file", input: { "path" => "a.rb", "old_string" => old, "new_string" => new })

        expect(block_of(held)).to eq(["#{indent}@@ edit_file not shown: its input is not text @@"])
      end
    end

    it "draws a text that is not valid, with each bad byte written out" do
      expect(block_of(write_of("a\xFFb\n"))).to eq(["#{indent}@@ write_file +1 @@", "#{indent}+a\\xFFb"])
    end

    it "says so when a secret runs across both texts and the mask takes the join with it" do
      masking = ->(text) { text.gsub(/AB.*CD/m, "[REDACTED]") }

      expect(block_of(edit("k AB", "CD z", mask: masking)))
        .to eq(["#{indent}@@ edit_file not shown: what it changes holds a secret @@"])
    end

    it "says so when the mask would change any text it draws, however it does so" do
      withheld = ["#{indent}@@ write_file not shown: what it changes holds a secret @@"]

      expect(block_of(write_of("pw=hunter2\n", mask: ->(text) { text.gsub("hunter2", "[REDACTED]") }))).to eq(withheld)
      expect(block_of(edit("k AB\nCD z", "k AB\nCD y", mask: ->(text) { text.gsub("AB\nCD", "<redacted:1>") })))
        .to eq(["#{indent}@@ edit_file not shown: what it changes holds a secret @@"])
    end

    it "never draws a placeholder, or any part of a secret, across generated edits and writes" do
      random = Random.new(31)
      real = ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: []) }
      pad = ["def a", "x = 1", "", "end"]
      leaks = Array.new(150) do |at|
        line, secret = generated_secret(random, at)
        text = [pad.sample(random:), line, pad.sample(random:)].join("\n")
        held = at.even? ? edit(text, "z\n", mask: real) : write_of(text, mask: real)
        drawn = block_of(held).join("\n")
        [line, drawn] if drawn.include?("<redacted") || drawn.include?(secret)
      end.compact

      expect(leaks).to eq([])
    end

    it "writes control and non-ASCII characters out as the row does" do
      spelled = '+a\e\u00E9\"q\\\\'

      expect(block_of(write_of("a\e\u00e9\"q\\\n")).last).to eq("#{indent}#{spelled}")
    end

    it "reads a megabyte write no further than its size" do
      lines = block_of(write_of("y\n" * 500_000))

      expect(lines).to eq(["#{indent}@@ write_file +500000 lines, 1000000 bytes: too large to show @@"])
    end

    it "draws a write just under the limit within the bound" do
      lines = block_of(write_of("y\n" * 300))

      expect(lines.size).to eq(Lain::Frontend::Neovim::ApprovalView::Diff::MAX_LINES + 2)
      expect(lines.grep(/not shown/).size).to eq(1)
    end
  end

  describe "the text a row works in" do
    def safe(text)
      held = pending
      row = described_class.new(held, held.call_face)
      yield row if block_given?
      row.send(:safe, text)
    end

    it "writes each run of invalid bytes with one conversion, and leaves valid text alone" do
      runs = []
      result = safe("#{"\xFF" * 1000}\u00e9 a\xFE\xFD") do |row|
        counting = proc do |original, bad|
          runs << bad.bytesize
          original.call(bad)
        end
        allow(row).to receive(:markers).and_wrap_original(&counting)
      end

      expect(result).to eq("#{"\u{F00FF}" * 1000}\u00e9 a\u{F00FE}\u{F00FD}")
      expect(runs).to eq([1000, 2])
    end

    it "reads the ends of the ranges of what is a character exactly" do
      valid = ["\xF4\x8F\xBF\xBF", "\xED\x9F\xBF", "\xE0\xA0\x80", "\xF0\x90\x80\x80"]
      invalid = ["\xF4\x90\x80\x80", "\xED\xA0\x80", "\xE0\x9F\xBF", "\xF0\x8F\xBF\xBF"]

      marked = invalid.map { |text| text.bytes.map { |byte| (0xF0000 + byte).chr("UTF-8") }.join }

      expect(valid.map { safe(_1) }).to eq(valid)
      expect(invalid.map { safe(_1) }).to eq(marked)
    end

    it "spells out a private-use character the text already holds, beside invalid bytes as well as without" do
      expect(safe("\u{F0041}\xFF")).to eq("\u{F0100}041\u{F00FF}")
      expect(safe("\u{F0041}")).to eq("\u{F0100}041")
    end
  end
end
