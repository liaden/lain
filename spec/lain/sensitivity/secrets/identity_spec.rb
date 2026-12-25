# frozen_string_literal: true

RSpec.describe Lain::Sensitivity::Secrets::Identity do
  let(:env) { { "HOME" => "/home/alice", "USER" => "alice" } }
  let(:git_values) { { "user.name" => "Alice Liddell", "user.email" => "a@example.org" } }
  let(:git) { ->(key) { git_values[key] } }
  let(:identity) { described_class.current(env:, git:, hostname: "wonder") }

  it "maps each identity value to its placeholder, longest first" do
    expect(identity.pairs).to eq(
      [["Alice Liddell", "<lain:git-author>"], ["a@example.org", "<lain:git-email>"],
       ["/home/alice", "/home/<lain:home>"], ["wonder", "<lain:host>"], ["alice", "<lain:user>"]]
    )
  end

  it "round-trips text holding every value" do
    text = "Alice Liddell <a@example.org> alice at /home/alice/src on wonder"
    aliased = identity.alias(text)

    expect([aliased, identity.restore(aliased)]).to eq(
      ["<lain:git-author> <<lain:git-email>> <lain:user> at /home/<lain:home>/src on <lain:host>", text]
    )
  end

  it "leaves a word that merely contains a value alone" do
    expect(identity.alias("Palace and alicex")).to eq("Palace and alicex")
  end

  describe "#alias_within_words" do
    it "aliases the account name inside a longer word" do
      expect(identity.alias_within_words("svc-alice-7 and malice")).to eq("svc-<lain:user>-7 and m<lain:user>")
    end

    it "returns the same object for text without the name" do
      text = +"nothing to hide"

      expect(identity.alias_within_words(text)).to equal(text)
    end

    it "leaves the host, the git author and a placeholder alone" do
      text = "Alice Liddell wonderland <lain:user>"

      expect(identity.alias_within_words(text)).to eq(text)
    end

    it "does not break a placeholder a short name spells part of" do
      clash = described_class.current(env: { "HOME" => "/h", "USER" => "lain" }, git: ->(_) {}, hostname: "x")

      expect(clash.alias_within_words("<lain:user> and plain")).to eq("<lain:user> and p<lain:user>")
    end

    it "leaves a short name inside an ordinary word alone" do
      tom = described_class.current(env: { "HOME" => "/h", "USER" => "tom" }, git: ->(_) {}, hostname: "x")

      expect(tom.alias_within_words("atomic")).to eq("atomic")
    end

    it "still aliases a short name as a whole word" do
      tom = described_class.current(env: { "HOME" => "/h", "USER" => "tom" }, git: ->(_) {}, hostname: "x")

      expect(tom.alias("hi tom, atomic")).to eq("hi <lain:user>, atomic")
    end

    it "aliases a name of exactly the floor inside a word" do
      mary = described_class.current(env: { "HOME" => "/h", "USER" => "mary" }, git: ->(_) {}, hostname: "x")

      expect(mary.alias_within_words("xmaryx")).to eq("x<lain:user>x")
    end

    it "does nothing without an account name" do
      bare = described_class.current(env: { "HOME" => "", "USER" => "" }, git: ->(_) {}, hostname: "")

      expect(bare.alias_within_words("alice")).to eq("alice")
    end
  end

  it "skips a value the box does not have" do
    bare = described_class.current(env: { "HOME" => " ", "USER" => "" }, git: ->(_) { "" }, hostname: "")

    expect(bare.pairs).to eq([])
  end

  it "leaves a value alone when a word character precedes it" do
    expect(identity.alias("xalice _alice alice_")).to eq("xalice _alice alice_")
  end

  it "does not rescan a placeholder when a value spells part of one" do
    clash = described_class.current(env: { "HOME" => "/home/user", "USER" => "user" }, git: ->(_) {},
                                    hostname: "host")
    aliased = clash.alias("/home/user user host")

    expect([aliased, clash.restore(aliased)])
      .to eq(["/home/<lain:home> <lain:user> <lain:host>", "/home/user user host"])
  end

  describe "a home that is not /home/<account>" do
    def built(home, account) = described_class.current(env: { "HOME" => home, "USER" => account }, git:, hostname: "x")

    it "restores a path under the account's home but outside HOME to where it came from" do
      scratch = built("/home/alice/tmp/h", "alice")
      text = "ls /home/alice/tmp/x /home/alice/tmp/h/y"

      aliased = [scratch.alias(text), scratch.alias_within_words(text)]

      expect(aliased.flat_map { [scratch.restore(_1), scratch.restore_paths(_1)] }).to all(eq(text))
    end

    it "restores a macOS home and the account's /home path each to its own" do
      mac = built("/Users/alice", "alice")
      text = "ls /Users/alice/x /home/alice/y"

      aliased = [mac.alias(text), mac.alias_within_words(text)]

      expect(aliased.flat_map { [mac.restore(_1), mac.restore_paths(_1)] }).to all(eq(text))
    end

    it "restores a flag glued to the account's /home path to that path, never into HOME" do
      text = "gcc -I/home/alice/inc -L/home/alice/tmp/h/lib"
      homes = [built("/home/alice/tmp/h", "alice"), built("/Users/alice", "alice")]

      expect(homes.flat_map { |id| [id.restore(id.alias(text)), id.restore_paths(id.alias(text))] }).to all(eq(text))
    end

    it "spells a path under HOME in command output as a read does, so a known path still blanks there" do
      scratch = built("/home/alice/tmp/lain/h", "alice")
      dir = "/home/alice/tmp/lain/h/MyProj/state/lain/worktrees"
      known = Lain::Sensitivity::KnownPaths.new([dir]).map { scratch.alias(_1) }
      output = "#{dir}/3f9a1c7e5b20f1e2d3c4b5a6978877665544332211"
      sent = [scratch.alias(output), scratch.alias(scratch.alias_within_words(output))]

      expect(sent.map { Lain::Sensitivity::Regions.detect(_1, known:) }).to all(be_empty)
      expect(Lain::Sensitivity::Regions.detect(sent.last)).not_to be_empty
    end

    it "never takes a sibling that HOME's name prefixes for HOME, and gives it back whole" do
      scratch = built("/home/alice/h", "alice")
      text = "ls /home/alice/h-old /home/alice/h.bak/y /home/alice/h+1 /home/alice/h.. /home/alice/h"
      aliased = [scratch.alias(text), scratch.alias(scratch.alias_within_words(text))]

      expect(aliased.map { _1.scan("<lain:home>").size }).to eq([1, 1])
      expect(aliased.flat_map { [scratch.restore(_1), scratch.restore_paths(_1)] }).to all(eq(text))
    end

    it "matches HOME in command output only as a whole path" do
      short = built("/h", "alice")

      expect(short.alias_within_words("/h/a /home/a /x/h alice")).to eq("/home/<lain:home>/a /home/a /x/h <lain:user>")
    end
  end

  it "survives a git that is not installed" do
    missing = described_class.current(env:, git: ->(_) { raise Errno::ENOENT }, hostname: "wonder")

    expect(missing.pairs.map(&:last)).to eq(["/home/<lain:home>", "<lain:host>", "<lain:user>"])
  end

  it "keeps one entry per real value" do
    same = described_class.current(env:, git: ->(key) { key == "user.name" ? "alice" : nil }, hostname: "wonder")

    expect(same.pairs.count { _1.first == "alice" }).to eq(1)
  end

  # Ordinary text holds bare `<host>` and `<user>`: in XML, docs and templates.
  it "restores only its own namespaced placeholders, never a bare one ordinary text holds" do
    text = "<host>docs</host> for <user> at /home/<user>"

    expect(identity.restore(text)).to eq(text)
  end

  # A string leaf can hold JSON or source text whose escapes are literal, so
  # `\n` before a value reads as a line break, not as a word.
  it "aliases a value right after a literal escape sequence" do
    escaped = described_class.current(env: { "HOME" => "/srv/me", "USER" => "alice" }, git: ->(_) {},
                                      hostname: "wonder")

    expect(escaped.alias('cd \\n/srv/me/dev \\talice \\"alice\\" \\/srv/me'))
      .to eq('cd \\n/home/<lain:home>/dev \\t<lain:user> \\"<lain:user>\\" \\/home/<lain:home>')
  end

  it "still leaves a value alone after an ordinary letter that is no escape" do
    expect(identity.alias("qalice nalice")).to eq("qalice nalice")
  end

  describe "#restore_paths" do
    def restored(text) = identity.restore_paths(text)

    {
      "/home/<lain:home>/dev/x" => "/home/alice/dev/x",
      "/home/<lain:home>" => "/home/alice",
      "~<lain:user>/dev" => "~alice/dev",
      "/home/<lain:home>/dev/<lain:user>-notes/a.md" => "/home/alice/dev/alice-notes/a.md",
      "PATH=/home/<lain:home>/bin:/home/<lain:home>/.local/bin" => "PATH=/home/alice/bin:/home/alice/.local/bin",
      %(cat "/home/<lain:home>/a b" > /home/<lain:home>/out;ls) => %(cat "/home/alice/a b" > /home/alice/out;ls),
      "ls --dir=/home/<lain:home>" => "ls --dir=/home/alice"
    }.each do |written, real|
      it("restores #{written.inspect}") { expect(restored(written)).to eq(real) }
    end

    [
      "<lain:user>", "<lain:git-author> <<lain:git-email>>", "<lain:user>@<lain:host>",
      "https://x.test/<lain:user>", "https://x.test/home/<lain:home>", "https://x.test/~<lain:user>",
      "/home/<lain:home>@<lain:host>", "/home/<lain:home>x", "/home/<lain:home><lain:host>", "~<lain:user>@x.test",
      "x/home/<lain:home>/a", "./home/<lain:home>/a", "//home/<lain:home>/a", "@/home/<lain:home>/a",
      "/mnt/<lain:user>/x",
      "curl -A 'probe (<lain:user>@local)' https://example.test", "GIT_AUTHOR_NAME=<lain:git-author>"
    ].each do |written|
      it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
    end

    describe "the end of a path" do
      {
        "a separator" => [" ", "\n", "\t", "\v", "\f", '"', "'", "`", ":", ";", "|", "&", "<", ">", ","],
        "a literal escape" => ['\\n', '\\t', '\\x20', '\\"', '\\ ', '\\\\\\"'],
        "an expansion" => ["$(id)", "${X}", "$X", "`id`", "*", "{", "}", "[", "]", "!"],
        "a delimiter" => ["(", ")", "@", "?", "#", "=", "^", "%20", "%26by="],
        "a character past ASCII" => [" ", "　", " ", "​", "”", "—", "é"],
        "a control" => ["\0", "\e"]
      }.each do |kind, stops|
        stops.each do |stop|
          it "is #{kind}: #{stop.inspect}" do
            expect(restored("/home/<lain:home>/a#{stop}<lain:user>")).to eq("/home/alice/a#{stop}<lain:user>")
          end
        end
      end

      it "is the git author or its email" do
        others = %w[<lain:git-author> <lain:git-email>]
        paths = others.flat_map { ["/home/<lain:home>/#{_1}/<lain:user>", "~<lain:user>/<lain:user>.#{_1}"] }

        expect(paths.map { restored(_1) })
          .to eq(others.flat_map { ["/home/alice/#{_1}/<lain:user>", "~alice/alice.#{_1}"] })
      end

      ["<lain:user>@", "<lain:user>.", "a", "-", "+", "<lain:user>", "/<lain:host>"].each do |before|
        it "is the host's placeholder after #{before.inspect}" do
          real = before.gsub("<lain:user>", "alice").gsub("<lain:host>", "wonder")

          expect(restored("/home/<lain:home>/#{before}<lain:host>.x.test"))
            .to eq("/home/alice/#{real}<lain:host>.x.test")
        end
      end
    end

    describe "inside a path" do
      it "restores a directory or a file named after the box" do
        expect(restored("ls /home/<lain:home>/dev/<lain:host>/a ~<lain:user>/<lain:host>.toml"))
          .to eq("ls /home/alice/dev/wonder/a ~alice/wonder.toml")
      end

      it "ends at a host that is not a segment's start, even when the account's placeholder follows" do
        expect(restored("/home/<lain:home>/a.<lain:host>/<lain:user>")).to eq("/home/alice/a.<lain:host>/<lain:user>")
      end

      it "leaves one named after the box outside a home path" do
        expect(restored("ls /srv/<lain:host>/a")).to eq("ls /srv/<lain:host>/a")
      end

      it "keeps dots, dashes, plusses, underscores, digits and slashes" do
        expect(restored("/home/<lain:home>/.a-b/c_1//d++/<lain:user>.d")).to eq("/home/alice/.a-b/c_1//d++/alice.d")
      end
    end

    it "gives back no value but the home, the account and a host after a slash, whatever the pattern matches" do
      stub_const("#{described_class}::HOME_PATH", /(?<url>\0)|.+/m)

      expect(restored("/home/<lain:home> <lain:user> /<lain:host> x<lain:host> <lain:git-author> <lain:git-email>"))
        .to eq("/home/alice alice /wonder x<lain:host> <lain:git-author> <lain:git-email>")
    end

    ["/", " ", "\n", '"', "'", "`", ":", ";", "|", "&", "<", ">", ",", ")", "]", "}", "\\"].each do |edge|
      it("restores a home followed by #{edge.inspect}") do
        expect(restored("/home/<lain:home>#{edge}")).to eq("/home/alice#{edge}")
      end
    end

    describe "a home path inside a URL" do
      [
        "https://x.test/?u=/home/<lain:home>", "https://x.test/-/home/<lain:home>/a", "file:///home/<lain:home>/x",
        "https://x.test/?a=/home/<lain:home>&b=/home/<lain:home>/c", 'https:\/\/x.test?u=/home/<lain:home>',
        "curl --url=https://x.test?u=/home/<lain:home>", "https://x.test:~<lain:user>/a",
        'ftp:\/\/x.test/a=/home/<lain:home>',
        "https://x.test;u=/home/<lain:home>", "curl x.test/a?u=/home/<lain:home>", "curl x.test/a?~<lain:user>/b",
        "curl 'x.test/a=1&u=/home/<lain:home>/b'", "curl x.test/%2F,/home/<lain:home>/b",
        "x.test?u=~<lain:user>/a", "curl https:/x.test=/home/<lain:home>", "curl HTTP:/x.test=/home/<lain:home>",
        'curl https:\\\\x.test=/home/<lain:home>', 'curl https:\x.test=/home/<lain:home>',
        "x.test/a&u.v-w_1=/home/<lain:home>", "x.test/a?b&/home/<lain:home>", "x.test/a%2f=/home/<lain:home>",
        "data:a:b,/home/<lain:home>", "data:,/home/<lain:home>", "data:text/plain,by=/home/<lain:home>",
        "data:x;data:,/home/<lain:home>", "data:xdata:,/home/<lain:home>", "DATA:,/home/<lain:home>",
        "mailto:a=/home/<lain:home>", "curl --url=data:,/home/<lain:home>", "curl -uhttps:/x=/home/<lain:home>"
      ].each do |written|
        it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
      end

      {
        "curl https://x.test -o /home/<lain:home>/out" => "curl https://x.test -o /home/alice/out",
        %(fetch "https://x.test" /home/<lain:home>/a) => %(fetch "https://x.test" /home/alice/a),
        %(["https://x.test","/home/<lain:home>/a"]) => %(["https://x.test","/home/alice/a"]),
        "'https://x.test','/home/<lain:home>/a'" => "'https://x.test','/home/alice/a'",
        "`https://x.test`,`/home/<lain:home>/a`" => "`https://x.test`,`/home/alice/a`",
        "scp f x.test:/home/<lain:home>/r" => "scp f x.test:/home/alice/r",
        "git clone git@x.test:/home/<lain:home>/r" => "git clone git@x.test:/home/alice/r",
        "docker run -v mydata:/home/<lain:home>/x" => "docker run -v mydata:/home/alice/x",
        "cd x&&/home/<lain:home>/bin/a" => "cd x&&/home/alice/bin/a",
        "cd x&&Y=/home/<lain:home>/a" => "cd x&&Y=/home/alice/a",
        "make &>/home/<lain:home>/log" => "make &>/home/alice/log",
        "make >&a=/home/<lain:home>/log" => "make >&a=/home/alice/log",
        "xmailto:a=/home/<lain:home>" => "xmailto:a=/home/alice",
        "xdata:,/home/<lain:home>" => "xdata:,/home/alice",
        "x?'/home/<lain:home>/a'" => "x?'/home/alice/a'",
        %(x?"/home/<lain:home>/a") => %(x?"/home/alice/a"),
        "x?`/home/<lain:home>/a`" => "x?`/home/alice/a`",
        "sleep 1&/home/<lain:home>/a" => "sleep 1&/home/alice/a",
        "date +%s>/home/<lain:home>/a" => "date +%s>/home/alice/a",
        "printf %2=/home/<lain:home>/a" => "printf %2=/home/alice/a",
        "printf %g1=/home/<lain:home>/a" => "printf %g1=/home/alice/a",
        "docker run -v data:/home/<lain:home>/x:/d" => "docker run -v data:/home/alice/x:/d",
        # A later `data:` starts its own scan: reading from each one to the comma is quadratic, 55 s on 256 KB.
        "data:/home/<lain:home>/a;data:,x" => "data:/home/alice/a;data:,x",
        "data:x /home/<lain:home>/a,b" => "data:x /home/alice/a,b",
        "ls x? /home/<lain:home>/a" => "ls x? /home/alice/a",
        "echo 50%'/home/<lain:home>/a'" => "echo 50%'/home/alice/a'",
        "/home/<lain:home>/a?u=/home/<lain:home>/b" => "/home/alice/a?u=/home/<lain:home>/b",
        "/home/<lain:home>/a:https://x.test/<lain:user>" => "/home/alice/a:https://x.test/<lain:user>"
      }.each do |written, real|
        it("restores the path beside it in #{written.inspect}") { expect(restored(written)).to eq(real) }
      end
    end

    operators = ["&&", "||", "|", ";", ">", ">>", "<", "&>", ">&"]
    operators.product(["ls x?", "ls x?a", "a&b=c", "a%2fb"]).each do |operator, before|
      it "starts a new word at #{operator.inspect} after #{before.inspect}" do
        expect(restored("#{before}#{operator}/home/<lain:home>/a")).to eq("#{before}#{operator}/home/alice/a")
      end
    end

    describe "a tilde home" do
      ["~<lain:user>", "cd ~<lain:user>", "curl -A '~<lain:user>'", "curl -d by=~<lain:user> x", "~<lain:user>:x",
       "by ~<lain:user>, ok", "x~<lain:user>/a", "/~<lain:user>/a", "-~<lain:user>/a",
       "(~<lain:user>/a"].each do |written|
        it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
      end

      where(:before) { [[""], [" "], ["\n"], ['"'], ["'"], ["`"], ["="], [":"]] }
      with_them do
        it("restores one with a path after") do
          expect(restored("#{before}~<lain:user>/a")).to eq("#{before}~alice/a")
        end
      end
    end

    describe "a home path glued to what precedes or follows it" do
      {
        "gcc -I/home/<lain:home>/inc -L/home/<lain:home>/lib" => "gcc -I/home/alice/inc -L/home/alice/lib",
        "-I/home/<lain:home>/inc" => "-I/home/alice/inc",
        %("-I/home/<lain:home>/inc") => %("-I/home/alice/inc"),
        "gcc -isystem /home/<lain:home>/inc" => "gcc -isystem /home/alice/inc",
        "ls /home/<lain:home>*" => "ls /home/alice*",
        "see /home/<lain:home>." => "see /home/alice.",
        "see /home/<lain:home>. Then" => "see /home/alice. Then",
        "(see '/home/<lain:home>.')" => "(see '/home/alice.')",
        'printf "a\n/home/<lain:home>/x"' => 'printf "a\n/home/alice/x"',
        '\t/home/<lain:home>' => '\t/home/alice'
      }.each do |written, real|
        it("restores #{written.inspect}") { expect(restored(written)).to eq(real) }
      end

      [
        "gcc -isystem/home/<lain:home>/inc", "x-I/home/<lain:home>/inc", "--I/home/<lain:home>", "-1/home/<lain:home>",
        "x -1/home/<lain:home>",
        "/home/<lain:home>.d", "/home/<lain:home>..", "-A~<lain:user>/a", '\q/home/<lain:home>'
      ].each do |written|
        it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
      end

      it "restores what alias aliased after each literal escape" do
        escapes = ["n", "t", "r", "b", "f", '"', "\\", "/"].map { "\\#{_1}/home/alice/x" }

        expect(escapes.map { restored(identity.alias(_1)) }).to eq(escapes)
      end
    end

    it "restores a home that is not under /home" do
      mac = described_class.current(env: { "HOME" => "/Users/bob", "USER" => "bob" }, git:, hostname: "wonder")

      expect(mac.restore_paths("ls /home/<lain:home>/a by <lain:user>")).to eq("ls /Users/bob/a by <lain:user>")
    end
  end

  describe ".session" do
    it "is one instance for the process, read once" do
      expect(described_class.session).to equal(described_class.session)
    end
  end

  it "is deeply frozen" do
    bare = described_class.current(env: {}, git: ->(_) {}, hostname: "")

    expect([identity, bare].map { Ractor.shareable?(_1) }).to eq([true, true])
  end
end
