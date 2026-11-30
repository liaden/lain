# frozen_string_literal: true

RSpec.describe Lain::Sensitivity::Secrets::Identity do
  let(:env) { { "HOME" => "/home/alice", "USER" => "alice" } }
  let(:git_values) { { "user.name" => "Alice Liddell", "user.email" => "a@example.org" } }
  let(:git) { ->(key) { git_values[key] } }
  let(:identity) { described_class.current(env:, git:, hostname: "wonder") }

  it "maps each identity value to its placeholder, longest first" do
    expect(identity.pairs).to eq(
      [["Alice Liddell", "<lain:git-author>"], ["a@example.org", "<lain:git-email>"],
       ["/home/alice", "/home/<lain:user>"], ["wonder", "<lain:host>"], ["alice", "<lain:user>"]]
    )
  end

  it "round-trips text holding every value" do
    text = "Alice Liddell <a@example.org> alice at /home/alice/src on wonder"
    aliased = identity.alias(text)

    expect([aliased, identity.restore(aliased)]).to eq(
      ["<lain:git-author> <<lain:git-email>> <lain:user> at /home/<lain:user>/src on <lain:host>", text]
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
      .to eq(["/home/<lain:user> <lain:user> <lain:host>", "/home/user user host"])
  end

  it "survives a git that is not installed" do
    missing = described_class.current(env:, git: ->(_) { raise Errno::ENOENT }, hostname: "wonder")

    expect(missing.pairs.map(&:last)).to eq(["/home/<lain:user>", "<lain:host>", "<lain:user>"])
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
      .to eq('cd \\n/home/<lain:user>/dev \\t<lain:user> \\"<lain:user>\\" \\/home/<lain:user>')
  end

  it "still leaves a value alone after an ordinary letter that is no escape" do
    expect(identity.alias("qalice nalice")).to eq("qalice nalice")
  end

  describe "#restore_paths" do
    def restored(text) = identity.restore_paths(text)

    {
      "/home/<lain:user>/dev/x" => "/home/alice/dev/x",
      "/home/<lain:user>" => "/home/alice",
      "~<lain:user>/dev" => "~alice/dev",
      "/home/<lain:user>/dev/<lain:user>-notes/a.md" => "/home/alice/dev/alice-notes/a.md",
      "PATH=/home/<lain:user>/bin:/home/<lain:user>/.local/bin" => "PATH=/home/alice/bin:/home/alice/.local/bin",
      %(cat "/home/<lain:user>/a b" > /home/<lain:user>/out;ls) => %(cat "/home/alice/a b" > /home/alice/out;ls),
      "ls --dir=/home/<lain:user>" => "ls --dir=/home/alice"
    }.each do |written, real|
      it("restores #{written.inspect}") { expect(restored(written)).to eq(real) }
    end

    [
      "<lain:user>", "<lain:git-author> <<lain:git-email>>", "<lain:user>@<lain:host>",
      "https://x.test/<lain:user>", "https://x.test/home/<lain:user>", "https://x.test/~<lain:user>",
      "/home/<lain:user>@<lain:host>", "/home/<lain:user>x", "/home/<lain:user><lain:host>", "~<lain:user>@x.test",
      "x/home/<lain:user>/a", "./home/<lain:user>/a", "//home/<lain:user>/a", "@/home/<lain:user>/a",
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
            expect(restored("/home/<lain:user>/a#{stop}<lain:user>")).to eq("/home/alice/a#{stop}<lain:user>")
          end
        end
      end

      it "is the git author or its email" do
        others = %w[<lain:git-author> <lain:git-email>]
        paths = others.flat_map { ["/home/<lain:user>/#{_1}/<lain:user>", "~<lain:user>/<lain:user>.#{_1}"] }

        expect(paths.map { restored(_1) })
          .to eq(others.flat_map { ["/home/alice/#{_1}/<lain:user>", "~alice/alice.#{_1}"] })
      end

      ["<lain:user>@", "<lain:user>.", "a", "-", "+", "<lain:user>", "/<lain:host>"].each do |before|
        it "is the host's placeholder after #{before.inspect}" do
          real = before.gsub("<lain:user>", "alice").gsub("<lain:host>", "wonder")

          expect(restored("/home/<lain:user>/#{before}<lain:host>.x.test"))
            .to eq("/home/alice/#{real}<lain:host>.x.test")
        end
      end
    end

    describe "inside a path" do
      it "restores a directory or a file named after the box" do
        expect(restored("ls /home/<lain:user>/dev/<lain:host>/a ~<lain:user>/<lain:host>.toml"))
          .to eq("ls /home/alice/dev/wonder/a ~alice/wonder.toml")
      end

      it "ends at a host that is not a segment's start, even when the account's placeholder follows" do
        expect(restored("/home/<lain:user>/a.<lain:host>/<lain:user>")).to eq("/home/alice/a.<lain:host>/<lain:user>")
      end

      it "leaves one named after the box outside a home path" do
        expect(restored("ls /srv/<lain:host>/a")).to eq("ls /srv/<lain:host>/a")
      end

      it "keeps dots, dashes, plusses, underscores, digits and slashes" do
        expect(restored("/home/<lain:user>/.a-b/c_1//d++/<lain:user>.d")).to eq("/home/alice/.a-b/c_1//d++/alice.d")
      end
    end

    it "gives back no value but the home, the account and a host after a slash, whatever the pattern matches" do
      stub_const("#{described_class}::HOME_PATH", /(?<url>\0)|.+/m)

      expect(restored("/home/<lain:user> <lain:user> /<lain:host> x<lain:host> <lain:git-author> <lain:git-email>"))
        .to eq("/home/alice alice /wonder x<lain:host> <lain:git-author> <lain:git-email>")
    end

    ["/", " ", "\n", '"', "'", "`", ":", ";", "|", "&", "<", ">", ",", ")", "]", "}", "\\"].each do |edge|
      it("restores a home followed by #{edge.inspect}") do
        expect(restored("/home/<lain:user>#{edge}")).to eq("/home/alice#{edge}")
      end
    end

    describe "a home path inside a URL" do
      [
        "https://x.test/?u=/home/<lain:user>", "https://x.test/-/home/<lain:user>/a", "file:///home/<lain:user>/x",
        "https://x.test/?a=/home/<lain:user>&b=/home/<lain:user>/c", 'https:\/\/x.test?u=/home/<lain:user>',
        "curl --url=https://x.test?u=/home/<lain:user>", "https://x.test:~<lain:user>/a",
        'ftp:\/\/x.test/a=/home/<lain:user>',
        "https://x.test;u=/home/<lain:user>", "curl x.test/a?u=/home/<lain:user>", "curl x.test/a?~<lain:user>/b",
        "curl 'x.test/a=1&u=/home/<lain:user>/b'", "curl x.test/%2F,/home/<lain:user>/b",
        "x.test?u=~<lain:user>/a", "curl https:/x.test=/home/<lain:user>", "curl HTTP:/x.test=/home/<lain:user>",
        'curl https:\\\\x.test=/home/<lain:user>', 'curl https:\x.test=/home/<lain:user>',
        "x.test/a&u.v-w_1=/home/<lain:user>", "x.test/a?b&/home/<lain:user>", "x.test/a%2f=/home/<lain:user>",
        "data:a:b,/home/<lain:user>", "data:,/home/<lain:user>", "data:text/plain,by=/home/<lain:user>",
        "data:x;data:,/home/<lain:user>", "data:xdata:,/home/<lain:user>", "DATA:,/home/<lain:user>",
        "mailto:a=/home/<lain:user>", "curl --url=data:,/home/<lain:user>", "curl -uhttps:/x=/home/<lain:user>"
      ].each do |written|
        it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
      end

      {
        "curl https://x.test -o /home/<lain:user>/out" => "curl https://x.test -o /home/alice/out",
        %(fetch "https://x.test" /home/<lain:user>/a) => %(fetch "https://x.test" /home/alice/a),
        %(["https://x.test","/home/<lain:user>/a"]) => %(["https://x.test","/home/alice/a"]),
        "'https://x.test','/home/<lain:user>/a'" => "'https://x.test','/home/alice/a'",
        "`https://x.test`,`/home/<lain:user>/a`" => "`https://x.test`,`/home/alice/a`",
        "scp f x.test:/home/<lain:user>/r" => "scp f x.test:/home/alice/r",
        "git clone git@x.test:/home/<lain:user>/r" => "git clone git@x.test:/home/alice/r",
        "docker run -v mydata:/home/<lain:user>/x" => "docker run -v mydata:/home/alice/x",
        "cd x&&/home/<lain:user>/bin/a" => "cd x&&/home/alice/bin/a",
        "cd x&&Y=/home/<lain:user>/a" => "cd x&&Y=/home/alice/a",
        "make &>/home/<lain:user>/log" => "make &>/home/alice/log",
        "make >&a=/home/<lain:user>/log" => "make >&a=/home/alice/log",
        "xmailto:a=/home/<lain:user>" => "xmailto:a=/home/alice",
        "xdata:,/home/<lain:user>" => "xdata:,/home/alice",
        "x?'/home/<lain:user>/a'" => "x?'/home/alice/a'",
        %(x?"/home/<lain:user>/a") => %(x?"/home/alice/a"),
        "x?`/home/<lain:user>/a`" => "x?`/home/alice/a`",
        "sleep 1&/home/<lain:user>/a" => "sleep 1&/home/alice/a",
        "date +%s>/home/<lain:user>/a" => "date +%s>/home/alice/a",
        "printf %2=/home/<lain:user>/a" => "printf %2=/home/alice/a",
        "printf %g1=/home/<lain:user>/a" => "printf %g1=/home/alice/a",
        "docker run -v data:/home/<lain:user>/x:/d" => "docker run -v data:/home/alice/x:/d",
        # A later `data:` starts its own scan: reading from each one to the comma is quadratic, 55 s on 256 KB.
        "data:/home/<lain:user>/a;data:,x" => "data:/home/alice/a;data:,x",
        "data:x /home/<lain:user>/a,b" => "data:x /home/alice/a,b",
        "ls x? /home/<lain:user>/a" => "ls x? /home/alice/a",
        "echo 50%'/home/<lain:user>/a'" => "echo 50%'/home/alice/a'",
        "/home/<lain:user>/a?u=/home/<lain:user>/b" => "/home/alice/a?u=/home/<lain:user>/b",
        "/home/<lain:user>/a:https://x.test/<lain:user>" => "/home/alice/a:https://x.test/<lain:user>"
      }.each do |written, real|
        it("restores the path beside it in #{written.inspect}") { expect(restored(written)).to eq(real) }
      end
    end

    operators = ["&&", "||", "|", ";", ">", ">>", "<", "&>", ">&"]
    operators.product(["ls x?", "ls x?a", "a&b=c", "a%2fb"]).each do |operator, before|
      it "starts a new word at #{operator.inspect} after #{before.inspect}" do
        expect(restored("#{before}#{operator}/home/<lain:user>/a")).to eq("#{before}#{operator}/home/alice/a")
      end
    end

    describe "a tilde home" do
      ["~<lain:user>", "cd ~<lain:user>", "curl -A '~<lain:user>'", "curl -d by=~<lain:user> x", "~<lain:user>:x",
       "by ~<lain:user>, ok", "x~<lain:user>/a", "/~<lain:user>/a", "-~<lain:user>/a",
       "(~<lain:user>/a"].each do |written|
        it("leaves #{written.inspect} as written") { expect(restored(written)).to eq(written) }
      end

      ["", " ", "\n", '"', "'", "`", "=", ":"].each do |before|
        it("restores one with a path after #{before.inspect}") do
          expect(restored("#{before}~<lain:user>/a")).to eq("#{before}~alice/a")
        end
      end
    end

    describe "a home path glued to what precedes or follows it" do
      {
        "gcc -I/home/<lain:user>/inc -L/home/<lain:user>/lib" => "gcc -I/home/alice/inc -L/home/alice/lib",
        "-I/home/<lain:user>/inc" => "-I/home/alice/inc",
        %("-I/home/<lain:user>/inc") => %("-I/home/alice/inc"),
        "gcc -isystem /home/<lain:user>/inc" => "gcc -isystem /home/alice/inc",
        "ls /home/<lain:user>*" => "ls /home/alice*",
        "see /home/<lain:user>." => "see /home/alice.",
        "see /home/<lain:user>. Then" => "see /home/alice. Then",
        "(see '/home/<lain:user>.')" => "(see '/home/alice.')",
        'printf "a\n/home/<lain:user>/x"' => 'printf "a\n/home/alice/x"',
        '\t/home/<lain:user>' => '\t/home/alice'
      }.each do |written, real|
        it("restores #{written.inspect}") { expect(restored(written)).to eq(real) }
      end

      [
        "gcc -isystem/home/<lain:user>/inc", "x-I/home/<lain:user>/inc", "--I/home/<lain:user>", "-1/home/<lain:user>",
        "x -1/home/<lain:user>",
        "/home/<lain:user>.d", "/home/<lain:user>..", "-A~<lain:user>/a", '\q/home/<lain:user>'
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

      expect(mac.restore_paths("ls /home/<lain:user>/a by <lain:user>")).to eq("ls /Users/bob/a by <lain:user>")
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
