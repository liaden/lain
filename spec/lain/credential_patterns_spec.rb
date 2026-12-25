# frozen_string_literal: true

require "yaml"

RSpec.describe Lain::CredentialPatterns do
  # The issuer-fixed shapes, the key block since widened from its header to
  # its whole span and the assignment to a compound name holding a literal
  # value. Written out rather than referenced so these examples compare the
  # shipped regexps against a literal, not against themselves. The gated
  # password shapes after them are pinned by what they refuse and store.
  let(:issued_today) do
    start = '(?:(?<![\w-])|(?<=^-|\\\\[ntrbf]|\\\\u\h{4}|%\h\h|[0-9;\[]m))'
    {
      "openai-style api key" => /#{start}sk-[A-Za-z0-9_-]{16,}/,
      "aws access key id" => /AKIA[0-9A-Z]{16}/,
      "pem private key block" => /-----BEGIN(?: [A-Z]+)? PRIVATE KEY-----(?:.*?-----END [A-Z ]*PRIVATE KEY-----|.*)/m,
      "github token" => /#{start}(?:gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,})(?![\w-])/,
      "stripe key" => /(?=[srw])#{start}(?:[sr]k_(?:live|test)|whsec)_[A-Za-z0-9]{8,}/,
      "slack token" => /#{start}xox[abposr]-[0-9A-Za-z-]{10,}/,
      "jwt" => /#{start}eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![\w-])/,
      "credential assignment" => Regexp.new(
        "(?<![A-Za-z0-9])(?:password|passwd|secret|api[_-]?key|token)(?:[_-](?:access[_-])?key(?:[_-]base)?)?" \
        '(?>\s*)(?:=>|:=|[:=])(?>\s*)' \
        '(?:"(?![^"\n]*#\{|\$[{(])[^"\n]+"|\'(?![^\'\n]*#\{|\$[{(])[^\'\n]+\'|' \
        '(?![-@$<:]|#\{|(?-i:ENV[\[.]|params\[|request\.))(?!(?>[^\s"\'`(\[.),;\\\\:]*)::)' \
        '(?=(?>[A-Za-z_]*)[^A-Za-z_\s"\'`(\[.),;\\\\])(?=(?>[0-9_]*)[^0-9_\s"\'`(\[.),;\\\\])' \
        '(?>[^\s"\'`(\[.),;\\\\]{6,})(?![(\[]|\.\w))',
        Regexp::IGNORECASE
      )
    }
  end
  # Slack's 2 rules sit inside the "slack token" shape, which names those tokens.
  let(:issuer_rules) do
    path = File.expand_path("../../lib/lain/issuer_rules.yml", __dir__)
    YAML.safe_load_file(path).fetch("rules").reject { _1.fetch("id").start_with?("slack-") }
  end
  let(:issuer_ids) { issuer_rules.map { _1.fetch("id") } }
  let(:issuer_rows) do
    path = File.expand_path("../fixtures/sensitivity/issuer_corpus.yml", __dir__)
    YAML.safe_load_file(path).select { issuer_ids.include?(_1.fetch("id")) }
  end
  let(:gated_today) { ["quoted password key", "url credentials", "bearer header", "password variable assignment"] }

  def names_matching(consumer, text)
    described_class.for(consumer).filter_map { |name, shape| name if shape.match?(text) }
  end

  # What a consumer that journals ONE name actually reports: the middleware
  # takes `.find`, so iteration order decides which name a line is refused
  # under.
  def first_name_matching(consumer, text)
    described_class.for(consumer).find { |_name, shape| shape.match?(text) }&.first
  end

  describe "the write side's active set" do
    it "holds the issuer-fixed names, the issuer rules, the assignment, then the gated password shapes" do
      prefixed = issued_today.keys - ["credential assignment"]

      expect(described_class.for(:write).keys)
        .to eq(prefixed + issuer_ids + ["credential assignment"] + gated_today)
    end

    it "holds the same issuer-fixed regexps, source and options both" do
      expect(described_class.for(:write).slice(*issued_today.keys)).to eq(issued_today)
    end

    it "is the very table the middleware guards with, so the two cannot drift" do
      expect(Lain::Middleware::RefuseSecretWrites::PATTERNS).to equal(described_class.for(:write))
    end

    it "is frozen, so a consumer cannot widen the other's set by mutating its own" do
      expect(described_class.for(:write)).to be_frozen
      expect(described_class.for(:content)).to be_frozen
    end
  end

  describe "the Slack and JWT issuer prefixes" do
    let(:slack) { %w[xoxb- 64233247356-88832438581-8p7JWeRiA62RVxnYNdDmmpDi].join }
    let(:jwt) { %w[eyJhbGciOiJIUzI1NiJ9. eyJzdWIiOiIxMjM0NSJ9. 2M1gvSBhrQVfK0PPDAa8wImgOI7QU0XDMQrfpX2mPOC].join }

    it "names a bare Slack token on the write side" do
      expect(first_name_matching(:write, "note: #{slack}")).to eq("slack token")
    end

    it "names a bare three-part JWT on the content side" do
      expect(first_name_matching(:content, jwt)).to eq("jwt")
    end

    it "leaves the public header alone, and prose about the prefixes" do
      prose = "eyJhbGciOiJIUzI1NiJ9 see xoxb-style tokens in the docs a JWT starts with eyJ"

      expect(names_matching(:write, prose)).to be_empty
    end
  end

  describe "the issuer rules" do
    def write(body)
      journal = RecordingChannel.new
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "memory_write",
                                          input: { "id" => "n", "description" => "d", "body" => body })
      stored = false
      Lain::Middleware::RefuseSecretWrites.new(journal:).call({ effect:, context: nil }) do |env|
        stored = true
        env.merge(result: Lain::Tool::Result.ok("wrote"))
      end
      [stored, journal.events.map(&:pattern)]
    end

    it "names each rule's token bare on both sides" do
      rows = issuer_rows.to_h { [_1.fetch("id"), _1.fetch("positive").join] }
      named = rows.transform_values { |token| %i[write content].map { first_name_matching(_1, token) } }

      expect(named).to eq(rows.keys.to_h { [_1, [_1, _1]] })
    end

    it "refuses a write of each rule's token and stores its near misses" do
      kinds = %w[positive near_miss glued phrase]
      answers = issuer_rows.to_h do |row|
        [row.fetch("id"), kinds.map { write("note #{row.fetch(_1).join} end") }]
      end

      expect(answers).to eq(issuer_ids.to_h { [_1, [[false, [_1]], *([[true, []]] * 3)]] })
    end

    # Each near miss is clean for 1 reason only, so it would be found if that guard were looser.
    start = '(?:(?<![\w-])|(?<=^-|\\\\[ntrbf]|\\\\u\h{4}|%\h\h|[0-9;\[]m))'
    {
      "near_miss" => ["length", ->(source) { source.sub(/\{([1-9]\d*)(?!.*\{[1-9])/) { "{#{_1[/\d+/].to_i - 1}" } }],
      "glued" => ["word boundary", ->(source) { source.delete_prefix(start) }],
      "phrase" => ["hyphen boundary", ->(source) { source.sub('(?<![\w-])', '(?<!\w)') }]
    }.each do |kind, (guard, loosened)|
      it "holds a #{kind} row for each rule that only its #{guard} keeps out" do
        shapes = described_class::ISSUER_RULES
        admitted = issuer_rows.map do |row|
          shape = shapes.fetch(row.fetch("id"))
          text = row.fetch(kind).join
          [row.fetch("id"), shape.match?(text), Regexp.new(loosened.call(shape.source)).match?(text)]
        end

        expect(admitted).to eq(issuer_ids.map { [_1, false, true] })
      end
    end

    describe "what may stand before a token" do
      def prefixed
        {
          "openai-style api key" => "sk-#{"a" * 20}", "github token" => "ghp_#{"Ab1" * 12}",
          "stripe key" => "sk_live_#{"a" * 24}", "slack token" => "xoxb-#{"1" * 12}",
          "jwt" => %w[eyJaaaaaaaa eyJaaaaaaaa aaaaaaaa].join(".")
        }
      end

      def tokens = prefixed.merge(issuer_rows.to_h { [_1.fetch("id"), _1.fetch("glued").drop(1).join] })

      def ruby_starts(id, text)
        text.b.to_enum(:scan, described_class.for(:content).fetch(id)).map { Regexp.last_match.byteoffset(0).first }
      end

      def rust_starts(id, text)
        index = Lain::Sensitivity::RustShapes.names.index(id)
        Lain::Sensitivity::RustShapes.compiled.scan(text.b).matches.select { _1.first == index }.map { _1[1] }
      end

      leads = ["-", "+", "x\n-", "x\r\n-", "\\n", "\\t", "\\r", "\\b", "\\f", "\\\"", "\\/", "\\u0022", "\\uFEFF",
               "\\u00e9", "%3D", "%3d", "%0a", "\e[31m", "\e[m", "\e[1;31m", "\e[38;5;9m", "\uFEFF", "\u200B", "\u200D",
               "\\\\n", "AAAA+", "ab==", "k/", "\u00e9", "\u65e5"]
      leads.each do |lead|
        it "finds each shape's token after #{lead.inspect}, in Ruby and in Rust" do
          at = lead.bytesize
          starts = tokens.map { |id, token| [id, ruby_starts(id, lead + token), rust_starts(id, lead + token)] }

          expect(starts).to eq(tokens.keys.map { [_1, [at], [at]] })
        end

        it "refuses a write of each shape's token after #{lead.inspect}, read as UTF-8" do
          missed = tokens.reject { |id, token| described_class.for(:write).fetch(id).match?("#{lead}#{token} end") }

          expect(missed.keys).to eq([])
        end
      end

      where(:lead) do
        [
          ["a"],
          ["Z"],
          ["7"],
          ["_"],
          ["x-"],
          ["my"],
          ["gitlab-x-"],
          ["--"],
          [" --"],
          ["a\n--"],
          ["x\\-"],
          ["%zz"],
          ["%3"],
          ["[abcm"],
          ["m"],
          ["\\u00"],
          ["\\uzzzz"],
          ["\\x"],
          ["n"],
          ["u0022"]
        ]
      end
      with_them do
        it "finds no token after it, in Ruby or Rust" do
          found = tokens.reject do |id, token|
            [ruby_starts(id, lead + token), rust_starts(id, lead + token)] == [[], []]
          end

          expect(found.keys).to eq([])
        end
      end
    end

    describe "how long a token may be" do
      {
        "aws-amazon-bedrock-api-key-long-lived" => [269, ->(n) { "ABSK#{"a" * n}" }],
        "gitlab-cicd-job-token" => [5, ->(n) { "glcbt-#{"a" * n}_#{"b" * 20}" }],
        "gitlab-pat-routable" => [300, ->(n) { "glpat-#{"a" * n}.#{"b" * 9}" }],
        "planetscale-oauth-token" => [64, ->(n) { "pscale_oauth_#{"a" * n}" }],
        "pypi-upload-token" => [1000, ->(n) { "pypi-AgEIcHlwaS5vcmc#{"a" * n}" }],
        "vault-batch-token" => [300, ->(n) { "hvb.#{"a" * n}" }]
      }.each do |id, (most, build)|
        it "finds a #{id} of the longest length, and none longer" do
          shape = described_class.for(:content).fetch(id)

          expect([most, most + 1].map { shape.match?(build.call(_1)) }).to eq([true, false])
        end
      end

      it "finds a sentry-org-token with either run at its longest, and none longer" do
        shape = described_class.for(:content).fetch("sentry-org-token")
        found = [[200, 10], [10, 200], [201, 10], [10, 201]].map do |before, after|
          shape.match?("sntrys_eyJpYXQiO#{"b" * before}LCJyZWdpb25fdXJs#{"b" * after}_#{"c" * 43}")
        end

        expect(found).to eq([true, true, false, false])
      end
    end

    it "reads the end of a token from its last run, not its first" do
      notion = "ntn_#{"0" * 46}"
      cicd = "glcbt-a_#{"b" * 20}"
      found = { "notion-api-token" => [notion, "#{notion}a"], "gitlab-cicd-job-token" => [cicd, "#{cicd}_"] }
              .map { |id, texts| texts.map { described_class.for(:content).fetch(id).match?(_1) } }

      expect(found).to eq([[true, false], [true, false]])
    end

    # A filler value is refused like a real one: no entropy bar reaches the write side.
    {
      "openai-style api key" => ["sk-ant-", "x" * 24],
      "github token" => ["ghp_", "x" * 36],
      "slack token" => ["xoxb-", "x" * 12],
      "gitlab-pat" => ["glpat-", "x" * 20],
      "gitlab-deploy-token" => ["gldt-", "x" * 20],
      "gitlab-runner-authentication-token" => ["glrt-", "x" * 20],
      "gcp-api-key" => ["AIza", "x" * 35],
      "databricks-api-token" => ["dapi", "0" * 32],
      "digitalocean-pat" => ["dop_v1_", "0" * 64],
      "notion-api-token" => ["ntn_", "0" * 46],
      "perplexity-api-key" => ["pplx-", "x" * 48],
      "pulumi-api-token" => ["pul-", "0" * 40],
      "pypi-upload-token" => ["pypi-AgEIcHlwaS5vcmc", "x" * 50],
      "rubygems-api-token" => ["rubygems_", "0" * 48],
      "shopify-access-token" => ["shpat_", "0" * 32]
    }.each do |name, parts|
      it "refuses a filler #{name} from a doc, and masks it" do
        text = "set it to #{parts.join} first"

        expect(write(text)).to eq([false, [name]])
        expect(Lain::Sensitivity::Regions.detect(text).map(&:bytes)).to eq([parts.join])
      end

      it "stores the #{name} prefix with a short filler" do
        expect(write("set it to #{parts.first}xxxx first")).to eq([true, []])
      end
    end

    # A `.` may end any token; 1 rule's alphabet holds it, so that rule takes the `.` along.
    describe "what may follow a token" do
      def spans(id, text)
        set = Lain::Sensitivity::RustShapes.compiled
        index = Lain::Sensitivity::RustShapes.names.index(id)
        rust = set.scan(text.b).matches.select { _1.first == index }.map { |_, _, _, groups| groups.fetch("value") }
        found = text.b.to_enum(:scan, described_class.for(:content).fetch(id)).map { Regexp.last_match }
        ruby = found.map { _1.byteoffset(:value) }
        { "ruby" => ruby, "rust" => rust }
      end

      terminators = [")", ".", ",", "]", "}", "<", ">", ":", ";", "!", "?", "&", "|", "\\", "@", "\xC3\xA9".b, ""]
      terminators.each do |terminator|
        it "finds each rule's token whole before #{terminator.inspect}, in Ruby and in Rust" do
          issuer_rows.each do |row|
            id = row.fetch("id")
            [row.fetch("positive").join, row.fetch("glued").drop(1).join].each do |token|
              finish = 4 + token.bytesize
              finish += 1 if id == "planetscale-oauth-token" && terminator == "."
              both = { "ruby" => [[4, finish]], "rust" => [[4, finish]] }

              expect(spans(id, "see ".b + token.b + terminator.b)).to eq(both), "#{id} before #{terminator.inspect}"
            end
          end
        end
      end

      it "ends a hex token at a letter or a hyphen its alphabet lacks" do
        token = "pul-#{"0" * 40}"

        expect(%w[g -x _y].map { spans("pulumi-api-token", "see #{token}#{_1}").values.uniq })
          .to all(eq([[[4, 4 + token.bytesize]]]))
      end

      it "keeps all of a token's padding, whatever follows it" do
        padded = { "1password-service-account-token" => "ops_eyJ#{"a" * 250}===",
                   "aws-amazon-bedrock-api-key-long-lived" => "ABSK#{"a" * 109}==" }
        ends = ["/", "+", "a", "=", "/x", ")", ""]
        found = padded.map { |id, token| ends.map { spans(id, "see #{token}#{_1}").values.uniq } }

        expect(found).to eq(padded.values.map { |token| [[[[4, 4 + token.bytesize]]]] * ends.size })
      end

      it "still finds a planetscale token of the longest length before a full stop" do
        token = "pscale_oauth_#{"a" * 64}"

        expect(spans("planetscale-oauth-token", "see #{token}.").values.uniq).to eq([[[4, 4 + token.bytesize]]])
      end
    end

    it "stores a sentence that names an issuer" do
      expect(write("the GitLab deploy token starts with gldt- and rotates monthly")).to eq([true, []])
    end

    it "leaves what follows a token out of its span" do
      token = issuer_rows.find { _1.fetch("id") == "pulumi-api-token" }.fetch("positive").join

      expect(described_class.for(:content).fetch("pulumi-api-token").match("a #{token}\nnext")[0]).to eq(token)
    end
  end

  # The regression the lookbehind exists for: unanchored, the key shape matched
  # inside hyphenated prose and refused a benign write under a pattern name it
  # never honestly matched. Asserted at the table so the move cannot lose it.
  describe "the api-key shape still stands alone" do
    let(:key) { described_class.for(:write).fetch("openai-style api key") }

    it "keeps the lookbehind rather than a bare word boundary" do
      expect(key.source).to include('(?<![\w-])')
    end

    it "does not match a hyphenated slug that merely contains sk-" do
      expect(key).not_to match("my-project-sk-#{"a" * 20}")
      expect(key).not_to match("ask-someone-to-help-with-planning-next-year")
    end

    it "still matches a real-shaped key at start, mid-sentence and after punctuation" do
      bodies = ["sk-#{"a" * 20}", "my key is sk-#{"a" * 20}", "KEY=sk-#{"a" * 20}"]

      expect(bodies).to all(match(key))
    end
  end

  # The whole block is one span, so a mask built from it covers the short last
  # base64 line that no entropy run reaches. A block the text cuts off before
  # its END -- a bounded read, a window -- is covered to the end of the text.
  describe "the private key block" do
    let(:block) { described_class.for(:content).fetch("pem private key block") }
    let(:pem) do
      "-----BEGIN RSA PRIVATE KEY-----\n" \
        "MIIG5AIBAAKCAYEAqwertyuiopasdfghjklzxcvbnmQWERTYUIOPASDFGHJKLZXC\n" \
        "Zm9vYmFy==\n" \
        "-----END RSA PRIVATE KEY-----\n"
    end

    it "spans BEGIN through END, the short last line inside it" do
      expect(block.match("before\n#{pem}after\n")[0]).to eq(pem.chomp)
    end

    it "spans to the end of the text when no END follows" do
      truncated = pem.lines.first(3).join

      expect(block.match("before\n#{truncated}")[0]).to eq(truncated)
    end

    it "keeps two blocks apart rather than spanning the text between them" do
      text = "#{pem}ordinary line\n#{pem}"

      expect(text.to_enum(:scan, block).map { Regexp.last_match[0] }).to eq([pem.chomp] * 2)
    end

    it "is the same shape on the write side, which refuses on the header alone" do
      expect(described_class.for(:write).fetch("pem private key block")).to equal(block)
      expect(block).to match("-----BEGIN OPENSSH PRIVATE KEY-----")
    end
  end

  describe "the credential assignment shape" do
    let(:shape) { described_class.for(:write).fetch("credential assignment") }

    it "sees the word as the last segment of a compound name holding a literal" do
      lines = ["AWS_SECRET_ACCESS_KEY=abc123def", "DB_PASSWORD=hunter2pass", "GITHUB_TOKEN=ghx_abc123",
               "OPENAI_API_KEY=sk-abc123", "STRIPE_SECRET=abc123def", "SECRET_KEY_BASE=abc123def456",
               "export SLACK_TOKEN=xoxb-abc123", %(api_token = "hunter2"), "password: hunter2pass."]

      expect(lines).to all(match(shape))
    end

    # A value that names something else -- a reference, a call, a bare word or
    # identifier -- is ordinary code, and the write side refuses a human's own
    # prose, so it may not refuse these.
    it "leaves ordinary code alone" do
      lines = ["token_count = 5", "max_tokens: 100", "note: remember this", "access_token = request.headers['X']",
               "id_token: nil", "refresh_token: params[:refresh]", "auth_token = SecureRandom.hex",
               "reset_password = true", "confirm_password: string", "page_token = resp.next",
               "client_secret: <%= ENV['X'] %>", "token_count = 123456"]

      expect(lines.grep_v(shape)).to eq(lines)
    end

    it "leaves a call, a reference, an interpolation and a short or numeric value alone" do
      lines = ["token = utf8_encode(x)", "token = response2.body", "password = hmac_sha256(key, msg)",
               "token = get_token2()", "secret = s3_bucket.key", "token = $abc123", "token = @tok3n_x",
               "token = abc12", "echo ${GITHUB_TOKEN:-unset}", %(api_key = "\#{api_key}"), "token = \#{placeholder}",
               %(token = "$(direnv exec . printenv X)"), "token = 12_345", "password: <redacted>",
               "auth_token = Lain::Token", "token = ::Token", "token: :bearer", %(token = "Bearer \#{t}")]

      expect(lines.grep_v(shape)).to eq(lines)
    end

    it "excludes a reference by its exact spelling, so a value merely starting with those letters is still seen" do
      lines = ["password=Envy2024!", "token=requestor99", "secret=Paramsx9z"]

      expect(lines).to all(match(shape))
    end

    it "accepts => and := as the assignment" do
      lines = [%(:password => "hunter2pass"), %(password := "hunter2pass")]

      expect(lines).to all(match(shape))
    end

    it "ends a bare value before a backslash, so a source escape is not part of it" do
      expect(shape.match(%(GITHUB_TOKEN=ghx_abc123\\n))[0]).to eq("TOKEN=ghx_abc123")
    end

    it "ends a bare value before a backtick or trailing punctuation" do
      values = ["`DB_PASSWORD=hunter2pass`.", "(DB_PASSWORD=hunter2pass)", "DB_PASSWORD=hunter2pass;",
                "DB_PASSWORD=hunter2pass, then"].map { shape.match(_1)[0] }

      expect(values).to all(eq("PASSWORD=hunter2pass"))
    end
  end

  # A real .env line keeps the name the read side journaled before the write
  # side widened, so reason counts do not shift; only a line the old shapes
  # never saw gets the new name.
  describe "which name the read side gives an assignment" do
    it "keeps the dotenv name for a compound .env line" do
      expect(first_name_matching(:content, "GITHUB_TOKEN=ghx_abc123def\n")).to eq("dotenv assignment")
    end

    it "keeps the credential name for a bare credential word" do
      expect(first_name_matching(:content, "password: hunter2pass")).to eq("credential assignment")
    end

    it "gives the new name to a compound literal only the widened shape sees" do
      expect(first_name_matching(:content, "then set DB_PASSWORD=hunter2pass")).to eq("credential literal assignment")
    end
  end

  describe "selecting a consumer" do
    # A read must mask whatever a write refuses: every write-side sample the
    # write side refuses is named by some content-side shape.
    it "gives the content side everything the write side has" do
      samples = ["sk-#{"a" * 20}", "AKIA#{"A" * 16}", "-----BEGIN PRIVATE KEY-----", "password: hunter2",
                 "AWS_SECRET_ACCESS_KEY=abc123def", "DB_PASSWORD=hunter2pass", "GITHUB_TOKEN=ghx_abc123",
                 "OPENAI_API_KEY=sk-abc123", "STRIPE_SECRET=abc123def", "SECRET_KEY_BASE=abc123def456",
                 "export SLACK_TOKEN=xoxb-abc123", "token_count = 5", "max_tokens: 100", "note: remember this",
                 "access_token = request.headers['X']", "id_token: nil", "refresh_token: params[:refresh]",
                 "auth_token = SecureRandom.hex", "reset_password = true", "confirm_password: string",
                 "page_token = resp.next", "client_secret: <%= ENV['X'] %>", '{"password": "hunter2pass"}',
                 "PGPASSWORD=hunter2pass", "MYSQL_PWD=hunter2pass", "postgres://app:hunter2pw@db/main",
                 "Authorization: Bearer abcdefgh12345678", "ghp_#{"a" * 36}"]
      unmasked = samples.select { names_matching(:write, _1).any? && names_matching(:content, _1).empty? }

      expect(described_class.for(:content).keys).to include(*described_class.for(:write).keys)
      expect(unmasked).to be_empty
    end

    it "gives the content side shapes the write side does not have" do
      extra = described_class.for(:content).keys - described_class.for(:write).keys
      expect(extra).not_to be_empty
    end

    it "names the known consumers when asked for one that does not exist" do
      expect { described_class.for(:writes) }.to raise_error(ArgumentError, /:writes.*write.*content/m)
    end
  end

  # The card's point: one table so the sides cannot drift, but the read side
  # needs shapes the write side must not gain. A single undifferentiated
  # constant can only satisfy one of those.
  describe "a widened shape does not reach the write side" do
    let(:prose) { "note: remember this" }

    it "matches the content side's yaml assignment shape" do
      expect(names_matching(:content, prose)).to include("yaml assignment")
    end

    it "matches nothing at all in the write set" do
      expect(names_matching(:write, prose)).to be_empty
    end

    it "does not refuse a memory_write whose body is that prose" do
      journal = RecordingChannel.new
      guard = Lain::Middleware::RefuseSecretWrites.new(journal:)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "memory_write",
                                          input: { "id" => "n", "description" => "d", "body" => prose })
      called = false
      guard.call({ effect:, context: nil }) do |env|
        called = true
        env.merge(result: Lain::Tool::Result.ok("wrote"))
      end

      expect(called).to be(true)
      expect(journal.events).to be_empty
    end
  end

  # The read side's suffixed key and mysql flag mask a value inside a line,
  # where a false hit costs one release decision; on the write side the same
  # shapes would refuse a note that only says where a password lives.
  describe "the password shapes that stay on the read side" do
    ["db_password: is stored in vault", "mysql -u root -pager less"].each do |prose|
      it "refuses nothing on the write side for #{prose.inspect}" do
        expect(names_matching(:write, prose)).to be_empty
      end
    end
  end

  describe "the password variable assignment" do
    let(:shape) { described_class.for(:write).fetch("password variable assignment") }

    it "sees an upper-case name ending in a password word holding a literal, bare or quoted" do
      lines = ["PGPASSWORD=hunter2pass", "MYSQL_PWD=hunter2pass", "export SMTP_PASSWD=hunter2pass",
               "run PGPASSWORD=hunter2pass psql", "PGPASSWORD='hunter2pass'", %(export PGPASSWORD="hunter2pass"),
               "MYSQL_PWD='hunter2pass'"]

      expect(lines).to all(match(shape))
    end

    it "leaves a reference, a dull value, a lower-case name and a directory alone" do
      lines = ["PGPASSWORD=$DB_PASSWORD", "PGPASSWORD=${DB_PASSWORD}", "PGPASSWORD=hunterpass",
               "pgpassword=hunter2pass", "OLDPWD=/home/tara/dev", "PWD=/home/tara/dev", "PGPASSWORD=ENV.fetch",
               "HOST_PWD=/home/tara/dev", "ORIGINAL_PWD=/srv/app", "INITIAL_PWD=/home/tara", "BUILD_PWD=~/build2",
               "HOST_PWD='/home/tara/dev'", %(PGPASSWORD="$DB_PASSWORD"), %(PGPASSWORD="${DB_PASSWORD}"),
               "PGPASSWORD='abc1'", "ORIG_PWD=$(pwd)"]

      expect(lines.grep_v(shape)).to eq(lines)
    end
  end

  # The read side leaves a reference, a template and a dull value clear, so
  # the write side may not refuse a note for holding one.
  describe "the gated password shapes" do
    ["postgres://app:${DB_PASSWORD}@db/main", "postgres://app:$PGPASSWORD@db/main", '{"password": "${DB_PASS}"}',
     "postgres://user:pass@localhost/db", "amqp://guest:guest@localhost:5672/",
     "http://localhost:3000?email=tara@example.com", "http://localhost:3000#frag@x",
     "the header is Authorization: Bearer followed by the token", "Authorization: Bearer YOUR_TOKEN_HERE"]
      .each do |line|
      it "refuses nothing on the write side for #{line.inspect}" do
        expect(names_matching(:write, line)).to be_empty
      end
    end

    {
      "postgres://app:hunter2pw@db/main" => "url credentials", '{"password": "hunter2pass"}' => "quoted password key",
      "Authorization: Bearer abcdefgh12345678" => "bearer header"
    }.each do |line, name|
      it "still names #{name.inspect} for #{line.inspect}" do
        expect(names_matching(:write, line)).to eq([name])
      end
    end
  end

  # Which name a consumer that journals ONE name gives a line both an older
  # shape and a gated one see.
  describe "the order of the shapes" do
    it "names the issuer prefix on the write side ahead of the assignment holding it" do
      expect(first_name_matching(:write, "GITHUB_TOKEN=ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gH3jK5")).to eq("github token")
    end

    it "keeps the dotenv name on the read side for a .env line holding url credentials" do
      expect(first_name_matching(:content, "DATABASE_URL=postgres://app:hunter2pw@db/main"))
        .to eq("dotenv assignment")
    end

    it "keeps the literal name on the read side ahead of the password variable" do
      expect(first_name_matching(:content, "then set PGPASSWORD=hunter2pass")).to eq("password variable assignment")
      expect(first_name_matching(:content, "then set DB_PASSWORD=hunter2pass")).to eq("credential literal assignment")
    end
  end

  describe "credential-file shapes on the content side" do
    it "names each format on the content side and none on the write side" do
      lines = ["machine h login u password hunter2hunter2", "db.example:5432:app:alice:s3cretpass",
               "alice:$apr1$abc$0123456789abcdefghijk", "password s3cretpass"]
      named = /netrc|pgpass|htpasswd|msmtprc/

      expect(lines.map { names_matching(:write, _1) }).to all(be_empty)
      expect(lines.map { names_matching(:content, _1) }).to all(include(a_string_matching(named)))
    end
  end

  describe "assignment shapes on the content side" do
    it "names a pattern for a dotenv line" do
      line = "ANTHROPIC_API_KEY=sk-ant-0000000000000000000"

      expect(names_matching(:content, line)).not_to be_empty
      expect(names_matching(:content, line)).to include("dotenv assignment")
    end

    it "sees a compound credential name on both sides, the write side naming the credential" do
      line = "DATABASE_PASSWORD=hunter2pass"

      expect(names_matching(:write, line)).to eq(["credential assignment", "password variable assignment"])
      expect(first_name_matching(:write, line)).to eq("credential assignment")
      expect(names_matching(:content, line)).to include("dotenv assignment")
    end

    it "names a pattern for a quoted toml assignment" do
      expect(names_matching(:content, %(api_token = "hunter2"))).to include("toml assignment")
    end

    it "reads a dotenv assignment anywhere in multi-line file bytes, not only the first line" do
      bytes = "# comment\n\nexport SESSION_SECRET=hunter2\n"

      expect(names_matching(:content, bytes)).to include("dotenv assignment")
    end

    # WRITE merges FIRST, so a line that is both an assignment and a known
    # issuer prefix is journaled under the shape that says more. Reversing the
    # merge leaves every other example in this file green.
    it "names the issuer prefix, not the syntax, when a line matches both" do
      line = %(api_key = "sk-#{"a" * 20}")

      expect(names_matching(:content, line)).to include("openai-style api key", "toml assignment")
      expect(first_name_matching(:content, line)).to eq("openai-style api key")
    end
  end

  # `for(:content)` exists to be run over raw file bytes, and Ruby's
  # regexp engine cares about the String's ENCODING, not its contents. The
  # contract is: hand it binary. These examples are the verification that
  # `File.binread` satisfies it, and the demonstration of why the contract is
  # needed at all. Normalizing inside the table is deliberately NOT done here
  # -- that is a calibration decision, not this table's.
  describe "the encoding contract for raw file bytes" do
    it "scans ASCII-8BIT bytes holding high bytes, and still finds the assignment" do
      bytes = (+"caf\xC3\xA9 notes\nSECRET_TOKEN=hunter2\n").force_encoding(Encoding::ASCII_8BIT)

      expect(names_matching(:content, bytes)).to include("dotenv assignment")
    end

    it "scans a BOM'd blob without raising" do
      bytes = (+"\xEF\xBB\xBF# config\nAPI_TOKEN=hunter2\n").force_encoding(Encoding::ASCII_8BIT)

      expect { names_matching(:content, bytes) }.not_to raise_error
      expect(names_matching(:content, bytes)).to include("dotenv assignment")
    end

    # `^` anchors before the BOM, and a BOM is not `[ \t]`, so the line-anchored
    # shapes cannot see a name the BOM sits directly in front of. The literal
    # assignment is not anchored, so a compound credential name there is seen.
    it "sees a credential literal a BOM sits directly in front of on line 1" do
      bytes = (+"\xEF\xBB\xBFAPI_TOKEN=hunter2\n").force_encoding(Encoding::ASCII_8BIT)

      expect(names_matching(:content, bytes)).to eq(["credential literal assignment"])
    end

    it "raises on a String whose encoding says UTF-8 but whose bytes are not" do
      invalid = (+"caf\xC3\x28 SECRET_TOKEN=hunter2").force_encoding(Encoding::UTF_8)

      expect(invalid.valid_encoding?).to be(false)
      expect { names_matching(:content, invalid) }.to raise_error(ArgumentError, /invalid byte sequence/)
    end

    # The documented encoding trap: UTF-16 is not
    # ASCII-compatible, and `valid_encoding?` is TRUE, so a caller cannot use
    # that predicate to decide whether a scan is safe.
    it "raises on UTF-16 even though its valid_encoding? is true" do
      utf16 = "SECRET_TOKEN=hunter2".encode(Encoding::UTF_16)

      expect(utf16.valid_encoding?).to be(true)
      expect { names_matching(:content, utf16) }.to raise_error(Encoding::CompatibilityError)
    end
  end

  # The yaml shape needs only a colon and a space, so it matches ordinary
  # prose. Recorded, not fixed: it is honest about being a SYNTAX shape, it is
  # kept off the write side, and a later calibration should tune it rather
  # than discover it.
  describe "the yaml assignment shape is imprecise by construction" do
    let(:prose) { "TODO: fix this" }

    it "names ordinary prose of the form 'word: text'" do
      expect(first_name_matching(:content, prose)).to eq("yaml assignment")
    end

    it "reaches nothing on the write side, which is what keeps the imprecision harmless" do
      expect(names_matching(:write, prose)).to be_empty
    end
  end

  describe "hyphenated prose is not a key" do
    let(:prose) { "ask-someone-to-help-with-this" }

    it "matches nothing on the write side" do
      expect(names_matching(:write, prose)).to be_empty
    end

    it "matches nothing on the content side either" do
      expect(names_matching(:content, prose)).to be_empty
    end
  end

  # A pattern name inside the reserved namespace would make `decline?` report a
  # genuine credential hit as a judgment call -- the exact inverse of the
  # mislabel the namespace exists to fix, and silent.
  describe "the reserved decline namespace" do
    it "refuses to build a table holding a name inside it" do
      expect { described_class.unreserved("decline:oracle" => /x/) }
        .to raise_error(/reserved "decline:" namespace/)
    end

    it "names the offending pattern when it refuses" do
      expect { described_class.unreserved("decline:oracle" => /x/) }
        .to raise_error(/decline:oracle/)
    end

    it "builds a table whose names are all outside it" do
      table = described_class.unreserved("aws access key id" => /AKIA/)

      expect(table).to eq("aws access key id" => /AKIA/)
      expect(table).to be_frozen
    end

    it "holds no reserved name in any shipped set" do
      %i[write content].each do |consumer|
        expect(described_class.for(consumer).keys.select { |name| described_class.decline?(name) }).to be_empty
      end
    end

    it "is the one prefix the middleware's decline? tests, so the two cannot drift" do
      expect(Lain::Middleware::RefuseSecretWrites::DECLINE_PREFIX).to eq(described_class::DECLINE_PREFIX)
      expect(Lain::Middleware::RefuseSecretWrites).to be_decline(described_class::DECLINE_PREFIX)
    end
  end
end
