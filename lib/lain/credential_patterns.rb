# frozen_string_literal: true

require "yaml"

module Lain
  # The one table of credential shapes, selected per consumer. A single
  # undifferentiated constant cannot satisfy both truths at once: the sides must
  # not drift apart, and the read side needs shapes the write side must not gain.
  #
  # `for(:write)` guards {Middleware::RefuseSecretWrites}, which refuses a user's
  # own prose, so every shape in it is gated on a credential NAME or an
  # issuer-fixed prefix. `for(:content)` adds assignment shapes and runs over file
  # BYTES, where an unrecognized `KEY=value` is exactly the risk and no prose is
  # being refused -- widening the write side with them would start refusing
  # `memory_write` on any note containing `foo: bar`.
  #
  # The assignment shapes are named for their SYNTAX rather than a credential,
  # because that is what they honestly detect: the name is what gets journaled
  # and put in a model-facing error, and calling a matched `foo: bar` a
  # credential teaches the model the wrong lesson.
  #
  # ENCODING CONTRACT: hand `for(:content)` BINARY bytes -- `File.binread`, not
  # `File.read`. Every shape is pure ASCII, so the regexps are US-ASCII with
  # `fixed_encoding?` false and match any ASCII-compatible encoding, ASCII-8BIT
  # included. What they cannot survive is a String whose declared encoding
  # disagrees with its bytes: invalid UTF-8 raises ArgumentError, and UTF-16
  # raises Encoding::CompatibilityError while `valid_encoding?` answers TRUE --
  # which is why a caller cannot use that predicate to decide a scan is safe.
  # Binary bytes have neither failure mode, but not raising is not finding: in
  # UTF-16 bytes a NUL splits every shape, so they match nothing. This table
  # deliberately does not normalize: one that re-encoded its input would hide
  # which consumer needed it. {Sensitivity::Regions::View} is where the read
  # side decodes UTF-16 before matching.
  module CredentialPatterns
    # A refusal that came from a judgment rather than a named pattern is not a
    # pattern hit. {Telemetry::WriteRefused} requires `pattern` non-nil, so a
    # decline carries a reason from this reserved namespace instead -- and no
    # pattern name may collide with it, or a genuine credential hit reads as a
    # judgment call.
    #
    # {Telemetry::WriteRefused} owns the FIELD and could have held the prefix,
    # but the prefix constrains what may be a pattern NAME and the names are
    # here. Telemetry describes a record's shape and never inspects a
    # vocabulary; the rule would sit apart from the only data that can violate it.
    DECLINE_PREFIX = "decline:"

    # @param reason [String] a journaled {Telemetry::WriteRefused#pattern}
    # @return [Boolean] true if a judgment declined the write, false if a
    #   credential pattern matched it
    def self.decline?(reason) = reason.start_with?(DECLINE_PREFIX)

    # Every set is built through this, so a new one cannot skip the check, which
    # asserts through {.decline?} itself rather than a second spelling of it.
    #
    # @param patterns [Hash{String => Regexp}]
    # @return [Hash{String => Regexp}] frozen
    def self.unreserved(patterns)
      reserved = patterns.keys.select { |name| decline?(name) }
      raise "credential patterns may not use the reserved #{DECLINE_PREFIX.inspect} namespace: #{reserved.inspect}" \
        unless reserved.empty?

      patterns.freeze
    end

    # One vocabulary for both assignment shapes. The write side's shape takes
    # the word as the last segment of a compound name, but only with a value
    # that looks like a literal, because it refuses a human's own prose and
    # ordinary code must pass: a reference, a constant or symbol, an
    # interpolation, a call or index, and a value of only letters or only
    # digits are not literals. Each run is atomic, since a backtracking one is
    # quadratic on a long pasted line.
    VOCABULARY = "password|passwd|secret|api[_-]?key|token"
    ASSIGNED_NAME = "(?<![A-Za-z0-9])(?:#{VOCABULARY})(?:[_-](?:access[_-])?key(?:[_-]base)?)?".freeze
    SEPARATOR = '(?>\s*)(?:=>|:=|[:=])(?>\s*)'
    QUOTED_LITERAL = '"(?![^"\n]*#\{|\$[{(])[^"\n]+"|\'(?![^\'\n]*#\{|\$[{(])[^\'\n]+\''
    VALUE_STOPS = '\s"\'`(\[.),;\\\\'
    BARE_LITERAL = '(?![-@$<:]|#\{|(?-i:ENV[\[.]|params\[|request\.))' \
                   "(?!(?>[^#{VALUE_STOPS}:]*)::)" \
                   "(?=(?>[A-Za-z_]*)[^A-Za-z_#{VALUE_STOPS}])(?=(?>[0-9_]*)[^0-9_#{VALUE_STOPS}])" \
                   "(?>[^#{VALUE_STOPS}]{6,})" \
                   '(?![(\[]|\.\w)'.freeze
    private_constant :VOCABULARY, :ASSIGNED_NAME, :SEPARATOR, :QUOTED_LITERAL, :VALUE_STOPS, :BARE_LITERAL

    # Where a secret is read FROM, so a value that is wholly one hides a name and
    # carries nothing. Both sides gate on it, which is why it is public: the read
    # side anchors it to a whole value, the write side to the value's delimiter.
    # Case-sensitive inside any table, since `$UPPER_NAME` is the variable shape.
    REFERENCE = '(?-i:\$\{[A-Za-z_]\w*\}|\$?\{\{\s*[\w.]+\s*\}\}|\$[A-Z_][A-Z0-9_]*|\$\([\w./-]+\)' \
                '|ENV(?:\[\s*(?:"\w+"|\'\w+\')\s*\]|\.fetch\(\s*(?:"\w+"|\'\w+\')\s*\))' \
                '|Rails\.application\.credentials\.dig\((?:\s*:\w+\s*,?)*\)?)'

    # A name hint is a weak signal and needs the value to be worth showing a
    # human. Without this floor the name arm reported `)`, `,`, `=`, `>` and
    # bare integers -- 24 pure-punctuation regions across `lib/` alone, each of
    # which becomes a prompt reading "release the value `)`?".
    #
    # SIX, not eight. The junk this exists to kill is 1-2 characters of
    # punctuation and 4-character integers, so six clears all of it -- while
    # eight would discard a `DATABASE_PASSWORD` holding `hunter2`, which is the
    # exact case the name-substring gate is argued from. A floor that deletes the recall
    # its own gate was designed to buy is set too high, whatever round number
    # it matches.
    SUBSTANCE_LENGTH = 6

    # The write side only matches a pattern, so the read side's value gate has
    # to be written into one.
    def self.real_value(chars, stop)
      "(?!#{REFERENCE}#{stop})(?=(?>#{chars}{#{SUBSTANCE_LENGTH},})#{stop})(?=#{chars}*?[A-Za-z0-9])#{chars}+"
    end
    private_class_method :real_value

    QUOTED_VALUE = %{(?<q>["'])#{real_value(%q([^"'\n]), '\k<q>')}\\k<q>}.freeze
    private_constant :QUOTED_VALUE

    # Where a token may start: not inside a word or a hyphenated name, except that a letter, a digit or a
    # hyphen is no part of a name when it ends a diff's line mark, a JSON or shell escape, a percent escape
    # or an ANSI colour. An escaped backslash before an `n` reads as an escape too, which only over-masks.
    # A combined diff's 2 marks and a grep of a diff are not exceptions, since `--` before a token is a flag's.
    # 1 lookbehind holds the exceptions because as separate ones they cost a dense text 4 times the scan.
    START = '(?:(?<![\w-])|(?<=^-|\\\\[ntrbf]|\\\\u\h{4}|%\h\h|[0-9;\[]m))'
    private_constant :START

    # The sk- shape is anchored with a lookbehind because unanchored it matched
    # INSIDE hyphenated prose ("ask-someone-to-help-..."), refusing a benign
    # write under a pattern name it never honestly matched: a real key stands
    # alone, never run into by a preceding word char or hyphen.
    #
    # The key block is one span from BEGIN through its END, because the read
    # side masks the span: matching the header alone left each base64 line to
    # the entropy detector, which misses a short last line -- half the 3072-bit
    # PKCS#8 keys `openssl genrsa` writes kept their tail in a masked read.
    # Text that ends before an END is covered to its end, since a bounded read
    # or a window can cut a block off; the write side still refuses on the
    # header alone.
    #
    # A Stripe value is found by its prefix alone, since a short or dull one
    # never reaches the entropy detector; the publishable `pk_` key is public.
    # Its shape opens with no fixed letter, so it looks for 1 of 3 before it asks where a token may start.
    # Slack and JWT are found the same way: a JWT needs both `eyJ` parts, so the
    # public header alone is not one.
    PREFIXED = unreserved(
      "openai-style api key" => /#{START}sk-[A-Za-z0-9_-]{16,}/,
      "aws access key id" => /AKIA[0-9A-Z]{16}/,
      "pem private key block" => /-----BEGIN(?: [A-Z]+)? PRIVATE KEY-----(?:.*?-----END [A-Z ]*PRIVATE KEY-----|.*)/m,
      "github token" => /#{START}(?:gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,})(?![\w-])/,
      "stripe key" => /(?=[srw])#{START}(?:[sr]k_(?:live|test)|whsec)_[A-Za-z0-9]{8,}/,
      "slack token" => /#{START}xox[abposr]-[0-9A-Za-z-]{10,}/,
      "jwt" => /#{START}eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![\w-])/
    )
    private_constant :PREFIXED

    # The 2 Slack rules are left out because the Slack shape names their tokens already.
    ISSUER_COVERED = %w[slack-bot-token slack-legacy-bot-token].freeze
    ISSUER_ROWS = YAML.safe_load_file(File.expand_path("issuer_rules.yml", __dir__))
                      .fetch("rules").reject { ISSUER_COVERED.include?(_1.fetch("id")) }.freeze
    # How gitleaks ends a rule: a delimiter it consumes, or a word boundary. Neither is kept, because
    # `(token)` and `token.` would be missed, and a consumed newline would be masked.
    ISSUER_ENDING = /(?:\(\?:\[[^\]]*\]\|[^()]*\)|\\b)\z/
    # A `.` ends a sentence and a `=` pads, so either may follow a token whose alphabet holds it.
    ENDS_ANY_TOKEN = /\\\.|=/
    # The end is looked for before the padding: after it, a `/` would cost the token its last `=`.
    ISSUER_PADDING = /\A(.*?)((?:=\{0,\d\})?\)*)\z/
    private_constant :ISSUER_COVERED, :ISSUER_ROWS, :ISSUER_ENDING, :ENDS_ANY_TOKEN, :ISSUER_PADDING

    # The whole token is the `value` group, because base64 padding would otherwise make one read
    # as an assignment to a name. Anything outside the alphabet of its last run ends it.
    def self.issuer_shape(source)
      token = source.sub(ISSUER_ENDING, "").delete_prefix('\b')
      alphabet = token.scan(/\[[^\]]*\]/).last.gsub(ENDS_ANY_TOKEN, "")
      run, padding = token.match(ISSUER_PADDING).captures
      Regexp.new("#{START}(?<value>#{run}(?!#{alphabet})#{padding})")
    end
    private_class_method :issuer_shape

    ISSUER_RULES = unreserved(ISSUER_ROWS.to_h { [_1.fetch("id"), issuer_shape(_1.fetch("regex"))] })
    # The literals each rule's matches hold, for the prefilter that skips a text without one.
    ISSUER_PREFIXES = ISSUER_ROWS.to_h { [_1.fetch("id"), _1.fetch("prefixes")] }.freeze

    ISSUED = unreserved(
      PREFIXED.merge(
        ISSUER_RULES,
        "credential assignment" => /#{ASSIGNED_NAME}#{SEPARATOR}(?:#{QUOTED_LITERAL}|#{BARE_LITERAL})/i
      )
    )

    # Shaped for masking a value inside a line, and each still names its
    # credential, so a write is refused for them too: a note stored with one
    # would hand back in the clear what a read masks. Each value is gated as the
    # read side gates it, so a note holding a reference or a placeholder stores.
    # A url's value stops at `?` and `#`, where an `@` is an email in a query;
    # a bearer token holds a digit or a symbol, where prose holds only letters.
    NAMED_SHAPES = unreserved(
      "quoted password key" =>
        /["'][\w-]*(?:password|passwd|pwd)["']\s*:\s*(?<q>["'])(?<value>#{real_value(%q([^"'\n]), '\k<q>')})\k<q>/i,
      "url credentials" => %r{\b[a-z][a-z0-9+.-]*://[^\s:/@?#]*:(?<value>#{real_value("[^\\s@/?#]", "@")})@}i,
      "bearer header" => %r{\bAuthorization:[ \t]*Bearer[ \t]+(?<value>(?=[A-Za-z_]*[\d.~+/=-])[A-Za-z0-9._~+/=-]{8,})}i
    )

    # `PGPASSWORD=` and `MYSQL_PWD=`, which the assignment shape's vocabulary
    # cannot reach. `_PWD` and never a bare `PWD`, which would refuse the
    # shell's `OLDPWD=/home/...`, and never a path, which `HOST_PWD` holds.
    # The lookbehind starts a name only where a word starts: without it a long
    # run of capitals is retried from every letter, which is quadratic.
    SHELL_VARIABLE = unreserved(
      "password variable assignment" =>
        %r{(?<![A-Za-z0-9_])[A-Z][A-Z0-9_]*(?:PASSW(?:OR)?D=|_PWD=(?!["']?[/~]))(?:#{QUOTED_VALUE}|#{BARE_LITERAL})}
    )

    WRITE = unreserved(ISSUED.merge(NAMED_SHAPES, SHELL_VARIABLE))

    # Where an assignment line starts: its indent, or the `+` or `-` (`++` in a
    # merge's combined diff) `git diff` puts before a line. A mark is taken only
    # with the name right after it, because an indented line in a diff is code,
    # whose `session = build(x)` would be masked on every changed line; an
    # indented `.env` line inside a diff is the accepted miss.
    MARGIN = '(?:[+-]{1,2}|[ \t]*)'
    # What grep, git grep and rg print before a line: `N:`, a context line's `N-`, `FILE:`,
    # `FILE:N:`, `FILE-N-`, `FILE:N:COL:`, `REV:FILE:N:`, a drive's `C:\`, and `grep -Z`'s NUL
    # after the file. It reads `key: value` as a file name too, which only over-masks.
    PATH_SEGMENT = '[^\s:\x00]+'
    GREP_LEAD = "(?:(?:[A-Za-z]:\\\\)?(?:#{PATH_SEGMENT}[:\\x00]){1,2}(?:\\d+:){0,2}|" \
                "(?:#{PATH_SEGMENT}[:\\x00])?(?:#{PATH_SEGMENT}[-\\x00])?\\d+-)".freeze
    # An indented `=` line in grep output is code far more often than a `.env`, and parking every
    # `grep -rn =` for a human costs more than that miss; a `key: value` line keeps its indent.
    LINE_LEAD = "(?:#{GREP_LEAD}|#{MARGIN})".freeze
    INDENTED_LINE_LEAD = "(?:#{GREP_LEAD})?#{MARGIN}".freeze

    # Name-agnostic on purpose, and the reason these stay off the write side:
    # WRITE's assignment shape sees only a credential word holding a literal, and
    # gating these on a name vocabulary would reproduce that narrowness over the
    # file bytes, where an unrecognized name or a dull value is exactly the risk.
    # `^` is line-anchored, which is what lets one scan cover a whole file.
    #
    # KNOWN IMPRECISION, measured rather than estimated. The argument above
    # carries the dotenv shape, which needs an `=`; it does not equally carry the
    # yaml shape, which needs only a colon and a space and so matches any prose
    # line of `word: text`. Over this repo's own markdown -- 134 files, `**/*.md`
    # less `references/repos/` and `.claude/` -- `for(:content)` matches 95, of
    # which the yaml shape alone accounts for 90, against 7 for `for(:write)`.
    #
    # Recorded rather than fixed on two grounds: the name claims a syntax and not
    # a credential, so it stays honest, and nothing here reaches the write side,
    # so no prose is refused over it. A consumer that cannot tolerate the rate
    # narrows at ITS end -- by file type, say -- not by widening a name here.
    ASSIGNMENTS = unreserved(
      "dotenv assignment" => /^#{LINE_LEAD}(?:export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*=[ \t]*\S+/,
      "toml assignment" => /^#{LINE_LEAD}[A-Za-z_][A-Za-z0-9_-]*[ \t]*=[ \t]*(?:"[^"]*"|'[^']*')/,
      "yaml assignment" => /^#{INDENTED_LINE_LEAD}[A-Za-z_][A-Za-z0-9_-]*:[ \t]+\S+/
    )

    # Credential files whose lines carry no `=` or `: ` for the assignment shapes
    # to key on. The secret is the named `value` group, so a detector can mask it
    # alone. Each is anchored to its own file grammar: a netrc entry needs
    # both a `login` and a `password`, a pgpass line is exactly five fields with a
    # numeric or `*` port, a non-numeric host and only `\:` escaping a colon in
    # a field, and an htpasswd value must be a crypt or `{SHA}` hash. That
    # keeps `/etc/passwd`, `/etc/shadow` and timestamped log lines region-free.
    #
    # KNOWN IMPRECISION for msmtprc: a bare `password <word>` line has no
    # neighbour that could confirm the file, and it must stay a region because
    # that is the whole grammar, so a prose line such as `password required` is
    # masked. Recorded rather than narrowed, on the ground that a false mask costs
    # one release decision and a missed credential costs the credential. A netrc
    # entry with no `login` is likewise not seen, because requiring one is what
    # keeps `default password reset` prose clean.
    FILE_FORMATS = unreserved(
      "netrc password" => /\b(?:machine[ \t]+\S+|default)[ \t]+
        (?:login[ \t]+\S+[ \t]+password[ \t]+(?<value>\S+)|
        password[ \t]+(?<value>\S+)[ \t]+login[ \t]+\S+)/x,
      "pgpass entry" => /^(?!\d+:)(?:[^\s:\\]|\\.)+:(?:\d+|\*):[^\s:]+:[^\s:]+:(?<value>(?:[^\s:\\]|\\.)+)$/,
      "htpasswd hash" => /^[^\s:]+:(?<value>\$(?:apr1|2[abxy]|[156])\$\S+|\{SHA\}\S+)$/,
      "msmtprc password" => /^[ \t]*password[ \t]+(?<value>\S+)[ \t]*$/
    )

    # The read side keeps the any-value shape the write side gave up, so a value
    # read from `$X` or `ENV[` is still masked: a false mask on a read costs one
    # release decision, where a false refusal on a write loses a note. The
    # named, literal and variable shapes come after the older ones, in that
    # order, so a line the older shapes already saw is journaled under the name
    # it always was.
    CONTENT = unreserved(
      ISSUED.merge("credential assignment" => /\b(?:#{VOCABULARY})\s*[:=]\s*\S+/i)
            .merge(ASSIGNMENTS, FILE_FORMATS, NAMED_SHAPES,
                   { "credential literal assignment" => WRITE.fetch("credential assignment") }, SHELL_VARIABLE)
    )

    # The issuer shapes first, so a line that is both an assignment and a known
    # issuer prefix is journaled under the shape that says more.
    SETS = { write: WRITE, content: CONTENT }.freeze

    # @param consumer [Symbol] `:write` or `:content`
    # @return [Hash{String => Regexp}] frozen; name => shape
    def self.for(consumer)
      SETS.fetch(consumer) do
        raise ArgumentError, "unknown credential-pattern consumer #{consumer.inspect}: expected #{SETS.keys.inspect}"
      end
    end
  end
end
